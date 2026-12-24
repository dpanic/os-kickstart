. /src/tests/container/assert.sh
# A fresh user with bash as the login shell. Not proved here: a real key at GitHub (ssh is a stub for that part).

S=shell/install.sh
# What a new terminal shows; empty when nothing complains.
zsh_errors() { as_dev "script -qec 'zsh -i -c exit' /dev/null" | tr -d '\r' | sed 's/\x1b[^a-zA-Z]*[a-zA-Z]//g' | grep -iE 'not found|no such file|error|cannot|command' || true; }
clean_zsh() { local e; e="$(zsh_errors)"; [[ -z "$e" ]] || { cat /home/dev/.zshrc; fail "$1: a new zsh says: $e"; }; }
in_zsh() { as_dev "script -qec 'zsh -i -c \"$1\"' /dev/null"; }

echo "--- plugins alone, first, on a machine without git"
command -v git && fail "git is here already"
ok module $S plugins
[[ -d /home/dev/.oh-my-zsh/custom/plugins/zsh-autosuggestions/.git ]] || fail "no plugin"

echo "--- the whole group; a password-only account cannot run chsh"
mv /etc/sudoers.d/dev /root/; echo 'dev ALL=(ALL) NOPASSWD:ALL, !/usr/bin/chsh' >/etc/sudoers.d/dev
ok module $S; has "run: chsh -s /usr/bin/zsh"; has "Shell tools setup complete"
[[ "$(getent passwd dev)" == */bin/bash ]] || fail "the stub did not hold"
cp /root/dev /etc/sudoers.d/dev; ok module $S zsh; [[ "$(getent passwd dev)" == */zsh ]] || fail "zsh is not the login shell"
[[ -f /home/dev/.oh-my-zsh/oh-my-zsh.sh ]] || fail "no oh-my-zsh after the plugins"
grep -q 'starship init' /home/dev/.zshrc || fail "no template in .zshrc"
[[ $(grep -c fzf.zsh /home/dev/.zshrc) == 1 ]] || fail "fzf line written twice"
clean_zsh "installed"
cp -p /home/dev/.zshrc /tmp/zshrc; echo 'eval "$(no-such-tool)"' >>/home/dev/.zshrc; [[ -n "$(zsh_errors)" ]] || fail "this check sees no errors at all"; cat /tmp/zshrc >/home/dev/.zshrc
in_zsh 'echo plugins=\$plugins; command -v fnm; command -v nvm; command -v fzf; command -v starship' >/tmp/out
grep -q 'plugins=git fzf zsh-autosuggestions zsh-syntax-highlighting' /tmp/out && grep -q share/fnm/fnm /tmp/out && grep -q '^nvm' /tmp/out && grep -q fzf /tmp/out && grep -q starship /tmp/out || { cat /tmp/out; fail "not everything is on PATH"; }

echo "--- a second run changes nothing"
snapshot once; ok module $S; lacks "[INSTALL]"; has "fnm"; snapshot twice; same once twice '\.git/|\.zcompdump|/cache/|share/kickstart/'

echo "--- git: no SSH rule without a key; with one it is written; an old rule is explained"
grep -q insteadOf /home/dev/.gitconfig && fail "the SSH rule was written without a key"
as_dev "git config --global 'url.git@github.com:.insteadOf' https://github.com/"
ok module $S git; has "--remove-section 'url.git@github.com:'"; has "/home/dev/.local/share/kickstart/gitconfig.template"
[[ -f /home/dev/.local/share/kickstart/gitconfig.template ]] || fail "the named template is not there"
ok module $S plugins --uninstall; ok module $S plugins; has "cloning zsh-autosuggestions"
mv /home/dev/.gitconfig /root/; printf '#!/bin/sh\necho "Hi dev! You have successfully authenticated, but"; exit 1\n' >/usr/local/bin/ssh; chmod +x /usr/local/bin/ssh
ok module $S git; grep -q 'insteadOf = https://github.com/' /home/dev/.gitconfig || fail "no SSH rule with a working key"
ok module $S git; lacks "remove-section"; rm /usr/local/bin/ssh

