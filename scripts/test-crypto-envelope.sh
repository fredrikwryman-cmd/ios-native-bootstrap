#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# ETAPP 09: kor E2EE-kuverttesterna, inklusive den vaddrade ramen v2 (4096/65536 B pa traden).
# IdentityManager behovs for nyckelparen; den ror aldrig nyckelringen med ephemeral: true.
xcrun --sdk macosx swiftc -parse-as-library \
  App/PostQuantum.swift \
  App/CoverTraffic.swift \
  App/IdentityManager.swift \
  App/CryptoEnvelopeEngine.swift \
  tests/CryptoEnvelopeTests.swift \
  -o "$tmp/crypto-envelope-tests"
"$tmp/crypto-envelope-tests"
