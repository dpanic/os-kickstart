. /src/tests/container/assert.sh

Y=yazi/install.sh
command -v unzip && fail "unzip is here already"
snapshot before; ok module $Y; as_dev 'yazi --version'; snapshot once; ok module $Y; lacks "[INSTALL]"; snapshot twice; same once twice
ok module $Y --uninstall; snapshot after; same before after
as_dev 'mkdir -p ~/.config/yazi; echo "[mgr]" >~/.config/yazi/yazi.toml'
ok module $Y; ok module $Y --uninstall; [[ "$(cat /home/dev/.config/yazi/yazi.toml)" == "[mgr]" ]] || fail "the user's folder is not as before"
ok last_module $Y; ok module $Y --uninstall; has "moved aside to /home/dev/.config/yazi.bak-"
grep -q mgr /home/dev/.config/yazi.bak-*/yazi.toml || fail "the user's yazi.toml is gone"
printf '#!/bin/bash\n[[ "$1" == -m ]] && echo aarch64 || exec /usr/bin/uname "$@"\n' >/usr/local/bin/uname; chmod +x /usr/local/bin/uname
ko module $Y; has "yazi-aarch64-unknown-linux-gnu.zip"; has "Nothing was changed"; [[ ! -e /usr/local/bin/yazi ]] || fail "installed a build that cannot run"
echo "all good"
