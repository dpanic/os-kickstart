. /src/tests/container/assert.sh
# A real sshd runs here; only systemctl is replaced, by one that starts and stops it. So a restart
# under systemd and the ssh.socket path are not what this case proves.

need openssh-server openssh-client sshpass
cat >/usr/local/bin/systemctl <<'STUB'
#!/bin/bash
echo "$*" >>/tmp/systemctl.log
[[ "$1" == is-active ]] && { [[ "$*" == *ssh.socket* ]] && exit 3; pgrep -xo sshd >/dev/null; exit; }
[[ "$1" == cat ]] && exit 0
if [[ "$1" == *restart ]]; then
    [[ -e /tmp/restart-fails ]] && { rm /tmp/restart-fails; exit 1; }
    pkill -x sshd; sleep 0.3
    mkdir -p /run/sshd && /usr/sbin/sshd
fi
STUB
chmod +x /usr/local/bin/systemctl
ssh-keygen -q -t ed25519 -N '' -f /root/k
ssh-keygen -q -t ed25519 -N '' -f /root/other
O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR"
by_key() { ssh $O -o BatchMode=yes -i "${3:-/root/k}" -p "$1" "$2@127.0.0.1" true; }
by_password() { sshpass -p dev ssh $O -o PubkeyAuthentication=no -p "$1" dev@127.0.0.1 true; }
give_key() { install -d -m 700 -o dev -g dev /home/dev/.ssh; install -m 600 -o dev -g dev /root/k.pub /home/dev/.ssh/authorized_keys; }
D=/etc/ssh/sshd_config.d
cp -a /etc/ssh /root/ssh-fresh
fresh() {
    rm -rf /etc/ssh /home/dev/.ssh /root/.ssh /home/dev/.local/state/kickstart; cp -a /root/ssh-fresh /etc/ssh
    mkdir -p /run/sshd "$D"; systemctl restart ssh
}
effective() { sshd -T -C user=dev,host=x,addr=203.0.113.1 | grep -Ex "$1" >/dev/null || fail "sshd does not say: $1"; }

echo "--- no key: refuses and changes nothing"
fresh; pkill -x sshd; rm -rf /run/sshd
snapshot before
ko module sshd/setup.sh; refused "no account that may log in over SSH has a usable key"; has "Nothing was changed"; lacks "password login off"
snapshot after; same before after

echo "--- keys that would not let anyone in"
fresh; mkdir -m 700 /root/.ssh
echo "command=\"echo Please login as ubuntu\" $(cat /root/k.pub)" >/root/.ssh/authorized_keys
ko module sshd/setup.sh; code 3
give_key; sed -i 's/^/expiry-time="20200101" /' /home/dev/.ssh/authorized_keys; ko module sshd/setup.sh; code 3
give_key; sed -i 's/^/#/' /home/dev/.ssh/authorized_keys; ko module sshd/setup.sh; code 3
give_key; chmod 666 /home/dev/.ssh/authorized_keys; ko module sshd/setup.sh; code 3; has "ignored by sshd"
give_key; echo 'AllowUsers root' >$D/20-allow.conf; ko module sshd/setup.sh; code 3
give_key; echo 'AuthenticationMethods publickey,password' >$D/20-allow.conf; ko module sshd/setup.sh; code 3
[[ ! -e $D/00-kickstart.conf ]] || fail "the drop-in was written"

echo Nonsense >$D/20-allow.conf; ko module sshd/setup.sh; refused "sshd already refuses its present settings"

echo "--- connected over SSH without a key of one's own, while root has one"
fresh; install -d -m 700 /root/.ssh; cp /root/k.pub /root/.ssh/authorized_keys
ko as_dev "SSH_CONNECTION='198.51.100.7 5000 192.0.2.9 22' bash /tmp/modules/sshd/setup.sh"
refused "you are connected over SSH as dev"

echo "--- key in the place sshd is told to look, own port and AllowUsers stay"
fresh; mkdir -p /etc/ssh/keys; cp /root/k.pub /etc/ssh/keys/dev
printf 'Port 2222\nAuthorizedKeysFile /etc/ssh/keys/%%u\n' >$D/10-own.conf; echo 'AllowUsers dev' >$D/20-allow.conf
systemctl restart ssh; by_password 2222 || fail "the password does not work before the test"
snapshot before
ok module sshd/setup.sh; has "password login off"
effective "port 2222"; effective "allowusers dev"; effective "passwordauthentication no"
by_key 2222 dev || fail "the key does not work"
! by_password 2222 || fail "the password still works"
! by_key 2222 dev /root/other 2>/dev/null || fail "any key works"
snapshot once; ok module sshd/setup.sh; snapshot twice; same once twice
same before twice '00-kickstart.conf|/state/kickstart/'
ok module sshd/setup.sh --uninstall; snapshot after; same before after
by_password 2222 || fail "the password does not work after uninstall"
ok module sshd/setup.sh --uninstall; has "nothing to revert"

