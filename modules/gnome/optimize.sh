#!/bin/bash
set -euo pipefail

# Ubuntu 24.04 GNOME Desktop Optimization
# Author: Dusan Panic <dpanic@gmail.com>
# Disables animations, unnecessary sounds, and non-essential extensions
# Safe to re-run -- idempotent

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_DIR/lib.sh"
parse_update_flag "$@"

# "SCHEMA KEY VALUE" of kickstart's settings.
SETTINGS=(
    "org.gnome.desktop.interface enable-animations false"
    "org.gnome.desktop.sound event-sounds false"
    "org.gnome.desktop.interface enable-hot-corners false"
    "org.gnome.desktop.peripherals.mouse accel-profile 'flat'"
    "org.gnome.desktop.peripherals.keyboard delay uint32 250"
    "org.gnome.desktop.peripherals.keyboard repeat-interval uint32 20"
)
# What was there before: "set SCHEMA KEY VALUE", "disabled EXTENSION", "enabled EXTENSION".
STATE="$KICKSTART_STATE_DIR/gnome"

SLICE_DROPIN="$HOME/.config/systemd/user/session.slice.d/10-kickstart-desktop.conf"

if [[ "$UNINSTALL" == true ]]; then
    echo "=== GNOME Optimization -- Revert ==="
    echo ""
    if [[ ! -f "$STATE" && ! -f "$SLICE_DROPIN" ]]; then
        skip "kickstart has no record of changes to this desktop; nothing to revert"
        exit 0
    fi
    echo "[1/4] Restoring animations, sounds, hot corners, mouse and keyboard..."
    for s in "${SETTINGS[@]}"; do
        read -r schema key value <<<"$s"
        before="$(awk -v s="$schema" -v k="$key" '$1 == "set" && $2 == s && $3 == k { sub(/^[^ ]+ [^ ]+ [^ ]+ /, ""); print }' "$STATE" 2>/dev/null)" || true
        if [[ -n "$before" ]]; then
            gsettings set "$schema" "$key" "$before"
            echo "  $key: $before"
        elif [[ "$(gsettings get "$schema" "$key")" == "$value" ]]; then
            # An earlier kickstart did not record what was there.
            gsettings reset "$schema" "$key"
            echo "  $key: default of the system"
        fi
    done

    echo "[2/4] Extensions kickstart turned off..."
    while read -r what ext; do
        [[ "$what" == disabled ]] || continue
        if gnome-extensions enable "$ext" 2>/dev/null; then echo "  enabled: $ext"; else warn "$ext could not be enabled"; fi
    done < <(cat "$STATE" 2>/dev/null)
    if [[ ! -f "$STATE" ]] || grep -q '^unknown' "$STATE"; then
        echo "  An earlier kickstart turned extensions off without a record. These are off now:"
        gnome-extensions list --disabled 2>/dev/null | sed 's/^/    /' || true
        echo "  To turn one on: gnome-extensions enable NAME"
    fi

    echo "[3/4] Extensions kickstart turned on..."
    while read -r what ext; do
        [[ "$what" == enabled ]] || continue
        if gnome-extensions disable "$ext" 2>/dev/null; then echo "  disabled: $ext"; fi
    done < <(cat "$STATE" 2>/dev/null)
    rm -f "$STATE"
    rmdir "$KICKSTART_STATE_DIR" 2>/dev/null || true

    echo "[4/4] Removing the desktop's swap ban and CPU share..."
    rm -f "$SLICE_DROPIN"
    systemctl --user daemon-reload
    echo "  done."

    echo ""
    echo "=== GNOME revert complete ==="
    exit 0
fi

KEEP_EXTENSIONS=(
    "ubuntu-dock@ubuntu.com"
    "ubuntu-appindicators@ubuntu.com"
    "tiling-assistant@ubuntu.com"
    "ding@rastersoft.com"
    "system-monitor@gnome-shell-extensions.gcampax.github.com"
    "launch-new-instance@gnome-shell-extensions.gcampax.github.com"
    # Canonical defaults introduced on Ubuntu 25.10/26.04 -- keep enabled
    "snapd-prompting@canonical.com"
    "snapd-search-provider@canonical.com"
    "web-search-provider@ubuntu.com"
)

echo "=== GNOME Desktop Optimization ==="
echo ""

# Once: a second run would record kickstart's own values as the earlier ones.
if [[ ! -f "$STATE" ]]; then
    mkdir -p "$KICKSTART_STATE_DIR"
    same=0
    record=""
    for s in "${SETTINGS[@]}"; do
        read -r schema key value <<<"$s"
        now="$(gsettings get "$schema" "$key")"
        if [[ "$now" == "$value" ]]; then same=$((same + 1)); fi
        record+="set $schema $key $now"$'\n'
    done
    # An earlier release was here and kept no record: the old values are not known.
    if [[ -f "$SLICE_DROPIN" || "$same" -eq "${#SETTINGS[@]}" ]]; then record="unknown"$'\n'; fi
    printf '%s' "$record" >"$STATE"
fi

echo "[1/5] Disabling animations, event sounds, hot corners..."
echo "[2/5] Flat mouse accel, faster keyboard repeat..."
for s in "${SETTINGS[@]}"; do
    read -r schema key value <<<"$s"
    gsettings set "$schema" "$key" "$value"
done
echo "  done."

echo "[3/5] Disabling non-essential GNOME extensions..."
ENABLED_EXTENSIONS=$(gnome-extensions list --enabled 2>/dev/null) || warn "GNOME Shell does not answer, extensions left as they are"

is_kept() {
    local ext="$1"
    for keep in "${KEEP_EXTENSIONS[@]}"; do
        [[ "$ext" == "$keep" ]] && return 0
    done
    return 1
}

# record_extension disabled|enabled NAME
record_extension() { grep -qxF "$1 $2" "$STATE" || echo "$1 $2" >>"$STATE"; }

disabled_count=0
while IFS= read -r ext; do
    [[ -z "$ext" ]] && continue
    if ! is_kept "$ext"; then
        if gnome-extensions disable "$ext" 2>/dev/null; then
            record_extension disabled "$ext"
            echo "  disabled: $ext"
            # NB: $(( )) assignment, not ((var++)) -- the latter returns exit 1
            # when the pre-increment value is 0 and trips `set -e`.
            disabled_count=$((disabled_count + 1))
        fi
    else
        echo "  kept:     $ext"
    fi
done <<< "$ENABLED_EXTENSIONS"
echo "  $disabled_count extensions disabled."

echo "[4/5] Ensuring kept extensions are enabled..."
for ext in "${KEEP_EXTENSIONS[@]}"; do
    grep -qxF "$ext" <<<"$ENABLED_EXTENSIONS" && continue
    if gnome-extensions enable "$ext" 2>/dev/null; then
        echo "  enabled: $ext"
        record_extension enabled "$ext"
    fi
done

echo "[5/5] Keeping the desktop out of swap and first in line for the CPU..."
# "install" is a message helper in lib.sh, so call the real one.
command install -D -m 644 "$SCRIPT_DIR/10-kickstart-desktop.conf" "$SLICE_DROPIN"
systemctl --user daemon-reload
echo "  done: $SLICE_DROPIN"

echo ""
echo "=== GNOME optimization complete ==="
echo "Note: some changes take full effect after GNOME Shell reload (log out/in)."
echo ""
echo "Enabled extensions:"
{ gnome-extensions list --enabled 2>/dev/null || true; } | sed 's/^/  /'
