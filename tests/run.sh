#!/bin/bash
# Run every tests/test_*.sh (or the ones given) in a fresh bash process.
# Tests only use temporary HOME/XDG trees and mocks; see tests/lib/assert.sh.
#
# Usage: tests/run.sh [-v] [tests/test_x.sh ...]
# Exit code: 0 when every test file passes.

set -u
if [ "${EUID:-0}" = 0 ] || [ "${UID:-0}" = 0 ]; then
    printf 'Refusing to run the test suite as root.\n' >&2
    exit 1
fi
here=$(cd -P "$(dirname "$0")" && pwd -P)

if [ "${1:-}" = "-v" ]; then
    export T_VERBOSE=1
    shift
fi

if [ $# -eq 0 ]; then
    set -- "$here"/test_*.sh
fi

failed=0
for t in "$@"; do
    printf '\n### %s\n' "$(basename "$t")"
    if ! bash "$t"; then
        failed=$((failed + 1))
    fi
done

printf '\n'
if [ "$failed" -ne 0 ]; then
    printf 'FAILED: %d test file(s)\n' "$failed"
    exit 1
fi
printf 'ALL TEST FILES PASSED\n'
