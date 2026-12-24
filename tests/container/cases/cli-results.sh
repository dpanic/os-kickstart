. /src/tests/container/assert.sh
. /src/tests/apparmor/container.sh
# The program itself: an item that fails, one that refuses, and items that run as root. run.sh builds the program and mounts it.

command -v kickstart >/dev/null || fail "run.sh did not mount the program"
need python3 udev openssh-server
kick() { as_dev "kickstart $*"; }
STATE=/home/dev/.local/state/kickstart
# The history and the logs stay after an uninstall; they say what happened on this machine.
NOTES='/state/kickstart/(history\.jsonl|logs/)'

echo "--- one failure does not stop the others; refused is not failed"
printf '#!/bin/bash\necho "no network" >&2; exit 128\n' >/usr/local/bin/git; chmod +x /usr/local/bin/git
ko kick run shell-fzf terminal-ncdu --yes; code 1; has "failed"; has "OK  ncdu (terminal-ncdu)"; rm /usr/local/bin/git
as_dev 'kickstart uninstall shell-fzf terminal-ncdu --yes' >/dev/null 2>&1 || fail "uninstall after a failure"
ko kick run sshd terminal-ncdu --yes; code 3; has "refused"; has "usable key"; has "OK  ncdu (terminal-ncdu)"
ok kick uninstall terminal-ncdu --yes

echo "--- items that run as root: the webhook is in no log, no record and no command line"
apparmor_stubs; hook=https://chat.example.com/hooks/SECRET123
# shellcheck disable=SC2016
wrap systemctl 'ps -eo args >>/tmp/ps; echo "[systemctl $*]"'; : >/tmp/ps; chmod 666 /tmp/ps
echo "$hook" >/tmp/hook; chmod 644 /tmp/hook
snapshot before
# From a file, or the command line of this case would show it.
ok as_dev 'export KICKSTART_WEBHOOK="$(cat /tmp/hook)"; kickstart run usb-monitor apparmor-monitor --yes'
lacks SECRET123; secret /var/lib/usb-monitor/webhook-url; secret /var/lib/apparmor-monitor/webhook-url
[[ -s /tmp/ps ]] || fail "the check of the command lines saw nothing"
! grep -q SECRET123 /tmp/ps || fail "the webhook was on a command line"
! grep -rq SECRET123 /var/lib/kickstart $STATE || fail "the webhook is in a log or a record"
[[ -s /var/lib/kickstart/items/usb-monitor && ! -e $STATE/items/usb-monitor ]] || fail "root's record is not in root's place"
ok kick status usb-monitor; has "what kickstart changed"; lacks "cannot be read"
ok kick update usb-monitor --yes; [[ "$(cat /var/lib/usb-monitor/webhook-url)" == "$hook" ]] || fail "the update lost the webhook"
ok kick uninstall usb-monitor apparmor-monitor --yes; snapshot after; same before after "$NOTES"
echo "all good"
