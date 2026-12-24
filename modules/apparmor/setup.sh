#!/bin/bash
set -euo pipefail

# AppArmor Learning Mode Setup
# Author: Dusan Panic <dpanic@gmail.com>
# Installs apparmor-utils, switches the enforcing profiles to complain (learning)
# mode, and installs a systemd timer that fires after LEARNING_DAYS to enforce (or
# remind). Sends Slack/Rocket.Chat-compatible webhook notifications.
#
# Only profiles in enforce mode take part. Ubuntu ships its app profiles (Chrome,
# Brave, Signal...) as `unconfined`, with almost no rules: complain and enforce would
# both strip that flag, and enforce would then block the app. profiles.py records
# every profile before the switch, and uninstall puts back exactly those.
#
# Docker safety (why this differs from a naive "complain everything"):
#   Some Ubuntu builds ship an AppArmor `runc`/`crun` profile that breaks
#   `docker run` (runc memfd re-exec -> "fork/exec /proc/self/fd/N: permission
#   denied") the moment the profile is LOADED -- even in COMPLAIN mode, where
#   the kernel logs every op as ALLOWED yet container creation still fails.
#   complain mode does NOT fix this; the profile must be UNLOADED/disabled.
#   So after switching to complain we run a docker smoke-test and, if container
#   creation is broken, DISABLE the container-runtime profiles (unload + symlink
#   into /etc/apparmor.d/disable/) and re-test. Those profiles are then also
#   excluded from the enforce step. Set DOCKER_SAFE=0 (or --no-docker-safe) to
#   skip this behaviour.
#
# This installer intentionally does NOT install apparmor-profiles /
# apparmor-profiles-extra: on recent Ubuntu (e.g. 26.04 "resolute" beta) that
# bundle is exactly what regresses docker, and the base apparmor package already
# ships ample profiles to learn from.
#
# Usage:
#   sudo ./setup.sh [--auto-enforce] [--no-docker-safe] <webhook-url>
#   sudo ./setup.sh --update
#   sudo ./setup.sh --uninstall
#
# Example:
#   sudo ./setup.sh --auto-enforce https://chat.example.tld/hooks/XXXX

if [[ $EUID -ne 0 ]]; then
    echo "Error: this script must be run as root (sudo)."
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${KICKSTART_STATE_DIR:=/var/lib/kickstart}"
source "$SCRIPT_DIR/../lib.sh"

# Parse flags and positional args
WEBHOOK_URL=""
AUTO_ENFORCE=0
DOCKER_SAFE="${DOCKER_SAFE:-1}"
parse_update_flag "$@"
open_record apparmor
for arg in ${_CLEAN_ARGS[@]+"${_CLEAN_ARGS[@]}"}; do
    case "$arg" in
        --auto-enforce)   AUTO_ENFORCE=1 ;;
        --no-docker-safe) DOCKER_SAFE=0 ;;
        *)                WEBHOOK_URL="$arg" ;;
    esac
done

LEARNING_DAYS=30
STATE_DIR="/var/lib/apparmor-setup"
RECORD_DIR="$STATE_DIR/profiles"        # written by profiles.py
WEBHOOK_FILE="$STATE_DIR/webhook-url"
SCRIPT_PATH="/usr/local/bin/apparmor-remind.sh"
SERVICE_PATH="/etc/systemd/system/apparmor-enforce.service"
TIMER_PATH="/etc/systemd/system/apparmor-enforce.timer"
DISABLE_DIR="/etc/apparmor.d/disable"

# Container-runtime profiles that, on some Ubuntu builds, break docker when
# loaded (even in complain mode). The docker smoke-test below disables these
# automatically when needed, and they are always excluded from enforce.
RUNTIME_PROFILES=(runc crun)

# ── Helpers ──────────────────────────────────────────────────────────────────