echo "--- --update"
ok module $S --update; clean_zsh "updated"

echo "--- uninstall, one by one: a new shell never complains"
echo 'my byobu line' >>/home/dev/.byobu/status
as_dev 'echo "alias me=1" >~/.oh-my-zsh/custom/mine.zsh; echo "alias mine=1" >>~/.zshrc'
for c in plugins fzf starship direnv nvm fnm byobu git zsh; do ok module $S $c --uninstall; clean_zsh "$c removed"; done
grep -q mine /home/dev/.zshrc || fail "the user's own line is gone"
ls /home/dev/.oh-my-zsh.bak-*/custom/mine.zsh /home/dev/.byobu.bak-*/status || fail "the user's files were not moved aside"
for p in .oh-my-zsh .byobu .fzf .fzf.zsh .nvm .local/share/fnm .config/starship.toml .local/share/kickstart; do [[ ! -e /home/dev/$p ]] || fail "$p is still there"; done
grep -q 'filter "lfs"' /home/dev/.gitconfig && fail "the LFS filter outlived git-lfs"

echo "--- a machine from v1.11.0: template with unguarded lines, own additions"
rm -rf /home/dev/.zshrc* /home/dev/.*.bak-*; cp /old/shell/zshrc.template /home/dev/.zshrc; echo 'alias mine=1' >>/home/dev/.zshrc; chown dev: /home/dev/.zshrc
ok module $S zsh plugins fnm fzf starship direnv; has "diff ~/.zshrc /home/dev/.local/share/kickstart/zshrc.template"; clean_zsh "own .zshrc"
in_zsh 'command -v fnm' | grep -q share/fnm/fnm || fail "fnm is not on PATH with a .zshrc of the user's own"
ok module $S fnm; lacks "[INSTALL]"
for c in plugins fzf starship direnv fnm zsh; do ok module $S $c --uninstall; clean_zsh "$c removed from an own .zshrc"; done
grep -q '^alias mine' /home/dev/.zshrc || fail "own line lost"; ls /home/dev/.zshrc.bak-* >/dev/null || fail "no copy of .zshrc"
rm -f /home/dev/.zshrc*; cp /old/shell/zshrc.template /home/dev/.zshrc; chown dev: /home/dev/.zshrc; ok module $S zsh; cmp /home/dev/.zshrc /src/modules/shell/zshrc.template || fail "old template kept"
echo '[ -f ~/.fzf.zsh ] && source ~/.fzf.zsh' >/home/dev/.zshrc; ok module $S zsh; cmp /home/dev/.zshrc /src/modules/shell/zshrc.template || fail "a .zshrc with only fzf's line was kept"

echo "--- byobu files that were there before come back"
as_dev 'mkdir -p ~/.byobu; echo mine >~/.byobu/status; echo own >~/.byobu/windows'
ok module $S byobu; ok module $S byobu; ok module $S byobu --uninstall
[[ "$(cat /home/dev/.byobu/status)" == mine && "$(cat /home/dev/.byobu/windows)" == own && ! -e /home/dev/.byobu/backend ]] || { ls -la /home/dev/.byobu; fail "byobu files not as before"; }

echo "--- bash user, fnm alone"
usermod -s /bin/bash dev; cp /home/dev/.bashrc /tmp/bashrc
ok module $S fnm; grep -q 'shell bash' /home/dev/.bashrc || fail "fnm not in .bashrc"; as_dev "bash -ic 'command -v fnm'" 2>/dev/null | grep -q share/fnm || fail "fnm not on PATH in bash"
ok module $S fnm; lacks "[INSTALL]"; ok module $S fnm --uninstall; cmp /tmp/bashrc /home/dev/.bashrc || fail ".bashrc not as before"
echo "all good"
