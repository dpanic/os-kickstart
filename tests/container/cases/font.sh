. /src/tests/container/assert.sh
# The font with the icons of the prompt. That a terminal shows them is not proved here.

S=shell/install.sh; H=/home/dev; DIR=$H/.local/share/fonts/JetBrainsMonoNerdFont; FAMILY=":family=JetBrainsMono Nerd Font"
# fc-cache's own list of the fonts.
NOISE="$KEPT_BY_APT|/\\.cache/|/etc/(fonts|xml|sgml)/"
curl_stub() { cat >/usr/local/bin/curl; chmod +x /usr/local/bin/curl; }

echo "--- a wrong checksum, or none: nothing is installed"
need xz-utils fontconfig; snapshot before
curl_stub <<'STUB'
#!/bin/bash
[[ "$*" == *SHA-256.txt* ]] && { /usr/bin/curl "$@" | sed 's/^...../00000/'; exit; }
exec /usr/bin/curl "$@"
STUB
ko module $S font; [[ "$(reason)" == *"does not match what the project published. Not installed."* ]] || fail "reason: $(reason)"
printf '#!/bin/bash\n[[ "$*" == *SHA-256.txt* ]] && exit 0\nexec /usr/bin/curl "$@"\n' | curl_stub
ko module $S font; [[ "$(reason)" == *"found no checksum"* ]] || fail "reason: $(reason)"
rm /usr/local/bin/curl; [[ ! -e $DIR ]] || fail "the font is there"
ok module $S font --uninstall; snapshot after; same before after "$NOISE"
apt-get purge -y -qq xz-utils fontconfig >/dev/null 2>&1; apt-get autoremove --purge -y -qq >/dev/null 2>&1; hash -r

echo "--- install, again, update, uninstall"
rm -rf $H/.cache; snapshot before; ok module $S font; as_dev "fc-list '$FAMILY' style" | grep -q Regular || fail "fc-list does not find the font"
# U+E0B0 and U+F09B, an arrow and a logo of the prompt.
for icon in e0b0 f09b; do as_dev "fc-list '$FAMILY:charset=$icon'" | grep -q . || fail "no icon $icon"; done
snapshot once; ok module $S font; lacks "[INSTALL]"; snapshot twice; same once twice
ok module $S font --update; has "updating the font"; snapshot twice; same once twice "$NOISE"
ok module $S font --uninstall; hash -r; snapshot after; same before after "$NOISE"

echo "--- the user's own copy stays"
need fontconfig; as_dev "mkdir -p $DIR; echo mine >$DIR/mine.txt"; snapshot own
ok module $S font; has "already installed"; ok module $S font --update; ok module $S font --uninstall; snapshot after; same own after "$NOISE"
echo "all good"
