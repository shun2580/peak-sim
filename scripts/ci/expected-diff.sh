#!/usr/bin/env bash
# The one way an intended difference gets through a comparison before and after a dependency change: a file in the
# pull request that names the difference, which the code owner has to approve (.github/CODEOWNERS).
#
#   scripts/ci/expected-diff.sh --name=<comparison> --diff=<file> --base=<rev> --head=<rev> --summary=<file>
#
# A comparison calls this only when it found a difference, and exits with the status of this script. A comparison that
# found none needs no file.
#
# --diff holds the whole difference, one line per difference: nothing left out, sampled or cut short (a long value may
# stand there as the sha256 of all of it), and nothing that changes when the same comparison runs again, such as commit
# ids, times, durations, memory figures or temporary paths. The sha256 of a difference is that of these lines sorted
# bytewise, each ended by a newline: `LC_ALL=C sort <file> | sha256sum`.
#
# The expected difference is scripts/ci/expected-diff/<comparison>.txt, read from the head commit:
#
#   sha256: <64 lower-case hexadecimal digits>
#   <what differs and why that is intended: at least one line of text>
#
# It is accepted only when the pull request writes it (the file at head is not the file at base) and its sha256 is the
# sha256 of the difference found now. So a file left over from an earlier pull request lets nothing through.
#
# The result is appended to --summary and printed.
# Exit status: 0 accepted; 1 not accepted; 2 usage, or it could not be judged.
set -euo pipefail

NAME="expected-diff"
DIR=scripts/ci/expected-diff

usage() {
    echo "usage: scripts/ci/$NAME.sh --name=<comparison> --diff=<file> --base=<rev> --head=<rev> --summary=<file>" >&2
}

name="" diff="" base="" head="" summary=""
for arg in "$@"; do
    case $arg in
        --name=*) name=${arg#--name=} ;;
        --diff=*) diff=${arg#--diff=} ;;
        --base=*) base=${arg#--base=} ;;
        --head=*) head=${arg#--head=} ;;
        --summary=*) summary=${arg#--summary=} ;;
        -h | --help) usage; exit 0 ;;
        *) usage; echo "::error::$NAME: unknown argument: $arg"; exit 2 ;;
    esac
done

cannot_judge() {
    echo "$NAME: $1" >&2
    echo "::error::$NAME: the expected difference could not be judged: $1"
    exit 2
}

if [ -z "$name" ] || [ -z "$diff" ] || [ -z "$base" ] || [ -z "$head" ] || [ -z "$summary" ]; then
    usage
    cannot_judge "every option is required"
fi
case $name in
    *[!a-z0-9-]*) cannot_judge "not a comparison name: $name" ;;
esac

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
base_sha=$(git -C "$ROOT" rev-parse --verify --quiet "$base^{commit}") || cannot_judge "the base commit is not here: $base"
head_sha=$(git -C "$ROOT" rev-parse --verify --quiet "$head^{commit}") || cannot_judge "the head commit is not here: $head"
# A difference was reported, so there is something to name: without its lines nothing may pass.
[ -f "$diff" ] && [ -s "$diff" ] || cannot_judge "the file with the difference is missing or empty"

actual=$(LC_ALL=C sort -- "$diff" | sha256sum) || cannot_judge "the sha256 of the difference could not be taken"
actual=${actual%% *}
lines=$(grep -c '' -- "$diff") || cannot_judge "the difference could not be read"

file=$DIR/$name.txt
# The object id of the file in a commit, or nothing when the commit has no such file.
blob_at() {
    git -C "$ROOT" ls-tree "$1" -- "$file" | awk '$2 == "blob" { print $3 }'
}
at_head=$(blob_at "$head_sha") || cannot_judge "git ls-tree failed on head"
at_base=$(blob_at "$base_sha") || cannot_judge "git ls-tree failed on base"

problem=""
if [ -z "$at_head" ]; then
    problem="there is no $file"
elif [ "$at_head" = "$at_base" ]; then
    problem="$file is the one the base already has: this pull request does not write it"
else
    text=$(git -C "$ROOT" cat-file blob "$at_head" | tr -d '\r') || cannot_judge "$file could not be read"
    named=$(grep -c '^sha256:' <<<"$text") || true
    expected=$(sed -n 's/^sha256: \([0-9a-f]\{64\}\)[[:space:]]*$/\1/p' <<<"$text")
    told=$(grep -v '^sha256:' <<<"$text" | grep -c '[^[:space:]]') || true
    if [ "$named" != 1 ] || [ -z "$expected" ]; then
        problem="$file must have exactly one line 'sha256: <64 lower-case hexadecimal digits>'"
    elif [ "$told" = 0 ]; then
        problem="$file says nothing about the difference: add what differs and why that is intended"
    elif [ "$expected" != "$actual" ]; then
        problem="$file names another difference (sha256 $expected)"
    fi
fi

# report <line>...
report() {
    printf '%s\n' "" "$@" | tee -a "$summary" || cannot_judge "the summary could not be written"
}

if [ -z "$problem" ]; then
    report "### expected difference ($name): ACCEPTED" "" \
        "sha256 of the difference: \`$actual\` ($lines lines)" \
        "It is the one \`$file\` of this pull request names. The code owner has to approve that file."
    exit 0
fi
report "### expected difference ($name): NOT ACCEPTED" "" \
    "$problem." "" \
    "sha256 of the difference: \`$actual\` ($lines lines)" "" \
    "If the difference is intended, write this sha256 to \`$file\` in this pull request and get the code owner's approval:" "" \
    '```' "sha256: $actual" "<what differs and why that is intended>" '```'
echo "::error::$name: the difference is not accepted: $problem. If it is intended, write 'sha256: $actual' with a summary of the difference to $file in this pull request and get the code owner's approval."
exit 1
