# shellcheck shell=bash
# Helpers for the cases. A case runs as root in a fresh container; the modules run as the user "dev",
# the way the menu starts them: from a private copy, without a terminal.
set -euo pipefail

cp -r /src/modules /tmp/modules
chown -R dev: /tmp/modules

fail() { echo "ASSERT: $*"; exit 1; }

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

# snapshot before: every file under /etc, /usr/local and the home, with mode, owner and checksum.
snapshot() {
    find /etc /usr/local /home/dev \( -type f -o -type l \) -printf '%m %u %p %l\n' | sort -k3 >"/tmp/$1.meta"
    find /etc /usr/local /home/dev -type f -print0 | sort -z | xargs -0 sha256sum >"/tmp/$1.sum"
}

# same before after 'regexp of paths that may differ'
same() {
    local kind
    for kind in meta sum; do
        diff <(grep -vE -- "${3:-^$}" "/tmp/$1.$kind") <(grep -vE -- "${3:-^$}" "/tmp/$2.$kind") \
            || fail "files differ between $1 and $2"
    done
}
