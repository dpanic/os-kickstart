#!/bin/bash
set -euo pipefail

# Install programs for developers: Visual Studio Code, Cursor, GitHub CLI, Claude Code
# Author: Dusan Panic <dpanic@gmail.com>
# Safe to re-run -- idempotent
#
# Usage:
#   ./install.sh             # install all
#   ./install.sh vscode gh   # install only Visual Studio Code and GitHub CLI

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$REPO_DIR/lib.sh"

ALL_COMPONENTS=(vscode cursor gh claude-code)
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

# describe COMPONENT: PACKAGES has the package first and then what apt has to take by name.
# KEY is the one that signs the repository. QUESTION is what the package asks about an apt source
# of its own. BREW, CASK and APP are for macOS.
describe() {
    QUESTION="" CASK=(--cask) APP=()
    case "$1" in
        vscode)
            # The library: on 24.04 apt otherwise takes a stand-in that Chrome cannot live with.
            NAME="Visual Studio Code" CMD=code PACKAGES=(code libasound2t64)
            KEY=BC528686B50D79E339D3721CEB3E94ADBE1229CF
            KEY_URL=https://packages.microsoft.com/keys/microsoft.asc
            REPO=https://packages.microsoft.com/repos/code
            KEYRING=/etc/apt/keyrings/vscode.gpg SOURCE=/etc/apt/sources.list.d/vscode.sources
            QUESTION=code/add-microsoft-repo
            BREW=visual-studio-code APP=("Visual Studio Code.app") ;;
        cursor)
            NAME="Cursor" CMD=cursor PACKAGES=(cursor libasound2t64)
            KEY=380FF4BCDC34A4BD92A3565342A1772E62E492D6
            KEY_URL=https://downloads.cursor.com/keys/anysphere.asc
            REPO=https://downloads.cursor.com/aptrepo
            KEYRING=/etc/apt/keyrings/cursor.gpg SOURCE=/etc/apt/sources.list.d/cursor.sources
            QUESTION=cursor/add-cursor-repo
            # The new name of the cask "cursor".
            BREW=grok-build-app APP=("Cursor.app" "Grok Build.app") ;;
        gh)
            NAME="GitHub CLI" CMD=gh PACKAGES=(gh)
            # Its older key, 2C61...6059, ran out in September 2026.
            KEY=7F38BBB59D064DBCB3D84D725612B36462313325
            KEY_URL=https://cli.github.com/packages/githubcli-archive-keyring.gpg
            REPO=https://cli.github.com/packages
            KEYRING=/etc/apt/keyrings/githubcli-archive-keyring.gpg SOURCE=/etc/apt/sources.list.d/github-cli.sources
            BREW=gh CASK=() ;;
        claude-code)
            NAME="Claude Code" CMD=claude PACKAGES=(claude-code)
            KEY=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE
            KEY_URL=https://downloads.claude.ai/keys/claude-code.asc
            REPO=https://downloads.claude.ai/claude-code/apt/stable
            KEYRING=/etc/apt/keyrings/claude-code.asc SOURCE=/etc/apt/sources.list.d/claude-code.sources
            BREW=claude-code ;;
    esac
    PACKAGE="${PACKAGES[0]}"
    if is_macos; then PACKAGE="$BREW"; fi
}

# present: from anywhere, also where a new terminal finds it but this script does not.
present() {
    local a
    command -v "$CMD" &>/dev/null && return 0
    [[ -x "$HOME/.local/bin/$CMD" || -x "/snap/bin/$CMD" ]] && return 0
    is_macos || return 1
    for a in ${APP[@]+"${APP[@]}"}; do
        [[ -d "/Applications/$a" || -d "$HOME/Applications/$a" ]] && return 0
    done
    return 1
}

# has_source: apt asks this repository already. A second entry with another key file is an error to apt.
has_source() {
    grep -rqsE --include='*.list' --include='*.sources' "^(deb |URIs:).*$REPO" /etc/apt/sources.list /etc/apt/sources.list.d
}

install_linux() {
    if has_source; then
        echo "  the apt repository is here already"
    else
        install "adding the apt repository of $NAME"
        signing_key "$KEY_URL" "$KEYRING" "$KEY"
        apt_source "$REPO" stable "$KEYRING" "$(machine_arch)" >"$WORK/$CMD.sources"
        put_file "$WORK/$CMD.sources" "$SOURCE" 644
    fi
    # Without this the package writes a source and a key too, and deletes them later, whoever made them.
    if [[ -n "$QUESTION" ]]; then
        record setting "$QUESTION" unanswered
        echo "$PACKAGE $QUESTION boolean false" | as_root debconf-set-selections
    fi
    install "installing $NAME"
    apt_install "${PACKAGES[@]}"
    echo "  installed: $NAME $(dpkg-query -W -f='${Version}' "$PACKAGE")"
}

# The answer goes after the package, see below.
undo_setting() { ANSWERED=true; }

TITLE="Setup"
[[ "$UNINSTALL" == true ]] && TITLE="Uninstall"
echo "=== Developer Programs $TITLE ==="
echo "  Components: ${COMPONENTS[*]}"
echo ""

if [[ "$UNINSTALL" == true ]]; then
    for c in "${ALL_COMPONENTS[@]}"; do
        want "$c" || continue
        describe "$c"
        echo "[REMOVE] $NAME..."
        open_record "dev-$c"
        if ! has_record; then
            skip "$NAME was not installed by kickstart, left as it is"
            continue
        fi
        ANSWERED=false
        undo_recorded
        # With the answer from above a later install by hand would get no apt source. The package
        # takes it along when it is purged; after a failed install there is no package to do so.
        if [[ "$ANSWERED" == true ]] && ! apt_installed "$PACKAGE"; then
            as_root dpkg --purge "$PACKAGE" || warn "the settings of the package $PACKAGE are left"
            echo PURGE | as_root debconf-communicate -fnoninteractive "$PACKAGE" >/dev/null || warn "the answer to $QUESTION is left"
        fi
    done

    echo ""
    echo "=== Developer programs uninstall complete ==="
    exit 0
fi

if is_linux; then need_arch "This item" amd64 arm64; fi

for c in "${ALL_COMPONENTS[@]}"; do
    want "$c" || continue
    describe "$c"
    next "$NAME"
    open_new_record "dev-$c"

    if ! present; then
        if is_linux; then
            install_linux
        else
            install "installing $NAME via Homebrew"
            if [[ ${#CASK[@]} -gt 0 ]]; then cask_install "$BREW"; else pkg_install "$BREW"; fi
        fi
    elif [[ "$UPDATE" != true ]]; then
        skip "$NAME already installed"
    elif from_packages "$PACKAGE" ${CASK[@]+"${CASK[@]}"}; then
        update "updating $NAME"
        pkg_upgrade "$PACKAGE" ${CASK[@]+"${CASK[@]}"}
    else
        skip "$NAME did not come from the package manager, update it where you got it"
    fi
    close_record
done

echo ""
echo "=== Developer programs setup complete ==="
echo "  Installed: ${COMPONENTS[*]}"
