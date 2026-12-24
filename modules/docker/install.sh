#!/bin/bash
set -euo pipefail

# Install Docker: Linux (Engine + Compose from official repo) or macOS (Docker Desktop via Homebrew)
# Author: Dusan Panic <dpanic@gmail.com>
# Linux: daemon.json (logging, concurrency), docker group
# Safe to re-run -- idempotent

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_DIR/lib.sh"

parse_update_flag "$@"

TITLE="Setup"
[[ "$UNINSTALL" == true ]] && TITLE="Uninstall"
echo "=== Docker $TITLE ==="
echo ""

if [[ "$UNINSTALL" == true ]]; then
    if is_macos; then
        remove "removing Docker Desktop"
        brew_remove docker --cask
    elif is_linux; then
        remove "removing Docker packages"
        apt_remove docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
        CFG_BEFORE="$(file_sha256 /etc/docker/daemon.json)"
        remove_ours /etc/docker/daemon.json "$SCRIPT_DIR/daemon.json"
        sudo rm -f /etc/apt/sources.list.d/docker.list /etc/apt/keyrings/docker.asc
        drop_template docker-daemon.json
        if command -v docker &>/dev/null; then
            skip "Docker of another origin (such as Ubuntu's docker.io) was not installed by kickstart, left as it is"
            if [[ "$(file_sha256 /etc/docker/daemon.json)" != "$CFG_BEFORE" ]]; then
                sudo systemctl restart docker || warn "docker did not restart; see: journalctl -u docker"
            fi
        fi
        echo "  note: docker data in /var/lib/docker left intact (remove manually if needed)"
    fi
    echo ""
    echo "=== Docker uninstall complete ==="
    exit 0
fi

if is_macos; then
    echo "[1/2] Docker Desktop..."
    if command -v docker &>/dev/null; then
        skip "docker already installed ($(docker --version))"
    elif [[ -d /Applications/Docker.app ]]; then
        skip "Docker Desktop already present at /Applications/Docker.app"
    else
        install "installing Docker Desktop (Homebrew cask)"
        cask_install docker
    fi

    echo "[2/2] verify docker..."
    docker --version

elif is_linux; then
    # [1/4] Docker Engine
    echo "[1/4] docker engine..."
    if command -v docker &>/dev/null; then
        skip "docker $(docker --version | head -1) already installed"
    else
        install "installing Docker from official repo"

        pkg_install ca-certificates curl

        sudo install -m 0755 -d /etc/apt/keyrings
        sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
            -o /etc/apt/keyrings/docker.asc
        sudo chmod a+r /etc/apt/keyrings/docker.asc

        echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
https://download.docker.com/linux/ubuntu \
$(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
            | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null

        pkg_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

        echo "  installed: $(docker --version)"
    fi

    # [2/4] Docker Compose (plugin)
    echo "[2/4] docker compose..."
    if docker compose version &>/dev/null; then
        skip "docker compose $(docker compose version --short 2>/dev/null || echo '?') already installed"
    else
        install "installing docker compose"
        # Ubuntu's own docker.io has its compose in Ubuntu's archive, not in Docker's.
        if apt-cache show docker-compose-plugin &>/dev/null; then
            pkg_install docker-compose-plugin
        else
            pkg_install docker-compose-v2
        fi
    fi

    # [3/4] Add current user to docker group
    echo "[3/4] docker group..."
    # Check the authoritative NSS group database (id -nG), not `groups`, which
    # reads the login session's cached credentials and lags a fresh usermod
    # until re-login. Split to one group per line and match exactly (grep -qx)
    # so names like `docker-admin` don't false-match (-w would: `-` is a word
    # boundary, so `grep -qw docker` still matches `docker-admin`).
    if id -nG "$(whoami)" | tr ' ' '\n' | grep -qx docker; then
        skip "user $(whoami) already in docker group"
    else
        install "adding $(whoami) to docker group"
        sudo usermod -aG docker "$(whoami)"
        echo "  NOTE: run 'newgrp docker' (or log out and back in) for the group change to take effect"
    fi

    # [4/4] Daemon config
    echo "[4/4] daemon.json..."
    DAEMON_CFG="/etc/docker/daemon.json"
    if [[ -f "$DAEMON_CFG" ]]; then
        skip "$DAEMON_CFG already exists (not overwriting)"
        echo "  Review template: $(keep_template "$SCRIPT_DIR/daemon.json" docker-daemon.json)"
    else
        install "deploying optimized daemon.json"
        sudo mkdir -p /etc/docker
        sudo cp "$SCRIPT_DIR/daemon.json" "$DAEMON_CFG"
        sudo systemctl restart docker || warn "docker did not restart, the new settings are not in use; see: journalctl -u docker"
    fi

else
    echo "Unsupported OS: $OS (Docker setup supports Linux and macOS only)" >&2
    exit 1
fi

echo ""
echo "=== Docker setup complete ==="
echo ""
if is_macos; then
    echo "Installed: Docker Desktop"
else
    echo "Installed: Docker Engine, Docker Compose, BuildX"
fi
echo ""
echo "Test with: docker run hello-world"
