#!/bin/bash
set -euo pipefail

# Kernel & network optimization: sysctl, limits, scheduler, autotune
# Author: Dusan Panic <dpanic@gmail.com>
# Source: https://github.com/dpanic/patchfiles
# Safe to re-run -- idempotent
#
# Usage:
#   ./optimize.sh                           # apply all optimizations, IPv6 stays on
#   ./optimize.sh sysctl limits scheduler cpufreq   # apply only listed components
#   ./optimize.sh ipv6                      # turn IPv6 off
#
# Requires: sudo (all files are system-level)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$REPO_DIR/lib.sh"

ALL_COMPONENTS=(sysctl ipv6 limits scheduler autotune cpufreq)
parse_update_flag "$@"
COMPONENTS=("${_CLEAN_ARGS[@]}")
if [[ ${#COMPONENTS[@]} -eq 0 ]]; then
    COMPONENTS=("${ALL_COMPONENTS[@]}")
    # IPv6 goes off only when somebody asks for it by name.
    [[ "$UNINSTALL" == true ]] || COMPONENTS=(sysctl limits scheduler autotune cpufreq)
fi

want() {
    local c
    for c in "${COMPONENTS[@]}"; do [[ "$c" == "$1" ]] && return 0; done
    return 1
}

STEP=0
count_steps() {
    local total=0
    for c in "${ALL_COMPONENTS[@]}"; do want "$c" && total=$((total + 1)); done
    echo "$total"
}
TOTAL=$(count_steps)
next() { STEP=$((STEP + 1)); echo "[$STEP/$TOTAL] $1..."; }

SYSCTL_CONF=/etc/sysctl.d/90-kickstart.conf
IPV6_CONF=/etc/sysctl.d/91-kickstart-no-ipv6.conf
SCHEDULER_RULES=/etc/udev/rules.d/60-scheduler.rules
RTPRIO_CONF=/etc/systemd/user.conf.d/10-rtprio.conf
CPU_STATE=/var/lib/kickstart/cpu-governor

# What earlier releases installed, so that their files are not taken for the user's.
LIMITS_REFS=("$SCRIPT_DIR/limits.conf" 027d99b05463ff765b50a773b96a02ba41e3a68499ee52a142083556256cb267)
AUTOTUNE_REFS=(
    0dd2bf8ef96aac915a5cf85cc5483140106d60f59f6412d98f44fe572d4b44c7
    5bfd4d18e6352e244c7b3b210df9fb48b5eb8ee81490be043715900fe72ae8f8
    99302aff77b29b6eb3534e73eba981e0510475c53e10fcdd75cff44d62ece417
    d8b4b0d651f330c3b6441de382693194d060bc1c4355020f11ec565b85e31ee4
)
SCHEDULER_REFS=(
    "$SCRIPT_DIR/60-scheduler.rules"
    4012ce569129fe5bfba6d8ea1514b1a01407e74368d1031f8afcfa0a54253a6e
    9091ace6c07aad5404843e905121a7990c217e7c519a0af7dc94a76edad64a0f
)

# ── /etc/sysctl.conf belongs to the user ──────────────────────────────────────
# v1.11.0 moved it to .pre-sysctld and left a pointer; releases before it wrote kickstart's own
# settings there, with the original in .bak-kickstart.
restore_sysctl_conf() {
    local file=/etc/sysctl.conf from
    [[ -f "$file" ]] || return 0
    grep -qE '^# (kickstart: these settings moved to|KICKSTART)' "$file" || return 0
    for from in "$file.pre-sysctld" "$file.bak-kickstart"; do
        [[ -f "$from" ]] || continue
        head -n 3 "$from" | grep -qE '^# (kickstart: these|KICKSTART)' && continue
        sudo mv "$from" "$file"
        remove "$file: your original is back"
        return 0
    done
}

# ── Lines kickstart adds to files of the system ───────────────────────────────
# drop_lines FILE COMMENT NEXT: takes out the comment and the line under it, nothing else.
drop_lines() {
    local file="$1"
    grep -qxF "$2" "$file" 2>/dev/null || return 0
    sudo sed -i "/^$2\$/{N;/\n$3\$/d}" "$file"
    # v1.11.0 copied the file before adding the same lines.
    if [[ -f "$file.bak-kickstart" ]] && cmp -s "$file" "$file.bak-kickstart"; then
        sudo rm -f "$file.bak-kickstart"
    fi
    remove "kickstart's lines taken out of $file"
}

# own_lines FILE COMMENT NEXT NEXT_REGEXP PRESENT_REGEXP: the comment and the line under it at the
# end of FILE, unless something there matches PRESENT already.
own_lines() {
    [[ -f "$1" ]] || { skip "$1 does not exist"; return 0; }
    if recorded line "$1" "$3" && grep -qxF -- "$3" "$1"; then return 0; fi
    # Those of an earlier release, or with a limit that is not the kernel's any more.
    drop_lines "$1" "$2" "$4" >/dev/null
    if grep -qE "$5" "$1"; then
        skip "$1 has its own setting for this"
        return 0
    fi
    add_line "$1" "$2"
    add_line "$1" "$3"
    echo "  added to $1: $3"
}

PAM_NEXT="session required pam_limits.so"
PAM_DESKTOP="# KICKSTART -- enable pam_limits for desktop sessions"
PAM_SSH="# KICKSTART -- enable pam_limits for SSH sessions"
SYSTEM_NOFILE="# KICKSTART -- increase systemd file descriptor limit"
USER_NOFILE="# KICKSTART -- increase systemd user file descriptor limit"

LIMITS_CONF=/etc/security/limits.conf
# The kernel refuses more than fs.nr_open, and pam_limits then keeps the old limit without a word.
# Ubuntu 24.04 has 1048576 there, 26.04 raises it.
render_limits() {
    local max
    max="$(cat "${KICKSTART_PROC:-/proc}/sys/fs/nr_open" 2>/dev/null || echo 1048576)"
    NOFILE=2097152
    [[ "$max" -ge "$NOFILE" ]] || NOFILE="$max"
    LIMITS_NEW="$WORK/limits.conf"
    sed "s/ nofile 2097152\$/ nofile $NOFILE/" "$SCRIPT_DIR/limits.conf" >"$LIMITS_NEW"
    LIMITS_REFS+=("$LIMITS_NEW")
}

nofile_lines() { own_lines "$1" "$2" "DefaultLimitNOFILE=$NOFILE" "DefaultLimitNOFILE=[0-9]*" '^DefaultLimitNOFILE='; }
pam_lines() { own_lines "$1" "$2" "$PAM_NEXT" "$PAM_NEXT" '^[^#]*pam_limits\.so'; }

# pam_limits wants the file to exist.
empty_limits() {
    printf '%s\n' '# See limits.conf(5). An older kickstart wrote over the original and its only backup.' \
        '# The default of the distribution holds nothing but comments, like this file.' \
        | sudo tee "$LIMITS_CONF" >/dev/null
    remove "$LIMITS_CONF is empty again. Your original is gone: an older kickstart wrote over its backup"
}

undo_setting() {
    [[ "$1" == cpu-freq-cap.service ]] || { error "unknown setting $1 in $RECORD"; return 1; }
    if [[ "$2" == enabled && -f /etc/systemd/system/cpu-freq-cap.service ]]; then
        sudo systemctl enable --now cpu-freq-cap.service || return 1
        echo "  your cpu-freq-cap.service is on again"
    fi
}

# ── IPv6 ──────────────────────────────────────────────────────────────────────
ipv6_on_now() {
    local key failed=false
    for key in all default lo; do
        sudo sysctl -w "net.ipv6.conf.$key.disable_ipv6=0" >/dev/null 2>&1 || failed=true
    done
    # A file of the user's own that keeps IPv6 off still counts.
    sudo sysctl --system >/dev/null 2>&1 || true
    if [[ "$failed" == true ]]; then
        warn "IPv6 could not be turned on right now; it is back after a reboot"
    elif [[ "$(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null)" == 1 ]]; then
        warn "IPv6 is still off: another file under /etc/sysctl.d or /etc/sysctl.conf says so"
    else
        echo "  IPv6 is on again. An address from the router may need a reconnect of the network."
    fi
}

TITLE="Optimization"
[[ "$UNINSTALL" == true ]] && TITLE="Revert"
echo "=== Kernel & Network $TITLE ==="
echo "  Components: ${COMPONENTS[*]}"
echo ""

if [[ "$UNINSTALL" == true ]]; then
    if want "cpufreq"; then
        echo "[REVERT] CPU governor pin..."
        open_record kernel-cpufreq
        profile="$(awk '$1 == "profile" { print $2 }' "$CPU_STATE" 2>/dev/null)" || true
        if has_record; then
            undo_recorded
        else
            # The one from v1.11.0 would leave every core at its lowest clock when it is stopped.
            if [[ -f /usr/bin/kickstart-cpu-governor.sh ]]; then
                sudo install -m 755 "$SCRIPT_DIR/cpu-governor.sh" /usr/bin/kickstart-cpu-governor.sh
            fi
            sudo systemctl disable --now kickstart-cpu-governor.path 2>/dev/null || true
            sudo systemctl disable --now kickstart-cpu-governor.service 2>/dev/null || true
            sudo rm -f \
                /etc/systemd/system/kickstart-cpu-governor.service \
                /etc/systemd/system/kickstart-cpu-governor-reapply.service \
                /etc/systemd/system/kickstart-cpu-governor.path \
                /usr/bin/kickstart-cpu-governor.sh \
                /etc/systemd/user.conf.d/10-kickstart-rttime.conf \
                /etc/systemd/user.conf.d/10-kickstart-rtprio.conf \
                "$CPU_STATE"
            restore_original "$RTPRIO_CONF" || true
            sudo rmdir /var/lib/kickstart 2>/dev/null || true
            # Whether it was on before is not known, and it would fight a fresh install.
            if [[ -f /etc/systemd/system/cpu-freq-cap.service ]]; then
                echo "  note: kickstart disabled your cpu-freq-cap.service; restore with"
                echo "        sudo systemctl enable --now cpu-freq-cap.service"
            fi
        fi
        sudo systemctl daemon-reload
        powerprofilesctl set "${profile:-balanced}" >/dev/null 2>&1 || true
        remove "CPU governor units + user RTTIME drop-in removed (reboot to drop RTTIME)"
    fi

    if want "autotune"; then
        echo "[REVERT] autotune service..."
        open_record kernel-autotune
        if has_record; then
            undo_recorded
        else
            sudo systemctl disable --now autotune.service 2>/dev/null || true
            sudo rm -f /etc/systemd/system/autotune.service /usr/bin/autotune.sh
        fi
        sudo systemctl daemon-reload
        remove "autotune service and script removed"
    fi

    if want "scheduler"; then
        echo "[REVERT] I/O scheduler..."
        open_record kernel-scheduler
        if has_record; then undo_recorded; else remove_ours "$SCHEDULER_RULES" "${SCHEDULER_REFS[@]}"; fi
        sudo udevadm control --reload 2>/dev/null || true
    fi

    if want "limits"; then
        echo "[REVERT] limits..."
        open_record kernel-limits
        if has_record; then
            undo_recorded
            if [[ ! -f "$LIMITS_CONF" ]]; then empty_limits; fi
        else
            render_limits
            if ! restore_original "$LIMITS_CONF" "${LIMITS_REFS[@]}"; then
                if is_ours "$LIMITS_CONF" "${LIMITS_REFS[@]}"; then
                    empty_limits
                else
                    skip "$LIMITS_CONF is not the file kickstart wrote, left as it is"
                fi
            fi
            drop_lines /etc/pam.d/common-session "$PAM_DESKTOP" "$PAM_NEXT"
            drop_lines /etc/pam.d/common-session-noninteractive "$PAM_SSH" "$PAM_NEXT"
            drop_lines /etc/systemd/system.conf "$SYSTEM_NOFILE" "DefaultLimitNOFILE=[0-9]*"
            drop_lines /etc/systemd/user.conf "$USER_NOFILE" "DefaultLimitNOFILE=[0-9]*"
        fi
    fi

    if want "sysctl"; then
        echo "[REVERT] sysctl..."
        open_record kernel-sysctl
        # Up to v1.11.0 this file turned IPv6 off too.
        IPV6_WAS_HERE=false
        if has_record; then
            undo_recorded
        else
            if grep -q '^net.ipv6.conf.all.disable_ipv6' "$SYSCTL_CONF" 2>/dev/null; then IPV6_WAS_HERE=true; fi
            sudo rm -f /etc/modules-load.d/kickstart.conf "$SYSCTL_CONF"
            restore_sysctl_conf
            remove "$SYSCTL_CONF removed"
        fi
        sudo sysctl --system >/dev/null 2>&1 || true
        if [[ "$IPV6_WAS_HERE" == true && ! -f "$IPV6_CONF" ]]; then ipv6_on_now; fi
    fi

    if want "ipv6"; then
        echo "[REVERT] IPv6..."
        open_record kernel-ipv6
        if [[ -f "$IPV6_CONF" ]]; then
            if has_record; then
                undo_recorded
            else
                sudo rm -f "$IPV6_CONF"
                remove "$IPV6_CONF removed"
            fi
            ipv6_on_now
        else
            skip "kickstart has not turned IPv6 off here"
        fi
    fi

    echo ""
    echo "=== Kernel optimization revert complete ==="
    echo "  A reboot is recommended to fully apply reverted settings."
    exit 0
fi

# ── sysctl drop-in ────────────────────────────────────────────────────────────
if want "sysctl"; then
    next "90-kickstart.conf"
    open_record kernel-sysctl

    # /etc/sysctl.conf is a dead end: systemd-sysctl only scans /etc/sysctl.d,
    # /run/sysctl.d, /usr/lib/sysctl.d and /usr/local/lib/sysctl.d, and Ubuntu 26.04
    # dropped the /etc/sysctl.d/99-sysctl.conf symlink that used to bridge the two.
    # Everything written there applied once via `sysctl -p` and was gone after a reboot.
    HAD_NO_IPV6=false
    if grep -q '^net.ipv6.conf.all.disable_ipv6' "$SYSCTL_CONF" 2>/dev/null; then HAD_NO_IPV6=true; fi
    put_own "$SCRIPT_DIR/90-kickstart.conf" "$SYSCTL_CONF" 644

    restore_sysctl_conf
    if [[ "$HAD_NO_IPV6" == true && ! -f "$IPV6_CONF" ]] && ! want "ipv6"; then
        warn "earlier releases turned IPv6 off here without saying so. It comes back at the next reboot;"
        echo "    to keep it off, pick \"disable IPv6\" as well"
    fi

    # Some keys are backed by loadable modules that aren't auto-loaded:
    #   tcp_bbr      -> net.ipv4.tcp_congestion_control = bbr
    #   nf_conntrack -> net.netfilter.nf_conntrack_* (also races systemd-sysctl at boot)
    # Load + persist them so the settings actually apply and survive reboot.
    printf 'tcp_bbr\nnf_conntrack\n' >"$WORK/modules-load"
    put_own "$WORK/modules-load" /etc/modules-load.d/kickstart.conf 644
    sudo modprobe tcp_bbr 2>/dev/null || true
    sudo modprobe nf_conntrack 2>/dev/null || true

    sudo sysctl --system >/dev/null 2>&1 || echo "  warning: some sysctl params may require autotune/reboot"

    # Assert the load-bearing optimization actually took -- don't silently stay on cubic.
    _cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "?")
    if [[ "$_cc" == "bbr" ]]; then
        echo "  congestion control: bbr"
    else
        echo "  WARNING: congestion control is '$_cc', expected bbr (tcp_bbr unavailable on this kernel?)"
    fi
    echo "  done: /etc/sysctl.d/90-kickstart.conf (from modules/kernel/90-kickstart.conf)"
fi

# ── ipv6 ──────────────────────────────────────────────────────────────────────
if want "ipv6"; then
    next "IPv6 off"

    read -r CLIENT_ADDR _ <<<"${SSH_CONNECTION:-}"
    if [[ "$CLIENT_ADDR" == *:* ]]; then
        error "you are connected over IPv6; this would cut you off. Nothing was changed. Connect over IPv4 first."
        exit 1
    fi
    open_record kernel-ipv6
    put_own "$SCRIPT_DIR/91-kickstart-no-ipv6.conf" "$IPV6_CONF" 644
    if sudo sysctl -p "$IPV6_CONF" >/dev/null 2>&1; then
        echo "  IPv6 is off, now and after a reboot. Uninstall this item to turn it on again."
    else
        warn "IPv6 could not be turned off right now; it is off after a reboot"
    fi
    echo "  done: $IPV6_CONF"
fi

# ── limits ────────────────────────────────────────────────────────────────────
if want "limits"; then
    next "file descriptor & process limits"

    open_record kernel-limits
    render_limits
    put_file "$LIMITS_NEW" "$LIMITS_CONF" 644 "${LIMITS_REFS[@]}"
    echo "  done: $LIMITS_CONF (open files: $NOFILE)"
    if [[ "$NOFILE" -lt 2097152 ]]; then echo "  this kernel allows no more than $NOFILE open files (fs.nr_open)"; fi

    pam_lines /etc/pam.d/common-session "$PAM_DESKTOP"
    pam_lines /etc/pam.d/common-session-noninteractive "$PAM_SSH"
    nofile_lines /etc/systemd/system.conf "$SYSTEM_NOFILE"
    nofile_lines /etc/systemd/user.conf "$USER_NOFILE"

    echo "  done: limits + PAM + systemd"
fi

# ── scheduler ─────────────────────────────────────────────────────────────────
if want "scheduler"; then
    next "I/O scheduler (none -- best for SSD/NVMe)"

    open_record kernel-scheduler
    put_file "$SCRIPT_DIR/60-scheduler.rules" "$SCHEDULER_RULES" 644 "${SCHEDULER_REFS[@]}"
    sudo udevadm control --reload 2>/dev/null || true
    sudo udevadm trigger 2>/dev/null || true
    echo "  done: $SCHEDULER_RULES. Spinning disks keep their own scheduler (after a reboot, if v1.11.0 changed it)."
fi

# ── autotune ──────────────────────────────────────────────────────────────────
if want "autotune"; then
    next "RAM-based autotune (conntrack, tw_buckets, file-max)"

    open_record kernel-autotune
    put_file "$SCRIPT_DIR/autotune.sh" /usr/bin/autotune.sh 755 "${AUTOTUNE_REFS[@]}"
    put_file "$SCRIPT_DIR/autotune.service" /etc/systemd/system/autotune.service 644
    record unit autotune.service
    sudo systemctl daemon-reload
    # --now: without it the RAM-based ceiling only lands at the next reboot, while the
    # sysctl --system above has already applied the static file -- that was the race.
    sudo systemctl enable --now autotune.service || warn "autotune.service failed; see: journalctl -u autotune"
    echo "  done: /usr/bin/autotune.sh + autotune.service (from modules/kernel/)"
fi

# ── cpufreq ───────────────────────────────────────────────────────────────────
if want "cpufreq"; then
    next "CPU governor pin + pre-boost cap + user RTTIME"

    open_record kernel-cpufreq
    # v1.11.0 has pinned this machine without a record; an empty one says that the earlier settings
    # are not known, or the pin itself would be recorded.
    if [[ -f /etc/systemd/system/kickstart-cpu-governor.service && ! -e "$CPU_STATE" ]]; then
        make_dir "$(dirname "$CPU_STATE")"
        record file "$CPU_STATE" -
        sudo touch "$CPU_STATE"
    fi
    put_own "$SCRIPT_DIR/cpu-governor.sh" /usr/bin/kickstart-cpu-governor.sh 755
    # root's service needs what was there before, so it is kept in a file of root's.
    make_dir "$(dirname "$CPU_STATE")"
    record file "$CPU_STATE" -
    sudo /usr/bin/kickstart-cpu-governor.sh remember
    if [[ -f "$CPU_STATE" ]]; then note_written "$CPU_STATE"; fi
    put_own "$SCRIPT_DIR/cpu-governor.service" /etc/systemd/system/kickstart-cpu-governor.service 644
    put_own "$SCRIPT_DIR/cpu-governor-reapply.service" /etc/systemd/system/kickstart-cpu-governor-reapply.service 644
    put_own "$SCRIPT_DIR/cpu-governor.path" /etc/systemd/system/kickstart-cpu-governor.path 644

    if [[ -f "$RTPRIO_CONF" || -f "$RTPRIO_CONF.bak-kickstart" ]]; then
        record_file "$RTPRIO_CONF"
        sudo rm -f "$RTPRIO_CONF"
    fi
    # Drop the RTPRIO-era file: earlier kickstarts shipped DefaultLimitRTPRIO=95 here, which
    # never applied and was never needed. Leaving it would keep the dead setting on the host.
    sudo rm -f /etc/systemd/user.conf.d/10-kickstart-rtprio.conf
    put_own "$SCRIPT_DIR/10-kickstart-rttime.conf" /etc/systemd/user.conf.d/10-kickstart-rttime.conf 644

    if [[ -f /etc/systemd/system/cpu-freq-cap.service ]]; then
        record setting cpu-freq-cap.service "$(systemctl is-enabled cpu-freq-cap.service 2>/dev/null || true)"
        sudo systemctl disable --now cpu-freq-cap.service 2>/dev/null || true
        echo "  superseded cpu-freq-cap.service (left on disk, disabled)"
    fi

    record unit kickstart-cpu-governor.service
    record unit kickstart-cpu-governor.path
    sudo systemctl daemon-reload
    sudo systemctl enable --now kickstart-cpu-governor.service \
        || warn "the CPU governor was not set; see: journalctl -u kickstart-cpu-governor"
    # Only there where power-profiles-daemon is.
    sudo systemctl enable --now kickstart-cpu-governor.path 2>/dev/null || true
    echo "  done: kickstart-cpu-governor.service + .path + user RTTIME"
    # Linger keeps user@UID.service alive across logout, so a re-login reuses the same manager
    # and the new rlimits never land. Say which one this host actually needs.
    if [[ "$(loginctl show-user "$(id -u)" -p Linger --value 2>/dev/null)" == "yes" ]]; then
        echo "  RTTIME needs a REBOOT (linger is on, so user@$(id -u).service survives logout)."
    else
        echo "  RTTIME takes effect after the next login (systemd --user rereads limits at session start)."
    fi
fi

echo ""
echo "=== Kernel optimization complete ==="
echo "  Applied: ${COMPONENTS[*]}"
echo ""
echo "  A reboot is recommended to fully apply all changes."
