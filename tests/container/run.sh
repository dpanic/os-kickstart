#!/usr/bin/env bash
# Runs test cases for the module scripts, each in its own throwaway Ubuntu container.
#
#   tests/container/run.sh 26.04            every case, JOBS at a time (4 by default)
#   tests/container/run.sh 24.04 ncdu sshd  the named ones
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
version="${1:?usage: run.sh <24.04|26.04> [case...]}"
shift
if [[ $# -eq 0 ]]; then
    for f in "$here"/cases/*.sh; do set -- "$@" "$(basename "$f" .sh)"; done
fi

docker build -q --build-arg "VERSION=$version" -t "ks-test:$version" "$here" >/dev/null
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

# The cases "cli" and "cli-results" run the program itself.
(cd "$repo" && CGO_ENABLED=0 GOOS=linux go build -o "$out/kickstart" .)

# The releases before the record; some cases start from a machine they set up.
for tag in v1.11.0 v1.12.0; do
    mkdir -p "$out/old/$tag"
    if git -C "$repo" rev-parse -q --verify "$tag" >/dev/null 2>&1; then
        git -C "$repo" archive "$tag" modules | tar -x -C "$out/old/$tag"
    else
        # A shallow clone has no tags.
        curl -fsSL "https://github.com/dpanic/os-kickstart/archive/refs/tags/$tag.tar.gz" \
            | tar -xz --strip-components=1 -C "$out/old/$tag"
    fi
done

run_case() {
    local name="$1"
    if docker run --rm --name "ks-${version//./}-$name-$$" --memory 3g --cpus 2 --pids-limit 2000 \
        -v "$repo:/src:ro" -v "$out/old:/old:ro" -v "$out/kickstart:/usr/bin/kickstart:ro" "ks-test:$version" bash "/src/tests/container/cases/$name.sh" >"$out/$name.log" 2>&1; then
        echo "ok    $version $name"
    else
        touch "$out/$name.failed"
        echo "FAIL  $version $name"
    fi
}

for name in "$@"; do
    while [[ "$(jobs -rp | wc -l)" -ge "${JOBS:-4}" ]]; do wait -n; done
    run_case "$name" &
done
wait

failed=0
for name in "$@"; do
    [[ -e "$out/$name.failed" ]] || continue
    failed=1
    echo "--- $name"
    cat "$out/$name.log"
done
exit "$failed"
