#!/bin/bash
# shellcheck disable=SC2088  # "~" in messages is meant for the reader
set -euo pipefail

# Install shell tooling: zsh, oh-my-zsh, fzf, starship, its font, direnv, plugins, nvm, fnm, byobu, git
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

ALL_COMPONENTS=(zsh fzf starship font direnv plugins nvm fnm byobu git)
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

OMZ="$HOME/.oh-my-zsh"
ZSH_CUSTOM="${ZSH_CUSTOM:-$OMZ/custom}"
# The two plugins are two items of the program with the same component.
PLUGINS=(zsh-autosuggestions zsh-syntax-highlighting)
case "${KICKSTART_ID:-}" in
    shell-autosuggestions) PLUGINS=(zsh-autosuggestions) ;;
    shell-syntax-hl) PLUGINS=(zsh-syntax-highlighting) ;;
esac
plugin_id() { if [[ "$1" == zsh-autosuggestions ]]; then echo shell-autosuggestions; else echo shell-syntax-hl; fi; }
FONT="JetBrainsMono Nerd Font"
FONT_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/fonts/JetBrainsMonoNerdFont"
BYOBU_DIR="$HOME/.byobu"
BYOBU_CONFIGS=(".tmux.conf" ".ctrl-a-workaround" "backend" "color.tmux" "datetime.tmux" "keybindings" "keybindings.tmux" "status")
# On PATH only through the rc file, so this script would not see an installed fnm.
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

# git_set KEY VALUE: in ~/.gitconfig, with the earlier value in the record when the file is the user's.
git_set() {
    local old
    old="$(git config --global --get "$1" || true)"
    [[ "$old" != "$2" ]] || return 0
    if ! recorded file "$HOME/.gitconfig"; then
        record setting "git $1" "$old"
        note_written "git $1" "$2"
    fi
    edit_ours "$HOME/.gitconfig" git config --global "$1" "$2"
}

set_login_shell() {
    sudo -n chsh -s "$1" "$(id -un)" 2>/dev/null || { [[ -t 0 ]] && chsh -s "$1"; }
}

# Lines of nvm, fnm and fzf are in these.
keep_edited_rc() { keep_edited "$HOME/.zshrc"; keep_edited "$HOME/.bashrc"; }

