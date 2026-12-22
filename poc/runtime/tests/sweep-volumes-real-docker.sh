#!/usr/bin/env bash
# One pass of bin/sweep-volumes against a real Docker. It makes and removes only its own volumes and containers, all named
# peak-test-sweep-*, and keeps its notes and its table in a temporary directory, so no other volume can have a note here and
# none can be removed. Nothing is pulled: PEAK_TEST_IMAGE (default alpine:3.25.1) must already be on the machine.
#
#   poc/runtime/tests/sweep-volumes-real-docker.sh
#
# The 72 hours are not waited for: the time of last use in the note is set back by hand.
# exit codes: 0 every line is ok / 1 a line failed / 2 the pass could not be made
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sweep="$here/../bin/sweep-volumes"
image="${PEAK_TEST_IMAGE:-alpine:3.25.1}"
p=peak-test-sweep
used_volume="$p-dbdata"
unnoted="$p-unnoted-dbdata"
held="$p-db"
busy="$p-busy"

docker image inspect "$image" >/dev/null 2>&1 || { echo "the image $image is not on this machine (nothing is pulled)" >&2; exit 2; }
for name in "$used_volume" "$unnoted"; do
  ! docker volume inspect "$name" >/dev/null 2>&1 || { echo "the volume $name exists already; nothing was touched" >&2; exit 2; }
done
for name in "$held" "$busy"; do
  ! docker container inspect "$name" >/dev/null 2>&1 || { echo "the container $name exists already; nothing was touched" >&2; exit 2; }
done
work="$(mktemp -d)" || exit 2
export PEAK_SIM_STATE_DIR="$work/state" PEAK_SIM_LOG_DIR="$work/logs"
unset PEAK_KEEP_VOLUMES PEAK_ORPHAN_MIN_AGE_HOURS
# What this prints goes into a pull request: the temporary directory is not named in it.
run_sweep() { bash "$sweep" "$@" 2>&1 | sed "s|${work:?}|<tmp>|g"; }

cleanup() { # only the names of this pass
  docker stop "$busy" >/dev/null 2>&1
  docker rm "$held" >/dev/null 2>&1
  docker volume rm "$used_volume" >/dev/null 2>&1
  docker volume rm "$unnoted" >/dev/null 2>&1
}
trap cleanup EXIT

failed=0
check() { local label="$1"; shift; if "$@" >/dev/null 2>&1; then echo "ok   $label"; else echo "FAIL $label"; failed=1; fi; }
last() { awk -F'\t' -v n="$1" '$2 == n { a = $4 } END { print a }' "$PEAK_SIM_LOG_DIR/volume-sweep.tsv"; } # the last action
size() { awk -F'\t' -v n="$1" '$2 == n { s = $3 } END { print s }' "$PEAK_SIM_LOG_DIR/volume-sweep.tsv"; }
there() { docker volume inspect "$1"; }
gone() { ! docker volume inspect "$1"; }
# the note says the last container was seen 73 hours ago, and that a sweep first saw the volume without one at the same time
set_back() { sed -i "s/^used=.*/used=$(($(date +%s) - 73 * 3600))/; /^idle=/d" "$PEAK_SIM_STATE_DIR/$used_volume"; echo "idle=$(($(date +%s) - 73 * 3600))" >>"$PEAK_SIM_STATE_DIR/$used_volume"; }

docker volume create "$used_volume" >/dev/null || exit 2
docker create --rm --pull=never --network none --name "$held" --label "com.docker.compose.project=$p" -v "$used_volume:/d:ro" "$image" sleep 60 >/dev/null || exit 2
run_sweep register --kind=calibration --project="$p" --volume="$used_volume"
run_sweep after --volume="$used_volume" --code=0
run_sweep orphans
check "a calibration's volume is kept" there "$used_volume"
check "the table says kept" test "$(last "$used_volume")" = kept
docker run -d --rm --pull=never --network none --name "$busy" --label "com.docker.compose.project=$p" -v "$used_volume:/d:ro" "$image" sleep 120 >/dev/null || exit 2
set_back
run_sweep orphans
check "a running container is use" test "$(last "$used_volume")" = in-use
check "the volume of a running container stays" there "$used_volume"
docker stop "$busy" >/dev/null
set_back
run_sweep orphans
check "after 73 hours without a container the volume is removed" gone "$used_volume"
check "the table says removed, with a size" test "$(last "$used_volume")" = removed -a "$(size "$used_volume")" != "-"
check "the container that did not run is removed with it" bash -c "! docker container inspect $held"

docker volume create "$unnoted" >/dev/null || exit 2
run_sweep orphans
check "a volume with no note asks for a decision and stays" test "$(last "$unnoted")" = needs-decision
docker volume rm "$unnoted" >/dev/null
run_sweep orphans
check "removed by hand, it gets a gone row" test "$(last "$unnoted")" = gone

echo "failed=$failed"
exit "$failed"
