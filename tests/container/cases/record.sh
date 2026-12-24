. /src/tests/container/assert.sh
# The record in lib.sh, with a module made for this case.

need ncdu && apt-get purge -y -qq ncdu >/dev/null
mkdir -p /tmp/modules/fake
cat >/tmp/modules/fake/install.sh <<'MODULE'
#!/bin/bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"
parse_update_flag "$@"
A="${_CLEAN_ARGS[0]:-a}"
open_record "$A"
undo_setting() { echo "$2" >/tmp/setting; }
if [[ "$UNINSTALL" == true ]]; then
    if has_record; then undo_recorded; else echo "the old way"; fi
    exit
fi
rm -f /tmp/ours-$A; printf 'ours %s\n' "$A" >/tmp/ours-$A
case "$A" in
    a)
        put_file /tmp/ours-a /etc/fake/deep/own.conf 644
        put_file /tmp/ours-a /etc/hosts.fake 644
        [[ ! -e /tmp/stop ]] || exit 9
        put_file /tmp/ours-a "$HOME/.fakerc" 600
        put_link /etc/hostname /usr/local/bin/fake
        add_line /etc/fake.lines "added by kickstart"
        record setting color "$(cat /tmp/setting)"; echo grey >/tmp/setting
        pkg_install ncdu ;;
    byobu | tmux) pkg_install "$A" ;;
    git-lfs) ensure_cmd git; pkg_install git-lfs ;;
    git) ensure_cmd git ;;
    init) pkg_install systemd-sysv ;;
    own) ensure_cmd curl; put_file /tmp/ours-own "$HOME/.fakerc" 600 ;;
    tab) put_file /tmp/ours-tab "/etc/a"$'\t'"b" 644 ;;
esac
close_record
MODULE
F=fake/install.sh; R=/home/dev/.local/state/kickstart; I=$R/items
fresh() { echo mine >/etc/hosts.fake; printf 'one\nadded by\n' >/etc/fake.lines; echo blue >/tmp/setting; chmod 666 /tmp/setting; }
fresh; chmod 666 /tmp/setting

