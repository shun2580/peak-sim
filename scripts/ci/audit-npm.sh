#!/usr/bin/env bash
# Audits the packages of an npm lock file against the published advisories.
#
#   scripts/ci/audit-npm.sh --dir=<directory with package.json and package-lock.json> [--omit-dev]
#
# `npm audit` runs in a Node.js image referenced by tag and digest, on copies of the two files only: no .npmrc of the
# directory takes part, nothing is installed and no package script runs. Development, optional and peer dependencies
# are included; with --omit-dev the development dependencies are left out and the optional and peer ones stay. The
# registry is always https://registry.npmjs.org/. HTTPS_PROXY, HTTP_PROXY and NO_PROXY are passed into the container
# when they are set. The names and versions of the locked packages are what npm sends to the registry.
#
# Needs bash and Docker on the host.
# Exit status: 0 no advisory of severity high or critical; non-zero when there is one, and also when the audit cannot
# be completed (no lock file, the image or the registry cannot be reached); 2 usage.
set -euo pipefail

NAME="audit-npm"
NODE_IMAGE="node:24-alpine@sha256:da569d43a16b0fb87cfd57abdbf55e8bf7175a19683ebca4328bbddb68061a4c"
REGISTRY="https://registry.npmjs.org/"

usage() {
    echo "usage: scripts/ci/$NAME.sh --dir=<directory> [--omit-dev]" >&2
}

fail() {
    echo "::error::$NAME: $1"
    echo "$NAME: $1" >&2
    exit "${2:-1}"
}

dir=""
dev_flag="--include=dev"
for arg in "$@"; do
    case $arg in
        --dir=*) dir=${arg#--dir=} ;;
        --omit-dev) dev_flag="--omit=dev" ;;
        -h | --help) usage; exit 0 ;;
        *) usage; fail "unknown argument: $arg" 2 ;;
    esac
done
[ -n "$dir" ] || { usage; fail "--dir is required" 2; }
[ -d "$dir" ] || fail "no such directory: $dir" 2
dir=$(cd "$dir" && pwd)
case $dir in
    *:* | *,*) fail "the path of the directory must not contain ':' or ','" 2 ;;
esac
for file in package.json package-lock.json; do
    [ -f "$dir/$file" ] || fail "the audit cannot be completed: $dir/$file is missing"
done

echo "$NAME: auditing $dir/package-lock.json in $NODE_IMAGE"
status=0
docker run --rm --user "$(id -u):$(id -g)" --env HOME=/tmp \
    --env HTTPS_PROXY --env HTTP_PROXY --env NO_PROXY \
    --volume "$dir/package.json:/input/package.json:ro" \
    --volume "$dir/package-lock.json:/input/package-lock.json:ro" \
    "$NODE_IMAGE" sh -euc '
        mkdir /tmp/audit
        cp /input/package.json /input/package-lock.json /tmp/audit/
        cd /tmp/audit
        exec npm audit --package-lock-only --audit-level=high \
            "$2" --include=optional --include=peer \
            --registry="$1" --update-notifier=false \
            --fetch-retries=2 --fetch-retry-mintimeout=1000 --fetch-retry-maxtimeout=5000 --fetch-timeout=60000
    ' sh "$REGISTRY" "$dev_flag" || status=$?

if [ "$status" != 0 ]; then
    fail "npm audit did not pass (exit $status): an advisory of severity high or critical, or the audit could not be completed (see above)" "$status"
fi
echo "$NAME: no advisory of severity high or critical"
