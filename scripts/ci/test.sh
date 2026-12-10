#!/usr/bin/env bash
# Runs the tests of the tool in its own PHP image and writes JUnit XML into test-results/ (PHP 8.3 only: the "test" job
# of ci.yml runs every supported PHP line; this script gives scripts/ci/check-test-count.sh one run to count).
#
#   scripts/ci/test.sh
#
# The same script runs at the base commit of a pull request, in a separate checkout, so it takes nothing from the
# working directory and installs only what composer.lock names.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$ROOT"

export PHP_VERSION=8.3
HOST_UID=$(id -u)
HOST_GID=$(id -g)
export HOST_UID HOST_GID
mkdir -p test-results

compose=(docker compose -f docker/compose.yaml)
run=("${compose[@]}" run --rm -T --no-deps php-dev)

"${compose[@]}" build php-dev
"${run[@]}" composer install --no-interaction --no-progress
"${run[@]}" vendor/bin/phpunit --testsuite Unit,Acceptance --filter no_such_test_name --log-junit test-results/phpunit.xml
"${run[@]}" vendor/bin/phpunit -c poc/runtime/phpunit.runtime.xml --testsuite RuntimeUnit --filter no_such_test_name --log-junit test-results/phpunit-runtime.xml
