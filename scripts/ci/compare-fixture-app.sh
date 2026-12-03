#!/usr/bin/env bash
# Shows that a change of the verification app's dependencies (fixtures/laravel-app/composer.json and composer.lock)
# does not silently change what peak-sim sees of that app. A change that is meant passes only through the expected
# difference file that scripts/ci/expected-diff.sh reads from head.
#
#   scripts/ci/compare-fixture-app.sh --base=<commit> --out=<new directory> [--head=<commit>]
#
# When neither of the two files differs between base and head, nothing is started and the script exits 0.
# Otherwise two copies of the head tree are made: "before" gets the two files as they are at base, "after" is head
# as it is. Everything else is the same in both, so a difference comes from the dependency change. Both are run with
# PHP 8.3 and MySQL in Docker:
#   1. export    docker/export-artisan.sh again. The new export of head must equal the committed one, and the
#                exports before and after are compared. The analysis (json and table) of both exports is compared
#                byte for byte.
#   2. tests     php artisan test of the verification app: head must pass with nothing skipped; the exit status, the
#                status and the number of assertions of every test, the query counts on the "[measure]" lines and the
#                "[growth] queries" lines are compared.
#   3. runtime   poc/runtime/bin/measure with the app's seeder: every record of attempts.jsonl is compared in status,
#                class, queries, by_connection, tables, rows_read, rows_examined, rows_examined_baseline, bytes,
#                gate_bypass and detail (that is, in every field but the one excluded below).
#
# Excluded from the comparison, because the value belongs to the process or the machine and not to what the app does:
#   - peak_mem in attempts.jsonl
#   - memory_bytes on the "[measure]" lines, the "[growth] memory" and "[growth] bytes_per_row" lines and the
#     "MEASURE peak_bytes" lines of the test log
#   - test durations, and the other files of a measurement record (they carry the run id, elapsed seconds, memory,
#     or are derived from attempts.jsonl)
# In a before/after run of a real upgrade (laravel/framework 13.39.0 to 13.45.0) on one machine, memory figures were
# the only measured values that differed.
#
# The runtime measurement uses the sizes 100 and 1000 only (plus the empty database, and the sweep over the items
# per order). Two sizes are the fewest that give a growth verdict, and the size 10000 took about four fifths of the
# measuring time when it was included. A difference that shows only at larger sizes is not seen here.
#
# The packages are fetched without credentials, so as few times as possible: both sides use one Composer cache on the
# host, the after side fills it first, and the before side is started only then. A failed composer install is tried
# once more after a short wait. After each install a line tells how many packages were downloaded and how many were
# not.
#
# A difference between before and after is handed to scripts/ci/expected-diff.sh as <out>/difference.jsonl (every
# difference in full, with no commit, time or path of this run in it), and its exit status becomes this script's.
# What is wrong with the head side by itself fails here and is not handed over: a committed export that differs from
# what head exports, and a test of head that fails, errs or is skipped. The before side may fail tests: they are head's
# tests, and a meant change of behaviour is what they would meet there.
#
# Needs bash, git and Docker with Compose on the host; no PHP. The base commit must be in the local repository.
# Environment: PEAK_COMPARE_PROJECT (default peak-fixcmp) prefixes the Compose projects; only those are torn down.
# PEAK_COMPARE_COMPOSER_CACHE (default <out>/composer-cache) is the Composer cache directory; name one outside --out
# to keep it from one run to the next.
# Output in --out: summary.md (always, once the arguments are accepted), diff.tsv, difference.jsonl, logs and the
# records of both sides.
# Exit status: 0 equal, skipped, or the difference is the expected one; 1 different and not expected, or the head side
# is broken by itself; 2 usage, or the comparison could not be made.
set -uo pipefail
umask 022

NAME=compare-fixture-app
APP=fixtures/laravel-app
SCALES=100,1000
RETRY_WAIT=15

usage() {
    echo "usage: scripts/ci/$NAME.sh --base=<commit> --out=<new directory> [--head=<commit>]" >&2
}

