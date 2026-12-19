// Offline regression checks for the Studio bridge source and the actual JS status renderer.
// Run: node tests/studio-bridge.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
const swift = readFileSync('App/StudioHost.swift', 'utf8').replace(/\r\n/g, '\n');
// Normaliserade radslut: filen checkas ut med CRLF pa Windows, och blocken nedan klipps ut pa
// radslut. Pa runnern ar den LF. Testet ska mata koden, inte utcheckningens radslut.
const html = readFileSync('App/Studio/index.html', 'utf8').replace(/\r\n/g, '\n');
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

// ---------- ETAPP 14: Burn-after-reading, DOM-rensning och systemnotiser ----------
// Kör den riktiga koden ur index.html i stället för att leta efter den med grep.
const cut = (from, to) => {
  const a = html.indexOf(from), b = html.indexOf(to, a);
  assert.ok(a >= 0 && b > a, 'hittade inte blocket: ' + from);
  return html.slice(a, b);
};
const burnSource = cut('const burnTimers = new Set();', '/* ---------- Systemnotiser ---------- */');
const noticeSource = cut('const SYSTEM_NOTICES = {', '/* ---------- Stealth Lock ---------- */');
const wipeSource = cut('function wipeDOM() {', '\nwindow.rabbitNativeWipeDOM');

const intervals = new Map();
const timeouts = [];
let ivNext = 0;
const posted = [];
const chatStub = { innerHTML: 'gammalt', insertAdjacentHTML(_, h) { chatStub.innerHTML += h; } };
const vsStub = { dataset: { s: 'review' }, setAttribute(k, v) { vsStub[k] = v; } };
const makeRow = (opts = {}) => ({
  isConnected: true, removed: false, children: [],
  classList: { names: new Set(), add(c) { this.names.add(c); } },
  appendChild(c) { this.children.push(c); return c; },
  remove() { this.removed = true; this.isConnected = false; },
  querySelectorAll(sel) {
    if (sel === '[data-native-note]') return (opts.notes || []).map(id => ({ dataset: { nativeNote: id } }));
    if (sel === '[data-clip]') return (opts.clips || []).map(id => ({ dataset: { clip: id } }));
    return [];
  },
});
const burnCtx = {
  I: { fire: '<svg/>', info: '<svg/>' },
  notes: {},
  timers: [7],
  cur: null,
  lastFrom: 'in',
  chat: chatStub,
  vs: vsStub,
  vsBackdrop: { classList: { removed: [], remove(c) { this.removed.push(c); } } },
  seenEnvelopes: new Set(['env-gammal']),
  relayPending: { m1: {} },
  esc: t => String(t),
  scrollDown() {},
  closeSheet() {},
  clearField() { burnCtx.fieldCleared = true; },
  setMode(m) { burnCtx.mode = m; },
  clearTimeout() {},
  setTimeout(fn) { timeouts.push(fn); return timeouts.length; },
  setInterval(fn) { const id = ++ivNext; intervals.set(id, fn); return id; },
  clearInterval(id) { intervals.delete(id); },
  document: { createElement: () => ({ className: '', innerHTML: '', setAttribute(k, v) { this[k] = v; } }) },
  window: {
    rabbitBurnSeconds: 0,
    webkit: { messageHandlers: { rabbitAudio: { postMessage: m => posted.push(m) } } },
  },
};
vm.createContext(burnCtx);
// const-deklarationer i ett vm-skript hamnar inte på kontextobjektet, så de lyfts ut uttryckligen.
vm.runInContext(burnSource + '\n' + noticeSource + '\n' + wipeSource
  + '\n;this.T = { burnClock, burnTimers, SYSTEM_NOTICES, armBurn, burnRow, wipeDOM };', burnCtx);
const T = burnCtx.T;
const tick = n => { for (let i = 0; i < n; i++) for (const fn of [...intervals.values()]) fn(); };

// Klockan ska följa samma form som BurnPolicy.clock i Swift.
for (const [secs, text] of [[30, '0:30'], [0, '0:00'], [60, '1:00'], [299, '4:59'], [3599, '59:59'],
                            [3600, '1:00:00'], [86399, '23:59:59']]) {
  assert.equal(T.burnClock(secs), text, 'fel klocka för ' + secs + ' s');
}

