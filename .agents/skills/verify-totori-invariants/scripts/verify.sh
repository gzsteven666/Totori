#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/totori-invariants.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export TMPDIR="$tmp"
printf 'import Foundation\nexit(CancellationProperties.verify() ? 0 : 1)\n' > "$tmp/main.swift"
check() {
    swiftc "$1" Checks/CancellationProperties.swift "$tmp/main.swift" -o "$tmp/run" || return 2
    "$tmp/run"
}
src=Sources/ConversionCancellation.swift
check "$src"
if [[ ${1:-} == --mutation ]]; then
    # Remove delivery to a process registered after cancellation, only in a scratch copy.
    sed '/^[[:space:]]*handler()$/d' "$src" > "$tmp/mutant.swift"
    if check "$tmp/mutant.swift" > "$tmp/log"; then echo 'Mutation escaped'; exit 1; fi
    grep '^FAIL cancellation trace ' "$tmp/log"
    echo 'PASS detected missing cancellation'
    check "$src"
fi
uv run --no-project --with z3-solver==4.13.4.0 scripts/prove-invariants.py
