#!/usr/bin/env bash
# Does a change of peak-sim's own Composer packages change what peak-sim prints?
#
#   scripts/ci/compare-tool-output.sh --base=<rev> --out=<new-dir> [--head=<rev>]
#
# When composer.json or composer.lock differs between base and head, both trees are installed from their own lock
# and each one's bin/peak-sim analyses the same inputs, taken from head: the fixture app with its exported artisan
# files, and every mini app under tests/Fixtures/Apps. The JSON and the table output must be identical byte by
# byte (the report is a function of the app and the export only; tests/Acceptance/DeterminismTest.php).
# A pull request that also changes the tool or those inputs, and changes the output with them, fails here too:
# put the dependency change in a pull request of its own.
# When neither file differs, nothing is built and the exit status is 0.
#
# Needs bash, git and docker compose on the host; PHP and Composer run in docker/compose.yaml's php-dev.
# Only committed trees are compared. The result is written to <new-dir>/summary.md.
# PHP_VERSION (default 8.3) and PEAK_COMPOSE_PROJECT (default peak-sim-output-diff) can be set.
#
# Exit status: 0 identical or nothing to compare; 1 the output differs; 2 usage, or the comparison could not be made.
set -euo pipefail

usage() {
    echo "usage: scripts/ci/compare-tool-output.sh --base=<rev> --out=<new-dir> [--head=<rev>]" >&2
}

BASE=""
HEAD_REV="HEAD"
OUT=""
for arg in "$@"; do
    case $arg in
        --base=*) BASE=${arg#--base=} ;;
        --head=*) HEAD_REV=${arg#--head=} ;;
        --out=*) OUT=${arg#--out=} ;;
        -h | --help) usage; exit 0 ;;
        *) usage; echo "compare-tool-output: unknown argument: $arg" >&2; exit 2 ;;
    esac
done
if [ -z "$BASE" ] || [ -z "$OUT" ]; then
    usage
    exit 2
fi
if [ -e "$OUT" ]; then
    echo "compare-tool-output: --out must not exist yet: $OUT" >&2
    exit 2
fi

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
SUMMARY="$OUT/summary.md"

# summary <result> <line>...
summary() {
    local result=$1
    shift
    {
        echo "## output-diff (tool): $result"
        echo
        printf '%s\n' "$@"
    } >"$SUMMARY"
    cat "$SUMMARY"
}

give_up() {
    summary "NOT COMPARED" "reason: $1"
    echo "::error::output-diff (tool): the comparison could not be made: $1"
    exit 2
}

base=$(git -C "$ROOT" rev-parse --verify --quiet "$BASE^{commit}") || give_up "the base commit is not here: $BASE"
head=$(git -C "$ROOT" rev-parse --verify --quiet "$HEAD_REV^{commit}") || give_up "the head commit is not here: $HEAD_REV"
changed=$(git -C "$ROOT" diff --name-only "$base" "$head" -- composer.json composer.lock | tr '\n' ' ') \
    || give_up "git diff failed"
if [ -z "$changed" ]; then
    summary "SKIPPED" "composer.json and composer.lock are the same in base and head." "base: $base" "head: $head"
    exit 0
fi
others=$(git -C "$ROOT" diff --name-only "$base" "$head" -- src bin fixtures/laravel-app fixtures/artisan-export tests/Fixtures/Apps tests/Support \
    ':(exclude)fixtures/laravel-app/composer.json' ':(exclude)fixtures/laravel-app/composer.lock' | wc -l) \
    || give_up "git diff failed"
others=$((others))

command -v docker >/dev/null 2>&1 || give_up "docker is not available"
PROJECT=${PEAK_COMPOSE_PROJECT:-peak-sim-output-diff}
export PHP_VERSION=${PHP_VERSION:-8.3}
HOST_UID=$(id -u)
HOST_GID=$(id -g)
export HOST_UID HOST_GID

WORK=$(mktemp -d "${TMPDIR:-/tmp}/peak-sim-output-diff.XXXXXX")
WORK=$(cd "$WORK" && pwd)

# dc <base|head> <docker compose arguments...>: each tree is run through its own compose file, which mounts it at /app.
dc() {
    local tree=$1
    shift
    docker compose -f "$WORK/$tree/docker/compose.yaml" -p "$PROJECT" "$@"
}
in_php() {
    local tree=$1
    shift
    dc "$tree" run --rm -T --no-deps -v "$ROOT/scripts/ci:/ci:ro" "$@"
}

# shellcheck disable=SC2329 # called through trap
cleanup() {
    # Only this run's own compose project and temporary directory.
    if [ -f "$WORK/head/docker/compose.yaml" ]; then
        dc head down -v >/dev/null 2>&1 || true
    fi
    rm -rf -- "${WORK:?}"
}
trap cleanup EXIT

# The committed files of one revision, without touching the repository's index or work tree.
extract() {
    mkdir -p "$WORK/$2"
    GIT_INDEX_FILE="$WORK/$2.index" git -C "$ROOT" read-tree "$1"
    GIT_INDEX_FILE="$WORK/$2.index" git -C "$ROOT" checkout-index --all --prefix="$WORK/$2/"
}
extract "$base" base || give_up "the base tree could not be written out"
extract "$head" head || give_up "the head tree could not be written out"
mkdir -p "$WORK/exports" "$WORK/result/base" "$WORK/result/head"

dc head build php-dev >&2 || give_up "the PHP image could not be built"
for side in base head; do
    in_php "$side" php-dev composer install --no-interaction --no-progress >&2 \
        || give_up "composer install failed on $side"
done

in_php head -v "$WORK/exports:/exports" php-dev php /ci/tool-output.php exports /app /exports >&2 \
    || give_up "the exports of the mini apps could not be written"
for side in base head; do
    in_php "$side" -v "$WORK/head:/in:ro" -v "$WORK/exports:/exports:ro" -v "$WORK/result/$side:/result" \
        php-dev php /ci/tool-output.php run /in /exports /result >&2 \
        || give_up "the tool could not be run on $side"
done

rc=0
in_php head -v "$WORK/result:/result:ro" php-dev php /ci/tool-output.php diff /result/base /result/head >"$OUT/diff.md" || rc=$?
cp -R "$WORK/result" "$OUT/result"
# docker compose exits 1 for its own failures too: without the report of the comparison nothing was compared.
if ! grep -q '^apps with differences: ' "$OUT/diff.md"; then
    rc=2
fi

details=(
    "base: $base"
    "head: $head"
    "changed dependency files: $changed"
    "files also changed in the tool or its inputs: $others"
    "PHP: $PHP_VERSION"
    "$(cat "$OUT/diff.md")"
)
case $rc in
    0) summary "IDENTICAL" "${details[@]}" ;;
    1)
        summary "DIFFERENT" "${details[@]}"
        echo "::error::output-diff (tool): peak-sim prints something else with the head's Composer packages than with the base's; see the job summary"
        ;;
    *)
        summary "NOT COMPARED" "${details[@]}"
        echo "::error::output-diff (tool): the comparison could not be made; see the job summary"
        rc=2
        ;;
esac
exit "$rc"
