. /src/tests/container/assert.sh
. /src/tests/apparmor/container.sh

# Machines that v1.11.0 (tests/apparmor/setup-v1.11.0.sh, as released) and older versions left behind.
need apparmor apparmor-utils
apparmor_stubs
hook=https://chat.example.com/hooks/SECRET123
old() { bash /src/tests/apparmor/setup-v1.11.0.sh "$@" >/tmp/old 2>&1; }
setup() { as_dev "sudo bash /tmp/modules/apparmor/setup.sh $*" >/tmp/out 2>&1; }
back_to_package() { # back_to_package ['regexp of files that may differ']
    snapshot after
    same before after "$@"
    all_parse
}
snapshot before
# The old uninstall enforced these too. They stay so, since the user may have wanted it, and are named.
shipped_complain="($(grep -lE '^[^#]*flags=\([^)]*complain' /etc/apparmor.d/* 2>/dev/null | paste -sd'|' || true))\$"
[[ "$shipped_complain" == *apparmor.d* ]] || fail "expected a profile that is shipped in complain mode"

echo "== v1.11.0 twice, then uninstall without a webhook"
old "$hook"
old "$hook"
! /usr/sbin/apparmor_parser -Q -K /etc/apparmor.d/loupe >/dev/null 2>&1 || fail "v1.11.0 no longer breaks loupe"
! /usr/sbin/apparmor_parser -Q -K /etc/apparmor.d/code >/dev/null 2>&1 || fail "v1.11.0 no longer breaks code"
setup --uninstall || { cat /tmp/out; fail "uninstall failed"; }
back_to_package

echo "== v1.11.0, then the new setup takes over"
old "$hook"
file_has /usr/local/bin/apparmor-remind.sh SECRET123
setup --update || { cat /tmp/out; fail "update failed"; }
file_has /tmp/out "AppArmor setup complete"
file_lacks /usr/local/bin/apparmor-remind.sh SECRET123
file_has /var/lib/apparmor-setup/webhook-url "$hook"
secret /var/lib/apparmor-setup/webhook-url
file_lacks /etc/systemd/system/apparmor-enforce.timer OnActiveSec
all_parse
setup --uninstall || { cat /tmp/out; fail "uninstall failed"; }
back_to_package

echo "== v1.11.0 installed and removed by its own uninstall"
old "$hook"
old --uninstall
setup --uninstall || { cat /tmp/out; fail "uninstall failed"; }
. /etc/os-release
[[ "$VERSION_ID" != 26.04 ]] || file_has /tmp/out "left as it is"
back_to_package "$shipped_complain"

echo "== an older version switched every profile, stubs too"
files=$(find /etc/apparmor.d -maxdepth 1 -type f)
aa-complain $files >/dev/null
printf 'WEBHOOK_URL="%s"\n' "$hook" >/usr/local/bin/apparmor-remind.sh
setup --uninstall || { cat /tmp/out; fail "uninstall failed"; }
back_to_package

echo "== ... and its uninstall enforced them, which blocks the apps"
aa-enforce $files >/dev/null
setup --uninstall || { cat /tmp/out; fail "uninstall failed"; }
back_to_package "$shipped_complain"

echo "== edited files: a broken one is repaired, a stub gets unconfined back, the rest is named"
apt-get install -y -qq --reinstall -o Dpkg::Options::=--force-confnew apparmor >/dev/null 2>&1
cp -a /etc/apparmor.d /tmp/clean
for f in loupe chrome plasmashell; do echo '# my note' >>/etc/apparmor.d/$f; done
aa-complain /etc/apparmor.d/plasmashell >/dev/null
old "$hook"
file_has /etc/apparmor.d/plasmashell complain
grep -q 'flags=.*flags=' /etc/apparmor.d/loupe || fail "loupe is not broken"
sed -i 's/flags=(unconfined)/flags=(complain)/' /etc/apparmor.d/chrome
setup --uninstall || { cat /tmp/out; fail "uninstall failed"; }
for f in loupe chrome; do
    diff <(cat /tmp/clean/$f; echo '# my note') /etc/apparmor.d/$f || fail "$f is not back"
done
file_has /tmp/out "/etc/apparmor.d/plasmashell: edited since the package installed it"
all_parse

echo "== a machine that never had the module keeps the user's own modes"
cp -a /tmp/clean/plasmashell /etc/apparmor.d/plasmashell
sed -i '$d' /etc/apparmor.d/loupe /etc/apparmor.d/chrome
aa-complain /etc/apparmor.d/nvidia_modprobe >/dev/null
snapshot own
setup --uninstall || { cat /tmp/out; fail "uninstall failed"; }
snapshot after
same own after