undo_setting() {
    local key="${1#git }"
    case "$1" in
        "git "*)
            # One the user has changed since is the user's.
            if is_noted "$1" "$(git config --global --get "$key" || true)"; then
                if [[ -n "$2" ]]; then
                    edit_ours "$HOME/.gitconfig" git config --global "$key" "$2"
                else
                    edit_ours "$HOME/.gitconfig" git config --global --unset "$key"
                fi
            fi
            forget_written "$1" ;;
        git-lfs-filter)
            # It would make every checkout of an LFS file fail.
            edit_ours "$HOME/.gitconfig" git lfs uninstall || warn "git-lfs could not take its filter out of ~/.gitconfig" ;;
        login-shell)
            [[ "$(basename "$(login_shell)")" == zsh ]] || return 0
            if ! set_login_shell "$2"; then
                error "zsh is still the login shell. Run: chsh -s $2  and then uninstall again"
                return 1
            fi
            echo "  login shell: $2" ;;
        *) error "unknown setting $1 in $RECORD"; return 1 ;;
    esac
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
        for p in "${PLUGINS[@]}"; do
            open_record "$(plugin_id "$p")"
            if has_record; then
                drop_tree "$ZSH_CUSTOM/plugins/$p"
                undo_recorded
            elif [[ -d "$ZSH_CUSTOM/plugins/$p" ]]; then
                remove "$p"
                rm -rf "$ZSH_CUSTOM/plugins/$p"
            else
                skip "$p not found"
            fi
            [[ -d "$ZSH_CUSTOM/plugins/$p" ]] || guard_zshrc "s/^(plugins=\\([^)]*?)[ \\t]*(?<![\\w-])$p(?![\\w-])/\$1/m"
        done
        # Left over where the plugins came without oh-my-zsh.
        rmdir "$ZSH_CUSTOM/plugins" "$ZSH_CUSTOM" "$OMZ" 2>/dev/null || true
    fi

    if want "nvm"; then
        echo "[REMOVE] nvm..."
        open_record shell-nvm
        if has_record; then
            drop_tree "$HOME/.nvm"
            keep_edited_rc
            undo_recorded
        elif [[ -d "$HOME/.nvm" ]]; then
            remove "removing ~/.nvm"
            rm -rf "$HOME/.nvm"
        else
            skip "nvm not installed"
        fi
    fi

    if want "fnm"; then
        echo "[REMOVE] fnm..."
        open_record shell-fnm
        if has_record; then
            drop_tree "$FNM_HOME"
            keep_edited_rc
            undo_recorded
        elif command -v fnm &>/dev/null; then
            remove "removing fnm"
            if is_macos; then brew_remove fnm; fi
            rm -rf "$FNM_HOME" "$HOME/.fnm"
        else
            skip "fnm not installed"
        fi
        hash -r
        command -v fnm &>/dev/null || rm -rf "${XDG_STATE_HOME:-$HOME/.local/state}/fnm_multishells"
        for rc in "$HOME/.zshrc" "$HOME/.bashrc"; do
            command -v fnm &>/dev/null || edit_rc "$rc" 's/\n?# fnm\nFNM_PATH=[^\n]*\nif \[ -d [^\n]*\n(?:[ \t]+[^\n]*\n)+fi\n//g'
        done
    fi

    if want "fzf"; then
        echo "[REMOVE] fzf..."
        open_record shell-fzf
        if has_record; then
            drop_tree "$HOME/.fzf"
            keep_edited_rc
            undo_recorded
            hash -r
        elif [[ -d "$HOME/.fzf" ]]; then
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
        open_record shell-starship
        if has_record; then
            undo_recorded
        else
            if command -v starship &>/dev/null; then
                remove "removing starship binary"
                sudo rm -f "$(command -v starship)"
            else
                skip "starship not installed"
            fi
            if [[ -f "$HOME/.config/starship.toml" ]]; then remove_ours "$HOME/.config/starship.toml" "$SCRIPT_DIR/starship.toml"; fi
        fi
        command -v starship &>/dev/null || guard_zshrc 's/^eval "\$\(starship init zsh\)"/command -v starship >\/dev\/null && $&/m'
    fi

    if want "font"; then
        echo "[REMOVE] $FONT..."
        open_record font-nerd
        if has_record; then
            drop_tree "$FONT_DIR"
            # While fc-cache is still there; programs keep a list of the fonts.
            if is_linux && command -v fc-cache &>/dev/null; then fc-cache || true; fi
            undo_recorded
        else
            skip "the font was not installed by kickstart, left as it is"
        fi
    fi

    if want "direnv"; then
        echo "[REMOVE] direnv..."
        open_record shell-direnv
        if has_record; then
            undo_recorded
        elif command -v direnv &>/dev/null; then
            remove "removing direnv"
            if is_macos; then brew_remove direnv; else apt_remove direnv; fi
        else
            skip "direnv not installed"
        fi
        command -v direnv &>/dev/null || guard_zshrc 's/^eval "\$\(direnv hook zsh\)"/command -v direnv >\/dev\/null && $&/m'
    fi

    if want "git"; then
        echo "[REMOVE] git-lfs..."
        open_record shell-git
        if has_record; then
            if recorded file "$HOME/.gitconfig"; then keep_edited "$HOME/.gitconfig"; fi
            undo_recorded
        elif command -v git-lfs &>/dev/null; then
            remove "removing git-lfs"
            # Its filter in ~/.gitconfig would make every checkout of an LFS file fail.
            git lfs uninstall || warn "git-lfs could not take its filter out of ~/.gitconfig"
            if is_macos; then brew_remove git-lfs; else apt_remove git-lfs; fi
        else
            skip "git-lfs not installed"
        fi
        drop_template gitconfig.template
        if [[ -f "$HOME/.gitconfig" ]]; then echo "  note: ~/.gitconfig stays, it holds your name and e-mail"; fi
    fi

    if want "byobu"; then
        echo "[REMOVE] byobu..."
        open_record shell-byobu
        BY_RECORD=false
        if has_record; then
            BY_RECORD=true
            # A folder of kickstart's with changes of the user's is kept in one piece.
            if recorded dir "$BYOBU_DIR"; then
                for cfg in "${BYOBU_CONFIGS[@]}"; do
                    if is_noted "$BYOBU_DIR/$cfg"; then rm -f "$BYOBU_DIR/$cfg"; fi
                done
                rmdir "$BYOBU_DIR" 2>/dev/null || move_aside "$BYOBU_DIR"
            fi
            undo_recorded
        elif command -v byobu &>/dev/null; then
            remove "removing byobu"
            if is_linux; then apt_remove byobu; fi
        else
            skip "byobu not installed"
        fi
        if [[ "$BY_RECORD" == false && -d "$BYOBU_DIR" ]]; then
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
        open_record shell-zsh
        BY_RECORD=false
        if has_record; then
            BY_RECORD=true
            # Before anything goes: a zsh that is still the login shell needs all of it.
            if recorded setting login-shell; then undo_setting login-shell "$(recorded_value login-shell)" || exit 1; fi
            if recorded dir "$OMZ" && omz_has_own_files; then
                echo "  ~/.oh-my-zsh holds files of your own"
                move_aside "$OMZ"
            fi
            drop_tree "$OMZ"
            keep_edited "$HOME/.zshrc"
            # An account whose login shell is gone cannot log in.
            if grep -qE '/zsh$' /etc/passwd; then KEEP+=(zsh); fi
            undo_recorded
        elif [[ ! -d "$OMZ" ]]; then
            skip "oh-my-zsh not installed"
        elif omz_has_own_files; then
            echo "  ~/.oh-my-zsh holds files of your own"
            move_aside "$OMZ"
        else
            remove "removing ~/.oh-my-zsh"
            rm -rf "$OMZ"
        fi
        [[ -d "$OMZ" ]] || guard_zshrc 's/^source ("?)\$ZSH\/oh-my-zsh\.sh\1/[ -f "\$ZSH\/oh-my-zsh.sh" ] && $&/m'
        drop_template zshrc.template
        if [[ "$BY_RECORD" == false ]]; then echo "  note: zsh package and default shell left intact"; fi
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