# Pick a smoke-test image: prefer a tiny local one, else any local image.
_smoke_image() {
    docker image inspect hello-world >/dev/null 2>&1 && { echo "hello-world"; return; }
    docker images -q 2>/dev/null | head -1
}

# Return 0 if `docker run` can create a container, 1 if container creation is
# broken by AppArmor. If docker is absent/down or no image exists, assume OK
# (nothing we can or should test).
docker_can_run() {
    command -v docker >/dev/null 2>&1 || return 0
    docker info >/dev/null 2>&1 || return 0
    local img out
    img="$(_smoke_image)"
    [[ -z "$img" ]] && return 0
    out=$(timeout 60 docker run --rm --entrypoint true "$img" 2>&1) && return 0
    # rc!=0: only treat as broken if it's the AppArmor/runc signature. Other
    # failures (e.g. image has no `true`) still mean runc init succeeded -> OK.
    echo "$out" | grep -qE 'fork/exec /proc/self/fd|unable to start container process' && return 1
    return 0
}

# Unload + persistently disable the container-runtime profiles.
disable_runtime_profiles() {
    mkdir -p "$DISABLE_DIR"
    local p
    for p in "${RUNTIME_PROFILES[@]}"; do
        [[ -f "/etc/apparmor.d/$p" ]] || continue
        apparmor_parser -R "/etc/apparmor.d/$p" 2>/dev/null || true
        ln -sf "/etc/apparmor.d/$p" "$DISABLE_DIR/$p"
        echo "  disabled (unloaded) container-runtime profile: $p"
    done
}

LOCAL_DIR=/etc/apparmor.d/local
LOCAL_APPS=(desktop-icons-ng libreoffice-soffice libreoffice-soffice.bin)

# put_override SOURCE APP: into the file the package made for it. One that an earlier release filled
# has no known original, and the profile does not load without the file, so that one stays.
put_override() {
    local file="$LOCAL_DIR/$2"
    [[ -f "$file" ]] || return 0
    if cmp -s "$1" "$file" && ! recorded file "$file"; then return 0; fi
    put_file "$1" "$file" 644
}

