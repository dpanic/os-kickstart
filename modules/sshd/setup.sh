#!/bin/bash
set -euo pipefail

# OpenSSH server hardening: login by key only, written to a file of its own.
# Safe to re-run -- idempotent
# Requires: sudo
#
# Usage:
#   ./setup.sh
#   ./setup.sh --uninstall

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$REPO_DIR/lib.sh"
parse_update_flag "$@"
open_record sshd

CONF=/etc/ssh/sshd_config
BACKUP="$CONF.bak-kickstart"
DROPIN=/etc/ssh/sshd_config.d/00-kickstart.conf
DISTRO_CONF=/usr/share/openssh/sshd_config
INCLUDE_LINE="Include $DROPIN # added by kickstart"
# Up to v1.11.0 kickstart replaced the whole sshd_config with one of these two files.
OLD_CONF_SHA256=(
    d8ba81e9fba4ca9acd86c97f47d4a673e8433aa8f941fb230bad9e29ed875eac
    eb4881e58a5b627ff885edde0f668b264c59fe5b3b176f448be9990e7969d904
)
SSHD="$(command -v sshd || echo /usr/sbin/sshd)"
ME="${SUDO_USER:-$(id -un)}"
# A connection from outside, so that a Match for localhost does not decide the answer.
read -r CLIENT_ADDR _ SERVER_ADDR _ <<<"${SSH_CONNECTION:-203.0.113.1 0 192.0.2.1 22}"

CHANGED=false
NEW_RECORD=true
PORTS_CHANGED=false
RUNNING=true

# ── What sshd itself would do ─────────────────────────────────────────────────
# load_effective CONF USER: sshd's own answer for this account, into EFF.
load_effective() {
    EFF="$(sudo "$SSHD" -T -f "$1" \
        -C "user=$2,host=client.invalid,addr=$CLIENT_ADDR,laddr=$SERVER_ADDR,lport=22" 2>"$WORK/sshd.err")" \
        || { error "sshd gives no answer for $2: $(cat "$WORK/sshd.err")"; return 1; }
}
opt() { awk -v k="$1" '$1 == k { $1 = ""; sub(/^ /, ""); print }' <<<"$EFF"; }

login_accounts() {
    { getent passwd "$ME"; getent passwd; } \
        | awk -F: '$7 !~ /(nologin|false|sync|shutdown|halt)$/ { print $1 }' | sort -u
}

# listening CONF: address:port pairs.
listening() { load_effective "$1" "$ME" && opt listenaddress | sort -u; }
ports() { sed 's/.*://' <<<"$1" | sort -un; }

# name_matches NAME PATTERN...: AllowUsers and friends; the host part is the user's own limit.
name_matches() {
    local name="$1" p found=1
    shift
    for p in "$@"; do
        if [[ "$p" == '!'* ]]; then
            p="${p#!}"
            # shellcheck disable=SC2053 # a pattern, as in sshd_config
            [[ "$name" == ${p%%@*} ]] && return 1
        fi
        # shellcheck disable=SC2053
        [[ "$name" == ${p%%@*} ]] && found=0
    done
    return "$found"
}

# may_connect USER: the lists and limits in EFF, keys aside.
may_connect() {
    local user="$1" list group ok methods m
    set -f
    list="$(opt denyusers)"
    # shellcheck disable=SC2086
    if [[ -n "$list" ]] && name_matches "$user" $list; then set +f; return 1; fi
    list="$(opt allowusers)"
    # shellcheck disable=SC2086
    if [[ -n "$list" ]] && ! name_matches "$user" $list; then set +f; return 1; fi
    list="$(opt denygroups)"
    if [[ -n "$list" ]]; then
        # shellcheck disable=SC2086
        for group in $(id -Gn "$user"); do
            if name_matches "$group" $list; then set +f; return 1; fi
        done
    fi
    list="$(opt allowgroups)"
    if [[ -n "$list" ]]; then
        ok=false
        # shellcheck disable=SC2086
        for group in $(id -Gn "$user"); do name_matches "$group" $list && ok=true; done
        if [[ "$ok" == false ]]; then set +f; return 1; fi
    fi
    set +f
    if [[ "$(id -u "$user")" == 0 ]]; then
        case "$(opt permitrootlogin)" in
            yes | without-password | prohibit-password) ;;
            *) return 1 ;;
        esac
    fi
    # A second factor that is a password or a code goes away with the hardening.
    methods="$(opt authenticationmethods)"
    [[ -z "$methods" || "$methods" == any ]] && return 0
    for m in $methods; do [[ "$m" =~ ^publickey(,publickey)*$ ]] && return 0; done
    return 1
}

