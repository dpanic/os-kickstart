#!/bin/bash
# shellcheck disable=SC2088  # "~" in messages is meant for the reader
set -euo pipefail

# Install shell tooling: zsh, oh-my-zsh, fzf, starship, direnv, plugins, nvm, fnm, byobu, git
# Author: Dusan Panic <dpanic@gmail.com>
# Replicates a full zsh dev environment from scratch
# Safe to re-run -- idempotent (skips already-installed components)
#
# Usage:
#   ./install-shell-tools.sh              # install everything
#   ./install-shell-tools.sh fzf byobu    # install only listed components

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$REPO_DIR/lib.sh"

ALL_COMPONENTS=(zsh fzf starship direnv plugins nvm fnm byobu git)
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

# Templates of earlier releases, so that they are not taken for the user's own file.
ZSHRC_REFS=(
    "$SCRIPT_DIR/zshrc.template"
    40798b2c5f97c92832d5ac2f5741e8bbc1a6eb685f1fdcced7c0437be91c33ff
    50e72d3b5db55ce39ba7c47d7175ea57ed63053766c3352c96fc7aeafc32b1fd
)
OMZ="$HOME/.oh-my-zsh"
ZSH_CUSTOM="${ZSH_CUSTOM:-$OMZ/custom}"
BYOBU_DIR="$HOME/.byobu"
BYOBU_CONFIGS=(".tmux.conf" ".ctrl-a-workaround" "backend" "color.tmux" "datetime.tmux" "keybindings" "keybindings.tmux" "status")
# Its installer adds this to the rc file only, so this script would not see an installed fnm.
FNM_HOME="${XDG_DATA_HOME:-$HOME/.local/share}/fnm"
PATH="$PATH:$HOME/.fnm:$FNM_HOME"

# The shell of the account; $SHELL still names the old one until the next login.
login_shell() {
    local sh=""
    if is_macos; then
        sh="$(dscl . -read "/Users/$(id -un)" UserShell 2>/dev/null | awk '{print $2}')" || true
    else
        sh="$(getent passwd "$(id -un)" | cut -d: -f7)" || true
    fi
    echo "${sh:-${SHELL:-}}"
}

# The file nvm and fnm have to be loaded from; empty for a shell they know better than we do.
rc_file() {
    local sh
    sh="$(basename "$(login_shell)")"
    if want "zsh"; then sh=zsh; fi
    case "$sh" in
        zsh)  echo "$HOME/.zshrc" ;;
        bash) echo "$HOME/.bashrc" ;;
    esac
}

# edit_rc FILE PERL: writes into the file, it may be a link into the user's dotfiles.
edit_rc() {
    local new
    [[ -f "$1" ]] || return 0
    new="$(mktemp)"
    perl -0pe "$2" "$1" >"$new"
    if ! cmp -s "$1" "$new"; then cat "$new" >"$1"; fi
    rm -f "$new"
}

# guard_zshrc PERL: the same for ~/.zshrc on uninstall, with one dated copy and a word about it.
ZSHRC_COPY=""
guard_zshrc() {
    local before
    [[ -f "$HOME/.zshrc" ]] || return 0
    before="$(file_sha256 "$HOME/.zshrc")"
    if [[ -z "$ZSHRC_COPY" ]]; then
        ZSHRC_COPY="$(dated_name "$HOME/.zshrc")"
        cp -p "$HOME/.zshrc" "$ZSHRC_COPY"
        # Kickstart's own file needs no copy.
        if is_ours "$HOME/.zshrc" "${ZSHRC_REFS[@]}"; then
            cp "$SCRIPT_DIR/zshrc.template" "$HOME/.zshrc"
        fi
    fi
    edit_rc "$HOME/.zshrc" "$1"
    if [[ "$(file_sha256 "$HOME/.zshrc")" != "$before" ]]; then
        echo "  ~/.zshrc no longer needs it"
    fi
}
# Copies that turned out to be the same, or kickstart's own file, are not kept.
finish_zshrc() {
    [[ -n "$ZSHRC_COPY" ]] || return 0
    if cmp -s "$ZSHRC_COPY" "$HOME/.zshrc" || is_ours "$ZSHRC_COPY" "${ZSHRC_REFS[@]}"; then
        rm -f "$ZSHRC_COPY"
    else
        echo "  your ~/.zshrc before this: $ZSHRC_COPY"
    fi
}

