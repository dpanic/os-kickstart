#!/bin/bash
set -euo pipefail

# Install Go programming language from go.dev tarball
# Author: Dusan Panic <dpanic@gmail.com>
# Safe to re-run -- idempotent

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_DIR/lib.sh"

parse_update_flag "$@"

GO_INSTALL_DIR="/usr/local/go"

open_record go

TITLE="Install"
[[ "$UNINSTALL" == true ]] && TITLE="Uninstall"
echo "=== Go Programming Language ($TITLE) ==="
echo ""

if [[ "$UNINSTALL" == true ]]; then
    if has_record; then
        drop_tree "$GO_INSTALL_DIR"
        undo_recorded
    elif [[ -d "$GO_INSTALL_DIR" ]]; then
        remove "removing $GO_INSTALL_DIR"
        sudo rm -rf "$GO_INSTALL_DIR"
    else
        skip "Go not installed at $GO_INSTALL_DIR"
    fi
    echo "  note: remove 'export PATH=\$PATH:/usr/local/go/bin' from your shell profile"
    echo ""
    echo "=== Go uninstall complete ==="
    exit 0
fi

# Go writes its telemetry into the home at every run; these runs are not the user's.
version_of() { XDG_CONFIG_HOME="$WORK" HOME="$WORK" "$1" version; }

install_go() {
    local label="$1" list file
    need_arch "Go" amd64 arm64
    ensure_cmd curl
    # The list names the newest release first, each file with its checksum.
    list="$(curl -fsSL 'https://go.dev/dl/?mode=json')" || list=""
    GO_VERSION="$(awk -F'"' '$2 == "version" && !v { v = $4 } END { print v }' <<<"$list")"
    if [[ -z "$GO_VERSION" ]]; then
        error "could not determine latest version of Go (see https://go.dev/dl/)"
        exit 1
    fi
    if is_macos; then file="$GO_VERSION.darwin"; else file="$GO_VERSION.linux"; fi
    file="$file-$(machine_arch).tar.gz"

    $label "downloading $GO_VERSION from go.dev"
    on_exit() { sudo rm -rf "$GO_INSTALL_DIR.kickstart"; }
    download "https://go.dev/dl/$file" "$WORK/$file" \
        "$(awk -F'"' -v f="$file" '$2 == "filename" { hit = ($4 == f) } hit && $2 == "sha256" { print $4 }' <<<"$list")"

    # The Go that is there stays until the new one has run.
    sudo rm -rf "$GO_INSTALL_DIR.kickstart"
    sudo mkdir -p "$GO_INSTALL_DIR.kickstart"
    sudo tar -C "$GO_INSTALL_DIR.kickstart" -xzf "$WORK/$file"
    if ! version_of "$GO_INSTALL_DIR.kickstart/go/bin/go" >/dev/null; then
        error "the downloaded Go does not run on this machine. Nothing was changed."
        exit 1
    fi
    # A Go that was there before is the user's, also after an update.
    [[ -d "$GO_INSTALL_DIR" ]] || record_tree "$GO_INSTALL_DIR"
    sudo rm -rf "$GO_INSTALL_DIR"
    sudo mv "$GO_INSTALL_DIR.kickstart/go" "$GO_INSTALL_DIR"
    echo "  installed: $(version_of "$GO_INSTALL_DIR/bin/go")"
}

echo "[1/2] go..."
if command -v go &>/dev/null || [[ -x "$GO_INSTALL_DIR/bin/go" ]]; then
    if [[ "$UPDATE" == true ]]; then
        install_go update
    else
        GO_BIN="$(command -v go || echo "$GO_INSTALL_DIR/bin/go")"
        skip "$(version_of "$GO_BIN" | awk '{print $3}') already installed ($GO_BIN)"
    fi
else
    install_go install
fi

echo "[2/2] PATH..."
GO_PATH_LINE='export PATH=$PATH:/usr/local/go/bin'
OTHER_GO="$(command -v go || true)"
if [[ -n "$OTHER_GO" && "$OTHER_GO" != "$GO_INSTALL_DIR/bin/go" && -x "$GO_INSTALL_DIR/bin/go" ]]; then
    warn "\"go\" on your PATH is still $OTHER_GO ($(version_of "$OTHER_GO" | awk '{print $3}')), which kickstart did not install."
    echo "    To use $GO_INSTALL_DIR, remove the other one or put this in your .zshrc or .profile:"
    echo '    export PATH=/usr/local/go/bin:$PATH'
elif [[ -n "$OTHER_GO" ]]; then
    skip "go is on PATH ($OTHER_GO)"
else
    echo "  Add to your .zshrc or .profile:"
    echo "    $GO_PATH_LINE"
fi

close_record
echo ""
echo "=== Go installation complete ==="
echo ""
echo "Run 'go version' to verify."
