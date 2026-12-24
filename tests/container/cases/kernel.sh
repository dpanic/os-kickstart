. /src/tests/container/assert.sh
# systemctl, udevadm, modprobe and sysctl need a booted system of their own: stubs. So this case
# proves the files, not the running kernel. The CPU pin itself: tests/kernel/cpu-governor-test.sh.

need systemd libpam-systemd udev
stub systemctl udevadm modprobe
cat >/usr/local/bin/sysctl <<'STUB'
#!/bin/bash
echo "$*" >>/tmp/sysctl.log
[[ "$1" == -w && -e /tmp/sysctl-fails ]] && exit 1
[[ "$1" == -n ]] && echo 0
exit 0
STUB
chmod +x /usr/local/bin/sysctl; touch /tmp/sysctl.log; chmod 666 /tmp/sysctl.log
echo '@dba hard memlock unlimited' >>/etc/security/limits.conf
printf 'net.ipv4.ip_forward=1\n' >>/etc/sysctl.conf
echo '# my own rule' >/etc/udev/rules.d/60-scheduler.rules
mkdir -p /etc/systemd/user.conf.d; printf '[Manager]\nDefaultLimitRTPRIO=1\n' >/etc/systemd/user.conf.d/10-rtprio.conf
K=kernel/optimize.sh
tar -C / -cf /root/etc.tar etc/security etc/sysctl.conf etc/sysctl.d etc/udev etc/systemd etc/pam.d etc/modules-load.d
fresh() { (cd /etc && rm -rf security sysctl.conf sysctl.d udev systemd pam.d modules-load.d); rm -rf /var/lib/kickstart /home/dev/.local; tar -C / -xf /root/etc.tar; : >/tmp/sysctl.log; }

snapshot before
for c in sysctl ipv6 limits scheduler autotune cpufreq; do
    echo "--- $c: twice, then uninstall"
    ok module $K $c; snapshot once; ok module $K $c; snapshot twice; same once twice
    diff /tmp/before.sum /tmp/twice.sum >/dev/null && fail "$c changed nothing"
    ok module $K $c --uninstall; snapshot after; same before after
done

echo "--- all without arguments leaves IPv6 alone; uninstall of all is clean"
ok module $K; [[ ! -e /etc/sysctl.d/91-kickstart-no-ipv6.conf ]] || fail "IPv6 went off unasked"
grep -rq 'net.ipv6\|^net.ipv4.tcp_mem' /etc/sysctl.d/90-kickstart.conf && fail "IPv6 or tcp_mem in the sysctl file"
grep -q 'ip_forward=1' /etc/sysctl.conf || fail "sysctl.conf was touched"
ok module $K --uninstall; snapshot after; same before after

echo "--- ipv6"
: >/tmp/sysctl.log; ok module $K ipv6; grep -q 91-kickstart-no-ipv6.conf /tmp/sysctl.log || fail "not applied at once"
ok module $K ipv6 --uninstall; has "IPv6 is on again"; grep -q 'all.disable_ipv6=0' /tmp/sysctl.log || fail "not on at once"
ok module $K ipv6; touch /tmp/sysctl-fails; ok module $K ipv6 --uninstall; has "back after a reboot"; rm /tmp/sysctl-fails
ko as_dev "SSH_CONNECTION='2001:db8::7 5000 2001:db8::1 22' bash /tmp/modules/$K ipv6"; refused "connected over IPv6"
snapshot after; same before after

echo "--- limits: no more than the kernel takes (24.04 has fs.nr_open 1048576)"
mkdir -p /tmp/proc/sys/fs; echo 1048576 >/tmp/proc/sys/fs/nr_open
ok as_dev "KICKSTART_PROC=/tmp/proc bash /tmp/modules/$K limits"; has "no more than 1048576"
grep -q '^\* hard nofile 1048576' /etc/security/limits.conf; grep -q '^DefaultLimitNOFILE=1048576' /etc/systemd/system.conf
ok module $K limits; [[ $(grep -c ^DefaultLimitNOFILE /etc/systemd/system.conf) == 1 ]] || fail "limit written twice"
echo '@me hard nofile 5' >>/etc/security/limits.conf; ok module $K limits
grep -lq '@me' /etc/security/limits.conf.bak-2* || fail "the user's later edit is lost"
rm /etc/security/limits.conf.bak-2*; ok module $K limits --uninstall; snapshot after; same before after

echo "--- from v1.11.0, everything twice (that destroyed the limits backup)"
fresh; ok old_module $K sysctl scheduler autotune cpufreq; ok old_module $K sysctl limits
grep -q 'moved to' /etc/sysctl.conf || fail "v1.11.0 should have replaced sysctl.conf"
ok module $K; has "earlier releases turned IPv6 off"
grep -q 'ip_forward=1' /etc/sysctl.conf || fail "sysctl.conf did not come back"
! grep -q ipv6 /etc/sysctl.d/90-kickstart.conf || fail "IPv6 still in the sysctl file"; [[ -e /var/lib/kickstart/cpu-governor && ! -s /var/lib/kickstart/cpu-governor ]] || fail "no mark for the unknown governor"
grep -q 'rotational}=="0"' /etc/udev/rules.d/60-scheduler.rules
ok module $K --uninstall; snapshot after
# v1.11.0 kept no copy of the scheduler rule.
same before after '/etc/udev/rules.d/60-scheduler.rules'; [[ ! -e /etc/udev/rules.d/60-scheduler.rules ]] || fail "scheduler rule left"
fresh; ok old_module $K limits; ok old_module $K limits; ok module $K limits --uninstall; has "Your original is gone"
! grep -qvE '^#' /etc/security/limits.conf || fail "kickstart's limits are still there"
! grep -rq KICKSTART /etc/pam.d /etc/systemd || fail "lines left in PAM or systemd"

echo "--- uninstall straight from v1.11.0"
fresh; ok old_module $K; ok module $K --uninstall; has "IPv6 is on again"; snapshot after; same before after '60-scheduler.rules'

echo "--- from v1.12.0: straight uninstall, and taken over by this release"
fresh; ok last_module $K; ok module $K --uninstall; snapshot after; same before after
fresh; ok last_module $K; ok module $K; ok module $K --uninstall; snapshot after; same before after
[[ ! -e /var/lib/kickstart && ! -e /home/dev/.local/state/kickstart ]] || fail "state is left"

echo "--- cpu-freq-cap.service of the user is turned off, and on again at the end"
echo '[Service]' >/etc/systemd/system/cpu-freq-cap.service; printf '#!/bin/bash\necho "$*" >>/tmp/systemctl.log; [[ "$1" != is-enabled ]] || echo enabled\n' >/usr/local/bin/systemctl; touch /tmp/systemctl.log; chmod 666 /tmp/systemctl.log
ok module $K cpufreq; grep -q 'disable --now cpu-freq-cap' /tmp/systemctl.log; : >/tmp/systemctl.log
ok module $K cpufreq --uninstall; tail -n 2 /tmp/systemctl.log | grep -q 'enable --now cpu-freq-cap' || fail "it stayed off"
grep -n 'disable --now kickstart-cpu-governor' /tmp/systemctl.log >/dev/null || fail "the service was not stopped"
echo "all good"
