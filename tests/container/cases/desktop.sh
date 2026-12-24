. /src/tests/container/assert.sh
# GNOME and Nautilus: the real gsettings and schemas with a file instead of a session.
# gnome-extensions, systemctl and the indexer need a running session: stubs.

echo "--- a server has no desktop: refused, nothing changed"
snapshot before; ko module gnome/optimize.sh; refused "GNOME is not on this machine. Nothing was changed."
ko module nautilus/optimize.sh; refused "is not on this machine. Nothing was changed."; snapshot after; same before after

need gsettings-desktop-schemas libglib2.0-bin nautilus
[[ "$(gsettings list-schemas)" == *Tracker3.Miner.Files* ]] || need tracker-miner-fs
stub systemctl localsearch tracker3
echo 'export GSETTINGS_BACKEND=keyfile' >>/home/dev/.profile
cat >/usr/local/bin/gnome-extensions <<'STUB'
#!/bin/bash
# Two lists of files: installed ones, and the enabled among them.
D=/tmp/ext
case "$1 $2" in
    "list --enabled") ls $D/on ;;
    "list --disabled") comm -23 <(ls $D/all) <(ls $D/on) ;;
    "list ") ls $D/all ;;
    enable*) [[ -e $D/all/$2 ]] && touch "$D/on/$2" ;;
    disable*) [[ -e $D/on/$2 ]] && rm "$D/on/$2" ;;
esac
STUB
chmod +x /usr/local/bin/gnome-extensions
mkdir -p /tmp/ext/{all,on}; touch /tmp/ext/all/{ubuntu-dock@ubuntu.com,ding@rastersoft.com,mine@x,off@x} /tmp/ext/on/{ubuntu-dock@ubuntu.com,mine@x}; chown -R dev: /tmp/ext
set_() { as_dev "gsettings set $*"; }
get() { as_dev "gsettings get $*"; }
G=gnome/optimize.sh; I=org.gnome.desktop.interface; K=org.gnome.desktop.peripherals.keyboard
state() { ls /tmp/ext/on; get $I enable-animations; get $I enable-hot-corners; get org.gnome.desktop.sound event-sounds; get org.gnome.desktop.peripherals.mouse accel-profile; get $K delay; get $K repeat-interval; }

echo "--- GNOME: twice, uninstall puts back exactly what was there"
set_ $K delay 333; set_ org.gnome.desktop.sound event-sounds false; set_ org.gnome.desktop.peripherals.mouse accel-profile adaptive
state >/tmp/before; ok module $G; ok module $G
[[ "$(ls /tmp/ext/on | tr '\n' ' ')" == "ding@rastersoft.com ubuntu-dock@ubuntu.com " && "$(get $K delay)" == "uint32 250" ]] || { state; fail "not applied"; }
ok module $G --uninstall; state >/tmp/after; diff /tmp/before /tmp/after || fail "not as before"; [[ ! -e /home/dev/.local/state/kickstart ]] || fail "record left"
ok module $G --uninstall; state >/tmp/after; diff /tmp/before /tmp/after || fail "a second uninstall changed settings"

echo "--- GNOME from v1.11.0: no record, so the system's defaults, and the user is told what is off"
ok old_module $G; ok module $G; ok module $G --uninstall; has "mine@x"; has "gnome-extensions enable NAME"
[[ "$(get $K delay)" == "uint32 500" && ! -e /tmp/ext/on/off@x ]] || { state; fail "v1.11.0 machine"; }

echo "--- GNOME from v1.12.0, which had a file of its own for this: uninstall, and taken over"
set_ $K delay 333; state >/tmp/before; ok last_module $G; ok module $G --uninstall; state >/tmp/after; diff /tmp/before /tmp/after || fail "v1.12.0 not as before"
ok last_module $G; ok module $G; ok module $G --uninstall; state >/tmp/after; diff /tmp/before /tmp/after || fail "taken over from v1.12.0, not as before"
[[ ! -e /home/dev/.local/state/kickstart && -z "$(find /home/dev/.config/systemd -type f)" ]] || fail "something of kickstart is left"

echo "--- Nautilus: the limit is in megabytes; index and thumbnails are cleared once"
N=nautilus/optimize.sh; mkdir -p /home/dev/.cache/thumbnails; touch /home/dev/.cache/thumbnails/a; chown -R dev: /home/dev/.cache
set_ org.freedesktop.Tracker3.Miner.Files index-recursive-directories "\"['&DOWNLOAD']\""
ok module $N; has " reset "; [[ "$(get org.gnome.nautilus.preferences thumbnail-limit)" == "uint64 1" ]] || fail "limit"
[[ ! -e /home/dev/.cache/thumbnails/a ]] || fail "cache kept the first time"
touch /home/dev/.cache/thumbnails/b; ok module $N; lacks " reset "; [[ -e /home/dev/.cache/thumbnails/b ]] || fail "cache cleared again"
ok module $N --uninstall; [[ "$(get org.gnome.nautilus.preferences thumbnail-limit)" == "uint64 50" ]] || fail "limit not back"
[[ "$(get org.freedesktop.Tracker3.Miner.Files index-recursive-directories)" == "['&DOWNLOAD']" ]] || fail "the user's own folders are not back"
for m in "ok module" "echo"; do
    ok last_module $N; $m $N; ok module $N --uninstall
    [[ "$(get org.gnome.nautilus.preferences thumbnail-limit)" == "uint64 50" && "$(get org.gnome.nautilus.preferences show-image-thumbnails)" == "'local-only'" ]] || fail "v1.12.0 machine, $m"
done
echo "all good"