fail_usage() {
    echo "$NAME: $1" >&2
    usage
    echo "::error::$NAME: $1"
    exit 2
}

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$here/../.." && pwd)

base="" head=HEAD out=""
for arg in "$@"; do
    case "$arg" in
        --help | -h) usage; exit 0 ;;
        --base=*) base=${arg#--base=} ;;
        --head=*) head=${arg#--head=} ;;
        --out=*) out=${arg#--out=} ;;
        *) fail_usage "unknown argument: $arg" ;;
    esac
done
[ -n "$base" ] || fail_usage "--base is required"
[ -n "$out" ] || fail_usage "--out is required"
base_sha=$(git -C "$ROOT" rev-parse --verify --quiet "$base^{commit}") || fail_usage "--base is not a commit of this repository: $base"
head_sha=$(git -C "$ROOT" rev-parse --verify --quiet "$head^{commit}") || fail_usage "--head is not a commit of this repository: $head"
if [ -e "$out" ]; then
    [ -d "$out" ] && [ -z "$(ls -A "$out")" ] || fail_usage "--out must not exist yet, or be an empty directory: $out"
fi
mkdir -p "$out" || fail_usage "cannot create --out: $out"
out=$(cd "$out" && pwd)

write_summary() { # $1: result, $2: text
    printf '## fixture app dependency comparison: %s\n\nresult: %s\nbase: %s\nhead: %s\n\n%s\n' \
        "$1" "$1" "$base_sha" "$head_sha" "$2" >"$out/summary.md"
}

give_up() { # $1: what could not be done, $2: log file (optional)
    local tail_text=""
    if [ -n "${2:-}" ] && [ -f "$2" ]; then
        # shellcheck disable=SC2016 # the backticks are Markdown, nothing to expand
        tail_text=$(printf 'Last lines of the log:\n\n```\n%s\n```' "$(tail -n 20 "$2")")
        tail -n 40 "$2" >&2
    fi
    write_summary error "$1"$'\n\n'"$tail_text"
    echo "$NAME: $1" >&2
    echo "::error::$NAME: $1"
    exit 2
}

git -C "$ROOT" diff --quiet "$base_sha" "$head_sha" -- "$APP/composer.json" "$APP/composer.lock"
case $? in
    0)
        write_summary skipped "$APP/composer.json and $APP/composer.lock are the same at base and head."
        echo "$NAME: skipped, the verification app's composer.json and composer.lock did not change"
        exit 0
        ;;
    1) ;;
    *) give_up "git diff between base and head failed" ;;
esac

export HOST_UID HOST_GID
HOST_UID=$(id -u)
HOST_GID=$(id -g)
export PHP_VERSION=8.3
project=${PEAK_COMPARE_PROJECT:-peak-fixcmp}

# One Composer cache for both sides. It is made here, by this user: Docker would make a missing one as root.
cache=${PEAK_COMPARE_COMPOSER_CACHE:-$out/composer-cache}
mkdir -p "$cache" || give_up "cannot create the Composer cache directory"
PEAK_COMPARE_COMPOSER_CACHE=$(cd "$cache" && pwd) || give_up "cannot enter the Composer cache directory"
export PEAK_COMPARE_COMPOSER_CACHE

# The database of these stacks is thrown away with its container: it is kept in memory, so no volume is made.
override="$out/compose.override.yaml"
cat >"$override" <<'YAML' || give_up "cannot write the Compose override"
services:
  php-dev:
    environment:
      COMPOSER_CACHE_DIR: /composer-cache
    volumes:
      - type: bind
        source: "${PEAK_COMPARE_COMPOSER_CACHE:?}"
        target: /composer-cache
  mysql:
    volumes:
      - type: tmpfs
        target: /var/lib/mysql
YAML

dc() { # $1: side, rest: docker compose arguments
    local side=$1
    shift
    docker compose -p "$project-$side" -f "$out/tree-$side/docker/compose.yaml" -f "$override" "$@"
}

