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
const read = p => readFileSync(p, 'utf8');
const pipeline = read('App/AudioPipeline.swift');
const playback = read('App/AudioPlayback.swift');
const bridge = read('App/StudioHost.swift');
const html = read('App/Studio/index.html');
const modifier = read('App/VoiceModifier.swift');
const gate = read('App/AudioEgressGate.swift');
assert.match(read('App/Info.plist'), /NSMicrophoneUsageDescription/);
assert.match(gate, /HMAC<SHA256>\.isValidAuthenticationCode/);
assert.match(modifier, /AVAudioUnitEQ/);
assert.match(modifier, /AVAudioUnitTimePitch/);
assert.match(pipeline, /gate\.accept\(signed, session: current\)/);
assert.match(pipeline, /gate\.dequeue\(session: current\)/);
assert.match(pipeline, /func cancel\(\)/);
assert.match(pipeline, /gate\.block\(\)/);
assert.doesNotMatch(playback, /inputNode|installTap/);
for (const action of ['startRecording','cancelRecording','stopAndCommitRecording','playVoiceClip','stopVoiceClip']) {
  assert.ok(bridge.includes('case "' + action + '"'), 'missing native handler: ' + action);
  assert.match(html, new RegExp("action:\\s*'" + action + "'"), 'missing JS event: ' + action);
}
assert.match(bridge, /name: "rabbitAudio"/);
assert.match(bridge, /rabbitNativeAudioEvent/);
assert.match(html, /nativeAudio\(\{\s*action:\s*'cancelRecording'\s*\}\)/);
assert.match(html, /audioCommitted/);
assert.match(html, /audioError/);
assert.match(html, /if \(!clipId\) return/);
assert.doesNotMatch(html.slice(html.indexOf('function addVoice('), html.indexOf('window.rabbitNativeAudioEvent')), /setInterval/);
console.log('PASS: static native audio bridge, cancellation, gate-only playback, EQ, HMAC wiring');
JS
