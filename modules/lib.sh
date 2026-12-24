#!/bin/bash
# shellcheck disable=SC2034  # used by the scripts that source this file
# Shared helpers for all kickstart scripts
# Source from a module script: source "$REPO_DIR/lib.sh"

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
RED='\033[0;31m'
NC='\033[0m'

skip()    { echo -e "  ${GREEN}[SKIP]${NC} $1"; }
install() { echo -e "  ${YELLOW}[INSTALL]${NC} $1"; }
update()  { echo -e "  ${CYAN}[UPDATE]${NC} $1"; }
remove()  { echo -e "  ${RED}[REMOVE]${NC} $1"; }
warn()    { echo -e "  ${YELLOW}[WARNING]${NC} $1"; }
error()   { echo -e "  ${RED}[ERROR]${NC} $1" >&2; }

# Action flags: --update refreshes to latest, --uninstall removes
UPDATE=false
UNINSTALL=false
_CLEAN_ARGS=()
parse_update_flag() {
    UPDATE=false
    UNINSTALL=false
    _CLEAN_ARGS=()
    for a in "$@"; do
        if [[ "$a" == "--update" ]]; then
            UPDATE=true
        elif [[ "$a" == "--uninstall" ]]; then
            UNINSTALL=true
        else
            _CLEAN_ARGS+=("$a")
        fi
    done
}

detect_os() {
    case "$(uname -s)" in
        Darwin) echo "macos" ;;
        Linux)  echo "linux" ;;
        *)      echo "unknown" ;;
    esac
}

OS="$(detect_os)"

ensure_brew() {
    if command -v brew &>/dev/null; then
        return
    fi
    echo "Homebrew not found -- installing..."
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    eval "$(/opt/homebrew/bin/brew shellenv 2>/dev/null || /usr/local/bin/brew shellenv 2>/dev/null)"
}

pkg_install() {
    if [[ "$OS" == "macos" ]]; then
        ensure_brew
        brew install "$@"
    else
        sudo apt-get update -qq
        sudo apt-get install -y "$@"
    fi
}

cask_install() {
    if [[ "$OS" == "macos" ]]; then
        ensure_brew
        brew install --cask "$@"
    else
        echo "cask_install is macOS-only" >&2
        return 1
    fi
}

is_macos() { [[ "$OS" == "macos" ]]; }
is_linux() { [[ "$OS" == "linux" ]]; }

# Reliable update for shallow git clones (git pull often fails with divergent branches)
git_update_shallow() {
    local dir="$1"
    local branch
    branch=$(git -C "$dir" symbolic-ref --short HEAD 2>/dev/null) || branch="master"
    git -C "$dir" fetch origin --depth=1 -q
    git -C "$dir" reset --hard "origin/$branch"
}

# ── The user's files: kept before a change, put back on uninstall ─────────────
# Templates the user may want to compare with outlive the menu's temporary folder here.
KICKSTART_DATA="${XDG_DATA_HOME:-$HOME/.local/share}/kickstart"
# What a module changed for this user, so that uninstall can put back exactly that.
KICKSTART_STATE="${XDG_STATE_HOME:-$HOME/.local/state}/kickstart"

# as_owner FILE COMMAND...: sudo only where this user may not write.
as_owner() {
    local dir
    dir="$(dirname "$1")"
    shift
    if [[ -w "$dir" ]]; then "$@"; else sudo "$@"; fi
}

file_sha256() {
    { sha256sum "$1" 2>/dev/null || shasum -a 256 "$1" 2>/dev/null; } | cut -d' ' -f1
}

# is_ours FILE REF...: FILE is exactly what kickstart wrote. REF is a shipped file or a sha256.
is_ours() {
    local file="$1" ref sha
    shift
    [[ -f "$file" ]] || return 1
    sha="$(file_sha256 "$file")"
    for ref in "$@"; do
        [[ "$sha" == "$ref" ]] && return 0
        [[ -f "$ref" ]] && cmp -s "$file" "$ref" && return 0
    done
    return 1
}

dated_name() {
    local name
    name="$1.bak-$(date +%Y%m%d-%H%M%S)"
    while [[ -e "$name" ]]; do name="${name}x"; done
    echo "$name"
}

# move_aside PATH: for whatever may hold the user's own work; nothing is deleted.
move_aside() {
    local to
    [[ -e "$1" ]] || return 0
    to="$(dated_name "$1")"
    as_owner "$1" mv "$1" "$to"
    remove "$1 moved aside to $to"
}

# keep_original FILE REF...: call before overwriting FILE. The first original stays in
# FILE.bak-kickstart; kickstart's own file never replaces it, a later edit gets a dated copy.
keep_original() {
    local file="$1" bak="$1.bak-kickstart" to
    shift
    [[ -f "$file" ]] || return 0
    if is_ours "$file" "$@"; then return 0; fi
    if [[ ! -f "$bak" ]] || is_ours "$bak" "$@"; then
        as_owner "$file" cp -p "$file" "$bak"
        echo "  backup: $bak"
    elif ! cmp -s "$file" "$bak"; then
        to="$(dated_name "$file")"
        as_owner "$file" cp -p "$file" "$to"
        echo "  backup: $to"
    fi
}

