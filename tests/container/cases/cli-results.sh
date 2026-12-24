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

echo "--- uninstall asks for the password first when it has to remove a package"
command -v unzip >/dev/null && fail "unzip is here already"
ok kick run shell-fnm --yes; cp /etc/sudoers.d/dev /root/dev; echo 'dev ALL=(ALL) ALL' >/etc/sudoers.d/dev
# On a terminal, where somebody types the password until sudo takes it. A sudo inside the script would wait for ever.
# TERM=dumb: any other terminal is asked for its colors first, and would answer with the password.
typing() { for _ in $(seq 40); do sleep 1; echo dev; done; }
ok timeout 60 su - dev -c "TERM=dumb script -qec 'kickstart uninstall shell-fnm --yes' /dev/null" < <(typing 2>/dev/null)
cp /root/dev /etc/sudoers.d/dev; ! command -v unzip >/dev/null || fail "unzip is left"

echo "--- items that run as root: the webhook is in no log, no record and no command line"
# What sudo tells the system log.
python3 -c '
import os, socket
s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM); s.bind("/dev/log"); os.chmod("/dev/log", 0o666)
with open("/tmp/syslog", "ab", 0) as out:
    while True: out.write(s.recv(65536) + b"\n")' &
until [[ -S /dev/log ]]; do sleep 0.1; done
apparmor_stubs; hook=https://chat.example.com/hooks/SECRET123
# shellcheck disable=SC2016
wrap systemctl 'ps -eo args >>/tmp/ps; echo "[systemctl $*]"'; : >/tmp/ps; chmod 666 /tmp/ps
echo "$hook" >/tmp/hook; chmod 644 /tmp/hook
snapshot before
# From a file, or the command line of this case would show it.
ok as_dev 'export KICKSTART_WEBHOOK="$(cat /tmp/hook)"; kickstart run usb-monitor apparmor-monitor --yes'
lacks SECRET123; secret /var/lib/usb-monitor/webhook-url; secret /var/lib/apparmor-monitor/webhook-url
[[ -s /tmp/ps ]] || fail "the check of the command lines saw nothing"
grep -aq KICKSTART_ID /tmp/syslog || grep -aq usb/monitor.sh /tmp/syslog || { cat /tmp/syslog; fail "the check of the system log saw nothing"; }
! grep -aq SECRET123 /tmp/syslog || fail "the webhook is in the system log"
! grep -q SECRET123 /tmp/ps || fail "the webhook was on a command line"
! grep -rq SECRET123 /var/lib/kickstart $STATE || fail "the webhook is in a log or a record"
[[ -s /var/lib/kickstart/items/usb-monitor && ! -e $STATE/items/usb-monitor ]] || fail "root's record is not in root's place"
ok kick status usb-monitor; has "what kickstart changed"; lacks "cannot be read"
ok kick update usb-monitor --yes; [[ "$(cat /var/lib/usb-monitor/webhook-url)" == "$hook" ]] || fail "the update lost the webhook"
ok kick uninstall usb-monitor apparmor-monitor --yes; snapshot after; same before after "$NOTES"
echo "all good"