# safe_path FILE USER HOME: StrictModes, the way sshd checks it.
safe_path() {
    local path home uid owner mode
    [[ "$(opt strictmodes)" == no ]] && return 0
    path="$(sudo realpath "$1")"
    home="$(sudo realpath "$3")"
    uid="$(id -u "$2")"
    while :; do
        read -r owner mode < <(sudo stat -c '%u %a' "$path")
        [[ "$owner" == 0 || "$owner" == "$uid" ]] || return 1
        (( (8#$mode & 8#022) == 0 )) || return 1
        [[ "$path" == "$home" || "$path" == / ]] && return 0
        path="$(dirname "$path")"
    done
}

# usable_key LINE: a key that gives a normal login today.
usable_key() {
    local options type key bits expires now accepted
    [[ "$1" =~ ^[[:space:]]*(.*[[:space:]])?(sk-[a-z0-9@.-]+|ssh-[a-z0-9@.-]+|ecdsa-[a-z0-9@.-]+)[[:space:]]+(AAAA[A-Za-z0-9+/=]+) ]] || return 1
    options="${BASH_REMATCH[1]}" type="${BASH_REMATCH[2]}" key="${BASH_REMATCH[3]}"
    [[ "$options" == '#'* ]] && return 1
    # Cloud images put root's key behind command="echo Please login as ...".
    [[ "$options" =~ (^|,)(command=|cert-authority) ]] && return 1
    if [[ "$options" =~ expiry-time=\"([0-9]+) ]]; then
        expires="${BASH_REMATCH[1]}"
        now="$(date +%Y%m%d%H%M%S)"
        [[ "$expires" > "${now:0:${#expires}}" ]] || return 1
    fi
    bits="$(ssh-keygen -l -f - <<<"$type $key" 2>/dev/null | cut -d' ' -f1)" || return 1
    [[ -n "$bits" ]] || return 1
    accepted=",$(opt pubkeyacceptedalgorithms),"
    if [[ "$type" == ssh-rsa ]]; then
        [[ "$accepted" == *,rsa-sha2-* ]] || return 1
        [[ "$bits" -ge "$(opt requiredrsasize | grep . || echo 1024)" ]] || return 1
    else
        [[ "$accepted" == *",$type,"* ]] || return 1
    fi
}

# has_key USER: a usable key in one of the files sshd would read for this account.
has_key() {
    local user="$1" home file line
    home="$(getent passwd "$user" | cut -d: -f6)"
    for file in $(opt authorizedkeysfile); do
        [[ "$file" == none ]] && continue
        file="${file//%h/$home}"
        file="${file//%u/$user}"
        file="${file//%U/$(id -u "$user")}"
        file="${file//%%/%}"
        [[ "$file" == /* ]] || file="$home/$file"
        sudo test -f "$file" || continue
        if ! safe_path "$file" "$user" "$home"; then
            echo "  $file is ignored by sshd: it, its folder or the home is writable by others" >&2
            continue
        fi
        while IFS= read -r line <&4 || [[ -n "$line" ]]; do
            if usable_key "$line"; then return 0; fi
        done 4< <(sudo cat "$file")
    done
    return 1
}

# who_can CONF: the accounts that can log in with a key, one per line.
who_can() {
    local user
    while IFS= read -r user <&3; do
        load_effective "$1" "$user" || return 1
        if may_connect "$user" && has_key "$user"; then echo "$user"; fi
    done 3< <(login_accounts)
}

# password_exceptions CONF: who may still use a password, or where a Match block says so.
password_exceptions() {
    local user file
    while IFS= read -r user <&3; do
        load_effective "$1" "$user" || return 1
        if [[ "$(opt passwordauthentication)" != no || "$(opt kbdinteractiveauthentication)" != no ]]; then
            echo "$user"
        fi
    done 3< <(login_accounts)
    # Files that sshd does not read are listed too: a warning too many is the safe side.
    for file in "$1" /etc/ssh/sshd_config.d/*.conf; do
        sudo test -f "$file" || continue
        sudo cat "$file" | awk -v f="$file" '
            tolower($1) == "match" { inside = (tolower($2) != "all") }
            inside && tolower($1) ~ /^(passwordauthentication|kbdinteractiveauthentication|challengeresponseauthentication)$/ \
                && tolower($2) == "yes" { print "a Match block in " f; exit }'
    done
}

# in_force: every line of the drop-in is what sshd answers.
in_force() {
    local line
    sudo "$SSHD" -t || return 1
    load_effective "$CONF" "$ME" || return 1
    while IFS= read -r line; do
        [[ -z "$line" || "$line" == '#'* || "$line" == Port* ]] && continue
        # Some builds come without GSSAPI and do not list it.
        [[ "$line" == GSSAPI* && -z "$(opt gssapiauthentication)" ]] && continue
        grep -qixF "$line" <<<"$EFF" || return 1
    done <"$WORK/00-kickstart.conf"
}

# ── Changing it, and back ─────────────────────────────────────────────────────
restart_sshd() {
    local unit=ssh
    systemctl cat ssh.service &>/dev/null || unit=sshd
    # Ubuntu generates the ports of ssh.socket from sshd_config.
    sudo systemctl daemon-reload || true
    if systemctl is-active --quiet ssh.socket; then
        if [[ "$PORTS_CHANGED" == true ]]; then
            # systemd refuses to restart the socket while the service holds it; open sessions stay.
            sudo systemctl stop "$unit" || true
            sudo systemctl restart ssh.socket || return 1
        else
            sudo systemctl try-restart "$unit" || return 1
        fi
        systemctl is-active --quiet ssh.socket
    elif systemctl is-active --quiet "$unit"; then
        sudo systemctl restart "$unit" || return 1
        systemctl is-active --quiet "$unit"
    else
        RUNNING=false
    fi
}

save_state() {
    sudo cp -p "$CONF" "$WORK/sshd_config"
    if [[ -f "$DROPIN" ]]; then sudo cp -p "$DROPIN" "$WORK/dropin"; fi
    if has_record; then NEW_RECORD=false; fi
    CHANGED=true
}

undo() {
    CHANGED=false
    warn "putting the SSH settings back as they were"
    # First, it would delete the file that v1.12.0 had put there.
    if [[ "$NEW_RECORD" == true ]]; then undo_recorded >/dev/null; fi
    sudo cp -p "$WORK/sshd_config" "$CONF"
    if [[ -f "$WORK/dropin" ]]; then sudo cp -p "$WORK/dropin" "$DROPIN"; else sudo rm -f "$DROPIN"; fi
    restart_sshd || error "sshd did not come back up. Do not close this session; look at: journalctl -u ssh"
}

on_exit() { if [[ "$CHANGED" == true ]]; then undo; fi; }
trap 'exit 130' INT TERM

# find_original: for a machine where an old kickstart replaced the whole file. Sets MAIN and FROM.
find_original() {
    if [[ -f "$BACKUP" ]] && ! is_ours "$BACKUP" "${OLD_CONF_SHA256[@]}"; then
        MAIN="$BACKUP"
        FROM="your own sshd_config is back, from $BACKUP"
    elif [[ -f "$DISTRO_CONF" ]]; then
        MAIN="$DISTRO_CONF"
        FROM="your own sshd_config is gone: an older kickstart wrote over its only backup.
  The distribution's default is in place. Set your own Port, AllowUsers and so on again."
    else
        return 1
    fi
}

if [[ ! -f "$CONF" ]]; then
    skip "openssh-server not installed ($CONF missing)"
    exit 0
fi

# sshd -t and -T stop without this folder, which only exists while sshd runs.
[[ -d /run/sshd ]] || sudo install -d -m 755 /run/sshd

REPLACED=false
if is_ours "$CONF" "${OLD_CONF_SHA256[@]}"; then REPLACED=true; fi

# ── Uninstall ─────────────────────────────────────────────────────────────────
if [[ "$UNINSTALL" == true ]]; then
    echo "=== SSH server -- Revert ==="
    echo ""
    if [[ ! -f "$DROPIN" && "$REPLACED" == false ]] && ! grep -qxF "$INCLUDE_LINE" "$CONF"; then
        skip "the hardening is not applied, nothing to revert"
        undo_recorded
        exit 0
    fi
    BEFORE="$(listening "$CONF")" || refuse "sshd cannot read its present settings. Nothing was changed. It says: $(sudo "$SSHD" -t 2>&1)"
    if [[ "$REPLACED" == true ]] && ! find_original; then
        refuse "no backup of your sshd_config and no default at $DISTRO_CONF. Nothing was changed."
    fi
    save_state
    if has_record && ! is_ours "$DROPIN"; then move_aside "$DROPIN"; fi
    sudo rm -f "$DROPIN"
    if [[ "$REPLACED" == true ]]; then
        sudo cp "$MAIN" "$CONF"
    else
        sudo sed -i "\\|^${INCLUDE_LINE}\$|d" "$CONF"
    fi
    if ! sudo "$SSHD" -t; then error "sshd refuses the settings without kickstart's file"; exit 1; fi
    AFTER="$(listening "$CONF")"
    [[ "$(ports "$BEFORE")" == "$(ports "$AFTER")" ]] || PORTS_CHANGED=true
    if ! restart_sshd; then error "sshd did not restart"; exit 1; fi
    CHANGED=false
    undo_recorded
    if [[ "$REPLACED" == true ]]; then
        sudo rm -f "$BACKUP"
        remove "$FROM"
    else
        remove "$DROPIN removed"
    fi
    if [[ "$PORTS_CHANGED" == true ]]; then
        warn "sshd now listens on port $(ports "$AFTER" | xargs), before on $(ports "$BEFORE" | xargs)"
    fi
    load_effective "$CONF" "$ME"
    echo "  password login for $ME: $(opt passwordauthentication)"
    echo ""
    echo "=== SSH revert complete ==="
    exit 0
fi

# ── Install ───────────────────────────────────────────────────────────────────
echo "=== SSH server hardening ==="
echo ""

echo "[1/3] Checking who can log in with a key..."
if ! problem="$(sudo "$SSHD" -t 2>&1)"; then
    refuse "sshd already refuses its present settings. Nothing was changed. It says:
$problem"
fi

cp "$SCRIPT_DIR/00-kickstart.conf" "$WORK/00-kickstart.conf"
MAIN="$CONF"
if [[ "$REPLACED" == true ]] && ! find_original; then
    refuse "an older kickstart replaced $CONF and there is no original to go back to. It stays as it is; password login is off in it."
fi

# The settings as they will be: kickstart's lines first, then the user's file.
{ echo "Include $WORK/00-kickstart.conf"; sudo cat "$MAIN"; } >"$WORK/candidate"
if ! problem="$(sudo "$SSHD" -t -f "$WORK/candidate" 2>&1)"; then
    refuse "sshd would refuse the new settings. Nothing was changed. It says:
$problem"
fi

KEY_USERS="$(who_can "$WORK/candidate")"
if [[ -z "$KEY_USERS" ]]; then
    refuse "no account that may log in over SSH has a usable key, so without a password nobody could log in.
  Nothing was changed. From your own computer run:  ssh-copy-id $ME@<this machine>
  then run this again."
fi
if ! grep -qxF "$ME" <<<"$KEY_USERS"; then
    if [[ -n "${SSH_CONNECTION:-}" ]]; then
        refuse "you are connected over SSH as $ME, and $ME could not log in again without a password.
  Nothing was changed. From your own computer run:  ssh-copy-id $ME@<this machine>"
    fi
    warn "$ME has no usable key and will not be able to log in over SSH, only: $(xargs <<<"$KEY_USERS")"
fi
echo "  login by key works for: $(xargs <<<"$KEY_USERS")"
EXCEPTIONS="$(password_exceptions "$WORK/candidate" | sed "s|$WORK/candidate|$CONF|" | sort -u)"

BEFORE="$(listening "$CONF")"
if [[ -f "$DROPIN" ]]; then
    # Ports kept from an earlier run (below) stay until the user deletes the line.
    grep '^Port ' "$DROPIN" >>"$WORK/00-kickstart.conf" || true
fi
if [[ "$REPLACED" == true ]]; then
    # Going back to the user's own file must not cut anyone off or let more people in.
    if [[ -n "$EXCEPTIONS" ]]; then
        refuse "your own sshd_config allows password login for: $(paste -sd, <<<"$EXCEPTIONS")
  kickstart's old file stays in place and keeps it off. Nothing was changed."
    fi
    if grep -qxF "$ME" <<<"$(who_can "$CONF")" && ! grep -qxF "$ME" <<<"$KEY_USERS"; then
        refuse "$ME can log in now and could not with your own sshd_config (AllowUsers or similar). Nothing was changed."
    fi
    AFTER="$(listening "$WORK/candidate")"
    if ! grep -qE '^(0\.0\.0\.0|\[::\]):' <<<"$AFTER"; then
        if [[ -n "${SSH_CONNECTION:-}" ]] && ! grep -qF "$SERVER_ADDR" <<<"$AFTER"; then
            refuse "your own sshd_config does not listen on $SERVER_ADDR, the address you are connected to. Nothing was changed."
        fi
        warn "with your own sshd_config sshd listens only on: $(xargs <<<"$AFTER")"
    fi
    for port in $(comm -23 <(ports "$BEFORE" | sort) <(ports "$AFTER" | sort)); do
        printf '# This machine answered on port %s until now. Delete the line once the other port works for you.\nPort %s\n' \
            "$port" "$port" >>"$WORK/00-kickstart.conf"
        warn "your own sshd_config uses port $(ports "$AFTER" | xargs); port $port stays open too, see $DROPIN"
    done
fi

echo "[2/3] Writing $DROPIN..."
save_state
put_own "$WORK/00-kickstart.conf" "$DROPIN" 644
if [[ "$REPLACED" == true ]]; then sudo cp "$MAIN" "$CONF"; fi
if ! in_force; then
    # No Include in the user's file, or something before it has the first word.
    if ! grep -qxF "$INCLUDE_LINE" "$CONF"; then
        record line "$CONF" "$INCLUDE_LINE"
        sudo sed -i "1i $INCLUDE_LINE" "$CONF"
        echo "  added one line at the top of $CONF so that sshd reads it"
    fi
    if ! in_force; then
        error "sshd does not take over the hardening"
        exit 1
    fi
fi
[[ "$(who_can "$CONF" 2>/dev/null)" == "$KEY_USERS" ]] || { error "the list of people who can log in is not as expected"; exit 1; }
echo "  done."

echo "[3/3] Restarting sshd..."
[[ "$(ports "$BEFORE")" == "$(ports "$(listening "$CONF")")" ]] || PORTS_CHANGED=true
if ! restart_sshd; then
    error "sshd did not restart with the new settings"
    exit 1
fi
CHANGED=false
close_record
if [[ "$REPLACED" == true ]]; then
    sudo rm -f "$BACKUP"
    echo "  $FROM"
fi

if [[ "$RUNNING" == false ]]; then
    echo "  sshd is not running; the settings count from its next start."
fi
EXCEPTIONS="$(password_exceptions "$CONF" | sort -u)"
if [[ -z "$EXCEPTIONS" ]]; then
    echo "  password login off, checked with sshd for every account"
else
    warn "password login is off, except for: $(paste -sd, <<<"$EXCEPTIONS")"
fi

echo ""
echo "=== SSH hardening complete ==="
