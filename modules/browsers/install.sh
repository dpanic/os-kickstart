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

# The keys that sign the packages: Google, Brave (three, it is changing them) and Signal.
CHROME_KEYS=(EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796)
BRAVE_KEYS=(DBF1A116C220B8C7164F98230686B78420038257 47D32A74E9A9E013A4B4926C68D513D36A73CD96 B2A3DCA350E67256740DF904DE4EC67BE4B0DCA0)
SIGNAL_KEYS=(DBA36B5181D0C816F630E889D980A17457F6FB06)

BRAVE_KEY=/usr/share/keyrings/brave-browser-archive-keyring.gpg
BRAVE_REPO=/etc/apt/sources.list.d/brave-browser-release.sources
SIGNAL_KEY=/usr/share/keyrings/signal-desktop-keyring.gpg
SIGNAL_REPO=/etc/apt/sources.list.d/signal-desktop.sources

# apt_source URL SUITE KEYRING ARCH: one of apt's own files, for packages signed by that key.
apt_source() { printf 'Types: deb\nURIs: %s\nSuites: %s\nComponents: main\nArchitectures: %s\nSigned-By: %s\n' "$1" "$2" "$4" "$3"; }

# The package brings its own apt source, so this one is only for the first download, in $WORK:
# Google lists no checksum on its download page, but signs its repository.
download_chrome() {
    local apt=(-qq -o "Dir::Etc::sourcelist=$WORK/chrome.sources" -o Dir::Etc::sourceparts=- -o "Dir::State::lists=$WORK/lists"
        -o "Dir::Cache=$WORK/cache" -o "APT::Architecture=$(machine_arch)" -o APT::Sandbox::User=root)
    signing_key https://dl.google.com/linux/linux_signing_key.pub "$WORK/chrome.gpg" "${CHROME_KEYS[@]}"
    apt_source https://dl.google.com/linux/chrome/deb/ stable "$WORK/chrome.gpg" "$(machine_arch)" >"$WORK/chrome.sources"
    mkdir -p "$WORK/lists/partial" "$WORK/cache/archives/partial" "$WORK/chrome"
    echo "  downloading: google-chrome-stable for $(machine_arch) from Google's apt repository"
    if ! apt-get "${apt[@]}" update || ! (cd "$WORK/chrome" && apt-get "${apt[@]}" download google-chrome-stable); then
        error "Chrome could not be downloaded, or it is not signed by Google. Not installed."
        return 1
    fi
}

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
        CHROME_OURS=false
        if ! has_record || recorded package apt google-chrome-stable; then CHROME_OURS=true; fi
        if has_record; then
            undo_recorded
        else
            remove "removing Google Chrome"
            if is_macos; then brew_remove google-chrome --cask; else apt_remove google-chrome-stable; fi
        fi
        # The apt source that the package makes for itself; apt keeps it, and would go on asking Google.
        if is_linux && [[ "$CHROME_OURS" == true ]] && ! apt_installed google-chrome-stable; then
            sudo rm -f /etc/apt/sources.list.d/google-chrome.list /etc/apt/sources.list.d/google-chrome.sources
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
            install "installing Chrome"
            download_chrome
            apt_install "$WORK"/chrome/*.deb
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
            signing_key https://brave-browser-apt-release.s3.brave.com/brave-browser-archive-keyring.gpg "$BRAVE_KEY" "${BRAVE_KEYS[@]}"
            apt_source https://brave-browser-apt-release.s3.brave.com stable "$BRAVE_KEY" "amd64 arm64" >"$WORK/brave.sources"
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
            signing_key https://updates.signal.org/desktop/apt/keys.asc "$SIGNAL_KEY" "${SIGNAL_KEYS[@]}"
            apt_source https://updates.signal.org/desktop/apt xenial "$SIGNAL_KEY" amd64 >"$WORK/signal.sources"
            put_file "$WORK/signal.sources" "$SIGNAL_REPO" 644
            install "installing Signal Desktop"
            # By name, or apt on 24.04 takes a stand-in for it that Chrome and Brave cannot live with.
            apt_install signal-desktop libasound2t64
            echo "  installed: Signal Desktop"
        fi
    fi
    close_record
fi

echo ""
echo "=== Desktop apps setup complete ==="
echo "  Installed: ${COMPONENTS[*]}"
