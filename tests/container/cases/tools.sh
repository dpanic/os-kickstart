. /src/tests/container/assert.sh
# zoxide, eza, bat and btop: packages of Ubuntu, a link for bat and a line in ~/.zshrc for zoxide.

T=terminal/install.sh; H=/home/dev; STATE=$H/.local/state/kickstart; NEW="zoxide eza bat btop"
LINE='if command -v zoxide >/dev/null; then eval "$(zoxide init zsh)"; fi'
# item terminal-bat bat [--uninstall]: the way the program runs it.
item() { as_dev "KICKSTART_ID=$1 bash /tmp/modules/${1%%-*}/install.sh $2 ${3:-}"; }

echo "--- each alone, twice, --update, and back"
snapshot before
for c in $NEW; do
    ok item terminal-$c $c; [[ -s $STATE/items/terminal-$c ]] || fail "no record of $c"
    as_dev "$c --version" >/dev/null || fail "$c does not start"
    snapshot once; ok item terminal-$c $c; lacks "[INSTALL]"; snapshot twice; same once twice
    ok item terminal-$c $c --update; has "updating $c"; snapshot twice; same once twice
    ok item terminal-$c $c --uninstall; hash -r; snapshot after; same before after
done

echo "--- all at once, --update first; one goes and the others stay"
ok module $T $NEW --update; [[ "$(readlink $H/.local/bin/bat)" == /usr/bin/batcat ]] || fail "no link for bat"
ok module $T eza --uninstall; hash -r; ! command -v eza || fail "eza is left"
for c in zoxide batcat btop; do command -v $c >/dev/null || fail "$c went with eza"; done
ok module $T $NEW --uninstall; snapshot after; same before after

echo "--- the name bat is taken: that program stays, and does not pass for this one"
as_dev 'mkdir -p ~/.local/bin; printf "#!/bin/bash\necho mine\n" >~/.local/bin/bat; chmod +x ~/.local/bin/bat'; snapshot own
ok module $T bat; has "the command is batcat here"; ok module $T bat --uninstall; snapshot after; same own after; rm -r $H/.local/bin

echo "--- here before kickstart: left alone, no line, no link"
apt-get install -y -qq $NEW >/dev/null 2>&1; snapshot own
ok module $T $NEW; has "bat already installed"; lacks "[INSTALL]"; for c in $NEW; do [[ ! -s $STATE/items/terminal-$c ]] || fail "$c was recorded"; done
ok module $T $NEW --uninstall; has "before kickstart"; snapshot after; same own after
ok module $T $NEW --uninstall; has "eza was not installed by kickstart"; snapshot after; same own after
apt-get purge -y -qq $NEW >/dev/null 2>&1; apt-get autoremove --purge -y -qq >/dev/null 2>&1; hash -r

echo "--- zoxide in a new zsh, before and after the zsh item"
need zsh git
in_zsh() { as_dev "script -qec 'zsh -i -c \"$1\"' /dev/null"; }
ok item terminal-zoxide zoxide; echo "$LINE" | cmp - $H/.zshrc || fail ".zshrc is not the one line"
in_zsh 'cd /usr/share && cd / && z share && pwd' | grep -q /usr/share || fail "z does not go to a folder"
ok item shell-zsh zsh; cmp $H/.zshrc /src/modules/shell/zshrc.template || fail "a ~/.zshrc with only zoxide's line was kept"
in_zsh 'cd /usr/share && cd / && z share && pwd' | grep -q /usr/share || fail "z does not work with the template"
in_zsh 'alias' | grep -E '^(ls|cat|cd)=.*(eza|bat|zoxide)' && fail "an alias over ls, cat or cd"
ok item terminal-zoxide zoxide --uninstall; hash -r; [[ -f $H/.zshrc ]] || fail ".zshrc went with zoxide"
[[ -z "$(in_zsh true | tr -d '\r' | sed 's/\x1b[^a-zA-Z]*[a-zA-Z]//g' | grep -i 'not found\|error')" ]] || fail "a new zsh complains without zoxide"
ok item shell-zsh zsh --uninstall; [[ ! -e $H/.zshrc && ! -e $STATE ]] || { ls -la $H; fail ".zshrc or a record is left"; }
rm -rf $H/.local/share/zoxide $H/.z* $H/.cache; rmdir $H/.local/share $H/.local 2>/dev/null || true

echo "--- fzf and zoxide share a ~/.zshrc that kickstart made; it goes with the last of them"
for order in "shell-fzf:fzf terminal-zoxide:zoxide" "terminal-zoxide:zoxide shell-fzf:fzf"; do
    read -r one two <<<"$order"; snapshot own
    ok item ${one%:*} ${one#*:}; ok item ${two%:*} ${two#*:}; [[ $(wc -l <$H/.zshrc) == 2 ]] || { cat $H/.zshrc; fail "not the two lines"; }
    ok item ${one%:*} ${one#*:} --uninstall; [[ $(wc -l <$H/.zshrc) == 1 ]] || fail "$one took the line of $two"
    ok item ${two%:*} ${two#*:} --uninstall; snapshot after; same own after
done

echo "--- a ~/.zshrc that zoxide made and the user went on with"
ok module $T zoxide; as_dev 'echo "alias mine=1" >>~/.zshrc'; ok module $T zoxide --uninstall
[[ "$(cat $H/.zshrc)" == "alias mine=1" ]] || { ls -la $H; fail ".zshrc is not the user's lines"; }
! compgen -G "$H/.zshrc.bak-*" || fail "a copy nobody needs"; rm $H/.zshrc

echo "--- a ~/.zshrc of the user's own"
as_dev 'echo "alias mine=1" >~/.zshrc'; snapshot own
ok module $T zoxide; [[ "$(tail -n 1 $H/.zshrc)" == "$LINE" ]] || fail "no line at the end"
ok module $T zoxide --uninstall; snapshot after; same own after
ok module $T zoxide; as_dev 'echo "alias later=1" >>~/.zshrc'; ok module $T zoxide --uninstall
[[ "$(cat $H/.zshrc)" == $'alias mine=1\nalias later=1' ]] || { cat $H/.zshrc; fail "not the user's lines"; }
as_dev "echo 'eval \"\$(zoxide init zsh)\"' >~/.zshrc"; ok module $T zoxide; [[ $(grep -c 'zoxide init' $H/.zshrc) == 1 ]] || fail "a second line"
ok module $T zoxide --uninstall; grep -q '^command -v zoxide >/dev/null && eval' $H/.zshrc || { cat $H/.zshrc; fail "their line would complain now"; }
echo "all good"
