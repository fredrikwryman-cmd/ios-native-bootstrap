#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
[[ "$(git hash-object App/RabbitV1.swift)" == "9de2379f1976480adb1babc33bd76cb5a1f9939b" ]] || { echo "Crypto source differs from verified lab; rerun compatibility first."; exit 1; }
xcrun --sdk macosx swiftc -parse-as-library App/RabbitV1.swift App/NativeNotesAPI.swift tests/NativeNotesAPIContract.swift -o "$temp/contract"
"$temp/contract" "$temp"
node tests/check-native-wire.mjs "$temp"
