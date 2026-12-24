# shellcheck shell=bash
# For the AppArmor and USB cases, after assert.sh. A container cannot load a policy, so the
# commands that would load one only parse it, and the webhook and systemd are stand-ins.

wrap() { # wrap <command> <script body>
    printf '#!/bin/bash\n%s\n' "$2" >"/usr/local/bin/$1"
    chmod +x "/usr/local/bin/$1"
}

apparmor_stubs() {
    stub systemctl udevadm logger
    wrap aa-complain 'exec /usr/sbin/aa-complain --no-reload "$@"'
    wrap aa-enforce 'exec /usr/sbin/aa-enforce --no-reload "$@"'
    # shellcheck disable=SC2016
    wrap apparmor_parser '[[ "$1" == -R ]] && exit 0
echo "$*" >>/tmp/parsed; exec /usr/sbin/apparmor_parser -Q -K "${@: -1}"'
    # shellcheck disable=SC2016
    wrap aa-status '[[ "$1" == --json ]] && exec cat /tmp/aa-status.json; echo 0'
    wrap journalctl 'cat /tmp/journal 2>/dev/null; true'
    # shellcheck disable=SC2016
    wrap curl 'echo "$*" >>/tmp/curl-args
while (($#)); do [[ "$1" == -K ]] && cat "$2" >>/tmp/curl-urls; [[ "$1" == -d ]] && { [[ "$2" == @- ]] && cat || printf "%s\n" "$2"; } >>/tmp/posts; shift; done
code="$(cat /tmp/http-code)"; printf %s "$code"; [[ "$code" != 000 ]] || exit 7'
    echo '{"profiles": {"cupsd": "enforce"}}' >/tmp/aa-status.json
    touch /tmp/posts /tmp/curl-args /tmp/curl-urls
    chmod 666 /tmp/posts /tmp/curl-args /tmp/curl-urls
    echo 200 >/tmp/http-code
}

file_has() { grep -qF -- "$2" "$1" || { cat "$1"; fail "$1 lacks: $2"; }; }
file_lacks() { ! grep -qF -- "$2" "$1" || { cat "$1"; fail "$1 has: $2"; }; }

# secret <file>: the webhook address is there, for root only
secret() { [[ "$(stat -c '%a %U' "$1")" == "600 root" ]] || fail "$1 is $(stat -c '%a %U' "$1")"; }

# Everyone can read the arguments of curl, so the address may only come to it in a file.
address_hidden() {
    file_has /tmp/curl-urls "url = \"$1\""
    file_lacks /tmp/curl-args "$1"
}

# refuses_without_address SCRIPT: before anything is changed, and without repeating what it was given.
refuses_without_address() {
    snapshot bare
    ko as_dev "bash /tmp/modules/$1"; refused "must be run as root"
    ko as_dev "sudo bash /tmp/modules/$1"; refused "a webhook address is needed"
    ko as_dev "sudo bash /tmp/modules/$1 http://chat.example.com/hooks/SECRET123"; refused "has to start with https://"; lacks SECRET123
    ko as_dev "KICKSTART_WEBHOOK='https://chat.example.com/SECRET123\"' sudo --preserve-env=KICKSTART_WEBHOOK bash /tmp/modules/$1"
    refused "has to start with https://"; lacks SECRET123
    snapshot after; same bare after
}

# takes_address_from_environment SCRIPT FILE: the way of the program; it wins over a stored one.
takes_address_from_environment() {
    local new=https://chat.example.com/hooks/SECRET456
    ok as_dev "KICKSTART_WEBHOOK=$new sudo --preserve-env=KICKSTART_WEBHOOK bash /tmp/modules/$1"; lacks SECRET456
    [[ "$(cat "$2")" == "$new" ]] || fail "the address from the environment is not in use"
    secret "$2"; address_hidden "$new"
    # v1.12.0 took other addresses too; what is set up goes on working.
    echo http://chat.lan.example/hooks/x >"$2"; ok as_dev "sudo bash /tmp/modules/$1 --update"
    [[ "$(cat "$2")" == http://chat.lan.example/hooks/x ]] || fail "the stored address changed"
}

# Every payload that went to the webhook is valid JSON.
posts_are_json() {
    python3 -c 'import json; d = json.JSONDecoder(strict=True); s = open("/tmp/posts").read().strip()
while s:
    _, n = d.raw_decode(s); s = s[n:].strip()' || { cat /tmp/posts; fail "a payload is not valid JSON"; }
}

unconfined() { grep -slE 'flags=\(unconfined\)' /etc/apparmor.d/* | wc -l || true; }
all_parse() {
    local f
    for f in /etc/apparmor.d/*; do
        [[ -f "$f" ]] || continue
        /usr/sbin/apparmor_parser -Q -K "$f" >/tmp/o 2>&1 || { cat /tmp/o; fail "$f does not parse"; }
    done
}