TITLE="Setup"
[[ "$UNINSTALL" == true ]] && TITLE="Uninstall"
echo "=== Shell Tools $TITLE ==="
echo "  Components: ${COMPONENTS[*]}"
echo ""

# omz_has_own_files: anything besides oh-my-zsh itself and the two plugins this script adds.
omz_has_own_files() {
    local changed
    changed="$(git -C "$OMZ" status --porcelain --ignored -uall 2>/dev/null)" || return 0
    grep -qvE '^!! (cache/|log/|custom/plugins/zsh-(autosuggestions|syntax-highlighting)/|.*\.zwc)|^$' <<<"$changed"
}

# ── Uninstall mode ────────────────────────────────────────────────────────────
if [[ "$UNINSTALL" == true ]]; then
    if want "plugins"; then
        echo "[REMOVE] zsh plugins..."
        for p in zsh-autosuggestions zsh-syntax-highlighting; do
            if [[ -d "$ZSH_CUSTOM/plugins/$p" ]]; then
                remove "$p"
                rm -rf "$ZSH_CUSTOM/plugins/$p"
            else
                skip "$p not found"
            fi
            guard_zshrc "s/^(plugins=\\([^)]*?)[ \\t]*(?<![\\w-])$p(?![\\w-])/\$1/m"
        done
        # Left over where the plugins came without oh-my-zsh.
        rmdir "$ZSH_CUSTOM/plugins" "$ZSH_CUSTOM" "$OMZ" 2>/dev/null || true
    fi

    if want "nvm"; then
        echo "[REMOVE] nvm..."
        if [[ -d "$HOME/.nvm" ]]; then
            remove "removing ~/.nvm"
            rm -rf "$HOME/.nvm"
        else
            skip "nvm not installed"
        fi
    fi

    if want "fnm"; then
        echo "[REMOVE] fnm..."
        if command -v fnm &>/dev/null; then
            remove "removing fnm"
            if is_macos; then brew_remove fnm; fi
            rm -rf "$FNM_HOME" "$HOME/.fnm"
        else
            skip "fnm not installed"
        fi
        for rc in "$HOME/.zshrc" "$HOME/.bashrc"; do
            edit_rc "$rc" 's/\n?# fnm\nFNM_PATH=[^\n]*\nif \[ -d [^\n]*\n(?:[ \t]+[^\n]*\n)+fi\n//g'
        done
    fi

    if want "fzf"; then
        echo "[REMOVE] fzf..."
        if [[ -d "$HOME/.fzf" ]]; then
            remove "uninstalling fzf"
            "$HOME/.fzf/uninstall" </dev/null || warn "fzf's own uninstall failed, its line may still be in ~/.zshrc"
            rm -rf "$HOME/.fzf"
        else
            skip "fzf not installed"
        fi
        command -v fzf &>/dev/null || guard_zshrc 's/^(plugins=\([^)]*?)[ \t]*(?<![\w-])fzf(?![\w-])/$1/m'
    fi

    if want "starship"; then
        echo "[REMOVE] starship..."
        if command -v starship &>/dev/null; then
            remove "removing starship binary"
            sudo rm -f "$(command -v starship)"
        else
            skip "starship not installed"
        fi
        if [[ -f "$HOME/.config/starship.toml" ]]; then remove_ours "$HOME/.config/starship.toml" "$SCRIPT_DIR/starship.toml"; fi
        guard_zshrc 's/^eval "\$\(starship init zsh\)"/command -v starship >\/dev\/null && $&/m'
    fi

    if want "direnv"; then
        echo "[REMOVE] direnv..."
        if command -v direnv &>/dev/null; then
            remove "removing direnv"
            if is_macos; then brew_remove direnv; else apt_remove direnv; fi
        else
            skip "direnv not installed"
        fi
        guard_zshrc 's/^eval "\$\(direnv hook zsh\)"/command -v direnv >\/dev\/null && $&/m'
    fi

    if want "git"; then
        echo "[REMOVE] git-lfs..."
        if command -v git-lfs &>/dev/null; then
            remove "removing git-lfs"
            # Its filter in ~/.gitconfig would make every checkout of an LFS file fail.
            git lfs uninstall || warn "git-lfs could not take its filter out of ~/.gitconfig"
            if is_macos; then brew_remove git-lfs; else apt_remove git-lfs; fi
        else
            skip "git-lfs not installed"
        fi
        drop_template gitconfig.template
        echo "  note: ~/.gitconfig stays, it holds your name and e-mail"
    fi

    if want "byobu"; then
        echo "[REMOVE] byobu..."
        if command -v byobu &>/dev/null; then
            remove "removing byobu"
            if is_linux; then apt_remove byobu; fi
        else
            skip "byobu not installed"
        fi
        if [[ -d "$BYOBU_DIR" ]]; then
            had_own=false
            for cfg in "${BYOBU_CONFIGS[@]}"; do
                # v1.11.0 kept the user's file as .bak.
                if [[ -f "$BYOBU_DIR/$cfg.bak" && ! -f "$BYOBU_DIR/$cfg.bak-kickstart" ]]; then
                    mv "$BYOBU_DIR/$cfg.bak" "$BYOBU_DIR/$cfg.bak-kickstart"
                fi
                if [[ -f "$BYOBU_DIR/$cfg.bak-kickstart" ]]; then had_own=true; fi
                remove_ours "$BYOBU_DIR/$cfg" "$SCRIPT_DIR/byobu/$cfg" >/dev/null
            done
            if [[ "$had_own" == true ]]; then
                remove "your earlier files are back in $BYOBU_DIR"
            elif ! rmdir "$BYOBU_DIR" 2>/dev/null; then
                move_aside "$BYOBU_DIR"
            fi
        fi
    fi

    if want "zsh"; then
        echo "[REMOVE] oh-my-zsh..."
        if [[ ! -d "$OMZ" ]]; then
            skip "oh-my-zsh not installed"
        elif omz_has_own_files; then
            echo "  ~/.oh-my-zsh holds files of your own"
            move_aside "$OMZ"
        else
            remove "removing ~/.oh-my-zsh"
            rm -rf "$OMZ"
        fi
        guard_zshrc 's/^source ("?)\$ZSH\/oh-my-zsh\.sh\1/[ -f "\$ZSH\/oh-my-zsh.sh" ] && $&/m'
        drop_template zshrc.template
        echo "  note: zsh package and default shell left intact"
    fi

    finish_zshrc
    echo ""
    echo "=== Shell tools uninstall complete ==="
    exit 0