// Utan tid satt får bubblan ingen nedräkning alls.
burnCtx.window.rabbitBurnSeconds = 0;
const untimed = makeRow();
T.armBurn(untimed);
assert.equal(untimed.children.length, 0, 'ingen tid betyder ingen nedräkning');
assert.equal(intervals.size, 0, 'ingen timer startas utan tid');

// Med 30 s ska bubblan räkna ned och sedan raderas, och spåren av den försvinna.
burnCtx.window.rabbitBurnSeconds = 30;
burnCtx.notes['n1'] = { secret: 'portkod' };
const timed = makeRow({ notes: ['n1'], clips: ['clip-1'] });
T.armBurn(timed);
const badge = timed.children[0];
assert.match(badge.innerHTML, /0:30/, 'nedräkningen börjar på 0:30');
assert.equal(badge.className, 'burnc', 'nedräkningen är den diskreta raden, inte metaraden');
tick(1);
assert.match(badge.innerHTML, /0:29/, 'nedräkningen tickar');
tick(28);
assert.match(badge.innerHTML, /0:01/, 'nedräkningen är kvar vid 1 s');
assert.equal(timed.removed, false, 'bubblan lever tills den når noll');
assert.ok(burnCtx.notes['n1'], 'anteckningen finns kvar tills dess');
tick(1);
assert.equal(intervals.size, 0, 'timern stannar vid noll');
assert.ok(timed.classList.names.has('burning'), 'bubblan tonar ut');
assert.equal(burnCtx.notes['n1'], undefined, 'anteckningen raderas ur det lokala minnet');
// Jämförs fält för fält: objektet skapades inne i vm-kontexten och har en annan prototyp.
assert.equal(posted.length, 1, 'exakt ett klipp ska nollställas');
assert.equal(posted[0].action, 'purgeVoiceClip', 'röstklippet nollställs i appens minne, inte bara i DOM:en');
assert.equal(posted[0].clipId, 'clip-1', 'rätt klipp nollställs');
timeouts.forEach(fn => fn());
assert.equal(timed.removed, true, 'noden försvinner ur DOM:en');

// Systemnotisen hämtar sin text ur den stängda listan, aldrig från motparten.
assert.deepEqual(Object.keys(T.SYSTEM_NOTICES), ['screenshot'], 'listan är stängd');
chatStub.innerHTML = '';
burnCtx.window.rabbitNativeSystemNotice('screenshot', true, false);
assert.match(chatStub.innerHTML, /Du tog en skärmdump/, 'egen skärmdump syns i flödet');
burnCtx.window.rabbitNativeSystemNotice('screenshot', false, false);
assert.match(chatStub.innerHTML, /Motparten tog en skärmdump/, 'motpartens skärmdump syns i flödet');
burnCtx.window.rabbitNativeSystemNotice('screenshot', true, true);
assert.match(chatStub.innerHTML, /kunde inte skickas/, 'en varning som inte gick fram sägs rakt ut');
chatStub.innerHTML = '';
burnCtx.window.rabbitNativeSystemNotice('vad-som-helst', false, false);
assert.equal(chatStub.innerHTML, '', 'en okänd token ritar ingenting');

// Stealth Lock: wipeDOM ska lämna flödet tomt och inga timrar igång.
burnCtx.window.rabbitBurnSeconds = 300;
const survivor = makeRow();
T.armBurn(survivor);
assert.equal(intervals.size, 1, 'en nedräkning är igång före låsningen');
chatStub.innerHTML = '<div class="row">Portkoden är 4471#</div>';
burnCtx.notes['n2'] = { secret: 'kvar' };
T.wipeDOM();
assert.equal(chatStub.innerHTML, '', 'inget meddelande ligger kvar i webbvyns DOM');
assert.equal(Object.keys(burnCtx.notes).length, 0, 'inga anteckningskort ligger kvar');
assert.equal(intervals.size, 0, 'ingen nedräkning överlever låsningen');
assert.equal(T.burnTimers.size, 0, 'listan över nedräkningar töms');
assert.equal(burnCtx.seenEnvelopes.size, 0, 'kuvertspåren nollställs');
assert.equal(Object.keys(burnCtx.relayPending).length, 0, 'inga halvskickade meddelanden ligger kvar');
assert.equal(burnCtx.fieldCleared, true, 'utkastet i inmatningsfältet rensas');
assert.equal(vsStub.dataset.s, 'idle', 'röstpanelen stängs');
assert.equal(burnCtx.lastFrom, null, 'radgrupperingen nollställs');