# restore_original FILE REF...: put the original back; fails when there is none.
restore_original() {
    local file="$1" bak="$1.bak-kickstart"
    shift
    [[ -f "$bak" ]] || return 1
    if is_ours "$bak" "$@"; then
        as_owner "$file" rm -f "$bak"
        return 1
    fi
    if [[ -f "$file" ]] && ! is_ours "$file" "$@" && ! cmp -s "$file" "$bak"; then
        move_aside "$file"
    fi
    as_owner "$file" mv "$bak" "$file"
    remove "$file: your original is back"
}

# remove_ours FILE REF...: restore the original, or delete the file when it is only kickstart's.
remove_ours() {
    local file="$1"
    [[ -f "$file" || -f "$file.bak-kickstart" ]] || return 0
    if restore_original "$@"; then return 0; fi
    [[ -f "$file" ]] || return 0
    if is_ours "$@"; then
        as_owner "$file" rm -f "$file"
        remove "$file removed"
    else
        skip "$file is not the file kickstart wrote, left as it is"
    fi
}

# keep_template SOURCE [NAME]: prints a path that is still there after the menu has closed.
keep_template() {
    local to
    to="$KICKSTART_DATA/${2:-$(basename "$1")}"
    mkdir -p "$KICKSTART_DATA"
    cp "$1" "$to"
    echo "$to"
}

drop_template() {
    rm -f "$KICKSTART_DATA/$1"
    rmdir "$KICKSTART_DATA" 2>/dev/null || true
}

# ── Packages and downloads ────────────────────────────────────────────────────
# ensure_cmd COMMAND...: installs the package of the same name where the command is missing.
ensure_cmd() {
    local c missing=()
    for c in "$@"; do command -v "$c" &>/dev/null || missing+=("$c"); done
    [[ ${#missing[@]} -eq 0 ]] && return 0
    install "installing ${missing[*]}"
    pkg_install "${missing[@]}"
}

# pkg_upgrade NAME [--cask]: an error stays an error; the package manager says "newest" itself.
pkg_upgrade() {
    local name="$1"
    shift
    if is_macos; then
        brew upgrade "$@" "$name" || { error "brew could not update $name"; return 1; }
    else
        sudo apt-get update -qq || { error "apt could not refresh its package lists"; return 1; }
        sudo apt-get install --only-upgrade -y "$name" || { error "apt could not update $name"; return 1; }
    fi
}

# apt_remove PACKAGE...: removes the installed ones and says so when apt fails.
apt_remove() {
    local p installed=()
    for p in "$@"; do
        [[ "$(dpkg-query -W -f='${db:Status-Status}' "$p" 2>/dev/null)" == "installed" ]] && installed+=("$p")
    done
    [[ ${#installed[@]} -eq 0 ]] && return 0
    sudo apt-get remove -y "${installed[@]}" || { error "apt could not remove ${installed[*]}"; return 1; }
}

# brew_remove NAME [--cask]
brew_remove() {
    local name="$1"
    shift
    if brew list "$@" "$name" &>/dev/null; then
        brew uninstall "$@" "$name" || { error "brew could not remove $name"; return 1; }
    else
        skip "$name was not installed by Homebrew, left as it is"
    fi
}

# machine_arch: amd64, arm64, or what uname says.
machine_arch() {
    case "$(uname -m)" in
        x86_64 | amd64)  echo "amd64" ;;
        aarch64 | arm64) echo "arm64" ;;
        *)               uname -m ;;
    esac
}

# need_arch NAME ARCH...: stops before anything is changed on a machine the project has no build for.
need_arch() {
    local name="$1" arch a
    shift
    arch="$(machine_arch)"
    for a in "$@"; do [[ "$a" == "$arch" ]] && return 0; done
    if [[ "$arch" == arm* ]]; then
        error "$name has no ARM build. Nothing was changed."
    else
        error "$name has no build for $arch. Nothing was changed."
    fi
    exit 1
}

# github_latest OWNER/REPO: the tag of the latest release.
github_latest() {
    local tag
    tag="$(curl -fsSI --max-time 30 "https://github.com/$1/releases/latest" 2>/dev/null \
        | tr -d '\r' | sed -n 's|^[Ll]ocation: .*/tag/||p')" || tag=""
    if [[ -z "$tag" ]]; then
        error "could not determine latest version of $1 (see https://github.com/$1/releases)"
        return 1
    fi
    echo "$tag"
}

# check_sha256 FILE SUM: SUM comes from the project; an empty one is a failure too.
check_sha256() {
    if [[ -n "$2" && "$(file_sha256 "$1")" == "$2" ]]; then
        echo "  checksum ok"
        return 0
    fi
    error "the checksum of $(basename "$1") does not match what the project published. Not installed."
    return 1
}

# github_https: public repositories are cloned over https even where the user's git config sends
# GitHub addresses to SSH. git takes the longest match, so these win over "https://github.com/".
github_https() {
    local owner i=0
    for owner in ohmyzsh zsh-users junegunn nvm-sh LazyVim; do
        export "GIT_CONFIG_KEY_$i=url.https://github.com/$owner/.insteadOf"
        export "GIT_CONFIG_VALUE_$i=https://github.com/$owner/"
        i=$((i + 1))
    done
    export GIT_CONFIG_COUNT="$i"
}
