#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
node vectors.mjs generate "$work/vectors.json"
xcrun --sdk macosx swiftc -parse-as-library RabbitV1.swift CompatibilityTests.swift -o "$work/compat"
"$work/compat" "$work/vectors.json" "$work/results.json"
node vectors.mjs verify "$work/vectors.json" "$work/results.json"
echo "PASS: native/web compatibility suite completed"
