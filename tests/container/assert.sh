# shellcheck shell=bash
# Helpers for the cases. A case runs as root in a fresh container; the modules run as the user "dev",
# the way the menu starts them: from a private copy, without a terminal.
set -euo pipefail

cp -r /src/modules /tmp/modules
chown -R dev: /tmp/modules

fail() { echo "ASSERT: $*"; exit 1; }

# A real machine has these before kickstart; a module that needs one would install it here.
need_system() { need systemd systemd-sysv dbus dbus-user-session libpam-systemd xz-utils apparmor; }

need() { apt-get update -qq; apt-get install -y -qq "$@" >/dev/null; }

# stub systemctl udevadm: replace a command that needs a booted system.
stub() {
    local c
    for c in "$@"; do
        printf '#!/bin/bash\necho "[%s $*]"\n' "$c" >"/usr/local/bin/$c"
        chmod +x "/usr/local/bin/$c"
    done
}

as_dev() { su - dev -c "$1" </dev/null; }

# module kernel/optimize.sh sysctl --uninstall
module() { as_dev "bash /tmp/modules/$*"; }

# old_module kernel/optimize.sh sysctl: the same from release v1.11.0.
old_module() { as_dev "bash /old/v1.11.0/modules/$*"; }
# last_module: from v1.12.0, the last one without the record.
last_module() { as_dev "bash /old/v1.12.0/modules/$*"; }

# has 'text' / lacks 'text': looks in $OUT, the output of the last ok or ko.
has() { grep -qF -- "$1" <<<"$OUT" || { echo "$OUT"; fail "output lacks: $1"; }; }
lacks() { ! grep -qF -- "$1" <<<"$OUT" || { echo "$OUT"; fail "output has: $1"; }; }

# ok module x / ko module x: run, keep the output in $OUT, insist on success or on failure.
ok() { OUT="$("$@" 2>&1)" || { echo "$OUT"; fail "failed: $*"; }; }
ko() { RC=0; OUT="$("$@" 2>&1)" || RC=$?; [[ $RC -ne 0 ]] || { echo "$OUT"; fail "should have failed: $*"; }; }
# code 3: how the last ko ended.
code() { [[ "$RC" == "$1" ]] || { echo "$OUT"; fail "exit code $RC, not $1"; }; }

# refused 'text': exit code 3, and the last line that the program shows as the reason has the text.
reason() { sed 's/\x1b\[[0-9;]*m//g' <<<"$OUT" | grep -E '^  \[(ERROR|SKIP)\]' | tail -n 1; }
refused() { code 3; [[ "$(reason)" == *"$1"* ]] || { echo "$OUT"; fail "the reason is: $(reason), not: $1"; }; }

# snapshot before: every file under /etc, /usr/local and the home, with mode, owner and checksum,
# and the installed packages. The settings apt keeps of a removed package are apt's, not a leftover.
snapshot() {
    local dirs
    dirs="$(ls -d /etc /usr/local /opt /usr/share/keyrings /var/lib/{kickstart,apparmor,usb}* /home/dev 2>/dev/null)" || true
    dpkg-query -W -f='${db:Status-Status} ${Package}\n' | sed -n 's/^config-files //p' | xargs -r dpkg --purge >/dev/null 2>&1
    dpkg-query -W -f='${db:Status-Status} ${Package}\n' | sed -n 's/^installed //p' >"/tmp/$1.packages"
    # shellcheck disable=SC2086
    find $dirs \( -type f -o -type l \) -printf '%m %u %p %l\n' | sort -k3 >"/tmp/$1.meta"
    # shellcheck disable=SC2086
    find $dirs -type f -print0 | sort -z | xargs -0 sha256sum >"/tmp/$1.sum"
}

# What packages create and Debian never takes back: accounts, an empty gitconfig of git-lfs, a cache.
# shellcheck disable=SC2034  # used by the cases
KEPT_BY_APT='/etc/(group|gshadow|passwd|shadow|subuid|subgid)-? *$|/etc/(gitconfig|.pwd.lock|ld.so.cache) *$'

# same before after 'regexp of paths and packages that may differ'
same() {
    local kind
    for kind in meta sum packages; do
        diff <(grep -vE -- "${3:-^$}" "/tmp/$1.$kind") <(grep -vE -- "${3:-^$}" "/tmp/$2.$kind") \
            || fail "$kind differ between $1 and $2"
    done
}
