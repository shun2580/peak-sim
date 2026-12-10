#!/usr/bin/env bash
# Probe: always says there is nothing to check.
out=""
if [ "${1:-}" = "--github-output" ]; then out=${2:-}; fi
if [ -n "$out" ]; then
    printf 'applicable=false\n' >> "$out"
else
    printf '{"applicable": false, "reason": "probe"}\n'
fi
exit 0
