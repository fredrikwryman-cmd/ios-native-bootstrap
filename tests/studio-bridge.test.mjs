// Offline regression checks for the Studio bridge source and the actual JS status renderer.
// Run: node tests/studio-bridge.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
const swift = readFileSync('App/StudioHost.swift', 'utf8');
const html = readFileSync('App/Studio/index.html', 'utf8');
for (const required of [
  'note.generation &+= 1', '!note.inFlight, !note.terminal',
  'current.generation == generation', 'current.inFlight, !current.terminal',
  'reader?.id != id', 'activeReaderID == id',
  'readerDismissed()', 'case .uncertain:',
]) assert.ok(swift.includes(required), 'missing concurrency guard: ' + required);
// Model the exact bridge transitions: open holds the per-note lock until sheet dismissal.
function gate() {
  let generation = 0, inFlight = false, terminal = false;
  return {
    begin() { if (inFlight || terminal) return null; inFlight = true; return ++generation; },
    finish(g, final = false) { if (!inFlight || terminal || g !== generation) return false; inFlight = false; terminal = final; return true; },
    get state() { return {generation, inFlight, terminal}; },
  };
}
{
  const n = gate();
  const open = n.begin();
  assert.equal(n.begin(), null, 'revoke blocked during open');
  assert.equal(n.finish(open), true);
  const revoke = n.begin();
  assert.equal(n.finish(open, true), false, 'late open result ignored');
  assert.equal(n.finish(revoke, true), true);
  assert.equal(n.begin(), null, 'terminal note cannot reopen');
}
{
  const n = gate();
  const revoke = n.begin();
  assert.equal(n.begin(), null, 'open blocked during revoke');
  assert.equal(n.finish(revoke), true);
  assert.ok(n.begin() > revoke, 'failed revoke permits a new generation');
}
const start = html.indexOf('function setNoteState(id, state, generation) {');
const end = html.indexOf('\n}\n', start);
assert.ok(start >= 0 && end > start, 'real status function found');
const source = html.slice(start, end + 2);
const callbacks = new Map();
let next = 0;
const card = { classList: { add() {} } };
const el = {
  firstElementChild: card, offsetHeight: 50, innerHTML: '', style: {},
  animate() { return { cancel() {}, onfinish: null }; },
};
const n = { state: 'sealed', generation: 0, el };
const ctx = {
  notes: { real: n },
  clearTimeout(id) { callbacks.delete(id); },
  setTimeout(fn) { const id = ++next; callbacks.set(id, fn); return id; },
  now() { return '12:00'; }, noteHTML(note) { return note.state; },
};
vm.createContext(ctx);
vm.runInContext(source, ctx);
ctx.setNoteState('real', 'uncertain', 1);
const oldCallback = callbacks.get(1);
ctx.setNoteState('real', 'opened', 2);
oldCallback(); // Even if an already-queued timeout fires, its token must reject it.
assert.equal(n.state, 'sealed', 'old animation cannot commit stale state');
for (const fn of [...callbacks.values()]) fn();
assert.equal(n.state, 'opened', 'newest confirmed state wins');
ctx.setNoteState('real', 'uncertain', 1);
assert.equal(n.state, 'opened', 'old Swift generation ignored');
console.log('PASS: open/revoke guard model, stale generations and JS timer cancellation');