fi

# Without an accepted key the "GitHub over SSH" rule breaks every clone, public ones too.
github_ssh_works() {
    local answer
    # ssh ends with 1 even when GitHub accepts the key.
    answer="$(ssh -T -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null git@github.com </dev/null 2>&1)" || true
    [[ "$answer" == *"successfully authenticated"* ]]
}

if want zsh || want fzf || want plugins || want nvm || want git; then ensure_cmd git; fi
ensure_cmd curl
github_https

# ── zsh + oh-my-zsh ──────────────────────────────────────────────────────────
if want "zsh"; then
    next "zsh + oh-my-zsh"

    if command -v zsh &>/dev/null; then
        skip "zsh $(zsh --version | head -1) already installed"
    else
        if is_linux; then
            install "installing zsh"
            pkg_install zsh
        fi
    fi

    ZSH_BIN="$(command -v zsh)"
    if [[ "$(basename "$(login_shell)")" == "zsh" ]]; then
        skip "zsh is already the default shell"
    elif sudo -n chsh -s "$ZSH_BIN" "$(id -un)" 2>/dev/null || { [[ -t 0 ]] && chsh -s "$ZSH_BIN"; }; then
        install "zsh is now the default shell, from the next login"
    else
        warn "the default shell could not be changed. To do it yourself, run: chsh -s $ZSH_BIN"
    fi

    if [[ -f "$OMZ/oh-my-zsh.sh" ]]; then
        if [[ "$UPDATE" == true ]]; then
            update "updating oh-my-zsh"
            git_update_shallow "$OMZ"
        else
            skip "oh-my-zsh already installed at ~/.oh-my-zsh"
        fi
    else
        install "cloning oh-my-zsh"
        # Not "git clone": the directory is there already when the plugins came first.
        git init -q "$OMZ"
        git -C "$OMZ" remote add origin https://github.com/ohmyzsh/ohmyzsh.git 2>/dev/null || true
        git -C "$OMZ" fetch -q --depth=1 origin master
        git -C "$OMZ" checkout -q -B master --track origin/master
    fi

    # Before fzf: its installer creates a ~/.zshrc of one line, which then passed for the user's own.
    if [[ ! -f "$HOME/.zshrc" ]] || ! grep -qvE '^[[:space:]]*(\[ -f ~/\.fzf\.zsh \] && source ~/\.fzf\.zsh)?$' "$HOME/.zshrc"; then
        install "copying zshrc.template -> ~/.zshrc"
        cat "$SCRIPT_DIR/zshrc.template" >"$HOME/.zshrc"
    elif cmp -s "$SCRIPT_DIR/zshrc.template" "$HOME/.zshrc"; then
        skip "~/.zshrc is up to date"
    elif is_ours "$HOME/.zshrc" "${ZSHRC_REFS[@]}"; then
        update "~/.zshrc was the template of an earlier release, now the current one"
        cat "$SCRIPT_DIR/zshrc.template" >"$HOME/.zshrc"
    else
        skip "~/.zshrc already exists (not overwriting)"
        echo ""
        echo "  To see what the template includes, run:"
        echo "    diff ~/.zshrc $(keep_template "$SCRIPT_DIR/zshrc.template")"
        echo ""
        echo "  Key lines to ensure are in your .zshrc:"
        echo "    plugins=(fzf git zsh-autosuggestions zsh-syntax-highlighting)"
        echo '    eval "$(starship init zsh)"'
        echo '    eval "$(direnv hook zsh)"'
        echo '    [ -f ~/.fzf.zsh ] && source ~/.fzf.zsh'
    fi
