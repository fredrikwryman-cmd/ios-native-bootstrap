#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# ETAPP 15: brusflodets schemalaggning och hybridnyckelutbytet. Tickern ar utbytt mot en klocka som
# inte gar av sig sjalv, sa reglerna gar att kontrollera utan att vanta i 35 sekunder. ML-KEM finns
# bara fran macOS 26; runnern kor macOS 26, sa den riktiga vagen testas dar och fallbacken gar att
# kontrollera overallt.
xcrun --sdk macosx swiftc -parse-as-library \
  App/PostQuantum.swift \
  App/CoverTraffic.swift \
  App/IdentityManager.swift \
  App/CryptoEnvelopeEngine.swift \
  tests/CoverAndPQTests.swift \
  -o "$tmp/cover-and-pq-tests"
"$tmp/cover-and-pq-tests"
