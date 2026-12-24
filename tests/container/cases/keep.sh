. /src/tests/container/assert.sh
# What is the user's stays: around an update, an uninstall, and a run that was cut short.

S=shell/install.sh; H=/home/dev
by_id() { as_dev "KICKSTART_ID=$1 bash /tmp/modules/$S $2 ${3:-}"; }
need git curl zsh; snapshot before

echo "--- lines of one's own in a ~/.zshrc that fzf made"
ok by_id shell-fzf fzf; as_dev 'echo "alias mine=1" >>~/.zshrc'; ok by_id shell-fzf fzf --uninstall
[[ "$(cat $H/.zshrc)" == "alias mine=1" ]] || { ls -la $H; fail ".zshrc is not the user's lines"; }
! compgen -G "$H/.zshrc.bak-*" || fail "a copy nobody needs"; rm $H/.zshrc

echo "--- nvm made ~/.zshrc and fzf uses it: it goes with the last one"
usermod -s /usr/bin/zsh dev
ok by_id shell-nvm nvm; ok by_id shell-fzf fzf; ok by_id shell-nvm nvm --uninstall; has "another item of kickstart uses it"
[[ "$(cat $H/.zshrc)" == *fzf.zsh* ]] && ! grep -q nvm $H/.zshrc || fail "fzf lost its line"
ok by_id shell-fzf fzf --uninstall; usermod -s /bin/bash dev; snapshot after; same before after "$KEPT_BY_APT"

echo "--- fzf cut short in the middle is finished by the next run"
printf '#!/bin/bash\n[[ "$*" == *checkout* ]] && exit 130\nexec /usr/bin/git "$@"\n' >/usr/local/bin/git; chmod +x /usr/local/bin/git
ko by_id shell-fzf fzf; [[ -d $H/.fzf && ! -e $H/.fzf/bin/fzf ]] || fail "the stub did not stop it"; rm /usr/local/bin/git
ok by_id shell-fzf fzf; lacks "already installed"; as_dev '$HOME/.fzf/bin/fzf --version' >/dev/null || fail "fzf is still not there"
ok by_id shell-fzf fzf; has "already installed"; ok by_id shell-fzf fzf --uninstall; snapshot after; same before after "$KEPT_BY_APT"

echo "--- edits in oh-my-zsh: an update does not lose them"
ok by_id shell-zsh zsh; T=$H/.oh-my-zsh/themes/robbyrussell.zsh-theme; as_dev "echo '# mine' >>$T"
ko by_id shell-zsh zsh --update; refused "has changes of your own"; grep -q '# mine' $T || fail "the edit is lost"

echo "--- the login shell cannot be set back: zsh keeps what it needs"
cp /etc/sudoers.d/dev /root/dev; echo 'dev ALL=(ALL) NOPASSWD:ALL, !/usr/bin/chsh' >/etc/sudoers.d/dev
ko by_id shell-zsh zsh --uninstall; code 1; has "zsh is still the login shell"
[[ -f $H/.oh-my-zsh/oh-my-zsh.sh && -f $H/.zshrc ]] || fail "a login shell without its files"
cp /root/dev /etc/sudoers.d/dev; ok by_id shell-zsh zsh --uninstall; [[ "$(getent passwd dev)" == */bash ]] || fail "zsh is still the login shell"

echo "--- a Go and a Neovim that somebody unpacked: updated, and never taken away"
program() { mkdir -p "$(dirname "$1")"; printf '#!/bin/bash\necho "%s"\n' "$2" >"$1"; chmod +x "$1"; }
program /usr/local/go/bin/go "go version go1.20 linux/amd64"
N="/opt/nvim-linux-$(uname -m)"; program "$N/bin/nvim" "NVIM v0.11.9"; ln -s "$N/bin/nvim" /usr/local/bin/nvim
for m in go neovim; do for u in "" --update --uninstall; do ok module $m/install.sh $u; done; done
/usr/local/go/bin/go version >/dev/null || fail "the user's Go is gone"
XDG_STATE_HOME=/tmp /usr/local/bin/nvim --version >/dev/null || fail "the user's Neovim is gone"
echo "all good"