fi

# ── fzf ───────────────────────────────────────────────────────────────────────
if want "fzf"; then
    next "fzf"

    if [[ -d "$HOME/.fzf" ]]; then
        if [[ "$UPDATE" == true ]]; then
            update "updating fzf"
            git_update_shallow "$HOME/.fzf"
            "$HOME/.fzf/install" --all --no-bash --no-fish
        else
            skip "fzf already installed at ~/.fzf"
        fi
    else
        install "cloning fzf from git"
        git clone --depth 1 https://github.com/junegunn/fzf.git "$HOME/.fzf"
        "$HOME/.fzf/install" --all --no-bash --no-fish
    fi
fi

# ── starship ──────────────────────────────────────────────────────────────────
if want "starship"; then
    next "starship"

    if command -v starship &>/dev/null; then
        if [[ "$UPDATE" == true ]]; then
            update "updating starship"
            curl -fsSL https://starship.rs/install.sh | sh -s -- -y
        else
            skip "starship $(starship --version | head -1) already installed"
        fi
    else
        install "installing starship"
        curl -fsSL https://starship.rs/install.sh | sh -s -- -y
    fi

    mkdir -p "$HOME/.config"
    if [[ -f "$HOME/.config/starship.toml" ]]; then
        skip "~/.config/starship.toml already exists (not overwriting)"
    else
        install "copying starship.toml"
        cp "$SCRIPT_DIR/starship.toml" "$HOME/.config/starship.toml"
    fi
fi

# ── direnv ────────────────────────────────────────────────────────────────────
if want "direnv"; then
    next "direnv"

    if command -v direnv &>/dev/null; then
        skip "direnv $(direnv version) already installed"
    else
        install "installing direnv"
        pkg_install direnv
    fi
fi