// Swift-sidan måste faktiskt kalla på rensningen, i rätt ordning, och bygga upp igen vid upplåsning.
for (const required of [
  'func wipeChatDOM()', 'window.rabbitNativeWipeDOM', 'func reloadChatAfterUnlock()',
  'window.rabbitNativeReloadChat', 'lock.onUnlock {', 'bridge.wipeChatDOM()',
  'func reportScreenshot()', 'CryptoEnvelopeEngine.sealSystem(.screenshot',
  'if veiled { PrivacyVeil() }', 'veiled = phase != .active',
]) assert.ok(swift.includes(required), 'saknas i StudioHost: ' + required);
const lockBlock = swift.slice(swift.indexOf('lock.onLock {'), swift.indexOf('lock.onUnlock {'));
assert.ok(lockBlock.indexOf('bridge.wipeChatDOM()') < lockBlock.indexOf('bridge.purgeAllAudio()'),
          'DOM-rensningen måste ligga först i låshanteraren');


// ---------- ETAPP 16: temat och nederkanten ----------

// Sidan tar emot ett tema fran native, och gor det genom en funktion som native faktiskt anropar.
assert.ok(/window\.rabbitNativeSetTheme\s*=/.test(html),
  'sidan maste exponera rabbitNativeSetTheme for native');
assert.ok(swift.includes('window.rabbitNativeSetTheme'),
  'StudioHost maste anropa sidans tema-funktion');
assert.ok(swift.includes('bridge.pushTheme(dark: bridge.resolvedDark)'),
  'temat maste skickas sa fort dokumentet laddat, annars ritas fel tema forst');

// Ljust ar startlaget i appen. Demon i en vanlig flik far fortfarande folja webblasaren.
const boot = html.slice(html.indexOf('const isNativeHost'));
assert.ok(/isNativeHost \? 'light'/.test(boot),
  'appen ska starta i ljust tema, inte i systemets');
assert.ok(/prefersDark \? 'dark' : 'light'/.test(boot),
  'utan app ska sidan folja webblasarens eget lage');

// setTheme far inte krascha pa demons temavaxlare, som inte finns i appen.
const setThemeBlock = html.slice(html.indexOf('function setTheme(t) {'),
                                 html.indexOf('function setTheme(t) {') + 600);
assert.ok(/if \(!active \|\| !ind\) return;/.test(setThemeBlock),
  'setTheme maste klara sig utan demons temavaxlare');

// Nederkanten: inget av en annan farg under inmatningsfaltet.
assert.ok(/\.app,\.screen,\.chat\{background:var\(--chat\)!important\}/.test(html),
  'chattytans farg maste malas hela vagen ned');
assert.ok(/\.app::after\{[^}]*height:env\(safe-area-inset-bottom/.test(html),
  'ett lager i chattytans farg maste ligga bakom hemindikatorn');
assert.ok(swift.includes('.ignoresSafeArea(.container, edges: .bottom)'),
  'webbvyn maste na skarmkanten, annars lyser fonstret igenom som en vit klack');
assert.ok(swift.includes('StudioChatScreen.surface(dark: scheme == .dark)'),
  'bakgrunden bakom webbvyn maste vara sidans chattyta, inte systemets');

console.log('PASS: open/revoke guard model, stale generations and JS timer cancellation, '
  + 'burn-after-reading countdown and deletion, DOM wipe on Stealth Lock, closed system notices, '
  + 'light theme pushed from native and a chat that reaches the bottom edge');
