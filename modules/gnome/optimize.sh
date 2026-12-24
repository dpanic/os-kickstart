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
SLICE_DROPIN="$HOME/.config/systemd/user/session.slice.d/10-kickstart-desktop.conf"
# Where v1.12.0 kept what was there before: "set SCHEMA KEY VALUE", "disabled EXTENSION",
# "enabled EXTENSION", or "unknown" on a machine set up by a release that kept nothing.
OLD_STATE="$KICKSTART_STATE_DIR/gnome"

undo_setting() {
    local ext="${1#extension }"
    if [[ "$ext" == "$1" ]]; then
        undo_gsetting "$1" "$2" "${SETTINGS[@]}"
    elif [[ "$2" == enabled ]]; then
        if gnome-extensions enable "$ext" 2>/dev/null; then echo "  enabled: $ext"; else warn "$ext could not be enabled"; fi
    else
        if gnome-extensions disable "$ext" 2>/dev/null; then echo "  disabled: $ext"; fi
    fi
}

# adopt: turns the traces of an earlier release into a record.
adopt() {
    local what rest schema key value known=true
    if [[ ! -f "$OLD_STATE" ]] && has_record; then return 0; fi
    if [[ -f "$OLD_STATE" ]]; then
        while read -r what rest; do
            case "$what" in
                set) read -r schema key value <<<"$rest"; record setting "$schema $key" "$value" ;;
                disabled) record setting "extension $rest" enabled ;;
                enabled) record setting "extension $rest" disabled ;;
                unknown) known=false ;;
            esac
        done <"$OLD_STATE"
    elif [[ -f "$SLICE_DROPIN" ]]; then
        known=false
    fi
    if [[ "$known" == false ]]; then
        for value in "${SETTINGS[@]}"; do
            read -r schema key _ <<<"$value"
            record setting "$schema $key" unknown
        done
    fi
    rm -f "$OLD_STATE"
}

# --update does the same as an install here.
UPDATE=false open_record gnome

if [[ "$UNINSTALL" == true ]]; then
    echo "=== GNOME Optimization -- Revert ==="
    echo ""
    if ! has_record; then
        if [[ ! -f "$OLD_STATE" && ! -f "$SLICE_DROPIN" ]]; then
            skip "kickstart has no record of changes to this desktop; nothing to revert"
            exit 0
        fi
        adopt
        rm -f "$SLICE_DROPIN"
    fi
    if grep -q $'\tunknown$' "$RECORD"; then
        echo "  An earlier kickstart turned extensions off without a record. These are off now:"
        gnome-extensions list --disabled 2>/dev/null | sed 's/^/    /' || true
        echo "  To turn one on: gnome-extensions enable NAME"
    fi
    undo_recorded
    systemctl --user daemon-reload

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

need_schemas GNOME org.gnome.desktop.interface org.gnome.desktop.peripherals.keyboard
echo "=== GNOME Desktop Optimization ==="
echo ""

adopt
echo "[1/5] Disabling animations, event sounds, hot corners..."
echo "[2/5] Flat mouse accel, faster keyboard repeat..."
apply_gsettings "${SETTINGS[@]}"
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

disabled_count=0
while IFS= read -r ext; do
    [[ -z "$ext" ]] && continue
    if ! is_kept "$ext"; then
        record setting "extension $ext" enabled
        if gnome-extensions disable "$ext" 2>/dev/null; then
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
INSTALLED_EXTENSIONS="$(gnome-extensions list 2>/dev/null)" || true
for ext in "${KEEP_EXTENSIONS[@]}"; do
    grep -qxF "$ext" <<<"$ENABLED_EXTENSIONS" && continue
    # Only one that is installed can be turned on.
    grep -qxF "$ext" <<<"$INSTALLED_EXTENSIONS" || continue
    record setting "extension $ext" disabled
    if gnome-extensions enable "$ext" 2>/dev/null; then echo "  enabled: $ext"; fi
done

echo "[5/5] Keeping the desktop out of swap and first in line for the CPU..."
put_own "$SCRIPT_DIR/10-kickstart-desktop.conf" "$SLICE_DROPIN" 644
systemctl --user daemon-reload
echo "  done: $SLICE_DROPIN"

echo ""
echo "=== GNOME optimization complete ==="
echo "Note: some changes take full effect after GNOME Shell reload (log out/in)."
echo ""
echo "Enabled extensions:"
{ gnome-extensions list --enabled 2>/dev/null || true; } | sed 's/^/  /'