# ── zsh plugins ───────────────────────────────────────────────────────────────
if want "plugins"; then
    next "zsh plugins"

    if [[ -d "$ZSH_CUSTOM/plugins/zsh-autosuggestions" ]]; then
        if [[ "$UPDATE" == true ]]; then
            update "updating zsh-autosuggestions"
            git_update_shallow "$ZSH_CUSTOM/plugins/zsh-autosuggestions"
        else
            skip "zsh-autosuggestions already installed"
        fi
    else
        install "cloning zsh-autosuggestions"
        git clone --depth=1 https://github.com/zsh-users/zsh-autosuggestions.git \
            "$ZSH_CUSTOM/plugins/zsh-autosuggestions"
    fi

    if [[ -d "$ZSH_CUSTOM/plugins/zsh-syntax-highlighting" ]]; then
        if [[ "$UPDATE" == true ]]; then
            update "updating zsh-syntax-highlighting"
            git_update_shallow "$ZSH_CUSTOM/plugins/zsh-syntax-highlighting"
        else
            skip "zsh-syntax-highlighting already installed"
        fi
    else
        install "cloning zsh-syntax-highlighting"
        git clone --depth=1 https://github.com/zsh-users/zsh-syntax-highlighting.git \
            "$ZSH_CUSTOM/plugins/zsh-syntax-highlighting"
    fi
fi

# ── nvm ───────────────────────────────────────────────────────────────────────
if want "nvm"; then
    next "nvm"

    if [[ -s "$HOME/.nvm/nvm.sh" && "$UPDATE" != true ]]; then
        skip "nvm already installed at ~/.nvm"
    else
        LATEST_NVM="$(github_latest nvm-sh/nvm)"
        install "installing nvm $LATEST_NVM"
        RC="$(rc_file)"
        # The template loads nvm already; another file gets the lines from nvm's installer.
        if [[ -n "$RC" ]] && grep -qs 'nvm\.sh' "$RC"; then RC=/dev/null; fi
        curl -fsSL "https://raw.githubusercontent.com/nvm-sh/nvm/${LATEST_NVM}/install.sh" | PROFILE="$RC" bash
    fi
fi