github_https

# ── zsh + oh-my-zsh ──────────────────────────────────────────────────────────
if want "zsh"; then
    next "zsh + oh-my-zsh"
    open_record shell-zsh
    ensure_cmd git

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
    else
        record setting login-shell "$(login_shell)"
        if set_login_shell "$ZSH_BIN"; then
            install "zsh is now the default shell, from the next login"
        else
            warn "the default shell could not be changed. To do it yourself, run: chsh -s $ZSH_BIN"
        fi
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
        record_tree "$OMZ"
        git init -q "$OMZ"
        git -C "$OMZ" remote add origin https://github.com/ohmyzsh/ohmyzsh.git 2>/dev/null || true
        git -C "$OMZ" fetch -q --depth=1 origin master
        git -C "$OMZ" checkout -q -B master --track origin/master
    fi

    # fzf and zoxide create a ~/.zshrc of one line when they come first; that is not the user's own.
    if [[ ! -f "$HOME/.zshrc" || -z "$(grep -vxF -e "$FZF_LINE" -e "$ZOXIDE_LINE" "$HOME/.zshrc" | tr -d '[:space:]')" ]]; then
        install "copying zshrc.template -> ~/.zshrc"
        put_file "$SCRIPT_DIR/zshrc.template" "$HOME/.zshrc" 644
    elif cmp -s "$SCRIPT_DIR/zshrc.template" "$HOME/.zshrc"; then
        skip "~/.zshrc is up to date"
    elif is_ours "$HOME/.zshrc" "${ZSHRC_REFS[@]}"; then
        update "~/.zshrc was the template of an earlier release, now the current one"
        put_file "$SCRIPT_DIR/zshrc.template" "$HOME/.zshrc" 644 "${ZSHRC_REFS[@]}"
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
        echo "    $FZF_LINE"
        echo "    $ZOXIDE_LINE"
    fi
    close_record
fi

