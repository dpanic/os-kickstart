. /src/tests/container/assert.sh
. /src/tests/apparmor/container.sh

need apparmor apparmor-utils systemd
apparmor_stubs
hook=https://chat.example.com/hooks/SECRET123
setup() { as_dev "sudo bash /tmp/modules/apparmor/setup.sh $*" >/tmp/out 2>&1; }
remind=/usr/local/bin/apparmor-remind.sh
timer=/etc/systemd/system/apparmor-enforce.timer
state=/var/lib/apparmor-setup

stubs=$(unconfined)
[[ $stubs -gt 50 ]] || fail "expected Ubuntu's unconfined stubs, found $stubs"
snapshot before

echo "== refusals"
refuses_without_address apparmor/setup.sh

echo "== setup"
setup "$hook" || { cat /tmp/out; fail "setup failed"; }
file_has /tmp/out "AppArmor setup complete"
file_lacks /tmp/out SECRET123
[[ "$(unconfined)" == "$stubs" ]] || fail "setup took unconfined from $((stubs - $(unconfined))) stubs"
file_has /etc/apparmor.d/nvidia_modprobe "profile nvidia_modprobe flags=(complain)"
all_parse
secret $state/webhook-url
file_lacks $remind SECRET123
due="$(sed -n 's/^OnCalendar=//p' $timer)"
days=$(( ($(date -d "$due" +%s) - $(date +%s) + 43200) / 86400 ))
[[ $days == 30 ]] || fail "the reminder is due in $days days"
file_has $timer "Persistent=true"
systemd-analyze calendar "$due" >/dev/null || fail "systemd rejects the date $due"
systemd-analyze verify $timer || fail "systemd rejects the timer"

echo "== again: same date, unless --update"
sed -i "s/^OnCalendar=.*/OnCalendar=$(date -d '+7 days' '+%Y-%m-%d %H:%M:%S')/" $timer
sum=$(sha256sum $timer)
setup || { cat /tmp/out; fail "second setup failed without a webhook"; }
file_has /tmp/out "AppArmor setup complete"
[[ "$(sha256sum $timer)" == "$sum" ]] || fail "the second setup moved the date"
[[ "$(unconfined)" == "$stubs" ]] || fail "the second setup changed the stubs"
setup --update || { cat /tmp/out; fail "update failed without a webhook"; }
[[ "$(sha256sum $timer)" != "$sum" ]] || fail "--update kept the date"
[[ "$(cat $state/webhook-url)" == "$hook" ]] || fail "the webhook address was lost"

echo "== the reminder and its two commands"
bash $remind >/dev/null
file_has /tmp/posts "--enforce"
file_lacks /tmp/posts "aa-enforce"
$remind --enforce >/dev/null
file_has /etc/apparmor.d/nvidia_modprobe "profile nvidia_modprobe {"
[[ "$(unconfined)" == "$stubs" ]] || fail "--enforce changed the stubs"
$remind --complain >/dev/null
file_has /etc/apparmor.d/nvidia_modprobe "profile nvidia_modprobe flags=(complain)"
[[ "$(unconfined)" == "$stubs" ]] || fail "--complain changed the stubs"
sed -i 's/^AUTO_ENFORCE=.*/AUTO_ENFORCE="1"/' $remind
bash $remind >/dev/null
file_has /etc/apparmor.d/nvidia_modprobe "profile nvidia_modprobe {"
[[ "$(unconfined)" == "$stubs" ]] || fail "auto-enforce changed the stubs"
$remind --complain >/dev/null
posts_are_json
sed -i 's/^AUTO_ENFORCE=.*/AUTO_ENFORCE="0"/' $remind
address_hidden "$hook"
takes_address_from_environment apparmor/setup.sh $state/webhook-url

echo "== uninstall"
setup --uninstall || { cat /tmp/out; fail "uninstall failed"; }
[[ ! -e $state && ! -e /var/lib/kickstart ]] || fail "$state or the record is still there"
snapshot after
same before after

echo "== a machine set up by v1.12.0: uninstall, and an update in between"
for u in "" --update; do
    bash /old/v1.12.0/modules/apparmor/setup.sh "$hook" >/tmp/out 2>&1 || { cat /tmp/out; fail "v1.12.0 failed"; }
    [[ -z "$u" ]] || setup $u || { cat /tmp/out; fail "update failed"; }
    setup --uninstall || { cat /tmp/out; fail "uninstall failed"; }
    [[ ! -e $state ]] || fail "$state of v1.12.0 is still there"
    snapshot after; same before after
done

echo "== overrides of the user's come back; apparmor-utils goes when kickstart brought it"
echo '# mine' >/etc/apparmor.d/local/desktop-icons-ng
apt-get purge -y -qq apparmor-utils >/dev/null 2>&1; apt-get autoremove --purge -y -qq >/dev/null 2>&1; snapshot own
setup "$hook" || { cat /tmp/out; fail "setup failed"; }
file_has /etc/apparmor.d/local/desktop-icons-ng pivot_root
setup --uninstall || { cat /tmp/out; fail "uninstall failed"; }
snapshot after; same own after "$KEPT_BY_APT"
need apparmor-utils; rm /etc/apparmor.d/local/desktop-icons-ng

echo "== a profile edited while learning keeps the edit; one the user disabled stays disabled"
ln -s /etc/apparmor.d/plasmashell /etc/apparmor.d/disable/plasmashell
setup "$hook" || { cat /tmp/out; fail "setup failed"; }
file_lacks /etc/apparmor.d/plasmashell "complain"
sed -i 's|^profile nvidia_modprobe .*|&\n  /etc/hostname r,|' /etc/apparmor.d/nvidia_modprobe
setup --uninstall || { cat /tmp/out; fail "uninstall failed"; }
file_has /etc/apparmor.d/nvidia_modprobe "/etc/hostname r,"
file_lacks /etc/apparmor.d/nvidia_modprobe complain
[[ -L /etc/apparmor.d/disable/plasmashell ]] || fail "uninstall enabled a disabled profile"

echo "== a webhook that does not answer is not a failed setup"
echo 000 >/tmp/http-code
setup "$hook" || { cat /tmp/out; fail "setup failed on an unreachable webhook"; }
file_has /tmp/out "AppArmor setup complete"
file_has /tmp/out "webhook test: FAILED (HTTP 000)"
setup --uninstall

echo "== aa-complain that stops early is said, with numbers"
printf 'profile broken /usr/bin/broken flags=(a) flags=(b) {\n}\n' >/etc/apparmor.d/zz-broken
ko as_dev "sudo bash /tmp/modules/apparmor/setup.sh $hook"; lacks "AppArmor setup complete"
reason | grep -qE 'NOT complete: [0-9]+ of [0-9]+ profile files' || fail "the reason has no numbers: $(reason)"
rm /etc/apparmor.d/zz-broken
setup --uninstall