in_side() { # $1: side, $2: shell command run in the app container at the repository root
    dc "$1" exec -T php-dev sh -c "$2"
}

stacks_up=0
cleanup() {
    [ "$stacks_up" = 1 ] || return 0
    local side
    for side in before after; do
        dc "$side" down --remove-orphans >"$out/$side/down.log" 2>&1 ||
            echo "$NAME: could not tear down the Compose project $project-$side" >&2
    done
    stacks_up=0
}
trap cleanup EXIT
trap 'exit 2' INT TERM

# step <side> <name> <command...>: run, log to <out>/<side>/<name>.log, note the time; on failure remember which.
step() {
    local side=$1 name=$2 started=$SECONDS code=0
    shift 2
    "$@" >"$out/$side/$name.log" 2>&1 || code=$?
    printf '%s\t%s\t%s\texit=%s\n' "$side" "$name" "$((SECONDS - started))s" "$code" | tee -a "$out/timings.tsv"
    [ "$code" = 0 ] || echo "$name" >"$out/$side/failed"
    return "$code"
}

for side in before after; do
    mkdir -p "$out/$side" "$out/tree-$side" || give_up "cannot create the working directories"
    git -C "$ROOT" archive --format=tar "$head_sha" | tar -xf - -C "$out/tree-$side" || give_up "cannot copy the head tree"
done
for file in composer.json composer.lock; do
    git -C "$ROOT" show "$base_sha:$APP/$file" >"$out/tree-before/$APP/$file" || give_up "base has no $APP/$file"
done
cp -R "$out/tree-after/fixtures/artisan-export" "$out/committed-export" || give_up "head has no fixtures/artisan-export"

stacks_up=1
step after build dc after build php-dev || give_up "the PHP image could not be built" "$out/after/build.log"

# composer_step <side> <name> <directory>: composer install in that directory of the side's tree, tried once more after
# a short wait if it fails (a host that refuses for a while, such as with HTTP 429, must not end the comparison).
composer_step() {
    local side=$1 name=$2 command="cd $3 && composer install --no-interaction --no-progress" installed downloaded
    if ! step "$side" "$name" in_side "$side" "$command"; then
        echo "$NAME: composer install failed on the '$side' side ($name), retrying once in ${RETRY_WAIT}s"
        sleep "$RETRY_WAIT"
        rm -f "$out/$side/failed"
        name=${name}_retry
        step "$side" "$name" in_side "$side" "$command" || return 1
    fi
    # Composer prints a "Downloading" line only for a package that it does not take from its cache.
    installed=$(grep -c '^  - Installing ' "$out/$side/$name.log")
    downloaded=$(grep -c '^  - Downloading ' "$out/$side/$name.log")
    echo "$NAME: $side $name: $installed packages installed, $downloaded downloaded, $((installed - downloaded)) without a download"
}

# Start one side's containers and fetch its packages.
fetch_side() {
    local side=$1
    step "$side" up dc "$side" up -d --no-build --wait || return 1
    if [ "$side" = after ]; then # the tool that analyses both exports and measures both apps
        composer_step "$side" composer_tool . || return 1
    fi
    composer_step "$side" composer_app "$APP"
}

# Migrate, export and test one side. A failing test run is a result and is compared; anything else that fails ends the
# comparison.
run_side() {
    local side=$1 tree="$out/tree-$1" code=0 started
    step "$side" migrate in_side "$side" "cd $APP && cp .env.example .env && php artisan key:generate --no-interaction && php artisan migrate:fresh --seed --no-interaction" || return 1
    step "$side" version in_side "$side" "cd $APP && php artisan --version" || return 1
    step "$side" export in_side "$side" 'sh docker/export-artisan.sh' || return 1
    cp -R "$tree/fixtures/artisan-export" "$out/$side/export" || return 1
    started=$SECONDS
    in_side "$side" "cd $APP && php artisan test --log-junit=/app/junit.xml" >"$out/$side/test.log" 2>&1 || code=$?
    printf '%s\t%s\t%s\texit=%s\n' "$side" test "$((SECONDS - started))s" "$code" | tee -a "$out/timings.tsv"
    echo "$code" >"$out/$side/test_exit"
    cp "$tree/junit.xml" "$out/$side/junit.xml" || { echo test >"$out/$side/failed"; return 1; }
}

