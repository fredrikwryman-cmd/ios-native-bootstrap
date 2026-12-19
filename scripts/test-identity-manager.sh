#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# ETAPP 10: kontaktkoden bar nu kon som delaren lyssnar pa, inne i det signerade omradet.
xcrun --sdk macosx swiftc -parse-as-library \
  App/PostQuantum.swift \
  App/CoverTraffic.swift \
  App/IdentityManager.swift \
  App/CryptoEnvelopeEngine.swift \
  tests/IdentityManagerTests.swift \
  -o "$tmp/identity-manager-tests"
"$tmp/identity-manager-tests"
