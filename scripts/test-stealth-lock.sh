#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# ETAPP 13: kontrollerar Stealth Lock, nodgesten, fem-sekundersnedrakningen, profilen och drop-koden.
# Keychain och UIKit finns inte i ett kommandoradsbygge, darfor kors lasets lagring mot
# InMemoryStealthStore och harstrukturen bakom knappen testas som ren aritmetik.
xcrun --sdk macosx swiftc -parse-as-library \
  App/PostQuantum.swift \
  App/CoverTraffic.swift \
  App/IdentityManager.swift \
  App/CryptoEnvelopeEngine.swift \
  App/StealthLock.swift \
  App/ProfileStore.swift \
  App/VoiceMemoWaveform.swift \
  App/Sources/Components/FoldInHalfNoteTicketView.swift \
  App/Sources/Components/VoiceMemoCaptureCardView.swift \
  App/AvatarLens.swift \
  App/GesturePadPhysics.swift \
  App/GestureEnrollmentFlow.swift \
  App/DropInbox.swift \
  tests/StealthLockTests.swift \
  -o "$tmp/stealth-lock-tests"
"$tmp/stealth-lock-tests"
