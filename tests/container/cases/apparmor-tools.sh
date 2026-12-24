. /src/tests/container/assert.sh
. /src/tests/apparmor/container.sh

need python3
bash /src/tests/apparmor/filters-test.sh
bash /src/tests/apparmor/tamper-test.sh
bash /src/tooling/fix-netdev-budget-test.sh

# The author's release watcher: takes the login from the environment, quotes it, keeps it on --update.
apparmor_stubs
env_file=/etc/apparmor-version-watch.env
! bash /src/tooling/version-watch.sh >/tmp/out 2>&1 || fail "it installed without a login"
file_has /tmp/out "NTFY_URL: is not set"
NTFY_URL=https://ntfy.example.com NTFY_TOPIC=t NTFY_AUTH='me:a b$HOME`id`' bash /src/tooling/version-watch.sh >/tmp/out 2>&1
file_lacks /tmp/out 'a b$HOME'
secret $env_file
bash /src/tooling/version-watch.sh --update >/dev/null 2>&1
# shellcheck source=/dev/null
[[ "$(. $env_file; echo "$NTFY_AUTH")" == 'me:a b$HOME`id`' ]] || fail "the login did not survive"
bash /src/tooling/version-watch.sh --uninstall >/dev/null
[[ ! -e $env_file ]] || fail "$env_file is still there"