echo "--- sshd_config without Include, and with password login on at the top"
fresh; give_key; printf 'Port 2200\nPasswordAuthentication yes\nUsePAM yes\n' >/etc/ssh/sshd_config; systemctl restart ssh
echo 'PermitRootLogin yes' >$D/50-not-read.conf
snapshot before
ok module sshd/setup.sh; ! by_password 2200 || fail "the password still works"; by_key 2200 dev
effective "permitrootlogin (without|prohibit)-password"
ok module sshd/setup.sh; [[ $(grep -c Include /etc/ssh/sshd_config) == 1 ]] || fail "Include added twice"
ok module sshd/setup.sh --uninstall; snapshot after; same before after

echo "--- edits in kickstart's file are kept as a copy; no folder for it, before and after"
fresh; give_key; rm -r $D; snapshot before
ok module sshd/setup.sh; echo '# my note' >>$D/00-kickstart.conf
ok module sshd/setup.sh --uninstall; grep -q 'my note' $D/00-kickstart.conf.bak-* || fail "the edit is lost"
rm $D/00-kickstart.conf.bak-*; snapshot after; same before after
fresh; give_key; rm -r $D; ok module sshd/setup.sh; ok module sshd/setup.sh --uninstall; [[ ! -e $D ]] || fail "$D is left"

echo "--- a machine set up by v1.12.0: uninstall, also with a second install in between"
for again in "" yes; do
    fresh; give_key; snapshot before; ok last_module sshd/setup.sh; [[ -z "$again" ]] || ok module sshd/setup.sh
    ok module sshd/setup.sh --uninstall; snapshot after; same before after; by_password 22 || fail "the password does not work after uninstall"
done

echo "--- a Match block of the user keeps passwords for some: said, not hidden"
fresh; give_key; printf 'Match User root\n  PasswordAuthentication yes\n' >>/etc/ssh/sshd_config
ok module sshd/setup.sh; has "password login is off, except for"; lacks "password login off, checked"

echo "--- a failed restart is reported and undone"
fresh; give_key; snapshot before; touch /tmp/restart-fails
ko module sshd/setup.sh; code 1; [[ "$(reason)" == *"did not restart"* ]] || fail "the last error is not the reason"; lacks "password login off"
snapshot after; same before after; by_password 22 || fail "the old settings are not back"
# On a machine that v1.12.0 has hardened, that is what it goes back to.
ok last_module sshd/setup.sh; snapshot before; touch /tmp/restart-fails; ko module sshd/setup.sh; code 1
snapshot after; same before after; ! by_password 22 || fail "the password works again"

echo "--- from v1.11.0 with a good backup"
fresh; give_key; echo 'AllowUsers dev' >>/etc/ssh/sshd_config; sed -i '1i Port 2222' /etc/ssh/sshd_config
cp /etc/ssh/sshd_config /root/own; systemctl restart ssh
ok old_module sshd/setup.sh; ! by_key 2222 dev 2>/dev/null || fail "v1.11.0 should have moved the port"
ok module sshd/setup.sh; has "your own sshd_config is back"; has "port 22 stays open too"
cmp /etc/ssh/sshd_config /root/own || fail "the original is not back"
[[ ! -e /etc/ssh/sshd_config.bak-kickstart ]] || fail "the old backup stayed"
by_key 2222 dev || fail "the own port is not back"; by_key 22 dev || fail "the port in use was cut off"
effective "allowusers dev"; ! by_password 2222 || fail "the password works"
ok module sshd/setup.sh; by_key 22 dev || fail "the second run cut off port 22"
ok module sshd/setup.sh --uninstall; cmp /etc/ssh/sshd_config /root/own; [[ ! -e $D/00-kickstart.conf ]]

echo "--- from v1.11.0 whose second run destroyed the backup"
fresh; give_key; echo 'AllowUsers dev' >>/etc/ssh/sshd_config; ok old_module sshd/setup.sh; ok old_module sshd/setup.sh
ok module sshd/setup.sh; has "your own sshd_config is gone"
cmp /etc/ssh/sshd_config /usr/share/openssh/sshd_config || fail "not the distribution's default"
by_key 22 dev; ! by_password 22 || fail "the password works"

echo "--- from v1.11.0, no key: stays hardened as it was"
fresh; ok old_module sshd/setup.sh; snapshot before; ko module sshd/setup.sh; code 3; snapshot after; same before after
effective "passwordauthentication no"

echo "--- from v1.11.0, the original let passwords in through a Match block: not brought back"
fresh; give_key; printf 'Match User dev\n  PasswordAuthentication yes\n' >>/etc/ssh/sshd_config; ok old_module sshd/setup.sh
snapshot before; ko module sshd/setup.sh; refused "allows password login for"; snapshot after; same before after

echo "--- uninstall straight from v1.11.0, both kinds"
fresh; cp /etc/ssh/sshd_config /root/own; ok old_module sshd/setup.sh; ok module sshd/setup.sh --uninstall
cmp /etc/ssh/sshd_config /root/own; by_password 22 || fail "the password does not work after uninstall"
fresh; ok old_module sshd/setup.sh; ok old_module sshd/setup.sh; ok module sshd/setup.sh --uninstall
has "is gone"; cmp /etc/ssh/sshd_config /usr/share/openssh/sshd_config
echo "all good"
