. /src/tests/container/assert.sh
# The packages install in a container; that the programs start is not proved here.

B=browsers/install.sh
arm() { printf '#!/bin/bash\n[[ "$1" == -m ]] && echo aarch64 || exec /usr/bin/uname "$@"\n' >/usr/local/bin/uname; chmod +x /usr/local/bin/uname; }

echo "--- ARM: Signal stops before anything is changed, Chrome takes its own build"
arm; snapshot before; ko module $B signal chrome; refused "Signal has no ARM build. Nothing was changed."; snapshot after; same before after
rm /usr/local/bin/uname; need gpg; snapshot before; arm; printf '#!/bin/bash\n[[ "$*" == *download* ]] && exit 100\nexec /usr/bin/apt-get "$@"\n' >/usr/local/bin/apt-get; chmod +x /usr/local/bin/apt-get
ko module $B chrome; has "google-chrome-stable for arm64"; code 1; [[ "$(reason)" == *"Not installed"* ]] || fail "reason: $(reason)"
rm /usr/local/bin/uname /usr/local/bin/apt-get; snapshot after; same before after

echo "--- a repository with another key: nothing is installed, no apt source is left"
printf '#!/bin/bash\n[[ "$*" == *signing_key.pub* || "$*" == *keyring.gpg* ]] && exec cat /tmp/other.asc\nexec /usr/bin/curl "$@"\n' >/usr/local/bin/curl; chmod +x /usr/local/bin/curl
/usr/bin/curl -fsSL https://updates.signal.org/desktop/apt/keys.asc >/tmp/other.asc
for c in chrome brave; do ko module $B $c; [[ "$(reason)" == *"is not the one kickstart knows. Not installed."* ]] || fail "reason: $(reason)"; done
rm /usr/local/bin/curl; snapshot after; same before after

echo "--- install, again, update, uninstall"
need_system; need curl gpg; snapshot before; ok module $B; ok module $B; lacks "[INSTALL]"; ok module $B --update; lacks "already at latest"
for c in google-chrome brave-browser signal-desktop; do command -v $c >/dev/null || fail "no $c"; done

echo "--- an update that fails is an error"
printf '#!/bin/bash\nexit 100\n' >/usr/local/bin/apt-get; chmod +x /usr/local/bin/apt-get
ko module $B brave --update; has "[ERROR]"; lacks "latest"
ko module $B brave --uninstall; has "apt-get remove -y"; has "[ERROR]"; rm /usr/local/bin/apt-get

echo "--- one goes, and the others keep what they need; apt puts nothing else in its place"
# As if Signal had come without naming it: only Chrome's record has the library.
as_dev "sed -i '/libasound2t64/d' ~/.local/state/kickstart/items/app-signal"
ok module $B chrome --uninstall; hash -r; ! command -v google-chrome || fail "Chrome stayed for another browser"
for c in brave-browser signal-desktop; do command -v $c >/dev/null || fail "$c went with Chrome"; done
ok module $B brave --uninstall; hash -r; ! command -v brave-browser || fail "Brave is left"
command -v signal-desktop >/dev/null && dpkg -s libasound2t64 >/dev/null || fail "Signal lost what it needs"

ok module $B --uninstall; hash -r
for c in google-chrome brave-browser signal-desktop; do command -v $c && fail "$c left"; done
for f in /etc/apt/sources.list.d/*{brave,signal}* /usr/share/keyrings/*{brave,signal}*; do [[ ! -e $f ]] || fail "$f left"; done
# Signal's own package leaves an empty marker, and takes Ubuntu's profile for Signal along.
snapshot after; same before after "$KEPT_BY_APT|/opt/Signal/.signal-postinst|/etc/apparmor.d/signal-desktop"
ok module $B --uninstall; hash -r

echo "--- a machine set up by v1.12.0"
ok last_module $B; ok module $B --uninstall; hash -r
for c in google-chrome brave-browser signal-desktop; do command -v $c && fail "$c of v1.12.0 left"; done
echo "all good"