# ── fzf ───────────────────────────────────────────────────────────────────────
if want "fzf"; then
    next "fzf"
    open_record shell-fzf
    ensure_cmd git curl
    # The clone and the program are of the same release. fzf's installer downloads the program
    # without a check, so it is put there first; the installer then only writes ~/.fzf.zsh.
    setup_fzf() {
        local tag file system=linux
        tag="$(github_latest junegunn/fzf)"
        if is_macos; then system=darwin; fi
        file="fzf-${tag#v}-${system}_$(machine_arch).tar.gz"
        github_download junegunn/fzf "$tag" "$file" "fzf_${tag#v}_checksums.txt"
        record_file "$HOME/.fzf.zsh"
        checkout_tag junegunn/fzf "$tag" "$HOME/.fzf"
        tar -xzf "$WORK/$file" -C "$HOME/.fzf/bin" fzf
        "$HOME/.fzf/install" --key-bindings --completion --no-update-rc --no-bash --no-fish
        note_written "$HOME/.fzf.zsh"
        grep -qs 'fzf\.zsh' "$HOME/.zshrc" || rc_line "$HOME/.zshrc" "$FZF_LINE"
    }

    # A run that was cut short leaves a folder without the program, or without ~/.fzf.zsh.
    # fzf writes that file only when zsh is there; the line in ~/.zshrc comes last on every machine.
    fzf_complete() {
        [[ -x "$HOME/.fzf/bin/fzf" ]] || return 1
        [[ -f "$HOME/.fzf.zsh" ]] || ! recorded dir "$HOME/.fzf" || grep -qs 'fzf\.zsh' "$HOME/.zshrc"
    }

    if [[ "$UPDATE" == true && -d "$HOME/.fzf" ]]; then
        update "updating fzf"
        setup_fzf
    elif fzf_complete; then
        skip "fzf already installed at ~/.fzf"
    else
        install "cloning fzf from git"
        [[ -d "$HOME/.fzf" ]] || record_tree "$HOME/.fzf"
        setup_fzf
    fi
    close_record
fi

# ── starship ──────────────────────────────────────────────────────────────────
if want "starship"; then
    next "starship"
    open_record shell-starship
    # Kickstart used to run the project's own installer, which puts the same file there.
    install_starship() {
        local file tag
        case "$(uname -s)-$(machine_arch)" in
            Linux-amd64)  file=starship-x86_64-unknown-linux-musl.tar.gz ;;
            Linux-arm64)  file=starship-aarch64-unknown-linux-musl.tar.gz ;;
            Darwin-amd64) file=starship-x86_64-apple-darwin.tar.gz ;;
            Darwin-arm64) file=starship-aarch64-apple-darwin.tar.gz ;;
            *) need_arch starship amd64 arm64 ;;
        esac
        ensure_cmd curl
        tag="$(github_latest starship/starship)"
        github_download starship/starship "$tag" "$file" "$file.sha256"
        tar -xzf "$WORK/$file" -C "$WORK" starship
        put_bin "$WORK/starship" /usr/local/bin/starship
    }

    if command -v starship &>/dev/null; then
        if [[ "$UPDATE" == true ]]; then
            update "updating starship"
            install_starship
        else
            skip "starship $(starship --version | head -1) already installed"
        fi
    else
        install "installing starship"
        install_starship
    fi

    if [[ -f "$HOME/.config/starship.toml" ]]; then
        skip "~/.config/starship.toml already exists (not overwriting)"
    else
        install "copying starship.toml"
        put_file "$SCRIPT_DIR/starship.toml" "$HOME/.config/starship.toml" 644
    fi
    close_record
fi

# ── the font with the icons of the starship prompt ────────────────────────────
if want "font"; then
    next "$FONT"
    open_new_record font-nerd

    font_found() {
        if is_macos; then
            compgen -G "$HOME/Library/Fonts/JetBrainsMonoNerdFont*" >/dev/null || compgen -G "/Library/Fonts/JetBrainsMonoNerdFont*" >/dev/null
        else
            # A folder of that name counts too: without fontconfig nothing else tells, and it may be the user's.
            [[ -d "$FONT_DIR" || -n "$(fc-list ":family=$FONT" 2>/dev/null)" ]]
        fi
    }
    # font_needs COMMAND PACKAGE: ensure_cmd for a command whose package has another name.
    font_needs() {
        if ! command -v "$1" &>/dev/null; then
            install "installing $2"
            pkg_install "$2"
        elif other_record apt "$2" >/dev/null; then
            record package apt "$2"
        fi
    }
    install_font() {
        local tag
        ensure_cmd curl
        font_needs xz xz-utils
        font_needs fc-cache fontconfig
        tag="$(github_latest ryanoasis/nerd-fonts)"
        github_download ryanoasis/nerd-fonts "$tag" JetBrainsMono.tar.xz SHA-256.txt
        mkdir "$WORK/font"
        # One family of the six in there, all of them would be 240 MB.
        tar -xJf "$WORK/JetBrainsMono.tar.xz" -C "$WORK/font" --wildcards 'JetBrainsMonoNerdFont-*.ttf' OFL.txt
        record_tree "$FONT_DIR"
        rm -rf "$FONT_DIR"
        cp -r "$WORK/font" "$FONT_DIR"
        fc-cache "$FONT_DIR"
        echo "  installed: $FONT $tag"
    }

    if recorded dir "$FONT_DIR" && [[ -d "$FONT_DIR" && "$UPDATE" == true ]]; then
        update "updating the font"
        install_font
    elif is_macos && [[ "$UPDATE" == true ]] && command -v brew &>/dev/null && from_packages font-jetbrains-mono-nerd-font --cask; then
        update "updating the font via brew"
        pkg_upgrade font-jetbrains-mono-nerd-font --cask
    elif font_found; then
        skip "$FONT already installed"
    else
        install "installing $FONT"
        if is_macos; then cask_install font-jetbrains-mono-nerd-font; else install_font; fi
        echo "  Still squares instead of icons? Choose \"$FONT\" in the settings of your terminal."
    fi
    close_record