# ── fnm ──────────────────────────────────────────────────────────────────────
if want "fnm"; then
    next "fnm"

    if command -v fnm &>/dev/null && [[ "$UPDATE" != true ]]; then
        skip "fnm $(fnm --version 2>/dev/null) already installed"
    elif is_macos; then
        if command -v fnm &>/dev/null; then pkg_upgrade fnm; else pkg_install fnm; fi
    else
        install "installing the latest fnm"
        ensure_cmd unzip
        FNM_ARGS=(--skip-shell)
        [[ -n "$(rc_file)" ]] || FNM_ARGS=()
        curl -fsSL https://fnm.vercel.app/install | bash -s -- ${FNM_ARGS[@]+"${FNM_ARGS[@]}"}
    fi

    RC="$(rc_file)"
    FNM_BIN_DIR="$(dirname "$(command -v fnm)")"
    if is_macos; then
        if [[ -z "$RC" ]] || ! grep -qs 'fnm env' "$RC"; then
            echo ""
            echo "  Add to your shell rc file (~/.bashrc or ~/.zshrc):"
            echo '    eval "$(fnm env --use-on-cd --shell zsh)"  # or --shell bash'
        fi
    elif [[ -n "$RC" && "$FNM_BIN_DIR" == "$HOME"/* ]] && ! grep -qsE '(share/|\.)fnm' "$RC"; then
        install "adding fnm to $RC"
        cat >>"$RC" <<EOF

# fnm
FNM_PATH="$FNM_BIN_DIR"
if [ -d "\$FNM_PATH" ]; then
  export PATH="\$FNM_PATH:\$PATH"
  eval "\$(fnm env --use-on-cd --shell $(basename "$RC" | sed 's/^\.//;s/rc$//'))"
fi
EOF
    fi
fi

# ── byobu + tmux (Linux: byobu + configs; macOS: tmux only) ───────────────────
if want "byobu"; then
    next "byobu + tmux"

    if is_linux; then
        PKGS=()
        if command -v byobu &>/dev/null; then
            skip "byobu already installed"
        else
            PKGS+=(byobu)
        fi

        if command -v tmux &>/dev/null; then
            skip "tmux $(tmux -V) already installed"
        else
            PKGS+=(tmux)
        fi

        if [[ ${#PKGS[@]} -gt 0 ]]; then
            install "installing ${PKGS[*]}"
            pkg_install "${PKGS[@]}"
        fi

        if [[ -d "$BYOBU_DIR" ]]; then
            local_changed=0
            for cfg in "${BYOBU_CONFIGS[@]}"; do
                src="$SCRIPT_DIR/byobu/$cfg"
                dst="$BYOBU_DIR/$cfg"
                if [[ ! -f "$src" ]]; then
                    continue
                fi
                if [[ -f "$dst" ]] && diff -q "$src" "$dst" &>/dev/null; then
                    continue
                fi
                if [[ -f "$dst" ]]; then
                    install "updating $cfg"
                    keep_original "$dst" "$src"
                else
                    install "copying $cfg"
                fi
                cp "$src" "$dst"
                local_changed=$((local_changed + 1))
            done
            if [[ $local_changed -eq 0 ]]; then
                skip "byobu config already up to date"
            fi
        else
            install "creating ~/.byobu/ with configs"
            mkdir -p "$BYOBU_DIR"
            for cfg in "${BYOBU_CONFIGS[@]}"; do
                src="$SCRIPT_DIR/byobu/$cfg"
                [[ -f "$src" ]] && cp "$src" "$BYOBU_DIR/$cfg"
            done
        fi

        if [[ -f "$BYOBU_DIR/backend" ]] && grep -q "tmux" "$BYOBU_DIR/backend"; then
            skip "byobu backend already set to tmux"
        else
            install "setting byobu backend to tmux"
            echo "BYOBU_BACKEND=tmux" > "$BYOBU_DIR/backend"
        fi
    fi

    if is_macos; then
        if command -v tmux &>/dev/null; then
            skip "tmux $(tmux -V) already installed"
        else
            install "installing tmux via brew"
            pkg_install tmux
        fi
    fi
fi

# ── git config ────────────────────────────────────────────────────────────────
if want "git"; then
    next "git config"

    if [[ -f "$HOME/.gitconfig" ]]; then
        skip "~/.gitconfig already exists (not overwriting)"
        echo "  Review template: $(keep_template "$SCRIPT_DIR/gitconfig.template")"
        if [[ "$(git config --global --get 'url.git@github.com:.insteadOf' || true)" == "https://github.com/" ]] && ! github_ssh_works; then
            warn "your git config sends every GitHub address over SSH, and GitHub does not accept a key of yours."
            echo "    If clones fail, take the rule out: git config --global --remove-section 'url.git@github.com:'"
        fi
    else
        install "copying gitconfig.template -> ~/.gitconfig"
        cp "$SCRIPT_DIR/gitconfig.template" "$HOME/.gitconfig"
        if github_ssh_works; then
            git config --global 'url.git@github.com:.insteadOf' https://github.com/
            echo "  GitHub accepts your SSH key: GitHub addresses go over SSH"
        fi
    fi

    if [[ -n "${KICKSTART_USER_NAME:-}" ]]; then
        git config --global user.name "$KICKSTART_USER_NAME"
        echo "  git user.name = $KICKSTART_USER_NAME"
    fi
    if [[ -n "${KICKSTART_USER_EMAIL:-}" ]]; then
        git config --global user.email "$KICKSTART_USER_EMAIL"
        echo "  git user.email = $KICKSTART_USER_EMAIL"
    fi
    if [[ -z "${KICKSTART_USER_NAME:-}" && -z "${KICKSTART_USER_EMAIL:-}" ]]; then
        current_name=$(git config --global user.name 2>/dev/null || true)
        if [[ "$current_name" == "CHANGEME" || -z "$current_name" ]]; then
            echo ""
            echo "  IMPORTANT: set your git identity:"
            echo '    git config --global user.name "Your Name"'
            echo '    git config --global user.email "your@email.com"'
        fi
    fi

    if command -v git-lfs &>/dev/null; then
        skip "git-lfs already installed"
    else
        install "installing git-lfs"
        pkg_install git-lfs
        git lfs install
    fi
fi

echo ""
echo "=== Shell tools setup complete ==="
echo "  Installed: ${COMPONENTS[*]}"
echo ""
want "byobu" && echo "  byobu  -- launch terminal multiplexer"
want "fnm" && echo "  fnm   -- fnm install --lts && fnm use lts-latest"
echo "Start a new terminal or run: exec zsh"