# Fill the local overrides of the desktop profiles, where they exist, so bwrap works under them
write_local_overrides() {
    cat << 'EOF' > "$WORK/bwrap"
  capability,
  network,
  unix,
  dbus,
  ptrace,
  signal,
  mount,
  remount,
  umount,
  pivot_root,
  allow file rwlkm /{**,},
  /{usr/,}bin/** rmix,
  /{usr/,}sbin/** rmix,
  /usr/local/** rmix,
  /usr/lib/** rmix,
  /opt/** rmix,
  /snap/bin/* rmix,
  owner @{HOME}/** rmix,
  @{PROC}/sys/user/max_user_namespaces r,
  @{PROC}/sys/kernel/overflowuid r,
  @{PROC}/sys/kernel/overflowgid r,
  @{PROC}/[0-9]*/cgroup r,
  @{PROC}/[0-9]*/setgroups rw,
  @{PROC}/[0-9]*/uid_map rw,
  @{PROC}/[0-9]*/gid_map rw,
  /sys/fs/cgroup/** r,
  owner @{HOME}/.local/share/gvfs-metadata/** r,
EOF

    cat << 'EOF' > "$WORK/bwrap-lo"
  capability,
  network,
  unix,
  dbus,
  ptrace,
  signal,
  mount,
  remount,
  umount,
  pivot_root,
  allow file rwlkm /{**,},
  /{usr/,}bin/* rmix,
  /{usr/,}sbin/* rmix,
  /usr/local/** rmix,
  /usr/libexec/** rmix,
  /opt/** rmix,
  /snap/bin/* rmix,
  owner @{HOME}/** rmix,
  @{PROC}/sys/user/max_user_namespaces r,
  @{PROC}/sys/kernel/overflowuid r,
  @{PROC}/sys/kernel/overflowgid r,
  @{PROC}/[0-9]*/cgroup r,
  @{PROC}/[0-9]*/setgroups rw,
  @{PROC}/[0-9]*/uid_map rw,
  @{PROC}/[0-9]*/gid_map rw,
  /sys/fs/cgroup/** r,
  owner @{HOME}/.local/share/gvfs-metadata/** r,
EOF

    put_override "$WORK/bwrap" desktop-icons-ng
    put_override "$WORK/bwrap-lo" libreoffice-soffice
    put_override "$WORK/bwrap-lo" libreoffice-soffice.bin
}

profiles() { python3 "$SCRIPT_DIR/profiles.py" "$@"; }

# Load the profile files named on stdin as "reload <file>" again.
reload_profiles() {
    local action f failed=0
    while read -r action f; do
        [[ "$action" == "reload" ]] || continue
        apparmor_parser -r "$f" >/dev/null || failed=$((failed + 1))
    done
    [[ $failed -eq 0 ]] || echo "  WARNING: $failed profile(s) did not load; a reboot loads them again." >&2
}

# Versions up to 1.11.0 kept no record and damaged some profiles; put that right once.
repair_old_setup() {
    [[ -d "$RECORD_DIR" ]] && return 0
    local legacy=()
    [[ -f "$SCRIPT_PATH" ]] && legacy=(--legacy)
    profiles repair "${legacy[@]}" | reload_profiles
}

# Break down the profiles that stayed in enforce after the complain switch.
# `aa-complain /etc/apparmor.d/*` only reaches profiles that live in that
# directory, so the learning window is never total and the step above must not
# read as if it were: snapd keeps its own profiles under
# /var/lib/snapd/apparmor/profiles/ and re-enforces them on every refresh, and
# child profiles (parent//hat) keep the mode they were compiled with because
# aa-complain on the parent does not cascade. Both are expected. Anything else
# is a profile that genuinely failed to switch, so name it -- that is the case
# worth acting on, and it was previously indistinguishable from the other two
# in the bare "still in enforce: N" count.
report_enforce_holdouts() {
    command -v python3 &>/dev/null || { echo "    (install python3 for a breakdown of the holdouts)"; return 0; }
    local snapd=0 child=0 p
    local -a other=()
    while read -r p; do
        [[ -z "$p" ]] && continue
        case "$p" in
            snap.*|snap-update-ns.*|*/snapd/*/snap-confine) snapd=$((snapd + 1)) ;;
            *//*)                                           child=$((child + 1)) ;;
            *)                                              other+=("$p") ;;
        esac
    done < <(aa-status --json 2>/dev/null | python3 -c '
import json, sys
try:
    profiles = json.load(sys.stdin)["profiles"]
except Exception:
    sys.exit(0)
for name, mode in profiles.items():
    if mode == "enforce":
        print(name)
' 2>/dev/null)

    echo "    snapd-owned (not in /etc/apparmor.d, re-enforced on refresh): $snapd"
    echo "    child profiles (parent//hat, mode does not cascade):          $child"
    if [[ ${#other[@]} -gt 0 ]]; then
        echo "    FAILED to switch -- investigate: ${other[*]}"
    else
        echo "    failed to switch:                                             0"
    fi
    [[ $snapd -gt 0 ]] && echo "  NOTE: snaps stay enforcing through the learning window -- their denials are real blocks, not learning noise."
    return 0
}

# ── Uninstall ────────────────────────────────────────────────────────────────

if [[ "$UNINSTALL" == true ]]; then
    echo "=== AppArmor -- Revert ==="
    echo ""
    echo "[1/3] Putting the profiles that learned back into enforce..."
    repair_old_setup
    _todo="$(profiles restore)"
    reload_profiles <<< "$_todo"
    # Profiles edited since (aa-logprof) keep the edits and only change mode.
    mapfile -t _edited < <(sed -n 's/^enforce //p' <<< "$_todo")
    if [[ ${#_edited[@]} -gt 0 ]]; then
        aa-enforce "${_edited[@]}" || echo "  WARNING: aa-enforce failed; still in complain mode: ${_edited[*]}" >&2
    fi
    echo "  done."
    for _p in "${RUNTIME_PROFILES[@]}"; do
        [[ -L "$DISABLE_DIR/$_p" ]] || continue
        echo "  $_p stays disabled so docker keeps working; on a fixed AppArmor build: sudo rm $DISABLE_DIR/$_p"
    done

    echo "[2/3] Removing reminder script and timer..."
    if has_record; then
        _overrides=()
        for _p in "${LOCAL_APPS[@]}"; do
            if recorded file "$LOCAL_DIR/$_p" && [[ -f "/etc/apparmor.d/$_p" && ! -e "$DISABLE_DIR/$_p" ]]; then _overrides+=("$_p"); fi
        done
        drop_tree "$STATE_DIR"
        undo_recorded
        for _p in ${_overrides[@]+"${_overrides[@]}"}; do echo "reload /etc/apparmor.d/$_p"; done | reload_profiles
    else
        systemctl disable apparmor-enforce.timer 2>/dev/null || true
        systemctl stop apparmor-enforce.timer 2>/dev/null || true
        rm -f "$SERVICE_PATH" "$TIMER_PATH" "$SCRIPT_PATH"
        rm -rf "$STATE_DIR"
    fi
    systemctl daemon-reload
    echo "  done."

    echo "[3/3] Status..."
    aa-status 2>/dev/null | head -10 || true

    echo ""
    echo "=== AppArmor revert complete ==="
    exit 0
fi

if [[ -z "$WEBHOOK_URL" && -f "$WEBHOOK_FILE" ]]; then
    WEBHOOK_URL="$(cat "$WEBHOOK_FILE")"
fi
# Versions up to 1.11.0 kept the address inside the script, which every user can read
if [[ -z "$WEBHOOK_URL" && -f "$SCRIPT_PATH" ]]; then
    WEBHOOK_URL=$(grep -oP '^WEBHOOK_URL="\K[^"]+' "$SCRIPT_PATH" 2>/dev/null || true)
fi

if [[ -z "$WEBHOOK_URL" ]]; then
    echo "Error: webhook URL is required."
    echo "Usage: sudo $0 [--auto-enforce] [--no-docker-safe] <webhook-url>"
    exit 1
fi

# Restrict the address to the URL character classes from RFC 3986, so that no
# quote, control byte or shell metacharacter is ever stored.
if [[ ! "$WEBHOOK_URL" =~ ^https://[A-Za-z0-9._~:/?\#%@\&=+-]+$ ]]; then
    echo "Error: webhook URL is not valid."
    echo "       Allowed: A-Z a-z 0-9 . _ ~ : / ? # % @ & = + -"
    echo "       Must start with https://"
    exit 1
fi

echo "=== AppArmor Learning Mode Setup ==="
echo "  Learning period: ${LEARNING_DAYS} days"
if [[ "$AUTO_ENFORCE" == "1" ]]; then
    echo "  Mode: AUTO-ENFORCE (profiles switch to enforce after ${LEARNING_DAYS} days, except ${RUNTIME_PROFILES[*]})"
else
    echo "  Mode: REMINDER ONLY (manual enforce after ${LEARNING_DAYS} days)"
fi
echo "  Docker-safe: $([[ "$DOCKER_SAFE" == "1" ]] && echo on || echo off)"
echo "  Webhook: $(cut -d/ -f1-3 <<< "$WEBHOOK_URL")/..."
echo ""

# The address lets anyone post to the channel, so only root may read it
if [[ ! -d "$STATE_DIR" ]]; then record_tree "$STATE_DIR"; fi
mkdir -p "$STATE_DIR"
command install -m 600 /dev/null "$WEBHOOK_FILE"
echo "$WEBHOOK_URL" > "$WEBHOOK_FILE"

echo "[1/5] Installing apparmor-utils..."
# Deliberately NOT installing apparmor-profiles / apparmor-profiles-extra -- see
# the header note. The base apparmor package already provides the profiles.
apt_install apparmor-utils
write_local_overrides
repair_old_setup
echo "  done."

echo "[2/5] Switching the enforcing profiles to complain (learning) mode..."
_list="$(profiles learn)"
mapfile -t _learn < <(sed '/^$/d' <<< "$_list")
_aa_rc=0
if [[ ${#_learn[@]} -gt 0 ]]; then
    # One bad profile makes aa-complain stop; the rest of the setup still goes on.
    aa-complain "${_learn[@]}" 2>&1 | tail -5 || _aa_rc=${PIPESTATUS[0]}
fi
read -r COVERED TOTAL < <(profiles coverage)
LEARNING_OK=0
[[ $_aa_rc -eq 0 && "$COVERED" == "$TOTAL" ]] && LEARNING_OK=1
echo "  In complain mode: $COVERED of $TOTAL profile files."
[[ $LEARNING_OK -eq 1 ]] || echo "  WARNING: aa-complain stopped early (exit $_aa_rc), see its message above." >&2

if [[ "$DOCKER_SAFE" == "1" ]]; then
    echo "  docker-safe: testing container creation under complain mode..."
    if docker_can_run; then
        echo "  docker OK under complain -- no runtime profiles need disabling."
    else
        echo "  docker BROKEN under complain -- complain is not enough on this AppArmor build."
        echo "  Disabling container-runtime profiles:"
        disable_runtime_profiles
        if docker_can_run; then
            echo "  docker OK after disabling ${RUNTIME_PROFILES[*]}."
        else
            echo "  WARNING: docker still broken after disabling ${RUNTIME_PROFILES[*]} -- investigate manually." >&2
        fi
    fi
fi
echo ""
# apparmor 4.x/5.x rewrote aa-status; its listing no longer appends "(complain)"
# per profile, so `grep -c complain` always returns 1. Use the machine-readable
# count flags instead (supported on both the legacy and the new binary).
COMPLAIN_COUNT=$(aa-status --count --complaining 2>/dev/null || echo "?")
ENFORCE_COUNT=$(aa-status --count --enforced 2>/dev/null || echo "?")
echo "  Profiles in complain mode: $COMPLAIN_COUNT"
echo "  Profiles still in enforce: $ENFORCE_COUNT"
report_enforce_holdouts
echo "  done."

echo "[3/5] Creating reminder/enforce script at $SCRIPT_PATH..."
cat > "$WORK/remind" << 'REMIND_SCRIPT'
#!/bin/bash
# Generated by os-kickstart apparmor setup.sh -- fired once by a systemd timer.
#   sudo apparmor-remind.sh --enforce    enforce the profiles that learned
#   sudo apparmor-remind.sh --complain   put them back into learning
WEBHOOK_URL="$(cat __STATE_DIR__/webhook-url 2>/dev/null)"
RECORD_DIR="__STATE_DIR__/profiles"
AUTO_ENFORCE="__AUTO_ENFORCE__"
LEARNING_DAYS="__LEARNING_DAYS__"
DISABLE_DIR="/etc/apparmor.d/disable"
RUNTIME_PROFILES=(__RUNTIME_PROFILES__)
HOSTNAME=$(hostname)

# Run aa-enforce or aa-complain on the profiles this setup switched, and no others: those
# shipped as unconfined would lose that flag. Disabled ones stay disabled.
switch_mode() {
    local tool="$1" copy name file files=()
    for copy in "$RECORD_DIR"/*; do
        name="$(basename "$copy")"
        file="/etc/apparmor.d/$name"
        [ -f "$file" ] && [ ! -e "$DISABLE_DIR/$name" ] || continue
        grep -qE 'flags=\([^)]*(unconfined|default_allow)' "$file" && continue
        files+=("$file")
    done
    [ ${#files[@]} -eq 0 ] || "$tool" "${files[@]}"
}

case "${1:-}" in
    --enforce)  switch_mode aa-enforce; exit ;;
    --complain) switch_mode aa-complain; exit ;;
esac

# 0 if docker can create a container, 1 if AppArmor breaks it.
docker_ok() {
    command -v docker >/dev/null 2>&1 || return 0
    docker info >/dev/null 2>&1 || return 0
    local img out
    img=$(docker image inspect hello-world >/dev/null 2>&1 && echo hello-world || docker images -q | head -1)
    [ -z "$img" ] && return 0
    out=$(timeout 60 docker run --rm --entrypoint true "$img" 2>&1) && return 0
    echo "$out" | grep -qE 'fork/exec /proc/self/fd|unable to start container process' && return 1
    return 0
}

if [ "$AUTO_ENFORCE" = "1" ]; then
    switch_mode aa-enforce >/dev/null 2>&1 || true
    # Belt-and-suspenders: keep the runtime profiles unloaded.
    for p in "${RUNTIME_PROFILES[@]}"; do apparmor_parser -R "/etc/apparmor.d/$p" 2>/dev/null || true; done
    logger "AppArmor: auto-enforced (excluding ${RUNTIME_PROFILES[*]}) after ${LEARNING_DAYS}-day learning period"

    ENFORCED=$(aa-status --count --enforced 2>/dev/null || echo "?")
    if docker_ok; then
        DOCKER_LINE="\n*Docker smoke-test:* :white_check_mark: PASS"
    else
        DOCKER_LINE="\n*Docker smoke-test:* :rotating_light: FAIL -- revert: \`sudo $0 --complain\`"
    fi
    MESSAGE_TEXT=":shield: *AppArmor: ${LEARNING_DAYS}-day learning complete -- AUTO-ENFORCED on \`${HOSTNAME}\`*\n\n*Profiles enforced:* ${ENFORCED}\n*Kept disabled (would break docker):* ${RUNTIME_PROFILES[*]}${DOCKER_LINE}\n\nVerify:\n\`\`\`\nsudo aa-status | head -20\n\`\`\`\nIf something breaks, revert with:\n\`\`\`\nsudo $0 --complain\n\`\`\`"
else
    PROFILES_COUNT=$(aa-status --count --complaining 2>/dev/null || echo "?")
    LOG_VIOLATIONS=$(journalctl -t kernel --since "__LEARNING_DAYS__ days ago" 2>/dev/null | grep -c 'apparmor="ALLOWED"' || true)
    MESSAGE_TEXT=":shield: *AppArmor: ${LEARNING_DAYS}-day learning period is complete*\n\n*Host:* \`${HOSTNAME}\`\n*Profiles in complain mode:* ${PROFILES_COUNT}\n*Logged allowed violations:* ${LOG_VIOLATIONS}\n\nReview learned rules:\n\`\`\`\nsudo aa-logprof\n\`\`\`\nThen enforce the profiles that learned:\n\`\`\`\nsudo $0 --enforce\n\`\`\`\nVerify:\n\`\`\`\nsudo aa-status | head -20\n\`\`\`"
fi

curl -s -X POST "$WEBHOOK_URL" \
  -H 'Content-Type: application/json' \
  -d @- <<EOFMSG
{
  "username": "AppArmor Bot",
  "icon_emoji": ":shield:",
  "text": "${MESSAGE_TEXT}\n\n---\n_Sent automatically by a systemd timer. The timer is now disabled._"
}
EOFMSG

logger "AppArmor: learning period notification sent."
systemctl disable apparmor-enforce.timer 2>/dev/null
REMIND_SCRIPT

sed -i "s|__STATE_DIR__|${STATE_DIR}|g; s|__LEARNING_DAYS__|${LEARNING_DAYS}|g; s|__AUTO_ENFORCE__|${AUTO_ENFORCE}|g; s|__RUNTIME_PROFILES__|${RUNTIME_PROFILES[*]}|g" "$WORK/remind"
put_own "$WORK/remind" "$SCRIPT_PATH" 755
echo "  done."

# A date, not a countdown: a countdown starts again at every boot. Running setup again keeps it.
DUE="$(sed -n 's/^OnCalendar=//p' "$TIMER_PATH" 2>/dev/null || true)"
if [[ "$UPDATE" == true || -z "$DUE" || "$(date -d "$DUE" +%s)" -le "$(date +%s)" ]]; then
    DUE="$(date -d "+${LEARNING_DAYS} days" '+%Y-%m-%d %H:%M:%S')"
fi

echo "[4/5] Creating systemd timer (fires on $DUE)..."
cat > "$WORK/service" << EOF
[Unit]
Description=AppArmor learning reminder/enforce (webhook notification)
After=docker.service apparmor.service
Wants=docker.service

[Service]
Type=oneshot
ExecStart=$SCRIPT_PATH
EOF

cat > "$WORK/timer" << EOF
[Unit]
Description=Trigger AppArmor reminder/enforce after ${LEARNING_DAYS} days

[Timer]
OnCalendar=$DUE
AccuracySec=1h
Persistent=true

[Install]
WantedBy=timers.target
EOF

put_own "$WORK/service" "$SERVICE_PATH" 644
put_own "$WORK/timer" "$TIMER_PATH" 644
record unit apparmor-enforce.timer
systemctl daemon-reload
systemctl enable --now apparmor-enforce.timer
close_record
echo "  done."

LEFT_DAYS=$(( ($(date -d "$DUE" +%s) - $(date +%s) + 86399) / 86400 ))
echo "[5/5] Sending test message..."
if [[ "$AUTO_ENFORCE" == "1" ]]; then
    TEST_TEXT=":white_check_mark: *AppArmor learning mode activated on \`$(hostname)\`* ($COVERED of $TOTAL profile files).\n*AUTO-ENFORCE* in ${LEFT_DAYS} days (except ${RUNTIME_PROFILES[*]})."
else
    TEST_TEXT=":white_check_mark: *AppArmor learning mode activated on \`$(hostname)\`* ($COVERED of $TOTAL profile files).\nReminder in ${LEFT_DAYS} days."
fi
HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" --max-time 15 -X POST "$WEBHOOK_URL" \
  -H 'Content-Type: application/json' \
  -d "{\"username\": \"AppArmor Bot\", \"icon_emoji\": \":shield:\", \"text\": \"${TEST_TEXT}\"}") || true

if [[ "$HTTP_CODE" == "200" ]]; then
    echo "  webhook test: OK (HTTP $HTTP_CODE)"
else
    echo "  webhook test: FAILED (HTTP $HTTP_CODE) -- the setup is in place, but check the address"
fi
echo "  done."

echo ""
if [[ $LEARNING_OK -eq 1 ]]; then
    echo "=== AppArmor setup complete ==="
else
    echo "=== AppArmor setup NOT complete: $COVERED of $TOTAL profile files are in learning mode ==="
fi
echo ""
echo "Timer fires on: $(date -d "$DUE" '+%A %Y-%m-%d %H:%M')"
if ls "$DISABLE_DIR"/* >/dev/null 2>&1; then
    echo "Disabled (kept out of complain/enforce to protect docker): $(basename -a "$DISABLE_DIR"/* | tr '\n' ' ')"
fi
echo ""
if [[ "$AUTO_ENFORCE" == "1" ]]; then
    echo "Mode: AUTO-ENFORCE (excluding ${RUNTIME_PROFILES[*]})"
    echo "  To cancel: sudo systemctl disable --now apparmor-enforce.timer"
else
    echo "Mode: REMINDER (manual enforce)"
    echo "  After the reminder: sudo aa-logprof ; then: sudo $SCRIPT_PATH --enforce"
fi
[[ $LEARNING_OK -eq 1 ]]
