. /src/tests/container/assert.sh
. /src/tests/apparmor/container.sh

need python3
apparmor_stubs
snapshot before
hook=https://chat.example.com/hooks/SECRET123
monitor() { as_dev "sudo bash /tmp/modules/apparmor/monitor.sh $*" >/tmp/out 2>&1; }
check=/usr/local/bin/apparmor-monitor.sh
state=/var/lib/apparmor-monitor

echo "== refusals"
refuses_without_address apparmor/monitor.sh

echo "== install, update and again, with the stored webhook"
monitor "$hook" || { cat /tmp/out; fail "install failed"; }
file_lacks /tmp/out SECRET123
secret $state/webhook-url
monitor --update || { cat /tmp/out; fail "update failed without a webhook"; }
monitor || { cat /tmp/out; fail "second install failed without a webhook"; }
[[ "$(cat $state/webhook-url)" == "$hook" ]] || fail "the webhook address was lost"
posts_are_json

echo "== a tamper alert held back by the rate limit goes out later"
changed='{"profiles": {"cupsd": "complain"}}'
echo "$changed" >/tmp/aa-status.json
: >/tmp/posts
date +%s >$state/last-alert
bash $check
file_lacks /tmp/posts "profile state changed"
echo 0 >$state/last-alert
bash $check
file_has /tmp/posts "profile state changed"
: >/tmp/posts
echo 0 >$state/last-alert
bash $check
file_lacks /tmp/posts "profile state changed"

echo "== one whose POST failed goes out later, also next to denials on every run"
echo '{"profiles": {}}' >/tmp/aa-status.json
echo 'kernel: apparmor="DENIED" operation="open" profile="cupsd" name="/x"' >/tmp/journal
echo 0 >$state/last-alert
echo 1 >$state/last-check
for code in 500 000; do
    echo $code >/tmp/http-code
    bash $check || fail "the check failed on HTTP $code"
    [[ "$(cat $state/last-check)" == 1 ]] || fail "denials were marked as sent on HTTP $code"
done
: >/tmp/posts
echo 200 >/tmp/http-code
bash $check
file_has /tmp/posts "profile state changed"
file_lacks /tmp/posts "DENIED"
echo 0 >$state/last-alert
bash $check
file_has /tmp/posts "DENIED"
[[ "$(cat $state/last-check)" != 1 ]] || fail "the period did not move after a sent alert"

address_hidden "$hook"
takes_address_from_environment apparmor/monitor.sh $state/webhook-url

echo "== uninstall without a webhook"
monitor --uninstall || { cat /tmp/out; fail "uninstall failed"; }
[[ ! -e $state && ! -e /var/lib/kickstart ]] || fail "$state or the record is still there"
snapshot after
same before after
monitor "$hook"; echo my-profile >>$state/ignore-profiles; monitor --uninstall
file_has "$(ls $state-ignore-profiles.bak-*)" my-profile
rm $state-ignore-profiles.bak-*; snapshot after; same before after

echo "== a machine set up by v1.12.0: uninstall, and an update in between"
for u in "" --update; do
    bash /old/v1.12.0/modules/apparmor/monitor.sh "$hook" >/dev/null 2>&1
    [[ -z "$u" ]] || monitor $u || { cat /tmp/out; fail "update failed"; }
    monitor --uninstall || { cat /tmp/out; fail "uninstall failed"; }
    [[ ! -e $state ]] || fail "$state of v1.12.0 is still there"
    snapshot after; same before after
done

echo "== a webhook that does not answer is not a failed install"
echo 000 >/tmp/http-code
monitor "$hook" || { cat /tmp/out; fail "install failed on an unreachable webhook"; }
file_has /tmp/out "webhook test: FAILED (HTTP 000)"
file_has /tmp/out "AppArmor Monitor setup complete"
