. /src/tests/container/dev.sh
H=/home/dev; ALL="vscode cursor gh claude-code"

echo "--- a processor without a build"
snapshot before; printf '#!/bin/bash\n[[ "$1" == -m ]] && echo riscv64 || exec /usr/bin/uname "$@"\n' >/usr/local/bin/uname; chmod +x /usr/local/bin/uname
ko module $D gh; refused "has no build for riscv64. Nothing was changed."; rm /usr/local/bin/uname; snapshot after; same before after

echo "--- a repository with another key: nothing is installed, no apt source is left"
need gpg; snapshot before
/usr/bin/curl -fsSL https://updates.signal.org/desktop/apt/keys.asc >/tmp/other.asc
printf '#!/bin/bash\n[[ "$*" == *microsoft.asc* || "$*" == *anysphere.asc* || "$*" == *keyring.gpg* || "$*" == *claude-code.asc* ]] && exec cat /tmp/other.asc\nexec /usr/bin/curl "$@"\n' >/usr/local/bin/curl; chmod +x /usr/local/bin/curl
for c in $ALL; do ko module $D $c; [[ "$(reason)" == *"is not the one kickstart knows. Not installed."* ]] || fail "$c, reason: $(reason)"; done
rm /usr/local/bin/curl; snapshot after; same before after

echo "--- the right key, but packages signed by another one"
sed 's/^\( *KEY\)=[0-9A-F]*$/\1=DBA36B5181D0C816F630E889D980A17457F6FB06/; s|^\( *KEY_URL\)=.*|\1=https://updates.signal.org/desktop/apt/keys.asc|' /src/modules/$D >/tmp/modules/$D
ko module $D claude-code; ! command -v claude || fail "installed without a good signature"
ko module $D vscode; [[ -n "$(debconf-show code)" ]] || fail "no answer was given, so this proves nothing"
ok module $D claude-code vscode --uninstall; snapshot after; same before after
[[ -z "$(debconf-show code)" ]] || fail "an answer to a package that was never installed is left"; cp /src/modules/$D /tmp/modules/$D

echo "--- all four, next to Chrome; one goes and the others stay"
ok module $D; ok module browsers/install.sh chrome; ok module $D cursor --uninstall; hash -r
for c in code gh claude google-chrome; do type -P $c >/dev/null || fail "$c went with Cursor"; done
ok module browsers/install.sh chrome --uninstall; ok module $D --uninstall; snapshot after; same before after "$NOISE"

echo "--- a source and a key from before stay, and are used"
curl -fsSL https://packages.microsoft.com/keys/microsoft.asc | gpg --dearmor >/usr/share/keyrings/microsoft.gpg
echo 'deb [arch=amd64 signed-by=/usr/share/keyrings/microsoft.gpg] https://packages.microsoft.com/repos/code stable main' >/etc/apt/sources.list.d/mine.list
curl -fsSL https://downloads.cursor.com/keys/anysphere.asc | gpg --dearmor >/usr/share/keyrings/anysphere.gpg
snapshot own; ok module $D vscode cursor; has "the apt repository is here already"
ok module $D vscode cursor --uninstall; snapshot after; same own after "$NOISE"; rm /etc/apt/sources.list.d/mine.list /usr/share/keyrings/{microsoft,anysphere}.gpg

echo "--- here before kickstart, from elsewhere: left alone"
for c in code cursor gh; do printf '#!/bin/bash\necho 1.0.0\n' >/usr/local/bin/$c; chmod +x /usr/local/bin/$c; done
as_dev 'mkdir -p ~/.local/bin; echo "#!/bin/bash" >~/.local/bin/claude; chmod +x ~/.local/bin/claude'; snapshot own
ok module $D; lacks "[INSTALL]"; has "Claude Code already installed"; ok module $D --update; has "did not come from the package manager"
[[ -z "$(cat $H/.local/state/kickstart/items/*)" ]] || fail "something was recorded"
ok module $D --uninstall; has "before kickstart"; snapshot after; same own after
echo "all good"