fi

# ── direnv ────────────────────────────────────────────────────────────────────
if want "direnv"; then
    next "direnv"
    open_record shell-direnv

    if command -v direnv &>/dev/null; then
        skip "direnv $(direnv version) already installed"
    else
        install "installing direnv"
        pkg_install direnv
    fi
    close_record
fi

# ── zsh plugins ───────────────────────────────────────────────────────────────
if want "plugins"; then
    next "zsh plugins"

    for p in "${PLUGINS[@]}"; do
        open_record "$(plugin_id "$p")"
        ensure_cmd git
        if [[ ! -d "$ZSH_CUSTOM/plugins/$p" ]]; then
            install "cloning $p"
            record_tree "$ZSH_CUSTOM/plugins/$p"
            git clone --depth=1 "https://github.com/zsh-users/$p.git" "$ZSH_CUSTOM/plugins/$p"
        elif [[ "$UPDATE" == true ]]; then
            update "updating $p"
            git_update_shallow "$ZSH_CUSTOM/plugins/$p"
        else
            skip "$p already installed"
        fi
        close_record
    done
fi

# ── nvm ───────────────────────────────────────────────────────────────────────
if want "nvm"; then
    next "nvm"
    open_record shell-nvm

    if [[ -s "$HOME/.nvm/nvm.sh" && "$UPDATE" != true ]]; then
        skip "nvm already installed at ~/.nvm"
    else
        ensure_cmd git curl
        LATEST_NVM="$(github_latest nvm-sh/nvm)"
        install "installing nvm $LATEST_NVM"
        if [[ ! -d "$HOME/.nvm" ]]; then record_tree "$HOME/.nvm"; fi
        # What nvm's installer does, without a script from the net that edits files on its own.
        checkout_tag nvm-sh/nvm "$LATEST_NVM" "$HOME/.nvm"
        # The template loads nvm already.
        if [[ -n "$(rc_file)" ]] && ! grep -qs 'nvm\.sh' "$(rc_file)"; then
            rc_line "$(rc_file)" 'export NVM_DIR="$HOME/.nvm"; if [ -s "$NVM_DIR/nvm.sh" ]; then . "$NVM_DIR/nvm.sh"; . "$NVM_DIR/bash_completion"; fi'
        fi
    fi
    close_record
fi

