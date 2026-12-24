#!/bin/bash
set -euo pipefail

# Install desktop apps: Chrome, Brave, Signal
# Author: Dusan Panic <dpanic@gmail.com>
# Safe to re-run -- idempotent
#
# Usage:
#   ./install-browsers.sh                # install all
#   ./install-browsers.sh chrome signal  # install only chrome and signal

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$REPO_DIR/lib.sh"

ALL_COMPONENTS=(chrome brave signal)
parse_update_flag "$@"
COMPONENTS=(${_CLEAN_ARGS[@]+"${_CLEAN_ARGS[@]}"})
if [[ ${#COMPONENTS[@]} -eq 0 ]]; then
    COMPONENTS=("${ALL_COMPONENTS[@]}")
fi

want() {
    local c
    for c in "${COMPONENTS[@]}"; do [[ "$c" == "$1" ]] && return 0; done
    return 1
}

STEP=0
count_steps() {
    local total=0
    for c in "${ALL_COMPONENTS[@]}"; do want "$c" && total=$((total + 1)); done
    echo "$total"
}
TOTAL=$(count_steps)
next() { STEP=$((STEP + 1)); echo "[$STEP/$TOTAL] $1..."; }

BRAVE_KEY=/usr/share/keyrings/brave-browser-archive-keyring.gpg
BRAVE_REPO=/etc/apt/sources.list.d/brave-browser-release.sources
SIGNAL_KEY=/usr/share/keyrings/signal-desktop-keyring.gpg
SIGNAL_REPO=/etc/apt/sources.list.d/signal-desktop.sources

# Not "google-chrome --version": the start script writes into the home at every run.
version_of() { dpkg-query -W -f='${Version}' "$1"; }

TITLE="Setup"
[[ "$UNINSTALL" == true ]] && TITLE="Uninstall"
echo "=== Desktop Apps $TITLE ==="
echo "  Components: ${COMPONENTS[*]}"
echo ""

if [[ "$UNINSTALL" == true ]]; then
    if want "chrome"; then
        echo "[REMOVE] Chrome..."
        open_record browser-chrome
        if has_record; then
            undo_recorded
        else
            remove "removing Google Chrome"
            if is_macos; then brew_remove google-chrome --cask; else apt_remove google-chrome-stable; fi
        fi
    fi

    if want "brave"; then
        echo "[REMOVE] Brave..."
        open_record browser-brave
        if has_record; then
            undo_recorded
        elif is_macos; then
            remove "removing Brave"
            brew_remove brave-browser --cask
        else
            remove "removing Brave"
            apt_remove brave-browser
            # Its key package stays only for another Brave, such as the beta.
            if ! dpkg-query -W -f='${db:Status-Status} ${Package}\n' 'brave-*' 2>/dev/null \
                | grep -v ' brave-keyring$' | grep -q '^installed '; then
                apt_remove brave-keyring
            fi
            sudo rm -f "$BRAVE_KEY" "$BRAVE_REPO"
        fi
    fi

    if want "signal"; then
        echo "[REMOVE] Signal..."
        open_record app-signal
        if has_record; then
            undo_recorded
        else
            remove "removing Signal Desktop"
            if is_macos; then brew_remove signal --cask; else apt_remove signal-desktop; fi
            if is_linux; then sudo rm -f "$SIGNAL_KEY" "$SIGNAL_REPO"; fi
        fi
    fi

    echo ""
    echo "=== Desktop apps uninstall complete ==="
    exit 0
fi

# Before anything is changed: Signal publishes no Linux build for ARM.
if is_linux; then
    if want "signal"; then need_arch "Signal" amd64; fi
    need_arch "This item" amd64 arm64
fi

# ── Google Chrome ─────────────────────────────────────────────────────────────
if want "chrome"; then
    next "Google Chrome"
    open_record browser-chrome

    if command -v google-chrome &>/dev/null || command -v google-chrome-stable &>/dev/null; then
        if [[ "$UPDATE" == true ]]; then
            if is_macos; then
                update "updating Chrome via brew"
                pkg_upgrade google-chrome --cask
            elif is_linux; then
                update "updating Chrome via apt"
                pkg_upgrade google-chrome-stable
            fi
        else
            skip "Google Chrome already installed"
        fi
    else
        if is_macos; then
            install "installing Chrome via Homebrew cask"
            cask_install google-chrome
        elif is_linux; then
            install "downloading Chrome .deb from Google"
            ensure_cmd curl
            curl -fsSL -o "$WORK/chrome.deb" "https://dl.google.com/linux/direct/google-chrome-stable_current_$(machine_arch).deb"
            apt_install "$WORK/chrome.deb"
            echo "  installed: Google Chrome $(version_of google-chrome-stable)"
        fi
    fi
    close_record
fi

# ── Brave ─────────────────────────────────────────────────────────────────────
if want "brave"; then
    next "Brave"
    open_record browser-brave

    if command -v brave-browser &>/dev/null; then
        if [[ "$UPDATE" == true ]]; then
            if is_macos; then
                update "updating Brave via brew"
                pkg_upgrade brave-browser --cask
            elif is_linux; then
                update "updating Brave via apt"
                pkg_upgrade brave-browser
            fi
        else
            skip "Brave already installed"
        fi
    else
        if is_macos; then
            install "installing Brave via Homebrew cask"
            cask_install brave-browser
        elif is_linux; then
            install "adding Brave apt repository"
            ensure_cmd curl
            curl -fsSLo "$WORK/brave.gpg" https://brave-browser-apt-release.s3.brave.com/brave-browser-archive-keyring.gpg
            put_file "$WORK/brave.gpg" "$BRAVE_KEY" 644
            curl -fsSLo "$WORK/brave.sources" https://brave-browser-apt-release.s3.brave.com/brave-browser.sources
            put_file "$WORK/brave.sources" "$BRAVE_REPO" 644
            install "installing Brave"
            apt_install brave-browser
            echo "  installed: Brave $(version_of brave-browser)"
        fi
    fi
    close_record
fi

# ── Signal ────────────────────────────────────────────────────────────────────
if want "signal"; then
    next "Signal Desktop"
    open_record app-signal

    if command -v signal-desktop &>/dev/null; then
        if [[ "$UPDATE" == true ]]; then
            if is_macos; then
                update "updating Signal via brew"
                pkg_upgrade signal --cask
            elif is_linux; then
                update "updating Signal via apt"
                pkg_upgrade signal-desktop
            fi
        else
            skip "Signal Desktop already installed"
        fi
    else
        if is_macos; then
            install "installing Signal via Homebrew cask"
            cask_install signal
        elif is_linux; then
            install "adding Signal apt repository"
            ensure_cmd curl gpg
            curl -fsSL https://updates.signal.org/desktop/apt/keys.asc | gpg --dearmor >"$WORK/signal.gpg"
            put_file "$WORK/signal.gpg" "$SIGNAL_KEY" 644
            curl -fsSLo "$WORK/signal.sources" https://updates.signal.org/static/desktop/apt/signal-desktop.sources
            put_file "$WORK/signal.sources" "$SIGNAL_REPO" 644
            install "installing Signal Desktop"
            apt_install signal-desktop
            echo "  installed: Signal Desktop"
        fi
    fi
    close_record
fi

echo ""
echo "=== Desktop apps setup complete ==="
echo "  Installed: ${COMPONENTS[*]}"
