. /src/tests/container/assert.sh
. /src/tests/apparmor/container.sh

need python3 udev
apparmor_stubs
snapshot before
hook=https://chat.example.com/hooks/SECRET123
monitor() { as_dev "sudo bash /tmp/modules/usb/monitor.sh $*" >/tmp/out 2>&1; }
state=/var/lib/usb-monitor

refuses_without_address usb/monitor.sh
monitor "$hook" || { cat /tmp/out; fail "install failed"; }
file_lacks /tmp/out SECRET123
secret $state/webhook-url
echo 1234:abcd >>$state/allow
monitor --update || { cat /tmp/out; fail "update failed without a webhook"; }
monitor || { cat /tmp/out; fail "second install failed without a webhook"; }
[[ "$(cat $state/webhook-url)" == "$hook" ]] || fail "the webhook address was lost"
file_has $state/allow 1234:abcd

plug() {
    USB_MONITOR_DETACHED=1 ACTION=add SUBSYSTEM=usb DEVTYPE=usb_device \
        ID_VENDOR_ID="$1" ID_MODEL_ID="$2" ID_VENDOR='Evil "Corp"' bash /usr/local/bin/usb-monitor-alert.sh
}
: >/tmp/posts
plug 1234 abcd
[[ ! -s /tmp/posts ]] || fail "an allowed device raised an alert"
plug dead beef
file_has /tmp/posts dead:beef
bash /usr/local/bin/usb-monitor-digest.sh
file_has /tmp/posts "USB Monitor digest"
posts_are_json
address_hidden "$hook"
takes_address_from_environment usb/monitor.sh $state/webhook-url

[[ "$(stat -c '%a %U' /var/lib/kickstart/items/usb-monitor)" == "644 root" ]] || fail "no record that status can read"
grep -rq SECRET123 /var/lib/kickstart && fail "the webhook address is in the record"
monitor --uninstall || { cat /tmp/out; fail "uninstall failed without a webhook"; }
[[ ! -e $state && ! -e /var/lib/kickstart ]] || fail "$state or the record is still there"
file_has "$(ls $state-allow.bak-*)" 1234:abcd
rm $state-allow.bak-*; snapshot after
same before after
monitor "$hook"; monitor --uninstall; snapshot after; same before after

echo "== a machine set up by v1.12.0: uninstall, and an update in between"
for u in "" --update; do
    bash /old/v1.12.0/modules/usb/monitor.sh "$hook" >/dev/null 2>&1
    [[ -z "$u" ]] || monitor $u || { cat /tmp/out; fail "update failed"; }
    monitor --uninstall || { cat /tmp/out; fail "uninstall failed"; }
    [[ ! -e $state ]] || fail "$state of v1.12.0 is still there"
    snapshot after; same before after
done

echo 000 >/tmp/http-code
monitor "$hook" || { cat /tmp/out; fail "install failed on an unreachable webhook"; }
file_has /tmp/out "webhook test: FAILED (HTTP 000)"
file_has /tmp/out "USB Monitor setup complete"
