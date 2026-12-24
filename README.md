# OS Kickstart

One program that sets up a new Ubuntu or macOS machine from a menu in the terminal, and undoes it when you change your mind.

![The menu: fzf and ncdu are found with the search, selected and installed](demo.gif)

On Ubuntu 24.04 or 26.04:

```bash
file="kickstart_linux_$(dpkg --print-architecture).tar.gz"
url=https://github.com/dpanic/os-kickstart/releases/latest/download
curl -fsSL -O "$url/$file" -O "$url/checksums.txt"
sha256sum -c --ignore-missing checksums.txt && tar xzf "$file" kickstart
./kickstart
```

On macOS with [Homebrew](https://brew.sh), take `kickstart_darwin_arm64.tar.gz` (Apple silicon) or `kickstart_darwin_amd64.tar.gz` (Intel) from the [latest release](https://github.com/dpanic/os-kickstart/releases/latest).

Pick what you want, choose Install, Update or Uninstall, and look over the list before it starts. Nothing is selected for you.

> [!IMPORTANT]
> It changes system settings and asks for `sudo`. Every item is a plain bash script in [`modules/`](modules), so you can read what it does before you run it.

## What is in the menu

**Tools** (Linux and macOS, unless noted)

| Item | What you get |
|---|---|
| zsh + oh-my-zsh | The shell with a ready configuration, plus fzf, starship, direnv, autosuggestions and syntax highlighting, each its own item |
| Neovim + LazyVim | An editor set up like an IDE, with ripgrep, fd and lazygit |
| Docker | Engine, Compose, BuildX and a daemon configuration |
| Go | The latest version from go.dev |
| nvm, fnm | Node.js version managers, take one |
| byobu + tmux | A terminal multiplexer with mouse support *(Linux)* |
| Yazi, ncdu | A terminal file manager, and a viewer of what fills the disk |
| git | LFS, GitHub over SSH when your key works, a configuration template |
| Chrome, Brave, Signal, PeaZip | From their own sources *(Linux; Signal and PeaZip only on amd64)* |

**Desktop and system** (Linux)

| Item | What it does |
|---|---|
| GNOME Optimize | No animations, sounds or hot corners, flat mouse acceleration, faster key repeat, and the desktop comes first for memory and CPU |
| Nautilus Optimize | Less file indexing, a limit for thumbnails |
| Kernel sysctl, limits, autotune | Network, memory and open file limits, some of them sized by the RAM at every boot |
| Kernel I/O scheduler | `none` for SSD and NVMe disks; spinning disks keep theirs |
| Kernel CPU governor | Steady clock without boost for less input lag; [how it works](docs/cpu-governor.md) |
| Kernel disable IPv6 | Turns IPv6 off for the whole machine |

**Security** (Linux)

| Item | What it does |
|---|---|
| SSH hardening | Login by key only. It refuses to start when no account has a key that works |
| AppArmor Setup | Puts the enforcing profiles into learning mode and reminds you after 30 days |
| AppArmor Monitor | A Slack message for blocked actions and changed profiles |
| USB Monitor | A Slack message when an unknown USB device is plugged in |

## Undo

Choose **Uninstall** for the same items. Your original files come back from the copies made before the first change, and files you edited later stay yours.

These stay on purpose: your `~/.zshrc` and `~/.gitconfig`, Docker's data in `/var/lib/docker`, and a Neovim configuration that is not LazyVim.

## It takes care not to break things

- Running it again is safe: what is already installed is skipped.
- An existing `~/.zshrc` is not overwritten, and an existing `~/.config/nvim` is copied first.
- SSH hardening goes into its own file, `/etc/ssh/sshd_config.d/00-kickstart.conf`. Your port and `AllowUsers` stay, and it takes itself back when `sshd` does not accept the result.
- The Slack address is kept in a file that only root can read.
- `Ctrl+C` stops the running script too, and a summary says what was done.

## Not for you if

- you set up many servers: use Ansible or a similar tool, this one is for the machine in front of you
- you use another Linux distribution: the scripts expect Ubuntu and `apt`

## Keys

| Key | Action |
|---|---|
| `Up` `Down` | Move |
| `Space` | Select |
| `/` | Search |
| `Ctrl+A` | Select or clear everything visible |
| `Enter` | Continue |
| `Esc` | Back |
| `q` | Quit |

An item says `[installed 1.2.3]` when you have it, and `[update 1.2.3 -> 1.3.0]` when there is a newer version.

## Tested on

Before each release the module scripts run in containers of Ubuntu 24.04 and 26.04, install and uninstall. A container has no desktop, no `systemd` and no kernel of its own, so GNOME, services after a reboot and kernel values are not covered, and macOS is not either. `./kickstart --version` tells which version to name in a bug report.

## Build it yourself

```bash
go install github.com/dpanic/os-kickstart@latest   # or, from a clone:
make build
make test
tests/container/run.sh 26.04                       # the module scripts, needs Docker
```

A push to `main` runs all tests and makes a release: the version comes from the commit messages (`feat` raises the minor version, `!` the major one). GitHub also attests where an archive was built, from v1.12.0 on: `gh attestation verify <archive> --repo dpanic/os-kickstart`.

## License

[MIT](LICENSE). The menu is built with [Bubble Tea](https://github.com/charmbracelet/bubbletea).

If OS Kickstart saved you an evening of setup, a star helps others find it.
