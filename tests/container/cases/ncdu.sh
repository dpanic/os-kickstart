. /src/tests/container/assert.sh

need ncdu && apt-get purge -y -qq ncdu >/dev/null
snapshot before
module terminal/install.sh ncdu
command -v ncdu >/dev/null || fail "ncdu is not installed"
module terminal/install.sh ncdu
module terminal/install.sh ncdu --uninstall
! command -v ncdu >/dev/null || fail "ncdu is still there"
snapshot after
same before after

echo "--- the user's own ncdu stays; one that v1.12.0 installed goes"
apt-get install -y -qq ncdu >/dev/null; snapshot own
ok module terminal/install.sh ncdu; ok module terminal/install.sh ncdu --uninstall; has "before kickstart"; snapshot after; same own after
apt-get purge -y -qq ncdu >/dev/null
ok last_module terminal/install.sh ncdu; ok module terminal/install.sh ncdu --uninstall; snapshot after; same before after
