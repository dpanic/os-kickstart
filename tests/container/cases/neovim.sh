. /src/tests/container/assert.sh

N=neovim/install.sh; H=/home/dev
echo "--- an old neovim, the user's own config, and an SSH rule for GitHub without a key"
printf '#!/bin/bash\necho "NVIM v0.9.5"\n' >/usr/bin/nvim; chmod +x /usr/bin/nvim
as_dev 'mkdir -p ~/.config/nvim; echo mine >~/.config/nvim/init.vim'
need git ripgrep; as_dev "git config --global 'url.git@github.com:.insteadOf' https://github.com/"; snapshot before
ok module $N; has "too old for LazyVim"; has "checksum ok"; [[ "$(as_dev 'XDG_STATE_HOME=/tmp/s nvim --version')" != *0.9.5* ]] || fail "still the old one"
[[ -f $H/.config/nvim/lua/config/lazy.lua ]] || fail "no LazyVim"; as_dev 'lazygit --version' >/dev/null
snapshot once; ok module $N; lacks "[INSTALL]"; snapshot twice; same once twice

echo "--- uninstall: LazyVim with the user's changes is kept aside, the earlier config is back"
as_dev 'echo own >~/.config/nvim/lua/own.lua; mkdir -p ~/.local/share/nvim; echo d >~/.local/share/nvim/d'
ok module $N --uninstall; [[ "$(cat $H/.config/nvim/init.vim)" == mine ]] || fail "the earlier config is not back"
ls $H/.config/nvim.bak-*/lua/own.lua $H/.local/share/nvim.bak-*/d >/dev/null || fail "the user's files are gone"
for f in rg /usr/bin/nvim; do command -v $f >/dev/null || fail "$f was removed"; done
hash -r; ! command -v fdfind || fail "fd-find is left"; rm -r $H/.config/nvim.bak-* $H/.local/share/nvim.bak-*; snapshot after; same before after "$KEPT_BY_APT"
[[ ! -e /usr/local/bin/nvim && ! -e /usr/local/bin/lazygit ]] || fail "binaries left"; compgen -G "/opt/nvim*" && fail "/opt left"
ok module $N --uninstall; has "is not LazyVim"; [[ -f $H/.config/nvim/init.vim ]] || fail "the user's config moved"

ok module $N; ok module $N --uninstall; snapshot after; same before after "$KEPT_BY_APT"

echo "--- a machine set up by v1.12.0: uninstall, and an update in between"
for u in "" --update; do
    ok last_module $N; [[ -z "$u" ]] || ok module $N $u
    ok module $N --uninstall; has "ripgrep and fd stay"; hash -r; command -v fdfind >/dev/null || fail "fd-find went"
    [[ ! -e /usr/local/bin/nvim && ! -e /usr/local/bin/lazygit && "$(cat $H/.config/nvim/init.vim)" == mine ]] || fail "v1.12.0 machine $u"
done

echo "--- no answer from GitHub is said; the config stays"
cat >/usr/local/bin/curl <<'STUB'
#!/bin/bash
[[ "$*" == *lazygit* ]] && exit 22
exec /usr/bin/curl "$@"
STUB
chmod +x /usr/local/bin/curl; ko module $N; has "could not determine latest version of jesseduffield/lazygit"
rm /usr/local/bin/curl; printf '#!/bin/bash\n[[ "$1" == clone ]] && exit 128\nexec /usr/bin/git "$@"\n' >/usr/local/bin/git; chmod +x /usr/local/bin/git
ko module $N; [[ "$(cat $H/.config/nvim/init.vim)" == mine ]] || fail "a failed clone took the config away"

echo "--- ARM: the other build is taken; it cannot run here, so nothing is replaced"
printf '#!/bin/bash\n[[ "$1" == -m ]] && echo aarch64 || exec /usr/bin/uname "$@"\n' >/usr/local/bin/uname; chmod +x /usr/local/bin/uname
ko module $N --update; has "nvim-linux-arm64.tar.gz"; has "Nothing was changed"
echo "all good"
