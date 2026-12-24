. /src/tests/container/assert.sh
# lib.sh's way to get something from the net: nothing unchecked reaches the machine.

lib() { as_dev "bash -c 'set -euo pipefail; source /tmp/modules/lib.sh; open_record x; cd \$WORK; $1'"; }
curl_stub() { cat >/usr/local/bin/curl; chmod +x /usr/local/bin/curl; }
because() { [[ "$(reason)" == *"$1"* ]] || { echo "$OUT"; fail "the reason is: $(reason), not: $1"; }; }
need gpg git

echo "--- download: only with the right checksum"
echo hello >/tmp/f; sum="$(sha256sum /tmp/f | cut -d' ' -f1)"
ok lib "download file:///tmp/f f $sum; cat f"; has hello; has "checksum ok"
ko lib "download file:///tmp/f f ${sum/%?????/00000}; echo went on"; because "does not match"; lacks "went on"
ko lib 'download file:///tmp/f f ""; echo went on'; because "found no checksum for f. Not installed."; lacks "went on"
ko lib "download file:///tmp/none f $sum"; because "could not download file:///tmp/none"

echo "--- GitHub's own checksum, also when its API has no answer left"
curl_stub <<'STUB'
#!/bin/bash
[[ "$*" == *api.github.com* ]] && exit 22
exec /usr/bin/curl "$@"
STUB
Z='sxyazi/yazi "$(github_latest sxyazi/yazi)" yazi-x86_64-unknown-linux-gnu.zip'
ok lib "github_download $Z"; has "checksum ok"
curl_stub <<'STUB'
#!/bin/bash
[[ "$*" == *api.github.com* || "$*" == *expanded_assets* ]] && exit 22
exec /usr/bin/curl "$@"
STUB
ko lib "github_download $Z; echo went on"; because "found no checksum for yazi-x86_64-unknown-linux-gnu.zip"; lacks "went on"
printf '#!/bin/bash\nexit 22\n' | curl_stub; ko lib 'tag="$(github_latest sxyazi/yazi)"; echo went on'; lacks "went on"; because "could not determine latest version of sxyazi/yazi"
rm /usr/local/bin/curl

echo "--- a signing key: only the ones asked for"
docker=9DC858229FC7DD38854AE2D88D81803C0EBFCD88
curl -fsSL https://download.docker.com/linux/ubuntu/gpg https://updates.signal.org/desktop/apt/keys.asc >/tmp/two.asc
[[ "$(gpg --show-keys --with-colons /tmp/two.asc | grep -c ^pub)" == 2 ]] || fail "not two keys to begin with"
ok lib "signing_key file:///tmp/two.asc /etc/apt/keyrings/x.gpg $docker"
[[ "$(gpg --show-keys --with-colons /etc/apt/keyrings/x.gpg | awk -F: '$1 == "pub" { p = 1 } $1 == "fpr" && p { print $10; p = 0 }')" == "$docker" ]] || fail "not that one key"
ok lib "undo_recorded"; [[ ! -e /etc/apt/keyrings/x.gpg ]] || fail "the key is left"
ko lib "signing_key https://updates.signal.org/desktop/apt/keys.asc /etc/apt/keyrings/x.gpg $docker"; because "is not the one kickstart knows"
[[ ! -e /etc/apt/keyrings/x.gpg ]] || fail "a wrong key was written"

echo "--- Homebrew's installer is still the one with the checksum in lib.sh"
ok lib 'download "https://raw.githubusercontent.com/Homebrew/install/$BREW_COMMIT/install.sh" f "$BREW_SHA256"; bash -n f'

echo "--- nothing in the modules goes around these functions"
if grep -rnE '\b(curl|wget)\b.*https?://' /src/modules --include='*.sh' | grep -v '^/src/modules/lib.sh:' | grep -v 'go.dev/dl/?mode=json'; then fail "an address without a check"; fi
if grep -rnE 'https?://[^ ]+ *\| *(sudo )?(ba|z)?sh' /src/modules; then fail "a script from the net is run"; fi

echo "--- a script that stops without a word gets a last line that says so"
ko lib 'false'; because "stopped early with code 1"
echo "all good"
