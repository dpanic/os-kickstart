#!/bin/bash
# shellcheck disable=SC2088  # "~" in messages is meant for the reader
set -euo pipefail

# Install Yazi terminal file manager (brew on macOS, GitHub binary on Linux)
# Author: Dusan Panic <dpanic@gmail.com>
# Safe to re-run -- idempotent

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_DIR/lib.sh"

parse_update_flag "$@"

wrapper() {
    cat <<'WRAPPER'
#!/bin/bash
# Yazi wrapper: cd into the directory yazi was in when it exited
# Usage: source this file, then use `ya` instead of `yazi`
# Or add to .zshrc/.bashrc:  function ya() { ... }

function ya() {
    local tmp
    tmp="$(mktemp -t "yazi-cwd.XXXXXX")"
    yazi "$@" --cwd-file="$tmp"
    if cwd="$(cat -- "$tmp")" && [[ -n "$cwd" ]] && [[ "$cwd" != "$PWD" ]]; then
        builtin cd -- "$cwd"
    fi
    rm -f -- "$tmp"
}
WRAPPER
}

open_record yazi

TITLE="Install"
[[ "$UNINSTALL" == true ]] && TITLE="Uninstall"
echo "=== Yazi Terminal File Manager ($TITLE) ==="
echo ""

if [[ "$UNINSTALL" == true ]]; then
    if has_record; then
        undo_recorded
        echo ""
        echo "=== Yazi uninstall complete ==="
        exit 0
    fi
    if is_macos; then
        remove "removing yazi"
        brew_remove yazi
    elif [[ -f /usr/local/bin/yazi ]]; then
        remove "removing yazi binary"
        sudo rm -f /usr/local/bin/yazi /usr/local/bin/ya
    else
        skip "no yazi installed by kickstart"
    fi
    if [[ -d "$HOME/.config/yazi" ]]; then
        if cmp -s <(wrapper) "$HOME/.config/yazi/ya.sh"; then rm -f "$HOME/.config/yazi/ya.sh"; fi
        # Whatever else is in there is the user's.
        rmdir "$HOME/.config/yazi" 2>/dev/null || move_aside "$HOME/.config/yazi"
    fi
    echo ""
    echo "=== Yazi uninstall complete ==="
    exit 0
fi

install_yazi_from_zip() {
    local label="$1" build
    need_arch "Yazi" amd64 arm64
    build=yazi-x86_64-unknown-linux-gnu
    if [[ "$(machine_arch)" == arm64 ]]; then build=yazi-aarch64-unknown-linux-gnu; fi
    ensure_cmd curl unzip
    $label "downloading latest yazi binary from GitHub"
    local ZIP_URL="https://github.com/sxyazi/yazi/releases/latest/download/$build.zip"

    echo "  downloading: $ZIP_URL"
    curl -fsSL -o "$WORK/yazi.zip" "$ZIP_URL"
    unzip -q "$WORK/yazi.zip" -d "$WORK"

    if ! "$WORK/$build/yazi" --version >/dev/null; then
        error "the downloaded yazi does not run on this machine. Nothing was changed."
        exit 1
    fi
    put_bin "$WORK/$build/yazi" /usr/local/bin/yazi
    put_bin "$WORK/$build/ya" /usr/local/bin/ya
    echo "  installed: $(yazi --version 2>/dev/null || echo 'yazi')"
}

# [1/3] Install yazi
echo "[1/3] yazi..."
if command -v yazi &>/dev/null; then
    if [[ "$UPDATE" == true ]]; then
        if is_macos; then
            update "updating yazi via brew"
            pkg_upgrade yazi
        elif is_linux; then
            install_yazi_from_zip update
        fi
    else
        skip "yazi $(yazi --version 2>/dev/null || echo '?') already installed"
    fi
else
    if is_macos; then
        pkg_install yazi
    elif is_linux; then
        install_yazi_from_zip install
    fi
fi

# [2/3] Yazi config directory
echo "[2/3] yazi config..."
YAZI_CONFIG="$HOME/.config/yazi"
if [[ -d "$YAZI_CONFIG" ]]; then
    skip "~/.config/yazi/ already exists"
else
    install "creating ~/.config/yazi/"
    make_dir "$YAZI_CONFIG"
fi

# [3/3] Shell wrapper for cd-on-exit behavior
echo "[3/3] yazi shell wrapper..."
WRAPPER_FILE="$YAZI_CONFIG/ya.sh"
if [[ -f "$WRAPPER_FILE" ]]; then
    skip "ya.sh wrapper already exists"
else
    install "creating ya.sh cd-on-exit wrapper"
    wrapper >"$WORK/ya.sh"
    put_file "$WORK/ya.sh" "$WRAPPER_FILE" 644
    echo ""
    echo "  Add to your .zshrc to enable cd-on-exit:"
    echo "    source ~/.config/yazi/ya.sh"
fi
close_record

echo ""
echo "=== Yazi installation complete ==="
echo ""
echo "Run 'yazi' to launch, or 'ya' (after sourcing wrapper) for cd-on-exit."
