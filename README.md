<p align="center">
  <img src="https://img.shields.io/badge/Ubuntu-24.04-E95420?style=flat-square&logo=ubuntu&logoColor=white" alt="Ubuntu 24.04" />
  <img src="https://img.shields.io/badge/Ubuntu-26.04-E95420?style=flat-square&logo=ubuntu&logoColor=white" alt="Ubuntu 26.04" />
  <img src="https://img.shields.io/badge/macOS-Supported-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS" />
  <img src="https://img.shields.io/badge/Go-Binary-00ADD8?style=flat-square&logo=go&logoColor=white" alt="Go" />
  <img src="https://img.shields.io/badge/TUI-Bubble_Tea-FF69B4?style=flat-square" alt="Bubble Tea TUI" />
</p>

# OS Kickstart

> **One binary to bootstrap a full dev environment on Ubuntu or macOS.**

by **Dusan Panic** \<dpanic@gmail.com\>

<p align="center">
  <img src="demo.gif" alt="OS Kickstart TUI demo" width="720" />
</p>

---

## Quick Start

**Download the latest release** (Linux, amd64 or arm64):

```bash
file="kickstart_linux_$(dpkg --print-architecture).tar.gz"
url=https://github.com/dpanic/os-kickstart/releases/latest/download
curl -fsSL -O "$url/$file" -O "$url/checksums.txt"
sha256sum -c --ignore-missing checksums.txt && tar xzf "$file" kickstart
./kickstart
```

On macOS the file is `kickstart_darwin_arm64.tar.gz` (Apple silicon) or `kickstart_darwin_amd64.tar.gz` (Intel), and `shasum -a 256` takes the place of `sha256sum`.

**Or build from source:**

```bash
git clone https://github.com/dpanic/os-kickstart.git
cd os-kickstart
make build
./kickstart
```

**Or install via Go:**

```bash
go install github.com/dpanic/os-kickstart@latest
```

---

## Features

- **Single binary** — all shell scripts and configs embedded via `go:embed`, zero dependencies
- **Interactive TUI** — multi-select menu with categories, search filter, scroll viewport
- **Install / Update / Uninstall** — fresh install, refresh to latest, or clean removal
- **Idempotent** — safe to re-run, skips what's already installed
- **Cross-platform** — Ubuntu 24.04 & 26.04 + macOS (Linux-only items auto-hidden on Mac)
- **Async update checks** — checks GitHub releases and go.dev for new versions in background
- **Installed detection** — shows `[installed X.Y.Z]` for tools already on the system

---

## What's Included

### Optimizations *(Linux only)*

| Module | Description |
|--------|-------------|
| GNOME Optimize | Disable animations, sounds, hot corners; flat mouse accel; faster key repeat; desktop never swapped and first in line for the CPU |
| Nautilus Optimize | Restrict Tracker indexing, limit thumbnails, clear cache |
| AppArmor Setup | Learning mode for the profiles that enforce + Slack reminder after 30 days |
| AppArmor Monitor | Slack alerts for blocked actions, changed profiles and a stopped AppArmor service |
| USB Monitor | Slack alert when an unknown USB device is plugged in, hourly digest |
| Kernel sysctl | Network, memory, conntrack tuning |
| Kernel disable IPv6 | Turns IPv6 off for the whole machine; the sysctl item leaves it on |
| Kernel limits | File descriptor & process limits |
| Kernel I/O scheduler | `none` for SSD/NVMe |
| Kernel autotune | RAM-based dynamic kernel params at boot |
| Kernel CPU governor | Performance pin, pre-boost freq cap, user RTTIME (see below) |
| SSH hardening | OpenSSH login by key only, in `/etc/ssh/sshd_config.d/00-kickstart.conf`; refuses when no account has a usable key |

### Installations

#### Shell

| Component | Description |
|-----------|-------------|
| zsh + oh-my-zsh | Modern shell with plugin framework |
| fzf | Fuzzy finder |
| starship | Cross-shell prompt with custom config |
| direnv | Per-directory environment variables |
| zsh plugins | autosuggestions + syntax-highlighting |
| nvm | Node.js version manager |
| fnm | Node.js version manager, alternative to nvm |
| byobu + tmux | Terminal multiplexer with mouse support *(Linux)* |
| git config | LFS, SSH-over-HTTPS, gitconfig template |

#### Terminal

| Tool | Description |
|------|-------------|
| ncdu | Interactive disk usage analyzer |
| Yazi | Blazing-fast terminal file manager |

#### Dev Tools

| Tool | Description |
|------|-------------|
| Docker | Engine + Compose + BuildX + daemon config |
| Go | Latest from go.dev |
| Neovim + LazyVim | IDE-grade editor with ripgrep, fd, lazygit |

#### Browsers & Apps *(Linux only)*

| App | Description |
|-----|-------------|
| Google Chrome | APT repo (amd64) |
| Brave | APT repo |
| Signal Desktop | APT repo (amd64) |
| PeaZip | Archive manager (200+ formats, amd64) |

---

## Kernel CPU governor *(Linux, opt-in)*

Pins the CPU for desktop input latency. Skipped on laptop/tablet chassis (types 8, 9, 10, 14, 30–32); override with `KICKSTART_CPU_GOVERNOR=force`.

