#!/usr/bin/env bash
# Scans container images for known vulnerabilities with Grype.
#
#   scripts/ci/scan-images.sh [--image=<reference>]
#
# Without --image: every image the tracked Dockerfiles and compose files take from a registry (the list that
# scripts/ci/check-image-pins.sh --list reads from them, so a new one is scanned without editing a list here), and
# the images built from docker/Dockerfile (PHP 8.2 and 8.3), poc/lab/compose/Dockerfile.fpm and
# poc/runtime/compose/Dockerfile.measure (their default PHP line). With --image only that reference is pulled and
# scanned.
#
# Grype is the release archive of the version below, checked against its sha256; it needs no account. Its
# vulnerability database is downloaded anew by every run (it has to be current, so it has no fixed digest). The images
# are catalogued and matched on this machine: no image and no package list is sent to a service. No configuration
# file and no GRYPE_* or SYFT_* variable of the caller takes part, and nothing is excluded from the result: a match
# Grype sets aside by one of its own default rules is listed and judged like any other.
#
# The findings of severity High and Critical, fixed or not, are printed with the build date of the database, and are
# appended to the file named by GITHUB_STEP_SUMMARY when that variable is set. The pulled and built images are left
# on the machine (the built ones as peak-sim-scan:<name>).
#
# Needs bash, git, curl, tar, sha256sum, python3 and Docker on a linux x86_64 host, and several GB of free disk space
# in TMPDIR for the database.
# Exit status: 0 the scan completed and found no vulnerability of severity Critical for which a fixed version is
# published; 1 it found one; 2 usage, or the scan could not be completed (the Grype archive or the database cannot be
# downloaded, the archive does not match its sha256, an image cannot be pulled, built or scanned).
set -euo pipefail

NAME="scan-images"
SCANNER_VERSION="0.122.1"
SCANNER_SHA256="f1ba7e2917ee1395618de20a98da0aa7c0fb1788927797651047c50502a37538"
SCANNER_URL="https://github.com/anchore/grype/releases/download/v${SCANNER_VERSION}/grype_${SCANNER_VERSION}_linux_amd64.tar.gz"
# <tag of the built image> <build context> <Dockerfile> <PHP line, or "-" for the default of the Dockerfile>
BUILDS="php-dev-8.2 docker docker/Dockerfile 8.2
php-dev-8.3 docker docker/Dockerfile 8.3
lab-fpm poc/lab/compose poc/lab/compose/Dockerfile.fpm -
measure poc/runtime/compose poc/runtime/compose/Dockerfile.measure -"

usage() {
    echo "usage: scripts/ci/$NAME.sh [--image=<reference>]" >&2
}

fail() {
    echo "::error::$NAME: $1"
    echo "$NAME: $1" >&2
    exit 2
}

only=""
for arg in "$@"; do
    case $arg in
        --image=?*) only=${arg#--image=} ;;
        -h | --help) usage; exit 0 ;;
        *) usage; fail "unknown argument: $arg" ;;
    esac
done
case $only in
    -*) usage; fail "not an image reference: $only" ;;
esac

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$here/../.." && pwd)

[ "$(uname -s) $(uname -m)" = "Linux x86_64" ] || fail "only a linux x86_64 host is supported"
for tool in git curl tar sha256sum python3 docker; do
    command -v "$tool" >/dev/null 2>&1 || fail "$tool is needed"
done

refs=()
if [ -n "$only" ]; then
    refs=("$only")
    BUILDS=""
else
    listed=$(bash "$here/check-image-pins.sh" --list) || fail "the images cannot be read from the tracked files (see above)"
    [ -n "$listed" ] || fail "no image found in the tracked files"
    mapfile -t refs <<<"$listed"
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/$NAME.XXXXXX") || fail "no temporary directory"
trap 'rm -rf -- "${work:?}"' EXIT
trap 'exit 2' INT TERM

