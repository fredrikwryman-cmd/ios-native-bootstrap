#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# ETAPP 12: kontrollerar att relatrafiken ar fail-closed och bara gar genom en fardig Tor-krets.
# Sjalva kretsen ar fejkad; det som testas ar grinden och livscykeln, inte Tor.
xcrun --sdk macosx swiftc -parse-as-library \
  App/PostQuantum.swift \
  App/CoverTraffic.swift \
  App/IdentityManager.swift \
  App/CryptoEnvelopeEngine.swift \
  App/TorTransportManager.swift \
  tests/TorTransportTests.swift \
  -o "$tmp/tor-transport-tests"
"$tmp/tor-transport-tests"
