. /src/tests/container/assert.sh
# The packages install in a container; that the programs start is not proved here.

B=browsers/install.sh
arm() { printf '#!/bin/bash\n[[ "$1" == -m ]] && echo aarch64 || exec /usr/bin/uname "$@"\n' >/usr/local/bin/uname; chmod +x /usr/local/bin/uname; }

echo "--- ARM: Signal stops before anything is changed, Chrome takes its own build"
arm; snapshot before; ko module $B signal chrome; has "Signal has no ARM build. Nothing was changed."; snapshot after; same before after
printf '#!/bin/bash\necho "curl $*"; exit 22\n' >/usr/local/bin/curl; chmod +x /usr/local/bin/curl
ko module $B chrome; has "google-chrome-stable_current_arm64.deb"; rm /usr/local/bin/uname /usr/local/bin/curl

echo "--- install, again, update, uninstall"
ok module $B; ok module $B; lacks "[INSTALL]"; ok module $B --update; lacks "already at latest"
for c in google-chrome brave-browser signal-desktop; do command -v $c >/dev/null || fail "no $c"; done

echo "--- an update that fails is an error"
printf '#!/bin/bash\nexit 100\n' >/usr/local/bin/apt-get; chmod +x /usr/local/bin/apt-get
ko module $B brave --update; has "[ERROR]"; lacks "latest"
ko module $B brave --uninstall; has "apt could not remove brave-browser"; rm /usr/local/bin/apt-get

ok module $B --uninstall; hash -r
for c in google-chrome brave-browser signal-desktop; do command -v $c && fail "$c left"; done
for f in /etc/apt/sources.list.d/*{brave,signal}* /usr/share/keyrings/*{brave,signal}*; do [[ ! -e $f ]] || fail "$f left"; done
ok module $B --uninstall; hash -r
echo "all good"
