#!/bin/bash
set -euo pipefail

# Ubuntu 24.04 Nautilus / File Manager Optimization
# Author: Dusan Panic <dpanic@gmail.com>
# Restricts Tracker indexing, limits thumbnails, clears stale cache
# Safe to re-run -- idempotent

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_DIR/lib.sh"
parse_update_flag "$@"

TRACKER_DIRS="['&DESKTOP', '&DOCUMENTS', '&MUSIC', '&PICTURES', '&VIDEOS']"
THUMBNAIL_LIMIT=1  # megabytes, the default is 50
# "SCHEMA KEY VALUE" of kickstart's settings, the values as gsettings prints them.
INDEX="org.freedesktop.Tracker3.Miner.Files index-recursive-directories $TRACKER_DIRS"
THUMBNAILS=(
    "org.gnome.nautilus.preferences show-image-thumbnails 'local-only'"
    "org.gnome.nautilus.preferences thumbnail-limit uint64 $THUMBNAIL_LIMIT"
    "org.gnome.nautilus.preferences search-filter-time-type 'last_modified'"
)
undo_setting() { undo_gsetting "$1" "$2" "$INDEX" "${THUMBNAILS[@]}"; }
restart_indexer() {
    systemctl --user restart localsearch-3.service 2>/dev/null \
        || systemctl --user restart tracker-miner-fs-3.service 2>/dev/null || true
}

open_record nautilus

if [[ "$UNINSTALL" == true ]]; then
    echo "=== Nautilus Optimization -- Revert ==="
    echo ""
    if has_record; then
        undo_recorded
    else
        # Set up by v1.12.0 or older, which kept no record.
        for s in "$INDEX" "${THUMBNAILS[@]}"; do
            read -r schema key _ <<<"$s"
            gsettings reset "$schema" "$key" 2>/dev/null || true
            echo "  $key: default of the system"
        done
    fi
    restart_indexer

    echo ""
    echo "=== Nautilus revert complete ==="
    exit 0
fi

need_schemas "Nautilus with its search index" org.gnome.nautilus.preferences org.freedesktop.Tracker3.Miner.Files
echo "=== Nautilus / File Manager Optimization ==="
echo ""

echo "[1/4] Restricting Tracker indexed directories..."
echo "  Excluding: \$HOME (recursive), Downloads"
echo "  Keeping:   Desktop, Documents, Music, Pictures, Videos"
DIRS_BEFORE="$(gsettings get org.freedesktop.Tracker3.Miner.Files index-recursive-directories)"
LIMIT_BEFORE="$(gsettings get org.gnome.nautilus.preferences thumbnail-limit)"
apply_gsettings "$INDEX" "${THUMBNAILS[@]}"
echo "  done."

echo "[2/4] Clearing Tracker index and restarting..."
# Only when the folders changed: building the index anew takes long.
if [[ "$DIRS_BEFORE" == "$TRACKER_DIRS" ]]; then
    skip "the indexed folders are the same, the search index stays"
else
    # Ubuntu 25.10/26.04 split Tracker3 into TinySPARQL + LocalSearch: the `tracker3`
    # CLI became `localsearch` and tracker-miner-fs-3.service became localsearch-3.service.
    if command -v localsearch >/dev/null 2>&1; then
        localsearch reset --filesystem 2>/dev/null || true
    elif command -v tracker3 >/dev/null 2>&1; then
        tracker3 reset -s -r 2>/dev/null || true
    fi
    restart_indexer
fi
echo "  done."

echo "[3/4] Configuring Nautilus thumbnails..."
echo "  thumbnails: local-only, for files up to $THUMBNAIL_LIMIT MB"
echo "  done."

echo "[4/4] Clearing thumbnail cache..."
if [[ "$LIMIT_BEFORE" == "uint64 $THUMBNAIL_LIMIT" ]]; then
    skip "the limit is the same, the thumbnails stay"
else
    CACHE_SIZE=$(du -sh ~/.cache/thumbnails/ 2>/dev/null | cut -f1 || echo "0")
    rm -rf ~/.cache/thumbnails/*
    echo "  freed: $CACHE_SIZE"
fi
echo "  done."

echo ""
echo "=== Nautilus optimization complete ==="
echo ""
echo "Current Tracker indexed dirs:"
gsettings get org.freedesktop.Tracker3.Miner.Files index-recursive-directories | sed 's/^/  /'