| Knob | What kickstart does |
|------|---------------------|
| Governor | `performance` on every cpufreq policy |
| Max freq | **Pre-boost only** — ACPI `nominal_freq` (AMD) or `base_frequency` (Intel). Turbo stays unreachable even though global `boost` stays `1` (so power-profiles-daemon can still write per-policy `boost`; `boost=0` makes those writes `EINVAL`) |
| Min freq | `amd_pstate_lowest_nonlinear_freq` when present, otherwise `cpuinfo_min_freq` |
| PPD | `powerprofilesctl set performance` |
| Watcher | `kickstart-cpu-governor.path` re-runs the pin when `/var/lib/power-profiles-daemon/state.ini` changes (sysfs has no inotify) |
| RTTIME | `/etc/systemd/user.conf.d/10-kickstart-rttime.conf` — `DefaultLimitRTTIME=200000`. rtkit refuses a realtime request from a client whose `RLIMIT_RTTIME` is infinity, and systemd's default *is* infinity, so this is what lets pipewire get RT at all. It also turns a runaway RT thread into `SIGXCPU`/`SIGKILL` instead of a pinned core. **Needs a reboot when `loginctl show-user $UID -p Linger` is `yes`, otherwise a new login.** |

No `DefaultLimitRTPRIO`. It is not needed — rtkit holds `CAP_SYS_NICE` and grants `SCHED_RR` regardless of the client's `RLIMIT_RTPRIO` — and it cannot work from `user.conf.d` anyway: the user manager inherits a hard limit of `0` from `user@.service` and cannot raise its own hard limit, so systemd clamps it. `systemctl --user show -p DefaultLimitRTPRIO` reports `95` while `/proc/<pid>/limits` still reads `0`. Setting it for real (from `/etc/systemd/system/user@.service.d/`) would grant every process in the session `SCHED_FIFO` up to 95 — above every threaded IRQ handler at FIFO 50 — for no benefit.

A handmade `/etc/systemd/system/cpu-freq-cap.service`, if present, is disabled (not deleted). Uninstall stops the units, puts back the governor, frequency range, boost and PPD profile recorded before the first pin, removes the RTTIME drop-in, and prints how to re-enable your `cpu-freq-cap.service`.

---

## TUI Controls

| Key | Action |
|-----|--------|
| `Up/Down` | Navigate |
| `Space` | Toggle selection |
| `Ctrl+A` | Select / deselect all |
| `/` | Filter / search |
| `Enter` | Confirm |
| `Esc` | Clear filter / go back |
| `q` | Quit |

---

## Modes

After selecting items, choose a mode:

| Mode | Description |
|------|-------------|
| **Install** | Fresh install, skips already-installed items |
| **Update** | Refresh to latest versions |
| **Uninstall** | Remove installed tools, revert optimizations, keep your own files |

Status badges in the menu:

- `[installed X.Y.Z]` — installed with version
- **`[update X.Y.Z -> A.B.C]`** — newer version available (bold white)
- `[installed]` — installed, version unknown

---

## Requirements

| | Requirement |
|-|-------------|
| Linux | Ubuntu 24.04 (GNOME 46) or 26.04 LTS "Resolute Raccoon" (GNOME 50) |
| macOS | macOS with Homebrew |
| Network | Internet connection for downloads |

CI runs module scripts in Ubuntu 24.04 and 26.04 containers (`tests/container`). macOS, a desktop session and a booted kernel are not part of it.

---

## Build & Release

```bash
make build           # Build binary
make test            # Run the Go tests
tests/container/run.sh 26.04   # Run the module scripts in containers (needs Docker)
make run             # Run from source
make release-local   # GoReleaser snapshot
```

A push to `main` makes a release: GitHub Actions runs all tests, computes the next version from the commit messages since the last tag (`feat` raises the minor version, a `!` after the type or `BREAKING CHANGE:` the major one, anything else the patch), tags it, and publishes binaries for linux/amd64, linux/arm64, darwin/amd64 and darwin/arm64 with `checksums.txt`. A push that changes only `README.md`, `docs/` or `.github/` releases nothing. Do not push tags by hand.

From v1.12.0 on, GitHub also attests where each archive was built: `gh attestation verify <archive> --repo dpanic/os-kickstart`.

---

## Safety

- Existing `~/.zshrc` is never overwritten (instructions printed instead)
- Existing `~/.config/nvim` is backed up before LazyVim clone
- Snap-related AppArmor profiles stay in enforce mode, and the ones Ubuntu ships as `unconfined` are not touched
- AppArmor uninstall enforces again only the profiles that setup switched to learning
- The webhook address is kept in a file that only root can read
- SSH hardening leaves your own `sshd_config` settings (port, `AllowUsers`) alone and undoes itself when sshd does not accept the result
- **Uninstall** puts back your originals from `.bak-kickstart` and keeps files you changed yourself
- Docker data (`/var/lib/docker`) is preserved on uninstall
- CPU governor pin is a no-op on laptops unless `KICKSTART_CPU_GOVERNOR=force`
- User RTTIME needs a reboot when linger is on (`user@UID.service` survives logout), else a new login; it bounds a runaway RT thread with `SIGXCPU`/`SIGKILL`
- GNOME uninstall restores mouse accel `default` and keyboard delay/repeat `500`/`30`, and removes the `session.slice` drop-in

---

## License

[MIT](LICENSE)

---

<p align="center">
  <sub>Built with <a href="https://github.com/charmbracelet/bubbletea">Bubble Tea</a></sub>
</p>
