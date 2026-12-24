. /src/tests/container/assert.sh
# The program itself, as a user runs it: a profile, twice, status, uninstall. run.sh builds the program and mounts it.

command -v kickstart >/dev/null || fail "run.sh did not mount the program"
need python3
kick() { as_dev "kickstart $*"; }
STATE=/home/dev/.local/state/kickstart
# The history and the logs stay after an uninstall; they say what happened on this machine.
NOTES='/state/kickstart/(history\.jsonl|logs/)'
# Files that git, sudo and apt write on their own.
NOISE="$NOTES|$KEPT_BY_APT|\\.sudo_as"

echo "--- questions and mistakes change nothing"
snapshot before
ok kick --version; ok kick help; ok kick list; has terminal-ncdu
kick list --json | python3 -c 'import json, sys; assert len(json.load(sys.stdin)) > 25' || fail "list --json"
ok kick status; ko kick run ncduu --yes; code 2; has "unknown item"
ko kick run terminal-ncdu; code 2; has "add --yes"
ko kick run usb-monitor --yes; code 2; has "KICKSTART_WEBHOOK"
ko kick run shell-git --yes; code 2; has "git.name"
cat >/home/dev/laptop.txt <<'PROFILE'
# my laptop
git.name = Ada Lovelace
git.email = ada@example.com
shell-fzf
shell-autosuggestions
shell-syntax-hl
shell-git
shell-byobu
terminal-ncdu
PROFILE
IDS="shell-fzf shell-autosuggestions shell-syntax-hl shell-git shell-byobu terminal-ncdu"
rm -f /tmp/before.*; snapshot before
ok kick run --profile laptop.txt --dry-run; has "Nothing is changed"; snapshot after; same before after

echo "--- a profile: every item has its own run, record and history"
ok kick run --profile laptop.txt --yes
for id in $IDS; do has "($id)"; [[ -s $STATE/items/$id ]] || fail "no record of $id"; done
[[ "$(grep -c '"action":"install","exit":0' $STATE/history.jsonl)" == 6 ]] || { cat $STATE/history.jsonl; fail "not six good runs"; }
[[ "$(as_dev 'git config --global user.name')" == "Ada Lovelace" ]] || fail "git has no name"
kick status --json $IDS | python3 -c '
import json, sys
for s in json.load(sys.stdin):
    assert s["changes"] and s["last"]["exit"] == 0, s
    assert s["installed"] or s["id"] == "shell-fzf", s  # fzf is on PATH only in a new terminal' || fail "status --json"

echo "--- the same profile again changes nothing"
snapshot once; ok kick run --profile laptop.txt --yes; lacks "[INSTALL]"; snapshot twice; same once twice "$NOTES|/\\.git/|/share/kickstart/"

echo "--- export finds the items and the name again, and run takes the file"
kick export >/tmp/export.txt || fail "export"; cat /tmp/export.txt
for id in $IDS; do grep -qx "$id" /tmp/export.txt || fail "export lacks $id"; done
grep -qx "git.name = Ada Lovelace" /tmp/export.txt && grep -qx "git.email = ada@example.com" /tmp/export.txt || fail "export lacks the git name"
ok kick run --profile /tmp/export.txt --dry-run; has "(shell-fzf)"

echo "--- uninstall one, the others stay; then all, and the machine is as before"
ok kick uninstall shell-syntax-hl --yes
P=/home/dev/.oh-my-zsh/custom/plugins; [[ ! -e $P/zsh-syntax-highlighting && -d $P/zsh-autosuggestions ]] || fail "the wrong plugin went"
command -v ncdu >/dev/null || fail "ncdu went too"
ok kick uninstall --profile laptop.txt --yes; snapshot after; same before after "$NOISE"
kick status --json $IDS | python3 -c 'import json, sys; assert not any(s.get("changes") or s["installed"] for s in json.load(sys.stdin))' || fail "status after uninstall"

echo "all good"