# ── fnm ──────────────────────────────────────────────────────────────────────
if want "fnm"; then
    next "fnm"
    open_record shell-fnm

    if command -v fnm &>/dev/null && [[ "$UPDATE" != true ]]; then
        skip "fnm $(fnm --version 2>/dev/null) already installed"
    elif is_macos; then
        if command -v fnm &>/dev/null; then pkg_upgrade fnm; else pkg_install fnm; fi
    else
        need_arch fnm amd64 arm64
        ensure_cmd curl unzip
        install "installing the latest fnm"
        FNM_ZIP=fnm-linux.zip
        if [[ "$(machine_arch)" == arm64 ]]; then FNM_ZIP=fnm-arm64.zip; fi
        FNM_TAG="$(github_latest Schniz/fnm)"
        github_download Schniz/fnm "$FNM_TAG" "$FNM_ZIP"
        unzip -q "$WORK/$FNM_ZIP" -d "$WORK"
        # Earlier releases left it in ~/.fnm where that folder was there.
        if [[ -d "$HOME/.fnm" ]]; then FNM_HOME="$HOME/.fnm"; fi
        put_bin "$WORK/fnm" "$FNM_HOME/fnm"
        hash -r
    fi

    RC="$(rc_file)"
    FNM_BIN_DIR="$(dirname "$(command -v fnm)")"
    FNM_SHELL="$(basename "${RC:-.zshrc}" | sed 's/^\.//;s/rc$//')"
    if is_macos || [[ -z "$RC" ]]; then
        if [[ -z "$RC" ]] || ! grep -qs 'fnm env' "$RC"; then
            echo ""
            echo "  Add to your shell rc file (~/.bashrc or ~/.zshrc):"
            echo '    eval "$(fnm env --use-on-cd --shell zsh)"  # or --shell bash'
        fi
    elif [[ "$FNM_BIN_DIR" == "$HOME"/* ]] && ! grep -qsE '(share/|\.)fnm' "$RC"; then
        install "adding fnm to $RC"
        rc_line "$RC" "if [ -x \"$FNM_BIN_DIR/fnm\" ]; then export PATH=\"$FNM_BIN_DIR:\$PATH\"; eval \"\$(fnm env --use-on-cd --shell $FNM_SHELL)\"; fi"
    fi
    close_record
fi

# ── byobu + tmux (Linux: byobu + configs; macOS: tmux only) ───────────────────
if want "byobu"; then
    next "byobu + tmux"
    open_record shell-byobu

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

        local_changed=0
        for cfg in "${BYOBU_CONFIGS[@]}"; do
            src="$SCRIPT_DIR/byobu/$cfg"
            dst="$BYOBU_DIR/$cfg"
            if cmp -s "$src" "$dst"; then continue; fi
            install "copying $cfg"
            put_file "$src" "$dst" 644
            local_changed=$((local_changed + 1))
        done
        if [[ $local_changed -eq 0 ]]; then skip "byobu config already up to date"; fi
    fi

    if is_macos; then
        if command -v tmux &>/dev/null; then
            skip "tmux $(tmux -V) already installed"
        else
            install "installing tmux via brew"
            pkg_install tmux
        fi
    fi
    close_record
fi

# ── git config ────────────────────────────────────────────────────────────────
if want "git"; then
    next "git config"
    open_record shell-git
    ensure_cmd git

    if [[ -f "$HOME/.gitconfig" ]]; then
        skip "~/.gitconfig already exists (not overwriting)"
        echo "  Review template: $(keep_template "$SCRIPT_DIR/gitconfig.template")"
        if [[ "$(git config --global --get 'url.git@github.com:.insteadOf' || true)" == "https://github.com/" ]] && ! github_ssh_works; then
            warn "your git config sends every GitHub address over SSH, and GitHub does not accept a key of yours."
            echo "    If clones fail, take the rule out: git config --global --remove-section 'url.git@github.com:'"
        fi
    else
        install "copying gitconfig.template -> ~/.gitconfig"
        put_file "$SCRIPT_DIR/gitconfig.template" "$HOME/.gitconfig" 644
        if github_ssh_works; then
            edit_ours "$HOME/.gitconfig" git config --global 'url.git@github.com:.insteadOf' https://github.com/
            echo "  GitHub accepts your SSH key: GitHub addresses go over SSH"
        fi
    fi

    if [[ -n "${KICKSTART_USER_NAME:-}" ]]; then
        git_set user.name "$KICKSTART_USER_NAME"
        echo "  git user.name = $KICKSTART_USER_NAME"
    fi
    if [[ -n "${KICKSTART_USER_EMAIL:-}" ]]; then
        git_set user.email "$KICKSTART_USER_EMAIL"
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
        record setting git-lfs-filter off
        edit_ours "$HOME/.gitconfig" git lfs install
    fi
    close_record
fi

echo ""
echo "=== Shell tools setup complete ==="
echo "  Installed: ${COMPONENTS[*]}"
echo ""
want "byobu" && echo "  byobu  -- launch terminal multiplexer"
want "fnm" && echo "  fnm   -- fnm install --lts && fnm use lts-latest"
echo "Start a new terminal or run: exec zsh"
