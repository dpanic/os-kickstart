. /src/tests/container/assert.sh
# That the window opens is not proved here.

P=peazip/install.sh
printf '#!/bin/bash\n[[ "$1" == -m ]] && echo aarch64 || exec /usr/bin/uname "$@"\n' >/usr/local/bin/uname; chmod +x /usr/local/bin/uname
ko module $P; refused "PeaZip has no ARM build. Nothing was changed."; rm /usr/local/bin/uname
printf '#!/bin/bash\nexit 22\n' >/usr/local/bin/curl; chmod +x /usr/local/bin/curl
ko module $P; has "could not determine latest version of peazip/PeaZip"
printf '#!/bin/bash\n[[ "$*" == *SHA256.txt* ]] && exit\nexec /usr/bin/curl "$@"\n' >/usr/local/bin/curl
ko module $P; code 1; [[ "$(reason)" == *"found no checksum for peazip_"*"Not installed"* ]] || fail "reason: $(reason)"; dpkg -s peazip 2>/dev/null && fail "installed without a checksum"; rm /usr/local/bin/curl
snapshot before; ok module $P; has "checksum ok"; ok module $P; has "already installed"; [[ "$(ldconfig -p)" == *libgtk-x11-2.0* ]] || fail "no GTK2"
ok module $P --uninstall; command -v peazip && fail "peazip left"; snapshot after; same before after "$KEPT_BY_APT"
ok last_module $P; ok module $P --uninstall; command -v peazip && fail "peazip of v1.12.0 left"
echo "all good"