for variable in $(compgen -e | grep -E '^(GRYPE|SYFT)_' || true); do
    unset "$variable"
done

curl -sSfL --proto '=https' --retry 3 -o "$work/grype.tar.gz" "$SCANNER_URL" ||
    fail "the Grype archive could not be downloaded"
printf '%s  %s\n' "$SCANNER_SHA256" "$work/grype.tar.gz" | sha256sum -c --status - ||
    fail "the Grype archive does not match its sha256"
tar -xzf "$work/grype.tar.gz" -C "$work" grype || fail "the Grype archive could not be unpacked"

# An explicit configuration file keeps any .grype.yaml of the repository or of the home directory out.
: >"$work/grype.yaml"
export GRYPE_DB_CACHE_DIR="$work/db"
export GRYPE_CHECK_FOR_APP_UPDATE=false
export GRYPE_EXTERNAL_SOURCES_ENABLE=false
export GRYPE_DB_REQUIRE_UPDATE_CHECK=true
grype() { (cd "$work" && ./grype -c "$work/grype.yaml" "$@" </dev/null); }

grype db update >&2 || fail "the vulnerability database could not be downloaded"
built=$(grype db status -o json | python3 -I -c 'import json, sys; s = json.load(sys.stdin); assert s["valid"]; print(s["built"])') ||
    fail "the vulnerability database could not be downloaded or is not valid"
export GRYPE_DB_AUTO_UPDATE=false
echo "$NAME: Grype $SCANNER_VERSION, vulnerability database built $built"

: >"$work/findings.tsv"
: >"$work/scanned.tsv"
incomplete=()

not_done() {
    incomplete+=("$1")
    echo "::error::$NAME: $1"
}

# scan <reference in the local Docker> <name in the output>
scan() {
    local reference=$1 label=$2
    if ! grype "docker:$reference" -o json --file "$work/result.json" >"$work/scan.log" 2>&1; then
        tail -n 30 "$work/scan.log" >&2
        not_done "the image could not be scanned: $label"
        return 0
    fi
    if python3 -I - "$work/result.json" "$label" "$work/findings.tsv" "$work/scanned.tsv" <<'PYTHON'
import json
import sys

result, label, findings, scanned = sys.argv[1:5]
with open(result, encoding="utf-8") as handle:
    document = json.load(handle)
matches = [(match, "") for match in document["matches"]]
matches += [(match, " (set aside by a default rule of Grype)") for match in document.get("ignoredMatches") or []]
rows = set()
for match, note in matches:
    vulnerability, artifact = match["vulnerability"], match["artifact"]
    severity = vulnerability.get("severity")
    if severity not in ("High", "Critical"):
        continue
    fix = vulnerability.get("fix") or {}
    versions = ",".join(fix.get("versions") or [])
    state = "fixed in " + versions if fix.get("state") == "fixed" or versions else (fix.get("state") or "unknown")
    rows.add((severity, vulnerability["id"], artifact["name"], artifact["version"], state + note))
rows = sorted(rows, key=lambda row: (row[0] != "Critical", row[1:]))
critical = sum(1 for row in rows if row[0] == "Critical")
blocking = sum(1 for row in rows if row[0] == "Critical" and row[4].startswith("fixed in "))
with open(findings, "a", encoding="utf-8") as handle:
    for row in rows:
        handle.write("\t".join((label,) + row) + "\n")
with open(scanned, "a", encoding="utf-8") as handle:
    handle.write("%s\t%d\t%d\t%d\n" % (label, len(rows) - critical, critical, blocking))
print("scan-images: scanned %s: High %d, Critical %d (with a published fix: %d)" % (label, len(rows) - critical, critical, blocking))
PYTHON
    then :; else not_done "the result of the scan could not be read: $label"; fi
}

for reference in "${refs[@]}"; do
    echo "$NAME: pulling $reference"
    if docker pull --quiet "$reference" >"$work/pull.log" 2>&1; then
        scan "$reference" "$reference"
    else
        tail -n 10 "$work/pull.log" >&2
        not_done "the image could not be pulled: $reference"
    fi
