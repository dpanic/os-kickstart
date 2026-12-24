#!/bin/bash
# shellcheck disable=SC2088  # "~" in messages is meant for the reader
set -euo pipefail

# Install Neovim + LazyVim starter config + dependencies
# Author: Dusan Panic <dpanic@gmail.com>
# Safe to re-run -- idempotent

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_DIR/lib.sh"

case "$(machine_arch)" in
    arm64) NVIM_BUILD=nvim-linux-arm64 LAZYGIT_BUILD=linux_arm64 ;;
    *)     NVIM_BUILD=nvim-linux-x86_64 LAZYGIT_BUILD=linux_x86_64 ;;
esac
NVIM_INSTALL_DIR="/opt/$NVIM_BUILD"
NVIM_CONFIG="$HOME/.config/nvim"
NVIM_DATA="$HOME/.local/share/nvim"
NVIM_MIN=0.11.2  # what LazyVim asks for

is_lazyvim() { [[ -f "$NVIM_CONFIG/lazyvim.json" ]] || grep -qs 'LazyVim/LazyVim' "$NVIM_CONFIG/lua/config/lazy.lua"; }
# Every run writes a log into the home; these runs are not the user's.
nvim_version() { XDG_STATE_HOME="$WORK" nvim --version 2>/dev/null | awk 'NR == 1 { sub(/^v/, "", $2); print $2 }'; }
nvim_new_enough() {
    [[ "$(printf '%s\n' "$NVIM_MIN" "$(nvim_version)" | sort -t. -k1,1n -k2,2n -k3,3n | head -n 1)" == "$NVIM_MIN" ]]
}

parse_update_flag "$@"
open_record neovim

TITLE="Setup"
[[ "$UNINSTALL" == true ]] && TITLE="Uninstall"
echo "=== Neovim + LazyVim $TITLE ==="
echo ""

if [[ "$UNINSTALL" == true ]]; then
    if has_record; then
        drop_tree "$NVIM_INSTALL_DIR"
        # Plugins and what the user has added there.
        if recorded dir "$NVIM_DATA"; then move_aside "$NVIM_DATA"; fi
        undo_recorded
        echo ""
        echo "=== Neovim uninstall complete ==="
        exit 0
    fi
    if is_macos; then
        remove "removing neovim and lazygit"
        brew_remove neovim
        brew_remove lazygit
    else
        if [[ "$(readlink /usr/local/bin/nvim 2>/dev/null)" == /opt/nvim-linux-* || -d "$NVIM_INSTALL_DIR" ]]; then
            remove "removing neovim"
            sudo rm -rf "$NVIM_INSTALL_DIR" /usr/local/bin/nvim
        else
            skip "no neovim installed by kickstart"
        fi
        hash -r
        if command -v nvim &>/dev/null; then echo "  $(command -v nvim) was not installed by kickstart, left as it is"; fi
        if [[ -f /usr/local/bin/lazygit ]]; then
            remove "removing lazygit"
            sudo rm -f /usr/local/bin/lazygit
        else
            skip "no lazygit installed by kickstart"
        fi
    fi
    echo "  note: ripgrep and fd stay, other tools use them"

    if is_lazyvim; then
        move_aside "$NVIM_CONFIG"
        move_aside "$NVIM_DATA"
        # Install moved the earlier config to nvim.bak.<seconds>; the names sort by time.
        for old in "$NVIM_CONFIG".bak.[0-9]*; do
            if [[ -d "$old" ]]; then EARLIER="$old"; fi
        done
        if [[ -n "${EARLIER:-}" ]]; then
            mv "$EARLIER" "$NVIM_CONFIG"
            remove "~/.config/nvim: your earlier config is back"
        fi
    elif [[ -d "$NVIM_CONFIG" ]]; then
        skip "~/.config/nvim is not LazyVim, left as it is"
    fi

    echo ""
    echo "=== Neovim uninstall complete ==="
    exit 0
fi

if is_linux; then need_arch "Neovim" amd64 arm64; fi
ensure_cmd curl git
github_https

# [1/4] Neovim via Homebrew (macOS) or GitHub release tarball (Linux)
echo "[1/4] neovim..."
install_nvim_linux() {
    local label="$1"
    $label "downloading latest neovim from GitHub releases"
    NVIM_URL="https://github.com/neovim/neovim/releases/latest/download/$NVIM_BUILD.tar.gz"
    echo "  downloading: $NVIM_URL"
    curl -fsSL -o "$WORK/nvim.tar.gz" "$NVIM_URL"
    tar -xzf "$WORK/nvim.tar.gz" -C "$WORK"
    if ! XDG_STATE_HOME="$WORK" "$WORK/$NVIM_BUILD/bin/nvim" --version >/dev/null; then
        error "the downloaded neovim does not run on this machine. Nothing was changed."
        exit 1
    fi
    record_tree "$NVIM_INSTALL_DIR"
    sudo rm -rf "$NVIM_INSTALL_DIR"
    sudo cp -r "$WORK/$NVIM_BUILD" "$NVIM_INSTALL_DIR"
    put_link "$NVIM_INSTALL_DIR/bin/nvim" /usr/local/bin/nvim
    hash -r
    echo "  installed: nvim $(nvim_version)"
}

