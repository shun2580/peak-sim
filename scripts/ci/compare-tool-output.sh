#!/usr/bin/env bash
# Does a change of peak-sim's own Composer packages change what peak-sim prints?
#
#   scripts/ci/compare-tool-output.sh --base=<rev> --out=<new-dir> [--head=<rev>]
#
# When composer.json or composer.lock differs between base and head, two copies of the head tree are made: "base" gets
# those two files as they are at base, "head" is head as it is. Both are installed from their own lock and each one's
# tool analyses the same inputs, taken from head: the fixture app with its exported artisan files, and every mini app
# under tests/Fixtures/Apps. scripts/ci/tool-output.php runs the application behind bin/peak-sim, all runs of a side
# in one PHP process. The JSON and the table output must be identical byte by byte (the report is a function of the
# app and the export only; tests/Acceptance/DeterminismTest.php).
# The code is head's on both sides, so a difference comes from the packages: a change of the code in the same pull
# request does not show here. Code that cannot run with the base's packages cannot be compared (exit 2): put the
# change of the packages in a pull request of its own.
# A difference passes only when the pull request names it in scripts/ci/expected-diff/output-diff.txt
# (scripts/ci/expected-diff.sh). The lines whose sha256 that file holds are written to <new-dir>/difference.jsonl: one
# per app and format that differs, with both exit statuses and the sha256 of both standard outputs.
# When neither file differs, nothing is built and the exit status is 0.
#
# Needs bash, git and docker on the host; PHP and Composer run in the repository's own image, built from head's
# docker/Dockerfile. The containers are run directly: nothing here needs the database, so no volume is made.
# The packages are fetched without credentials, so as few times as possible: head is installed first into a Composer
# cache that base then takes from, and a failed install is tried once more after a short wait.
# Only committed trees are compared. The result is written to <new-dir>/summary.md.
# PHP_VERSION (default 8.3) can be set.
#
# Exit status: 0 identical, nothing to compare, or the difference is the expected one; 1 the output differs;
# 2 usage, or the comparison could not be made.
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

command -v docker >/dev/null 2>&1 || give_up "docker is not available"
PHP_VERSION=${PHP_VERSION:-8.3}
RETRY_WAIT=15
IMAGE="peak-sim-output-diff:php$PHP_VERSION"
USER_IDS="$(id -u):$(id -g)"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/peak-sim-output-diff.XXXXXX")
WORK=$(cd "$WORK" && pwd)

# in_php <base|head> <docker run arguments...>: one throwaway container with that tree mounted at /app, run as the
# host user so that nothing in the temporary directory ends up owned by root.
in_php() {
    local tree=$1
    shift
    docker run --rm --user "$USER_IDS" --workdir /app \
        -e HOME=/tmp -e COMPOSER_HOME=/tmp/composer -e COMPOSER_CACHE_DIR=/tmp/composer/cache \
        -v "$WORK/$tree:/app" -v "$ROOT/scripts/ci:/ci:ro" "$@"
}

# shellcheck disable=SC2329 # called through trap
cleanup() {
    # Only this run's own temporary directory.
    rm -rf -- "${WORK:?}"
}
trap cleanup EXIT

# The committed files of one revision, without touching the repository's index or work tree.
extract() {
    mkdir -p "$WORK/$2"
    GIT_INDEX_FILE="$WORK/$2.index" git -C "$ROOT" read-tree "$1"
    GIT_INDEX_FILE="$WORK/$2.index" git -C "$ROOT" checkout-index --all --prefix="$WORK/$2/"
}
extract "$head" base || give_up "the tree for the base side could not be written out"
extract "$head" head || give_up "the head tree could not be written out"
for file in composer.json composer.lock; do
    git -C "$ROOT" cat-file blob "$base:$file" >"$WORK/base/$file" || give_up "base has no $file"
done
mkdir -p "$WORK/composer-cache" "$WORK/exports" "$WORK/result/base" "$WORK/result/head" "$WORK/canonical"

# composer install of one tree, with the cache both share.
install_once() {
    in_php "$1" -v "$WORK/composer-cache:/composer-cache" -e COMPOSER_CACHE_DIR=/composer-cache \
        "$IMAGE" composer install --no-interaction --no-progress >&2
}

docker build --quiet --build-arg "PHP_VERSION=$PHP_VERSION" --tag "$IMAGE" "$WORK/head/docker" >&2 \
    || give_up "the PHP image could not be built"
for side in head base; do
    if ! install_once "$side"; then
        echo "compare-tool-output: composer install failed on $side, retrying once in ${RETRY_WAIT}s" >&2
        sleep "$RETRY_WAIT"
        install_once "$side" || give_up "composer install failed twice on $side"
    fi
done

in_php head --network none -v "$WORK/exports:/exports" "$IMAGE" php /ci/tool-output.php exports /app /exports >&2 \
    || give_up "the exports of the mini apps could not be written"
for side in base head; do
    in_php "$side" --network none -v "$WORK/head:/in:ro" -v "$WORK/exports:/exports:ro" -v "$WORK/result/$side:/result" \
        "$IMAGE" php /ci/tool-output.php run /in /exports /result >&2 \
        || give_up "the tool could not be run on $side"
done

rc=0
in_php head --network none -v "$WORK/result:/result:ro" -v "$WORK/canonical:/canonical" "$IMAGE" \
    php /ci/tool-output.php diff /result/base /result/head /canonical/difference.jsonl >"$OUT/diff.md" || rc=$?
cp -R "$WORK/result" "$OUT/result"
if [ -f "$WORK/canonical/difference.jsonl" ]; then
    cp "$WORK/canonical/difference.jsonl" "$OUT/difference.jsonl"
fi
# A failure of docker itself must not read as a difference: without the report of the comparison nothing was compared.
if ! grep -q '^apps with differences: ' "$OUT/diff.md"; then
    rc=2
fi

details=(
    "base: $base"
    "head: $head"
    "changed dependency files: $changed"
    "compared: head's files with the base's composer.json and composer.lock (base), and head as it is (head)"
    "PHP: $PHP_VERSION"
    "$(cat "$OUT/diff.md")"
)
case $rc in
    0) summary "IDENTICAL" "${details[@]}" ;;
    1)
        summary "DIFFERENT" "${details[@]}"
        rc=0
        bash "$ROOT/scripts/ci/expected-diff.sh" --name=output-diff --diff="$OUT/difference.jsonl" \
            --base="$base" --head="$head" --summary="$SUMMARY" || rc=$?
        if [ "$rc" != 0 ]; then
            echo "::error::output-diff (tool): peak-sim prints something else with the head's Composer packages than with the base's; see the job summary"
        fi
        ;;
    *)
        summary "NOT COMPARED" "${details[@]}"
        echo "::error::output-diff (tool): the comparison could not be made; see the job summary"
        rc=2
        ;;
esac
exit "$rc"