done

if [ -n "$BUILDS" ]; then
    while read -r tag context dockerfile php; do
        args=()
        [ "$php" = - ] || args=(--build-arg "PHP_VERSION=$php")
        label="built from $dockerfile ($([ "$php" = - ] && echo "default PHP line" || echo "PHP $php"))"
        echo "$NAME: building the image $label"
        if docker build "${args[@]}" --file "$ROOT/$dockerfile" --tag "peak-sim-scan:$tag" "$ROOT/$context" \
            </dev/null >"$work/build.log" 2>&1; then
            scan "peak-sim-scan:$tag" "$label"
        else
            tail -n 30 "$work/build.log" >&2
            not_done "the image could not be built: $label"
        fi
    done <<<"$BUILDS"
fi

python3 -I - "$work/findings.tsv" "$work/scanned.tsv" "$built" "$SCANNER_VERSION" "$work/summary.md" <<'PYTHON'
import sys

findings, scanned, built, version, summary = sys.argv[1:6]
with open(findings, encoding="utf-8") as handle:
    rows = [line.rstrip("\n").split("\t") for line in handle]
with open(scanned, encoding="utf-8") as handle:
    images = [line.rstrip("\n").split("\t") for line in handle]

print()
print("Findings of severity High and Critical (Grype %s, vulnerability database built %s)" % (version, built))
print("image | severity | vulnerability | package | version | fix")
for row in rows:
    print(" | ".join(row))
print()
print("Scanned images: %d" % len(images))
for label, high, critical, blocking in images:
    print("  %s: High %s, Critical %s (with a published fix: %s)" % (label, high, critical, blocking))

# The summary of a workflow step has a size limit, so it holds one line per vulnerability with the packages and
# images it was found in; every finding is named in it.
grouped = {}
for label, severity, identifier, package, installed, fix in rows:
    entry = grouped.setdefault((severity != "Critical", severity, identifier), (set(), set()))
    entry[0].add("%s %s (%s)" % (package, installed, fix))
    entry[1].add(label)
numbers = {image[0]: str(number) for number, image in enumerate(images, 1)}
with open(summary, "w", encoding="utf-8") as handle:
    handle.write("### Image scan: findings of severity High and Critical\n\n")
    handle.write("Grype %s, vulnerability database built %s.\n\n" % (version, built))
    for label, high, critical, blocking in images:
        handle.write("- image %s: `%s`: High %s, Critical %s (with a published fix: %s)\n"
                     % (numbers[label], label, high, critical, blocking))
    handle.write("\n```\n")
    for (_, severity, identifier), (packages, labels) in sorted(grouped.items()):
        handle.write("%s %s: %s [images %s]\n" % (severity, identifier, "; ".join(sorted(packages)),
                     ",".join(sorted((numbers[label] for label in labels), key=int))))
    handle.write("```\n")
PYTHON

if [ ${#incomplete[@]} -gt 0 ]; then
    {
        echo
        echo "The scan is incomplete:"
        printf -- '- %s\n' "${incomplete[@]}"
    } | tee -a "$work/summary.md"
fi
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    cat "$work/summary.md" >>"$GITHUB_STEP_SUMMARY" || fail "the findings could not be appended to GITHUB_STEP_SUMMARY"
fi

blocking=$(awk -F '\t' '{ n += $4 } END { print n + 0 }' "$work/scanned.tsv")
if [ ${#incomplete[@]} -gt 0 ]; then
    fail "the scan could not be completed (${#incomplete[@]} image(s))"
fi
if [ "$blocking" -gt 0 ]; then
    echo "::error::$NAME: vulnerabilities of severity Critical with a published fix: $blocking (see the list above)"
    exit 1
fi
echo "$NAME: no vulnerability of severity Critical with a published fix"
