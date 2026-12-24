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
    wrap curl 'while (($#)); do [[ "$1" == -d ]] && { [[ "$2" == @- ]] && cat || printf "%s\n" "$2"; } >>/tmp/posts; shift; done
code="$(cat /tmp/http-code)"; printf %s "$code"; [[ "$code" != 000 ]] || exit 7'
    echo '{"profiles": {"cupsd": "enforce"}}' >/tmp/aa-status.json
    : >/tmp/posts
    chmod 666 /tmp/posts
    echo 200 >/tmp/http-code
}

file_has() { grep -qF -- "$2" "$1" || { cat "$1"; fail "$1 lacks: $2"; }; }
file_lacks() { ! grep -qF -- "$2" "$1" || { cat "$1"; fail "$1 has: $2"; }; }

# secret <file>: the webhook address is there, for root only
secret() { [[ "$(stat -c '%a %U' "$1")" == "600 root" ]] || fail "$1 is $(stat -c '%a %U' "$1")"; }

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
