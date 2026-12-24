. /src/tests/container/assert.sh

G=go/install.sh
arm() { printf '#!/bin/bash\n[[ "$1" == -m ]] && echo aarch64 || exec /usr/bin/uname "$@"\n' >/usr/local/bin/uname; chmod +x /usr/local/bin/uname; }
# curl that hands out the list of releases with wrong checksums.
bad_sums() {
    cat >/usr/local/bin/curl <<'STUB'
#!/bin/bash
[[ "$*" == *mode=json* ]] && { /usr/bin/curl "$@" | sed -E 's/("sha256": ")[0-9a-f]{8}/\1deadbeef/'; exit; }
exec /usr/bin/curl "$@"
STUB
    chmod +x /usr/local/bin/curl
}

echo "--- install, again, uninstall"
need curl; snapshot before; ok module $G; has "checksum ok"; /usr/local/go/bin/go version; compgen -G "/usr/local/*kickstart*" && fail "leftovers"
ok module $G; has "already installed (/usr/local/go/bin/go)"

echo "--- a wrong checksum, a build for another machine and no answer leave the present Go alone"
echo mine >/usr/local/go/mark
bad_sums; ko module $G --update; has "Not installed"; [[ -f /usr/local/go/mark ]] || fail "go was replaced"
printf '#!/bin/bash\nexit 22\n' >/usr/local/bin/curl; ko module $G --update; has "could not determine latest version of Go"; rm /usr/local/bin/curl
arm; ko module $G --update; has "linux-arm64.tar.gz"; has "Nothing was changed"; [[ -f /usr/local/go/mark ]] || fail "go was replaced"; rm /usr/local/bin/uname
compgen -G "/usr/local/*kickstart*" && fail "leftovers"
ok module $G --update; [[ ! -f /usr/local/go/mark ]] || fail "not updated"
ok module $G --uninstall; [[ ! -e /usr/local/go ]] || fail "go left"; snapshot after; same before after
ok last_module $G; ok module $G --update; ok module $G --uninstall; rm -r /home/dev/.config/go; snapshot after; same before after

echo "--- with the distribution's Go"
need golang-go; ok module $G; has "/usr/bin/go"; lacks "/usr/local/go/bin/go"
ok module $G --update; has 'on your PATH is still /usr/bin/go'
ok module $G --uninstall; [[ ! -e /usr/local/go ]] && command -v go >/dev/null || fail "not only kickstart's Go went"
echo "all good"