echo "--- each line is there before its change"
cat >/usr/local/bin/install <<'STUB'
#!/bin/bash
grep -qF "${@: -1}" /home/dev/.local/state/kickstart/items/* || echo "NOT RECORDED: ${*: -1}" >>/tmp/late
exec /usr/bin/install "$@"
STUB
chmod +x /usr/local/bin/install; touch /tmp/late; chmod 666 /tmp/late
ok module $F; rm /usr/local/bin/install; [[ ! -s /tmp/late ]] || { cat /tmp/late; fail "changed before it was recorded"; }
printf 'dir\t/etc/fake\ndir\t/etc/fake/deep\nfile\t/etc/fake/deep/own.conf\t-\nfile\t/etc/hosts.fake\t/etc/hosts.fake.bak-kickstart\nfile\t/home/dev/.fakerc\t-\nfile\t/usr/local/bin/fake\t-\nline\t/etc/fake.lines\tadded by kickstart\nsetting\tcolor\tblue\npackage\tapt\tncdu\n' >/tmp/want
diff /tmp/want $I/a || fail "the record is not what the contract says"
[[ "$(stat -c '%a %U' $R $I $I/a $R/written | tr '\n' ' ')" == "700 dev 700 dev 600 dev 600 dev " ]] || fail "modes: $(stat -c '%a %U' $R $I $I/a)"
ok module $F --uninstall; rm /etc/hosts.fake /etc/fake.lines

echo "--- twice: nothing is recorded twice, and uninstall is exact"
fresh; snapshot before; ok module $F; cp $I/a /tmp/once
apt-get purge -y -qq ncdu >/dev/null; ok module $F; command -v ncdu >/dev/null; diff /tmp/once $I/a || fail "the second run changed the record"
[[ "$(cat /tmp/setting)" == grey ]]; ok module $F --uninstall; snapshot after; same before after
[[ "$(cat /tmp/setting)" == blue && ! -e $R && ! -e /etc/fake ]] || fail "setting, state or folder left"
ok module $F --uninstall; has "the old way"; snapshot after; same before after

echo "--- an install that stopped half way"
touch /tmp/stop; ko module $F; rm /tmp/stop; grep -q mine /etc/hosts.fake && fail "it did not get that far"
ok module $F --uninstall; snapshot after; same before after

echo "--- stopped between the record and the change: the file is still the user's"
su dev -c "mkdir -p $I; printf 'file\t/etc/hosts.fake\t/etc/hosts.fake.bak-kickstart\nfile\t/etc/nothing\t-\npackage\tapt\tncdu\n' >$I/a"
ok module $F --uninstall; snapshot after; same before after

echo "--- edits of the user after the install are kept as copies"
ok module $F; echo 'my edit' >>/etc/hosts.fake; echo 'my edit' >>/home/dev/.fakerc; echo 'my line' >>/etc/fake.lines
ok module $F --uninstall; has "moved aside"
grep -q 'my edit' /etc/hosts.fake.bak-2* && grep -q 'my edit' /home/dev/.fakerc.bak-2* || fail "an edit is lost"
[[ "$(cat /etc/hosts.fake)" == mine && "$(tail -n 1 /etc/fake.lines)" == "my line" && ! -e /home/dev/.fakerc ]] || fail "not as before"
rm /etc/hosts.fake.bak-2* /home/dev/.fakerc.bak-2*; fresh
echo own >/home/dev/.fakerc; chown dev: /home/dev/.fakerc; ok module $F; echo 'my edit' >>/home/dev/.fakerc; ok module $F; ok module $F --uninstall
[[ "$(cat /home/dev/.fakerc)" == own ]] && grep -q 'my edit' /home/dev/.fakerc.bak-2* || fail "the original or the edit is lost"
rm /home/dev/.fakerc*; snapshot after; same before after

echo "--- a link of the user's comes back, and what it points to is never written"
for to in dotfile nowhere; do
    as_dev "echo mine >~/dotfile; ln -sfn ~/$to ~/.fakerc"; snapshot linked
    ok module $F; [[ ! -L /home/dev/.fakerc ]] || fail "still the link"; ok module $F --uninstall; snapshot after; same linked after
done
rm /home/dev/.fakerc /home/dev/dotfile

echo "--- what cannot be taken back stays in the record"
ok module $F; printf '#!/bin/bash\n[[ "$1" == remove ]] && exit 100\nexec /usr/bin/apt-get "$@"\n' >/usr/local/bin/apt-get; chmod +x /usr/local/bin/apt-get
ko module $F --uninstall; has "uninstall can be run again"; [[ -f $I/a ]] || fail "the record is gone"
rm /usr/local/bin/apt-get; ok module $F --uninstall; snapshot after; same before after

echo "--- packages: the user's stay, dependencies go, a shared one goes with the last item"
apt-get install -y -qq ncdu >/dev/null 2>&1; snapshot own; ok module $F; grep -q ncdu $I/a && fail "ncdu was the user's"; ok module $F --uninstall; snapshot after; same own after
apt-get purge -y -qq ncdu >/dev/null 2>&1; snapshot before
ok module $F byobu; ok module $F tmux; [[ -f $I/tmux ]]; ok module $F byobu --uninstall; ok module $F tmux --uninstall; snapshot after; same before after
ok module $F git; ok module $F git-lfs; grep -q $'apt\tgit$' $I/git-lfs || fail "git-lfs does not say that it uses git"
ok module $F git --uninstall; has "git stays"; command -v git-lfs >/dev/null || fail "git-lfs went with git"
ok module $F git-lfs --uninstall; snapshot after; same before after "$KEPT_BY_APT"
ok module $F git; apt-get install -y -qq git-lfs >/dev/null 2>&1; ok module $F git --uninstall; grep -qE "stays, needed by git-lfs: (.* )?git( |$)" <<<"$OUT" || fail "git does not stay"; command -v git-lfs >/dev/null || fail "the user's git-lfs went too"
apt-get autoremove --purge -y -qq git-lfs git >/dev/null 2>&1; snapshot before
ok module $F tmux; ok module $F byobu; ok module $F tmux --uninstall; has "stays, needed by byobu: "; command -v tmux >/dev/null || fail "tmux went"; ok module $F byobu --uninstall; snapshot after; same before after "$KEPT_BY_APT"

if grep -q 26.04 /etc/os-release; then
    echo "--- a package that Ubuntu marks as protected stays, with what it needs"
    ok module $F init; grep -q $'apt\tsystemd-sysv$' $I/init && fail "it is on the list to remove"
    ok module $F init --uninstall; has "stays, needed by"; command -v init >/dev/null || fail "init is gone"
fi

echo "--- update without a record, and refusals"
ok module $F own --update; [[ ! -e $R ]] || fail "half a record hides that an older release was here"; rm /home/dev/.fakerc
ko module $F tab; has "cannot be recorded"; compgen -G '/etc/a*b' && fail "it was written"
ko as_dev "KICKSTART_STATE_DIR=here bash /tmp/modules/$F"; code 3
ko as_dev "KICKSTART_ID=../../x bash /tmp/modules/$F"; code 3
ok module $F own; chown root: $I/own; ko module $F own --uninstall; code 3; has "belongs to another user"; chown dev: $I/own
ko as_dev "sudo KICKSTART_STATE_DIR=$R bash /tmp/modules/$F own --uninstall"; code 3; has "belongs to another user"; ok module $F own --uninstall
ok as_dev "sudo KICKSTART_STATE_DIR=/var/lib/kickstart KICKSTART_ID=named bash /tmp/modules/$F own"
[[ "$(stat -c '%a %U' /var/lib/kickstart /var/lib/kickstart/items /var/lib/kickstart/items/named | tr '\n' ' ')" == "755 root 755 root 644 root " ]] || fail "status cannot read root's record"
echo "all good"
