#!/bin/bash
# Regression test for the profile-state (tamper) diff in check.sh.
# Self-contained: synthetic aa-status --json snapshots, no root or aa-status.
#
#   bash tests/apparmor/tamper-test.sh
#
# Exists because libvirt loads libvirt-<uuid> (and //passt) on every VM start
# and unloads it on every stop, and the monitor paged "profile state changed"
# for each. Add/remove of those must stay quiet; a mode switch on them, and any
# change to a real profile, must still alert.

set -uo pipefail
SRC="$(dirname "${BASH_SOURCE[0]}")/../../modules/apparmor/check.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# Pull the python diff out of check_tamper -- sourcing the whole file would run
# its main body (and exit early on the unreadable root-owned webhook-url).
awk '/python3 -c "$/{f=1;next} /^" 2>\/dev\/null/{f=0} f' "$SRC" \
    | sed -e "s#\$baseline_file#$TMP/base.json#" -e "s#\$IGNORE_FILE#$TMP/ignore#" > "$TMP/diff.py"
grep -q "print('CHANGED'" "$TMP/diff.py" || { echo "cannot load the tamper diff from $SRC"; exit 1; }
: > "$TMP/ignore"

fail=0
check() { # check <want> <got> <label>
    if [[ "$1" == "$2" ]]; then echo "  ok   $3"; else echo "  FAIL $3 (want=$1 got=$2)"; fail=1; fi
}
snap() { # snap <file> <name=mode>... -> aa-status --json shape
    local out=$1; shift
    python3 -c 'import json,sys; json.dump({"profiles": dict(a.split("=",1) for a in sys.argv[2:])}, open(sys.argv[1],"w"))' "$out" "$@"
}
diff_of() { # diff_of <baseline> <current> -> the diff's output on one line
    cp "$1" "$TMP/base.json"
    python3 "$TMP/diff.py" < "$2" | paste -sd' '
}

VM=libvirt-00000000-1111-2222-3333-444444444444
REAL=(/usr/bin/evince=enforce /usr/sbin/cupsd=enforce firefox=complain)
snap "$TMP/novm.json"      "${REAL[@]}"
snap "$TMP/vm.json"        "${REAL[@]}" "$VM=enforce" "$VM//passt=enforce"
snap "$TMP/vmcomplain.json" "${REAL[@]}" "$VM=complain" "$VM//passt=enforce"
snap "$TMP/noreal.json"    /usr/sbin/cupsd=enforce firefox=complain
snap "$TMP/notvm.json"     "${REAL[@]}" libvirtd=enforce libvirt-qemu=enforce

echo "TEST 1 -- a VM's own profiles coming and going is not a change"
check "OK 2|2|1|1" "$(diff_of "$TMP/vm.json" "$TMP/novm.json")" "VM stop"
check "OK 2|2|1|1" "$(diff_of "$TMP/novm.json" "$TMP/vm.json")" "VM start"

echo "TEST 2 -- real changes still alert"
check "CHANGED 2|1|1|1 -enforce|/usr/bin/evince" "$(diff_of "$TMP/novm.json" "$TMP/noreal.json")" \
    "real profile removed"
check "CHANGED 2|2|1|1 enforce>complain|$VM" "$(diff_of "$TMP/vm.json" "$TMP/vmcomplain.json")" \
    "VM profile weakened to complain"

echo "TEST 3 -- only libvirt-<uuid> is lifecycle; other libvirt* names alert"
check "CHANGED 2|4|1|1 +enforce|libvirt-qemu +enforce|libvirtd" "$(diff_of "$TMP/novm.json" "$TMP/notvm.json")" \
    "libvirtd / libvirt-qemu added"

echo
[[ $fail -eq 0 ]] && echo "PASS" || echo "FAIL"
exit $fail