side_failed() { # $1: side
    local failed
    failed=$(cat "$out/$1/failed" 2>/dev/null || echo copy)
    give_up "step '$failed' failed on the '$1' side" "$out/$1/$failed.log"
}

# The after side fetches first and alone, which fills the cache; the before side is started only then and takes from it
# what the two locks share. The rest of both sides runs at the same time.
fetch_side after || side_failed after
{ fetch_side before && run_side before; } &
before_job=$!
run_side after &
after_job=$!
before_code=0 after_code=0
wait "$before_job" || before_code=$?
wait "$after_job" || after_code=$?
[ "$before_code" = 0 ] || side_failed before
[ "$after_code" = 0 ] || side_failed after

# Both exports are analysed by the same tool, at paths of the same form.
mkdir -p "$out/tree-after/.compare"
for side in before after; do
    cp -R "$out/$side/export" "$out/tree-after/.compare/export-$side" || give_up "cannot copy the export of the '$side' side"
    for format in json table; do
        dc after exec -T php-dev php bin/peak-sim analyze "$APP" --export-dir=".compare/export-$side" --format="$format" \
            >"$out/$side/analyze.$format" 2>"$out/$side/analyze.$format.log" ||
            give_up "the analysis ($format) failed on the '$side' export" "$out/$side/analyze.$format.log"
    done
done
cleanup

# One measurement after the other: they build the same image and the measured values must not depend on the neighbour.
for side in before after; do
    mkdir -p "$out/$side/measure" || give_up "cannot create the record directory"
    # The measuring container runs as uid 1000, which need not be the user running this script.
    chmod 0777 "$out/$side/measure" || give_up "cannot open the record directory to the measuring container"
    step "$side" measure env -u PEAK_REPO_ROOT -u PEAK_COMPOSE_FILE -u PEAK_PHP_IMAGE -u PEAK_OUT_DIR -u PEAK_APP_ROOT \
        PEAK_COMPOSE_PROJECT="$project-m-$side" \
        bash "$out/tree-after/poc/runtime/bin/measure" --app="$out/tree-$side/$APP" --static="$out/$side/analyze.json" \
        --data=seeder --scales="$SCALES" --request-timeout=60 --purge --out="$out/$side/measure" ||
        give_up "the runtime measurement failed on the '$side' side" "$out/$side/measure.log"
done

stacks_up=1
result=0
dc after run --rm -T --no-deps -v "$out:/cmp" -v "$here/fixture-app-compare.php:/compare.php:ro" \
    php-dev php /compare.php /cmp "$base_sha" "$head_sha" 2>"$out/compare.log" || result=$?
cleanup
echo "$NAME: ${SECONDS}s in all"
case $result in
    0) echo "$NAME: equal" ;;
    1)
        echo "$NAME: the verification app behaves differently after the dependency change (see summary.md)"
        bash "$here/expected-diff.sh" --name=fixture-app-diff --diff="$out/difference.jsonl" --base="$base_sha" \
            --head="$head_sha" --summary="$out/summary.md"
        result=$?
        case $result in
            0) echo "$NAME: the difference is the expected one" ;;
            1) echo "::error::$NAME: the verification app behaves differently after the dependency change and the difference is not the expected one (see summary.md)" ;;
            *)
                result=2
                echo "::error::$NAME: the difference could not be held against the expected one (see summary.md)"
                ;;
        esac
        ;;
    3)
        echo "::error::$NAME: the head side is broken by itself, its committed export or its tests (see summary.md)"
        result=1
        ;;
    *) give_up "the comparison of the records failed (exit $result)" "$out/compare.log" ;;
esac
exit "$result"
