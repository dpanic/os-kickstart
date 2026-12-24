#!/bin/bash
set -euo pipefail

# Install PeaZip archiver (Homebrew cask on macOS, .deb on Linux)
# Author: Dusan Panic <dpanic@gmail.com>
# Handles 200+ archive formats (7z, rar, zip, tar, zstd, brotli, etc.)
# Safe to re-run -- idempotent

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_DIR/lib.sh"

parse_update_flag "$@"

TITLE="Install"
[[ "$UNINSTALL" == true ]] && TITLE="Uninstall"
echo "=== PeaZip Archiver ($TITLE) ==="
echo ""

if [[ "$UNINSTALL" == true ]]; then
    remove "removing PeaZip"
    if is_macos; then brew_remove peazip --cask; else apt_remove peazip; fi
    echo ""
    echo "=== PeaZip uninstall complete ==="
    exit 0
fi

install_peazip_deb() {
    local label="$1"
    $label "fetching latest PeaZip GTK2 .deb from GitHub"

    need_arch "PeaZip" amd64
    ensure_cmd curl
    local PEAZIP_VER url deb
    PEAZIP_VER="$(github_latest peazip/PeaZip)"
    url="https://github.com/peazip/PeaZip/releases/download/${PEAZIP_VER}"
    deb="peazip_${PEAZIP_VER}.LINUX.GTK2-1_amd64.deb"

    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT
    echo "  downloading: $url/$deb"
    curl -fsSL -o "$TMP_DIR/$deb" "$url/$deb"
    curl -fsSL -o "$TMP_DIR/SHA256.txt" "$url/SHA256.txt"
    check_sha256 "$TMP_DIR/$deb" "$(tr -d '\r' <"$TMP_DIR/SHA256.txt" | awk -v f="$deb" '$2 == f { print $1 }')"
    sudo dpkg -i "$TMP_DIR/$deb" || sudo apt-get install -f -y

    # The GTK2 .deb declares no Depends but dynamically links libgtk-x11-2.0,
    # which is not part of a default Ubuntu 24.04+/26.04 install -- without it
    # the package installs but the binary fails to launch. Pull the GTK2 runtime
    # explicitly (t64 variant on 26.04, falling back to the pre-t64 name).
    if ! ldconfig -p | grep -q 'libgtk-x11-2.0.so.0'; then
        echo "  installing GTK2 runtime for peazip..."
        sudo apt-get install -y libgtk2.0-0t64 2>/dev/null \
            || sudo apt-get install -y libgtk2.0-0 \
            || warn "the GTK2 runtime could not be installed; PeaZip will not start without it"
    fi

    PEAZIP_VER=$(dpkg -l peazip 2>/dev/null | awk '/^ii/{print $3}' || echo '?')
    echo "  installed: peazip ${PEAZIP_VER}"
}

# [1/2] Install PeaZip
echo "[1/2] peazip..."
if is_macos; then
    if [[ -d /Applications/PeaZip.app ]] || command -v peazip &>/dev/null; then
        if [[ "$UPDATE" == true ]]; then
            update "updating PeaZip via Homebrew cask"
            pkg_upgrade peazip --cask
        else
            skip "PeaZip already installed"
        fi
    else
        install "installing PeaZip via Homebrew cask"
        cask_install peazip
        echo "  installed: PeaZip.app"
    fi
elif is_linux; then
    if dpkg -l peazip &>/dev/null 2>&1 && dpkg -l peazip | grep -q '^ii'; then
        if [[ "$UPDATE" == true ]]; then
            install_peazip_deb update
        else
            PEAZIP_VER=$(dpkg -l peazip | awk '/^ii/{print $3}')
            skip "peazip ${PEAZIP_VER} already installed"
        fi
    else
        install_peazip_deb install
    fi
else
    echo "  ERROR: PeaZip installer supports Linux (apt) and macOS (Homebrew) only."
    exit 1
fi

# [2/2] Verify
echo "[2/2] verification..."
if is_macos; then
    if [[ -d /Applications/PeaZip.app ]] || command -v peazip &>/dev/null; then
        skip "PeaZip found ($(command -v peazip 2>/dev/null || echo /Applications/PeaZip.app))"
    else
        echo "  PeaZip cask installed but app not found under /Applications and no peazip in PATH"
    fi
else
    if command -v peazip &>/dev/null; then
        skip "peazip binary found at $(command -v peazip)"
    else
        echo "  peazip installed via dpkg but not in PATH"
        echo "  try: /usr/bin/peazip or check the .desktop entry"
    fi
fi

echo ""
echo "=== PeaZip installation complete ==="
echo ""
if is_macos; then
    echo "PeaZip is a standalone app in Applications (open from Finder or Spotlight)."
else
    echo "PeaZip integrates with the Nautilus context menu automatically."
fi
echo "Supported formats: 7z, rar, zip, tar.gz, zstd, brotli, and 200+ more."