install_nvim() {
    if is_linux; then
        install_nvim_linux "$1"
    elif brew list neovim &>/dev/null; then
        pkg_upgrade neovim
    else
        pkg_install neovim
    fi
}

if ! command -v nvim &>/dev/null; then
    install_nvim install
elif [[ "$UPDATE" == true ]]; then
    install_nvim update
elif ! nvim_new_enough; then
    echo "  nvim $(nvim_version) is too old for LazyVim, which needs $NVIM_MIN"
    install_nvim install
else
    skip "nvim $(nvim_version) already installed"
fi
nvim_new_enough || warn "$(command -v nvim) is still $(nvim_version) and comes first on your PATH; LazyVim needs $NVIM_MIN"

# [2/4] ripgrep + fd (brew: fd; apt: fd-find)
echo "[2/4] ripgrep + fd-find..."
PKGS_TO_INSTALL=()
if command -v rg &>/dev/null; then
    skip "ripgrep $(rg --version | head -1) already installed"
else
    PKGS_TO_INSTALL+=(ripgrep)
fi

if command -v fdfind &>/dev/null || command -v fd &>/dev/null; then
    skip "fd-find already installed"
else
    if is_macos; then
        PKGS_TO_INSTALL+=(fd)
    else
        PKGS_TO_INSTALL+=(fd-find)
    fi
fi

if [[ ${#PKGS_TO_INSTALL[@]} -gt 0 ]]; then
    install "installing ${PKGS_TO_INSTALL[*]}"
    pkg_install "${PKGS_TO_INSTALL[@]}"
fi

# [3/4] lazygit
echo "[3/4] lazygit..."
install_lazygit_linux() {
    local label="$1"
    $label "downloading latest lazygit from GitHub"
    local tag file
    tag="$(github_latest jesseduffield/lazygit)"
    file="lazygit_${tag#v}_$LAZYGIT_BUILD.tar.gz"
    LAZYGIT_URL="https://github.com/jesseduffield/lazygit/releases/download/$tag"
    echo "  downloading: $LAZYGIT_URL/$file"
    curl -fsSL -o "$WORK/$file" "$LAZYGIT_URL/$file"
    curl -fsSL -o "$WORK/lazygit.sums" "$LAZYGIT_URL/checksums.txt"
    check_sha256 "$WORK/$file" "$(awk -v f="$file" '$2 == f { print $1 }' "$WORK/lazygit.sums")"
    tar -xzf "$WORK/$file" -C "$WORK" lazygit
    put_bin "$WORK/lazygit" /usr/local/bin/lazygit
    echo "  installed: lazygit $tag"
}

if command -v lazygit &>/dev/null; then
    if [[ "$UPDATE" == true ]]; then
        if is_macos; then
            update "updating lazygit via brew"
            pkg_upgrade lazygit
        elif is_linux; then
            install_lazygit_linux update
        fi
    else
        skip "lazygit already installed"
    fi
else
    if is_macos; then
        pkg_install lazygit
    elif is_linux; then
        install_lazygit_linux install
    fi
fi

# [4/4] LazyVim starter config
echo "[4/4] LazyVim config..."
if is_lazyvim || [[ -f "$NVIM_CONFIG/lazy-lock.json" ]]; then
    skip "LazyVim config already present at ~/.config/nvim/"
else
    install "cloning LazyVim starter to ~/.config/nvim/"
    # First the clone: when it fails, the present config is still in its place.
    git clone -q --depth=1 https://github.com/LazyVim/starter "$WORK/starter"
    rm -rf "$WORK/starter/.git"
    make_dir "$(dirname "$NVIM_CONFIG")"
    BACKUP=-
    if [[ -e "$NVIM_CONFIG" ]]; then BACKUP="${NVIM_CONFIG}.bak.$(date +%s)"; fi
    record file "$NVIM_CONFIG" "$BACKUP"
    if [[ "$BACKUP" != - ]]; then
        mv "$NVIM_CONFIG" "$BACKUP"
        echo "  your earlier config: $BACKUP"
    fi
    # LazyVim fills it at its first start.
    if [[ ! -e "$NVIM_DATA" ]]; then record dir "$NVIM_DATA"; fi
    note_written "$NVIM_CONFIG" "$(file_id "$WORK/starter")"
    cp -r "$WORK/starter" "$NVIM_CONFIG"
fi
close_record

echo ""
echo "=== Neovim + LazyVim setup complete ==="
echo ""
echo "Run 'nvim' to launch. LazyVim will auto-install plugins on first start."
echo ""
echo "Recommended: add to your .zshrc:"
echo '  export EDITOR=nvim'
