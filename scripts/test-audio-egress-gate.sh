#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
xcrun --sdk macosx swiftc -parse-as-library App/AudioEgressGate.swift tests/AudioEgressGateTests.swift -o "$tmp/audio-gate-tests"
"$tmp/audio-gate-tests"
node --input-type=module <<'JS'
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
const pipeline = readFileSync('App/AudioPipeline.swift', 'utf8');
const playback = readFileSync('App/AudioPlayback.swift', 'utf8');
const plist = readFileSync('App/Info.plist', 'utf8');
assert.match(plist, /NSMicrophoneUsageDescription/);
assert.match(pipeline, /gate\.accept\(/);
assert.match(pipeline, /gate\.block\(\)/);
assert.match(playback, /gate\.dequeue\(session:/);
assert.doesNotMatch(playback, /inputNode|installTap/);
console.log('PASS: capture, gate and playback separation (static checks)');
JS
