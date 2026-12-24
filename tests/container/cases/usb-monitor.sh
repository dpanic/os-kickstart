. /src/tests/container/assert.sh
. /src/tests/apparmor/container.sh

need python3 udev
apparmor_stubs
snapshot before
hook=https://chat.example.com/hooks/SECRET123
monitor() { as_dev "sudo bash /tmp/modules/usb/monitor.sh $*" >/tmp/out 2>&1; }
state=/var/lib/usb-monitor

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

monitor --uninstall || { cat /tmp/out; fail "uninstall failed without a webhook"; }
[[ ! -e $state ]] || fail "$state is still there"
snapshot after
same before after

echo 000 >/tmp/http-code
monitor "$hook" || { cat /tmp/out; fail "install failed on an unreachable webhook"; }
file_has /tmp/out "webhook test: FAILED (HTTP 000)"
file_has /tmp/out "USB Monitor setup complete"
