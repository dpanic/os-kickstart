# shellcheck shell=bash
# Every item the way the program runs it, one component per call. The cases alone-* install each by
# itself on a machine that has none of the tools it needs, the cases order-* all of them together.
. /src/tests/container/assert.sh

need_system; stub systemctl
apt-get purge -y -qq curl >/dev/null 2>&1; apt-get autoremove --purge -y -qq >/dev/null 2>&1
for c in curl git gpg unzip zsh; do ! command -v $c || fail "$c is here already"; done
ITEMS=(shell-zsh:zsh shell-fzf:fzf shell-starship:starship shell-direnv:direnv shell-autosuggestions:plugins
    shell-syntax-hl:plugins shell-nvm:nvm shell-fnm:fnm shell-byobu:byobu shell-git:git font-nerd:font
    terminal-ncdu:ncdu terminal-zoxide:zoxide terminal-eza:eza terminal-bat:bat terminal-btop:btop
    dev-vscode:vscode dev-cursor:cursor dev-gh:gh dev-claude-code:claude-code
    browser-chrome:chrome browser-brave:brave app-signal:signal yazi docker go neovim peazip)
# What packages, git, zsh and Signal's own package write by themselves.
NOISE="$KEPT_BY_APT|/etc/shells|/etc/zsh/|\\.zcompdump|/\\.cache/|/opt/Signal/.signal-postinst|/etc/apparmor.d/signal-desktop"

# item shell-zsh:zsh [--uninstall]
item() {
    local id="${1%%:*}" component="" script
    shift
    case "$id" in
        shell-* | font-*) script=shell ;;
        dev-*) script=dev ;;
        terminal-*) script=terminal ;;
        browser-* | app-*) script=browsers ;;
        *) script="$id" ;;
    esac
    if [[ "$script" != "$id" ]]; then component="$(printf '%s\n' "${ITEMS[@]}" | sed -n "s/^$id://p")"; fi
    as_dev "KICKSTART_ID=$id bash /tmp/modules/$script/install.sh $component $*"
}

snapshot before

# alone N: every third item, from the Nth, installed and taken back by itself.
alone() {
    local n i
    for ((n = $1 - 1; n < ${#ITEMS[@]}; n += 3)); do
        i="${ITEMS[n]}"
        echo "--- $i alone"
        ok item "$i"; [[ -f /home/dev/.local/state/kickstart/items/${i%%:*} ]] || fail "no record"
        ok item "$i" --uninstall; snapshot after; same before after "$NOISE"
    done
    echo "all good"
}

# all_in ORDER...: each once more after the last one, which may not change anything.
all_in() {
    local i
    for i in "$@"; do echo "  $i"; ok item "$i"; done
    hash -r; for i in zsh starship direnv byobu git-lfs ncdu google-chrome brave-browser signal-desktop yazi docker nvim lazygit peazip zoxide eza batcat btop code cursor gh claude fc-list; do type -P $i >/dev/null || fail "no $i"; done
    ok as_dev "zsh -ic 'command -v fzf; bindkey \"^R\"'"; has .fzf/bin/fzf; has fzf-history-widget
    snapshot once; for i in "$@"; do ok item "$i"; lacks "[INSTALL]"; done; snapshot twice; same once twice '\.git/|share/kickstart/'
}
none_left() {
    local i
    for i in "$@"; do echo "  $i"; ok item "$i" --uninstall; done
    snapshot after; same before after "$NOISE"; [[ ! -e /home/dev/.local/state/kickstart ]] || fail "a record is left"
}

# shellcheck disable=SC2034  # used by the cases
mapfile -t LAST_FIRST < <(printf '%s\n' "${ITEMS[@]}" | tac)
