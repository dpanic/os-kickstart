#!/bin/bash
set -euo pipefail

# Install terminal tools: ncdu, zoxide, eza, bat, btop
# Author: Dusan Panic <dpanic@gmail.com>
# Safe to re-run -- idempotent
#
# Usage:
#   ./install.sh           # install all
#   ./install.sh ncdu bat  # install only ncdu and bat

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_DIR/lib.sh"

ALL_COMPONENTS=(ncdu zoxide eza bat btop)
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

# Ubuntu has another program called bat, so its package calls this one batcat.
is_bat() { command -v bat &>/dev/null && [[ "$(bat --version 2>/dev/null </dev/null)" == "bat "* ]]; }
present() { if [[ "$1" == bat ]]; then command -v batcat &>/dev/null || is_bat; else command -v "$1" &>/dev/null; fi; }

link_bat() {
    local link="$HOME/.local/bin/bat"
    if is_bat || ! command -v batcat &>/dev/null; then return 0; fi
    if command -v bat &>/dev/null || [[ -e "$link" || -L "$link" ]]; then
        echo "  the command is batcat here, something else is called bat already"
    else
        put_link "$(command -v batcat)" "$link"
        echo "  $link starts it, from the next login"
    fi
}

add_zoxide_line() {
    if ! grep -qs 'zoxide init' "$HOME/.zshrc"; then rc_line "$HOME/.zshrc" "$ZOXIDE_LINE"; fi
    echo '  in bash, add this to ~/.bashrc: eval "$(zoxide init bash)"'
}

TITLE="Setup"
[[ "$UNINSTALL" == true ]] && TITLE="Uninstall"
echo "=== Terminal Tools $TITLE ==="
echo "  Components: ${COMPONENTS[*]}"
echo ""

if [[ "$UNINSTALL" == true ]]; then
    if want "ncdu"; then
        echo "[REMOVE] ncdu..."
        open_record terminal-ncdu
        if has_record; then
            undo_recorded
        elif command -v ncdu &>/dev/null; then
            remove "removing ncdu"
            if is_macos; then brew_remove ncdu; else apt_remove ncdu; fi
        else
            skip "ncdu not installed"
        fi
    fi

    for c in zoxide eza bat btop; do
        want "$c" || continue
        echo "[REMOVE] $c..."
        open_record "terminal-$c"
        if ! has_record; then
            skip "$c was not installed by kickstart, left as it is"
            continue
        fi
        if [[ "$c" == zoxide ]]; then keep_edited "$HOME/.zshrc"; fi
        undo_recorded
        hash -r
        if [[ "$c" == zoxide ]] && ! command -v zoxide &>/dev/null; then
            guard_zshrc 's/^eval "\$\(zoxide init zsh[^\n]*\)"/command -v zoxide >\/dev\/null && $&/m'
            if [[ -d "$HOME/.local/share/zoxide" ]]; then echo "  note: ~/.local/share/zoxide stays, it is the list of your folders"; fi
        fi
    done
    finish_zshrc

    echo ""
    echo "=== Terminal tools uninstall complete ==="
    exit 0
fi

if want "ncdu"; then
    next "ncdu"
    open_record terminal-ncdu

    if command -v ncdu &>/dev/null; then
        skip "ncdu $(ncdu --version 2>/dev/null | head -1 || echo '?') already installed"
    else
        install "installing ncdu"
        pkg_install ncdu
    fi
    close_record
fi

for c in zoxide eza bat btop; do
    want "$c" || continue
    next "$c"
    open_new_record "terminal-$c"

    if ! present "$c"; then
        install "installing $c"
        pkg_install "$c"
        hash -r
        if [[ "$c" == bat ]]; then link_bat; fi
        if [[ "$c" == zoxide ]]; then add_zoxide_line; fi
    elif [[ "$UPDATE" == true ]] && from_packages "$c"; then
        update "updating $c"
        pkg_upgrade "$c"
    else
        skip "$c already installed"
    fi
    close_record
done

echo ""
echo "=== Terminal tools setup complete ==="
echo "  Installed: ${COMPONENTS[*]}"
echo ""
echo "Quick start:"
if want "ncdu"; then echo "  ncdu    -- interactive disk usage analyzer"; fi
if want "zoxide"; then echo "  z name  -- go to a folder you were in before (zoxide), in a new terminal"; fi
if want "eza"; then echo "  eza -l  -- list files with colors"; fi
if want "bat"; then echo "  bat     -- show a file with colors"; fi
if want "btop"; then echo "  btop    -- what uses the processor, memory, disks and network"; fi
