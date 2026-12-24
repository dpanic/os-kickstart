. /src/tests/container/assert.sh
# systemctl is a stub: that the daemon accepts daemon.json is not proved here.

stub systemctl
D=docker/install.sh; CFG=/etc/docker/daemon.json

echo "--- from Docker's own repository: twice, uninstall"
need_system; snapshot before; ok module $D; docker compose version >/dev/null || fail "no compose"; cmp $CFG /src/modules/docker/daemon.json
id -nG dev | grep -qw docker || fail "not in the group"
snapshot once; ok module $D; lacks "[INSTALL]"; has "/home/dev/.local/share/kickstart/docker-daemon.json"; [[ -f /home/dev/.local/share/kickstart/docker-daemon.json ]] || fail "the named template is not there"
snapshot twice; same once twice share/kickstart
ok module $D --uninstall; for f in $CFG /etc/apt/sources.list.d/docker.list /etc/apt/keyrings/docker.asc /home/dev/.local/share/kickstart; do [[ ! -e $f ]] || fail "$f left"; done
hash -r; command -v docker && fail "docker left"; snapshot after; same before after "$KEPT_BY_APT"
ok last_module $D; ok module $D --uninstall; hash -r; command -v docker && fail "docker of v1.12.0 left"
[[ ! -e $CFG ]] || fail "daemon.json of v1.12.0 left"; gpasswd -d dev docker

echo "--- with Ubuntu's docker.io and the user's own settings"
need docker.io; echo '{"data-root": "/srv/docker"}' >$CFG; cp $CFG /tmp/own.json
ok module $D; docker compose version >/dev/null || fail "no compose for docker.io"
ok module $D --uninstall; lacks "systemctl restart"; cmp $CFG /tmp/own.json || fail "the user's daemon.json is gone"
! id -nG dev | grep -qw docker || fail "still in the group"
command -v docker >/dev/null || fail "Ubuntu's docker was removed"

echo "--- a restart that fails is said"
rm $CFG; printf '#!/bin/bash\nexit 1\n' >/usr/local/bin/systemctl; ok module $D; has "docker did not restart"
echo "all good"
