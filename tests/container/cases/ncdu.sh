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
