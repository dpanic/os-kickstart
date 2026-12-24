# shellcheck shell=bash
# Programs from the apt repositories of their makers. That the two editors open a window is not proved here.
# The cases dev-each-* take each program alone, the case dev has the rest.
. /src/tests/container/assert.sh

D=dev/install.sh
sources() { grep -rlE 'packages.microsoft|cursor.com|cli.github|claude.ai' /etc/apt /usr/share/keyrings 2>/dev/null; ls /etc/apt/keyrings/* /usr/share/keyrings/{microsoft,anysphere}* 2>/dev/null; }
# What a start of the programs writes, and lists that packages of the desktop keep.
NOISE="$KEPT_BY_APT|/\\.cache/"
# type -P below: assert.sh has a function called code.
cmd_of() { case "$1" in vscode) echo code ;; claude-code) echo claude ;; *) echo "$1" ;; esac; }

need_system

# each PROGRAM...: alone, twice, --update, and back.
each() {
    local c
    need gpg; snapshot before
    for c in "$@"; do
        echo "  $c"; ok module $D $c; as_dev "HOME=\$(mktemp -d) $(cmd_of $c) --version" || fail "$c does not start"
        snapshot once; ok module $D $c; lacks "[INSTALL]"; snapshot twice; same once twice
        ok module $D $c --update; has "updating"; snapshot twice; same once twice
        apt-get update 2>&1 | grep -E '^(W|E):' && fail "apt complains"
        ok module $D $c --uninstall; hash -r; ! type -P "$(cmd_of $c)" || fail "$c is left"
        [[ -z "$(sources)" ]] || { sources; fail "a source or a key of $c is left"; }
        snapshot after; same before after "$NOISE"
    done
    [[ -z "$(debconf-show code; debconf-show cursor)" ]] || fail "an answer to a package is left"
    echo "all good"
}
