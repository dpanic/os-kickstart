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

## What it can set up

<!-- items: written by `go generate` from modules/*/module.json -->

**Tools** (Linux and macOS, unless noted)

| Item | Name for commands | What it does |
|---|---|---|
| zsh + oh-my-zsh | `shell-zsh` | The shell with a ready configuration |
| fzf | `shell-fzf` | Fuzzy search for files and for the command history |
| starship prompt | `shell-starship` | A fast prompt |
| JetBrainsMono Nerd Font | `font-nerd` | A font with the icons that the starship prompt shows |
| direnv | `shell-direnv` | Loads the environment variables of a folder when you enter it |
| zsh-autosuggestions | `shell-autosuggestions` | Suggests commands from your history while you type; needs zsh |
| zsh-syntax-highlighting | `shell-syntax-hl` | Colors a command while you type it, so a mistake shows before you run it; needs zsh |
| nvm | `shell-nvm` | A Node.js version manager; take this one or fnm |
| fnm | `shell-fnm` | A Node.js version manager; take this one or nvm |
| git config | `shell-git` | LFS, GitHub over SSH when your key works, a configuration template |
| byobu + tmux | `shell-byobu` | A terminal multiplexer with mouse support *(Linux)* |
| ncdu | `terminal-ncdu` | A viewer of what fills the disk |
| zoxide | `terminal-zoxide` | A `cd` that learns your folders: `z name` goes to one you were in before; needs zsh |
| eza | `terminal-eza` | A more colorful `ls` |
| bat | `terminal-bat` | A `cat` with colors and line numbers |
| btop | `terminal-btop` | Shows what uses the processor, memory, disks and network |
| Yazi | `yazi` | A terminal file manager |
| Docker | `docker` | Engine, Compose, BuildX and a daemon configuration |
| Go | `go` | The latest version from go.dev |
| Neovim + LazyVim | `neovim` | An editor set up like an IDE, with ripgrep, fd and lazygit |
| Visual Studio Code | `dev-vscode` | The code editor, from the Microsoft repository |
| Cursor | `dev-cursor` | A code editor with an AI assistant, from the Cursor repository; on macOS it is now called Grok Build |
| GitHub CLI | `dev-gh` | GitHub in the terminal, from the GitHub repository |
| Claude Code | `dev-claude-code` | An AI assistant for code in the terminal, from the Anthropic repository |
| Google Chrome | `browser-chrome` | The browser, from Google *(Linux)* |
| Brave | `browser-brave` | The browser, from the Brave repository *(Linux)* |
| Signal Desktop | `app-signal` | The messenger, from the Signal repository *(Linux, only amd64)* |
| PeaZip | `peazip` | An archive manager, from its GitHub releases *(Linux, only amd64)* |

**System** (Linux)

| Item | Name for commands | What it does |
|---|---|---|
| GNOME Optimize | `gnome` | No animations, sounds or hot corners, flat mouse acceleration, faster key repeat, and the desktop comes first for memory and CPU |
| Nautilus Optimize | `nautilus` | Less file indexing, a limit for thumbnails |
| AppArmor Setup | `apparmor` | Puts the enforcing profiles into learning mode and reminds you on Slack after 30 days |
| AppArmor Monitor | `apparmor-monitor` | A Slack message for blocked actions and changed profiles |
| USB Monitor | `usb-monitor` | A Slack message when an unknown USB device is plugged in |
| Kernel ▸ sysctl.d | `kernel-sysctl` | Network, memory and connection tracking values |
| Kernel ▸ disable IPv6 | `kernel-ipv6` | Turns IPv6 off for the whole machine |
| Kernel ▸ limits | `kernel-limits` | Higher limits for open files and processes |
| Kernel ▸ I/O scheduler | `kernel-scheduler` | `none` for SSD and NVMe disks; spinning disks keep theirs |
| Kernel ▸ autotune | `kernel-autotune` | Sizes some of the limits by the RAM at every boot |
| Kernel ▸ CPU governor | `kernel-cpufreq` | Steady clock without boost for less input lag; [how it works](docs/cpu-governor.md) |
| SSH ▸ sshd hardening | `sshd` | Login by key only. It refuses to start when no account has a key that works |

<!-- end of items -->

## Without the menu

The same items work as commands, with the names from the tables:

```bash
./kickstart list                                   # what there is for this machine
./kickstart run shell-fzf terminal-ncdu --dry-run  # say what would happen, change nothing
./kickstart run shell-fzf terminal-ncdu            # show the same, ask, then install
./kickstart status shell-fzf                       # the version, the last run, its log and what was changed
./kickstart update shell-fzf
./kickstart uninstall shell-fzf terminal-ncdu
```

To set up the next machine the same way, let the program write down what this one has:

```bash
./kickstart export > laptop.txt
```

The file has one name on a line, so you can also write or change it by hand:

```
# laptop.txt
shell-zsh
shell-git
docker

git.name = Ada Lovelace
git.email = ada@example.com
```

```bash
./kickstart run --profile laptop.txt --yes
```

`--yes` does not ask, and without a terminal nothing starts unless you give it. `sudo` may still want your password. The Slack address is a secret, so a profile cannot hold it: set `KICKSTART_WEBHOOK`, or type it when asked. `list` and `status` print JSON with `--json`.

The exit code is 0 when all went well, 1 when something failed, 2 for a mistake in the command, 3 when an item refused to start and nothing failed, and 130 when you stopped it.

## Undo

Choose **Uninstall** for the same items, in the menu or as a command. Every item keeps a record of what it changed, and uninstall takes back exactly that: your original files return, new packages and files go, and what was on the machine before stays.

These stay on purpose: Docker's data in `/var/lib/docker`, a Neovim configuration that is not LazyVim, and your own edits. A `~/.zshrc` or `~/.gitconfig` that you changed stays in place, other files that you changed are kept next to the old place as `.bak-<date>`.

## It takes care not to break things

- Running it again is safe: what is already installed is skipped.
- An existing `~/.zshrc` is not overwritten, and an existing `~/.config/nvim` is copied first.
- SSH hardening goes into its own file, `/etc/ssh/sshd_config.d/00-kickstart.conf`. Your port and `AllowUsers` stay, and it takes itself back when `sshd` does not accept the result.
- A program it downloads is checked before it is installed: by a checksum, or by the signature of the package repository. Source code comes from GitHub over https, and fzf and nvm at the tag of a release.
- The Slack address is kept in a file that only root can read, and it has to be `https`.
- `Ctrl+C` stops the running script too, and a summary says what was done.
- Every run leaves a log in `~/.local/state/kickstart/logs`, and `./kickstart status` shows the last run of each item.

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
go install github.com/dpanic/os-kickstart/v2@latest  # or, from a clone:
make build
make test
tests/container/run.sh 26.04                       # the module scripts, needs Docker
```

The tables above come from `modules/*/module.json`. After a change there, run `go generate`.

A push to `main` runs all tests and makes a release: the version comes from the commit messages (`feat` raises the minor version, `!` the major one). GitHub also attests where an archive was built, from v1.12.0 on: `gh attestation verify <archive> --repo dpanic/os-kickstart`.

## License

[MIT](LICENSE). The menu is built with [Bubble Tea](https://github.com/charmbracelet/bubbletea).

If OS Kickstart saved you an evening of setup, a star helps others find it.
