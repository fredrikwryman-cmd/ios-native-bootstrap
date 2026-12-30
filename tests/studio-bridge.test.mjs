// Offline regression checks for the Studio bridge source and the actual JS status renderer.
// Run: node tests/studio-bridge.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
const swift = readFileSync('App/StudioHost.swift', 'utf8').replace(/\r\n/g, '\n');
// ETAPP 17: filerna de nya kontrollerna läser. Samma normalisering: utcheckningens radslut ska
// aldrig kunna avgöra om ett test går igenom.
const read = f => readFileSync(f, 'utf8').replace(/\r\n/g, '\n');
const lockSwift = read('App/StealthLock.swift');
const physicsSwift = read('App/GesturePadPhysics.swift');
const lensSwift = read('App/AvatarLens.swift');
const avatarSwift = read('App/AvatarView.swift');
// ETAPP 18
const coverSwift = read('App/CoverTraffic.swift');
const plist = read('App/Info.plist');
const readme = read('README.md');
// ETAPP 18d
const distribute = read('scripts/distribute.sh');
const compliance = read('scripts/clear-export-compliance.py');
const testflight = read('.github/workflows/testflight.yml');
// ETAPP 18b
const burnControlSwift = read('App/BurnControl.swift');
const engineSwift = read('App/CryptoEnvelopeEngine.swift');
const torSwift = read('App/TorTransportManager.swift');
const torControllerObjC = read('Packages/TorBinary/Sources/TorCore/TORController.m');
const settingsSwift = read('App/SettingsView.swift');
const identityViewSwift = read('App/IdentitySheetView.swift');
const profileEditorSwift = read('App/OnboardingView.swift');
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
  inlineNoteID: null,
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
// ETAPP 17: skrivsignalen är en notis i kryptolagret men ritas aldrig som en rad i flödet, så den
// hör inte hemma i textlistan. Den plockas av före uppslaget.
assert.ok(!('typing' in T.SYSTEM_NOTICES), 'skrivsignalen ska inte ha någon flödestext');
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

// ---------- Tor control-port recovery and stable chat status ----------
assert.ok(torSwift.includes('"127.0.0.1:auto", forKey: "ControlPort"'),
  'Tor control port must bind to loopback TCP');
assert.ok(torSwift.includes('"127.0.0.1:auto", forKey: "SocksPort"'),
  'Tor SOCKS port must bind to loopback TCP');
assert.ok(torSwift.includes('config.cookieAuthentication = true'), 'control cookie authentication stays enabled');
assert.ok(torSwift.includes('.applicationSupportDirectory'), 'embedded Tor uses app-private Application Support');
assert.ok(torSwift.includes('values.isExcludedFromBackup = true'), 'Tor state is excluded from backup');
assert.ok(torSwift.includes('if !controller.isConnected'),
  'control port attachment must account for TorController connecting in its initializer');
assert.ok(torSwift.includes('retryControlPort(config, attemptsLeft: attemptsLeft)'),
  'failed control-port connection and authentication are retried');
assert.ok(torControllerObjC.includes('[self connect:nil]'),
  'regression anchor: TorController file initializer connects immediately');
assert.ok(html.includes("if (ev.clientMsgID) toast(ev.message || 'Reläfel', I.ban)"),
  'poll failures must not restart transient toast animations');
assert.ok(html.includes("ev.event === 'relayTransport'"), 'native Tor state drives the persistent chat status');
const relayStatusSource = cut('function relayStatusUpdate(', '\nfunction setRelayStatus');
const relayStatusContext = {};
vm.createContext(relayStatusContext);
vm.runInContext(relayStatusSource + '\n;this.update = relayStatusUpdate;', relayStatusContext);
const statusUpdate = relayStatusContext.update;
const disconnected = statusUpdate(null, false, 'Tor-kontrollporten är inte ansluten.');
assert.equal(disconnected.changed, true, 'first failure is shown');
const retry = statusUpdate(disconnected.key, false, 'Tor-kontrollporten är inte ansluten.');
assert.equal(retry.changed, false, 'same failure across retries does not toggle the banner');
const connected = statusUpdate(retry.key, true, 'Ansluten via Tor.');
assert.equal(connected.connected, true, 'connected state dismisses the banner');
assert.equal(connected.changed, true, 'banner dismisses once on recovery');
assert.equal(statusUpdate(connected.key, true, 'Ansluten via Tor.').changed, false,
  'repeated connected notifications do not replay the fade');
assert.equal(statusUpdate(connected.key, false, 'Tor-kontrollporten är inte ansluten.').changed, true,
  'a real later disconnect shows the status again');

// Original dark-green note cards use the protected one-time reader, not the Etapp 19 fold ticket.
assert.ok(!swift.includes('FoldInHalfNoteTicketView') && !swift.includes('activeTicket'),
  'the Etapp 19 native fold ticket must be removed');
assert.ok(/reader\s*=\s*StudioReaderRoute\(id: id, url: url, generation: note\.generation\)/.test(swift),
  'opening a real note must return to the original protected reader route');
assert.ok(!html.includes('Innehållet visas i den skyddade läsaren'), 'no placeholder countdown after opening');
assert.ok(read('App/StealthLock.swift').includes('#else\n    static let enabled = false'), 'DevUnlock is disabled in Release builds');

// The Settings/Identity redesign (96c50b0, bf0b922, ac09b85) deliberately moved the
// carousel to SettingsDetailsView, uses the device codename in Identity, and shows
// successful gesture changes inline. Verify those real interactions, not the retired layout.
const avatarCarouselSwift = read('App/AvatarCarousel.swift');
assert.ok(settingsSwift.includes('NavigationLink { SettingsDetailsView(bridge: bridge) }') &&
  settingsSwift.includes('AvatarCarousel(profiles: profiles)'),
  'the settings tab leads to the profile details and avatar editor');
assert.ok(!settingsSwift.includes('TextField(') && !settingsSwift.includes('showsAlias: true'),
  'Settings does not expose a name-editing field');
assert.ok(avatarCarouselSwift.includes('profiles.setAvatar(.builtIn(now))'),
  'selecting an avatar persists the selected built-in portrait');
assert.ok(identityViewSwift.includes('TextField("Kodnamn", text: $aliasDraft)') &&
  identityViewSwift.includes('identity.updateDisplayName(aliasDraft)') &&
  identityViewSwift.includes('aliasDraft = identity.displayName'),
  'the device codename can be edited, saved and restored on the Identity screen');
assert.ok(profileEditorSwift.includes('.buttonBorderShape(.capsule)'), 'profile actions use capsule buttons');
assert.ok(!avatarCarouselSwift.includes('BracketCorner'), 'avatar focus frame is removed');
assert.ok(/GestureChangeView\(kind: kind\)\s*\{\s*banner\s*=/.test(settingsSwift) &&
  /if let banner\s*\{\s*Text\(banner\)/.test(settingsSwift),
  'a successful gesture change still displays a confirmation in Settings');

const voiceStudio = read('App/VoiceStudioView.swift');
const voiceWidget = read('App/VoiceMemoWidget.swift');
assert.ok(!voiceStudio.includes('Profilen läggs på medan rösten spelas in'),
  'remove the long voice-profile explainer from the studio');
assert.ok(!voiceStudio.includes('Klippet skickas aldrig och sparas aldrig'),
  'remove the redundant clip privacy footer from the studio');
assert.ok(voiceStudio.includes('GeometryReader') && voiceStudio.includes('geometry.size.height * 0.46'), 'studio balances available height');
assert.ok(voiceWidget.includes('VStack(spacing: 10)'), 'player vertical spacing is compact');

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


// ---------- ETAPP 17: skrivbubblan, biljetten och mönsterlåset ----------

// Bubblan växer fram i tre steg, 70 ms isär, i de storlekar formgivningen anger.
assert.ok(/\.tw \.tw-s1\{width:6px;height:6px/.test(html), 'första cirkeln ska vara 6 pt');
assert.ok(/\.tw \.tw-s2\{width:11px;height:11px/.test(html), 'andra cirkeln ska vara 11 pt');
assert.ok(/\.tw \.tw-bub\{[^}]*width:62px;height:38px/.test(html), 'bubblan ska vara 62 x 38 pt');
assert.ok(/\.tw \.tw-s2\{[^}]*transition-delay:\.07s/.test(html), '70 ms till andra steget');
assert.ok(/\.tw \.tw-bub\{[^}]*transition-delay:\.14s/.test(html), '140 ms till tredje steget');

// Prickarna: 8 pt, en sekunds period, 5 pt lyft, 0,15 cykel förskjutning per prick.
assert.ok(/\.tw-dots i\{width:8px;height:8px/.test(html), 'prickarna ska vara 8 pt');
assert.ok(/animation:tw-wave 1s linear infinite/.test(html), 'perioden ska vara 1,0 s');
assert.ok(/translateY\(-5px\)/.test(html), 'lyftet ska vara 5 pt');
assert.ok(/\.tw-dots i:nth-child\(2\)\{animation-delay:-\.85s\}/.test(html),
  'andra pricken ska ligga 0,15 cykel efter');
assert.ok(/\.tw-dots i:nth-child\(3\)\{animation-delay:-\.70s\}/.test(html),
  'tredje pricken ska ligga 0,30 cykel efter');

// Texten tonar in genom oskärpa, prickarna krymper bort och satelliterna dras tillbaka.
assert.ok(/\.tw-text\{[^}]*filter:blur\(7px\)/.test(html), 'texten ska börja oskarp');
assert.ok(/\.tw\.done \.tw-text\{opacity:1;filter:blur\(0\)\}/.test(html), 'texten ska tona in skarp');
assert.ok(/\.tw\.done \.tw-dots\{transform:scale\(\.2\);opacity:0\}/.test(html), 'prickarna ska krympa bort');
assert.ok(/\.tw\.done \.tw-s1,\.tw\.done \.tw-s2\{transform:scale\(0\)/.test(html),
  'de två små cirklarna ska dras tillbaka in i hörnet');

// Det är SAMMA nod som morfar. Byttes bubblan ut mot en ny rad skulle meddelandet hoppa.
const typingSource = html.slice(html.indexOf('function showTyping'), html.indexOf('async function alexReply'));
assert.ok(/function resolveTyping\(w, text\)/.test(typingSource), 'bubblan ska lösas upp, inte bytas ut');
assert.ok(/w\.classList\.add\('done'\)/.test(typingSource), 'morfningen ska köras på samma nod');
assert.ok(/measureBubble\(text\)/.test(typingSource),
  'bubblan ska morfa mot en uppmätt storlek och inte mot en gissning');
assert.ok(/nativeHaptic\('soft'\)/.test(typingSource), 'en mjuk puls när meddelandet landar');

// En inkommande text morfar den bubbla som redan stod och skrev.
assert.ok(/if \(peerTyping && peerTyping\.isConnected\) \{\s*r = resolveTyping\(peerTyping, ev\.text\);/.test(html),
  'ett inkommande meddelande ska morfa den pågående skrivbubblan');

// Skrivsignalen går den krypterade vägen, och strypningen ligger i native.
assert.ok(swift.includes('CryptoEnvelopeEngine.sealSystem(.typing'),
  'skrivsignalen ska förseglas som varje annan systemnotis');
assert.ok(swift.includes('RelayJitter.wait()') && /func reportTyping\(\)/.test(swift),
  'skrivsignalen ska gå över reläet med samma jitter som allt annat');
assert.ok(/typingSignalWindow/.test(swift),
  'det måste finnas en strypning, annars bränner ett snabbt finger ratchetsteg');
assert.ok(/action: 'typing'/.test(html), 'sidan ska be native om en skrivsignal');
assert.ok(/notice === 'typing'/.test(html), 'sidan ska plocka av skrivsignalen före flödestexten');

// Biljetten: två sidor, vända från varandra, som viks längs mittvecket.
assert.ok(/\.tk-stack\{[^}]*transform-style:preserve-3d/.test(html), 'kortet ska vara en 3D-stapel');
assert.ok(/\.tk\.open \.tk-stack\{transform:rotateX\(-180deg\)\}/.test(html), 'kortet ska vändas ut och in');
assert.ok(/\.tk-back\{position:absolute;inset:0;transform:rotateX\(180deg\)\}/.test(html),
  'baksidan ska ligga på samma plats, vänd bort');
assert.ok(/backface-visibility:hidden/.test(html), 'baksidan får inte lysa igenom framsidan');
assert.ok(/\.tk-crease\{/.test(html), 'vecket ska synas');
assert.ok(/\.tk\.folding \.tk-shadow\{opacity:\.75\}/.test(html), 'skuggan ska djupna medan kortet står på kant');
assert.ok(/Förseglad engångsanteckning/.test(html), 'framsidan ska säga vad biljetten är');
assert.ok(/1 öppning/.test(html), 'framsidan ska säga att den öppnas en gång');
assert.ok(/Tryck för att öppna/.test(html), 'framsidan ska säga vad ett tryck gör');
assert.ok(/background:var\(--note\)/.test(html), 'biljetten ska ta sina färger ur temat, inte ur egna värden');

// Vikningen, nedräkningen och raderingen.
const ticketSource = html.slice(html.indexOf('function foldOpenTicket'), html.indexOf('chat.addEventListener'));
assert.ok(/nativeHaptic\('medium'\)/.test(ticketSource), 'en medelstark puls när kortet viks');
assert.ok(/startTicketCountdown/.test(ticketSource), 'baksidan ska räkna ned till självförstörelse');
assert.ok(/burnClock\(left\)/.test(html), 'nedräkningen ska använda samma klocka som burn-after-reading');
const ticketWipeSource = html.slice(html.indexOf('function wipeTicket'));
assert.ok(/body\.textContent = ''/.test(ticketWipeSource), 'raderingen ska tömma texten ur DOM:en');
assert.ok(/clearInterval\(ticketTimers\[id\]\)/.test(ticketWipeSource), 'raderingen ska stoppa klockan');
assert.ok(/data-ticket-wipe/.test(html), 'det ska finnas en knapp för omedelbar radering');

// Klartexten i ett RIKTIGT krypterat kort stannar i den skyddade läsaren.
assert.ok(/function foldOpenNative/.test(html), 'ett krypterat kort ska öppnas via den skyddade läsaren');
assert.ok(!swift.includes('.sheet(item: $bridge.reader'), 'chat notes are native inline views, never sheets');
assert.ok(!/data-ticket-text\][^;]*=\s*ev\.(plain|text|secret)/.test(html),
  'inget reläsvar får skrivas rakt in i biljettens textfält');

// Mönsterlåset: 3x3 i koden, och ritytans fysik bor i en egen fil som går att mäta.
assert.ok(/static let grid = 3/.test(lockSwift), 'rutnätet ska vara 3 x 3');
assert.ok(/static let snapRadius: CGFloat = 26/.test(physicsSwift), 'snappradien ska vara 26 pt');
assert.ok(/static let twangAmplitude: CGFloat = 7/.test(physicsSwift), 'utslaget ska vara 7 pt');
assert.ok(/static let shakeDistance: CGFloat = 10/.test(physicsSwift), 'skakningen ska vara 10 pt');
assert.ok(/static let rollbackStagger: TimeInterval = 0\.05/.test(physicsSwift), '50 ms mellan segmenten');
assert.ok(/static let popStagger: TimeInterval = 0\.06/.test(physicsSwift), '60 ms mellan punkterna');
assert.ok(/static let lightWaveDuration: TimeInterval = 0\.70/.test(physicsSwift), 'ljusvågen ska ta 0,7 s');
assert.ok(/needsGestureReenrollment/.test(lockSwift),
  'en gest från det gamla rutnätet måste gå att upptäcka, annars står appen låst utan nyckel');

// Avatarformen: samma andel i appen och på sidan.
assert.ok(/static let cornerRatio: CGFloat = 0\.30/.test(lensSwift), 'radien ska vara 30 % av sidan');
assert.ok(/border-radius:30%/.test(html), 'chattens avatar ska ha samma andel som appens');
assert.ok(/\.clipShape\(AvatarView\.shape\(side: side\)\)/.test(avatarSwift),
  'appens avatar ska klippas med den gemensamma formen');
assert.ok(!/\.clipShape\(Circle\(\)\)/.test(avatarSwift), 'ingen avatar får vara en cirkel längre');


// ---------- ETAPP 18: headern, brusflodet och exportdeklarationen ----------

// Raden sjalv: satt hojd, satt padding, tva grupper och ingenting daremellan.
assert.ok(/\.header\{[^}]*height:52px/.test(html), 'headern ska vara 52 pt hög');
assert.ok(/\.header\{[^}]*padding:0 12px/.test(html), 'headern ska ha 12 pt sidluft');
assert.ok(/\.header\{[^}]*align-items:center/.test(html), 'allt i raden ska ligga mitt i höjdled');
assert.ok(/\.header\{[^}]*justify-content:space-between/.test(html), 'grupperna ska gå ut mot var sin kant');
assert.ok(/\.hd-left,\.hd-right\{display:flex;align-items:center;gap:10px/.test(html),
  'båda grupperna ska vara rader med 10 pt mellan delarna');

// Ett matt for alla fyra runda elementen, skrivet pa ETT stalle. Star de i var sin regel glider de isär
// vid nasta andring, vilket ar precis hur de hamnade olika stora fran borjan.
const sizeRule = html.match(/\.icon-btn,\.back,\.avatar\{([^}]*)\}/);
assert.ok(sizeRule, 'de fyra runda elementen ska dela en måttregel');
assert.ok(/width:36px/.test(sizeRule[1]) && /height:36px/.test(sizeRule[1]),
  'alla fyra ska vara 36 x 36 pt');
assert.ok(/flex-shrink:0/.test(sizeRule[1]), 'inget av dem får krympa när namnet är långt');

// En ikonstorlek och en streckbredd for de tre atgardsknapparna, ocksa pa ett stalle.
const iconRule = html.match(/\.icon-btn svg,\.back svg\{([^}]*)\}/);
assert.ok(iconRule, 'ikonerna ska dela en storleksregel');
assert.ok(/width:18px/.test(iconRule[1]) && /height:18px/.test(iconRule[1]),
  'ikonerna ska vara 18 x 18 pt');
assert.ok(/stroke-width:2\b/.test(iconRule[1]), 'ikonerna ska ha samma streckbredd');

// Ingen av de tre knapparna far bara med sig en egen streckbredd fran markupen: da slar attributet
// CSS-regeln och de vager olika igen.
// Sidan har mer an en header; ta den som borjar vid chattens egen oppningstagg.
const headerStart = html.indexOf('<header class="header">');
const headerMarkup = html.slice(headerStart, html.indexOf('</header>', headerStart));
assert.ok(!/stroke-width="2\.4"/.test(headerMarkup), 'tillbaka-pilen ska inte bära en egen streckbredd');
assert.ok(/class="hd-left"/.test(headerMarkup) && /class="hd-right"/.test(headerMarkup),
  'headern ska ha en vänster- och en högergrupp');
// Vansterns tre delar i ordning, hogerns tva.
assert.ok(headerMarkup.indexOf('id="backBtn"') < headerMarkup.indexOf('id="contactAvatar"'),
  'tillbaka-knappen ska stå före avataren');
assert.ok(headerMarkup.indexOf('id="contactAvatar"') < headerMarkup.indexOf('id="contactName"'),
  'avataren ska stå före namnet');
assert.ok(headerMarkup.indexOf('id="callBtn"') < headerMarkup.indexOf('id="burnBtn"'),
  'videoknappen ska stå före BURN');
assert.ok(headerMarkup.indexOf('class="hd-right"') > headerMarkup.indexOf('id="contactName"'),
  'högergruppen ska komma efter vänstergruppen');

// Brickan med antalet olasta ligger OVANPA knappen, sa knappens yttermatt star kvar.
assert.ok(/\.back-count\{position:absolute/.test(html),
  'antalet olästa ska ligga ovanpå knappen, inte bredvid den och göra den bredare');

// BURN behaller sin farg. Samma matt betyder inte samma utseende.
assert.ok(/\.burn\{color:#E5484D!important;background:rgba\(229,72,77,\.12\)!important\}/.test(html),
  'BURN ska vara röd trots att den har samma mått som de andra');

// Brusflodet: en parad kontakt ar inte langre ett villkor.
assert.ok(/var shouldSend: Bool \{ enabled && foreground && unlocked && circuitUp \}/.test(coverSwift),
  'brus ska gå ut utan att en kontakt är parad');
assert.ok(!/hasDestination/.test(coverSwift),
  'det gamla destinationsvillkoret ska vara borta, inte bara kringgått');
assert.ok(/Aktiv: till en egen decoy-kö/.test(coverSwift),
  'statusraden ska säga när bruset går till en decoy-kö');
assert.ok(/final class CoverDecoy/.test(coverSwift), 'det ska finnas en decoy-destination');
assert.ok(/Curve25519\.KeyAgreement\.PrivateKey\(\)/.test(coverSwift),
  'decoyns mottagare ska vara ett riktigt kastnyckelpar');
// Koden utan kommentarer: prosan far namna nyckelringen, koden far inte rora den.
const coverCode = coverSwift.replace(/\/\/[^\n]*/g, '');
assert.ok(!/SecItem|Keychain|store\.write|UserDefaults|FileManager/.test(coverCode),
  'decoy-nyckeln får aldrig skrivas ned någonstans');
assert.ok(/CoverDecoy\.shared/.test(swift) && /sealCover\(toQueue: queue/.test(swift),
  'attrappen ska gå till decoy-kön när ingen parning finns');

// Exportdeklarationen stammer mot det appen faktiskt gor.
// Plisten utan XML-kommentarer: anteckningen om varfor koden saknas ar inte en kod.
const plistKeys = plist.replace(/<!--[\s\S]*?-->/g, '');
// ETAPP 18c: UPPMATT. true utan en matchande efterlevnadskod avvisas av App Store Connect med 409
// (korning 50554955713), och koden gar inte att satta forran ett CCATS- eller ERN-beslut finns. Bada
// nycklarna ar darfor utelamnade, sa att fragan stalls per bygge i App Store Connect.
assert.ok(!/<key>ITSAppUsesNonExemptEncryption<\/key>/.test(plistKeys),
  'ITSAppUsesNonExemptEncryption utan matchande kod fäller uppladdningen: nyckeln ska inte ligga här');
assert.ok(!/<false\/>\s*(?=[\s\S]*ITSApp)|<key>ITSAppUsesNonExemptEncryption<\/key><false\/>/.test(plistKeys),
  'den får aldrig komma tillbaka som false: appen har egen E2EE ovanpå TLS');
assert.ok(/Export compliance/.test(readme) && /App Store Connect/.test(readme),
  'vägen till deklarationen ska stå dokumenterad, eftersom den inte står i plisten');

// Men utan nyckeln hamnar bygget pa Missing Compliance och gar inte att installera. Svaret maste
// darfor komma fran API:t i stallet, automatiskt, efter varje uppladdning.
assert.ok(/clear-export-compliance\.py/.test(distribute),
  'uppladdningen ska följas av att exportfrågan besvaras, annars fastnar bygget på Missing Compliance');
assert.ok(distribute.indexOf('altool --upload-app') < distribute.indexOf('clear-export-compliance.py'),
  'frågan kan inte besvaras innan bygget finns: steget ska ligga efter uppladdningen');
assert.ok(/PATCH/.test(compliance) && /\/v1\/builds\//.test(compliance),
  'svaret ska sättas med PATCH mot builds-endpointen');
assert.ok(/usesNonExemptEncryption/.test(compliance), 'det är det attributet som svaret sätter');
// Ett svar per bygge ar allt Apple tillater. Ett redan besvarat bygge ar klart, inte trasigt, och
// far inte falla korningen.
assert.ok(/ATTRIBUTE\.INVALID/.test(compliance),
  'ett redan besvarat bygge ska räknas som klart, inte som ett fel');
// Och varje obesvarat bygge tas, inte bara det som just gick upp: ett bygge som redan ligger och
// vantar ska bli klart av nasta korning.
assert.ok(/usesNonExemptEncryption"\) is None/.test(compliance),
  'varje bygge utan svar ska besvaras, så ett väntande bygge också blir klart');

// Vardet star pa ETT stalle, i workflow-filen, och skriptet vagrar gissa om det saknas.
assert.ok(/EXPORT_COMPLIANCE_EXEMPT: "true"/.test(testflight),
  'svaret ska stå i workflow-filen, inte vara inbakat i skriptet');
assert.ok(!/usesNonExemptEncryption.*=.*(True|False)\b/.test(
    compliance.replace(/uses_non_exempt = exempt == "false"/, '')),
  'inget hårdkodat svar får ligga i skriptet');
assert.ok(/if exempt not in \("true", "false"\)/.test(compliance),
  'ett saknat eller skevt värde ska stoppa steget, inte tolkas');
assert.ok(/uses_non_exempt = exempt == "false"/.test(compliance),
  'undantagen kryptering betyder usesNonExemptEncryption = false; den vändningen är lätt att vända fel');

// Vantan pa Apples bearbetning far inte kunna falla jobbet efter att bygget redan gatt upp.
assert.ok(/timeout-minutes: 35/.test(testflight),
  'jobbet ska ha tid att vänta ut bearbetningen');
assert.ok(/return 0/.test(compliance.slice(compliance.indexOf('har inte dykt upp'))),
  'ett bygge som ännu bearbetas ska inte fälla körningen: uppladdningen gick ju igenom');
assert.ok(!/<key>ITSEncryptionExportComplianceCode<\/key>/.test(plistKeys),
  'ingen påhittad efterlevnadskod får ligga i Info.plist: den faller vid uppladdning');


// ---------- ETAPP 18b: BURN i headern, och decoy-paket som aldrig nar gransnittet ----------

// BURN i chatt-headern beter sig likadant som i flikfalten av ett skal: det finns bara EN
// implementation. Knappen i sidan tar tiden pa ingenting och vet ingenting om trosklar - den
// rapporterar att ett finger gick ner och att det gick upp, och native mater pressen.
const headerBurn = html.slice(html.indexOf('const burnBtn ='), html.indexOf("$('#vsStudioBtn')"));
assert.ok(/burnSend\('burnDown'\)/.test(headerBurn) && /burnSend\('burnUp'\)/.test(headerBurn),
  'headerns BURN ska rapportera ner och upp till native');
assert.ok(!/setTimeout|setInterval|Date\.now|performance\.now/.test(headerBurn),
  'headerns BURN får inte ta tiden själv: då finns två klockor och de går isär');
assert.ok(!/0\.3|300|5000|5\.0/.test(headerBurn),
  'inga tröskelvärden får ligga i sidan: de bor i BurnCountdown och ingen annanstans');
// Fingret kan lamna knappen utan att slappas. Varje sadan vag maste rapporteras, annars haller native
// kvar en press som anvandaren tror att de avbrutit.
for (const ev of ['pointerdown', 'pointerup', 'pointercancel', 'pointerleave']) {
  assert.ok(new RegExp(`burnBtn\\.addEventListener\\('${ev}'`).test(headerBurn),
    `headerns BURN ska lyssna på ${ev}, annars kan en press bli hängande`);
}
// Native lamnar bada vagarna till samma controller som BurnButton i varje flikfalt anvander.
assert.ok(/case "burnDown": BurnController\.shared\.beginHold\(\)/.test(swift)
  && /case "burnUp": BurnController\.shared\.endHold\(\)/.test(swift),
  'headerns press ska gå till samma BurnController som flikfältens knapp');
assert.ok(/struct BurnButton/.test(burnControlSwift)
  && /controller\.beginHold\(\)/.test(burnControlSwift)
  && /controller\.endHold\(\)/.test(burnControlSwift),
  'flikfältens knapp ska gå till samma två metoder');
assert.ok(/static let shared = BurnController\(\)/.test(burnControlSwift),
  'det ska finnas exakt en controller, annars kan två pressar löpa samtidigt');
assert.ok(/BurnCountdown\.outcome\(forPressOf: total\)/.test(burnControlSwift),
  'utfallet ska avgöras av BurnCountdown, oavsett var pressen gjordes');

// Decoy-paket: tre lås, och det räcker att ett av dem håller.
//
// Ett. Enheten hämtar bara från köer som hör till en känd kontakt. Decoy-kön är ingens inkorg, så
// paketet läses aldrig ens.
assert.ok(/contacts\.first\(where: \{ \$0\.inboxQueueId == queueId \}\) else \{ return false \}/.test(swift),
  'ett kuvert från en kö som ingen kontakt äger ska inte ens öppnas');
// Tva. Ett oppnat cover-kuvert lamnar funktionen fore varje pushRelay.
const handleStart = swift.indexOf('if opened.kind == "cover" { return true }');
assert.ok(handleStart > 0, 'ett cover-kuvert ska konsumeras och glömmas');
const afterCover = swift.slice(handleStart);
assert.ok(afterCover.indexOf('pushRelay') > 0,
  'cover-raden ska ligga före varje pushRelay i mottagningen');
assert.ok(swift.indexOf('pushRelay(["event": "relayMessage"') > handleStart,
  'inget cover-kuvert får nå relayMessage: raden som släpper det ligger före');
// Tre. Nyttolasten bar ingen text att visa aven om nagon ritade den.
assert.ok(/case "cover":[\s\S]{0,900}?kind: "cover"[^\n]*text: nil/.test(engineSwift),
  'ett dekrypterat cover-kuvert ska bära text: nil');
assert.ok(/guard inner\.text == CoverTraffic\.marker/.test(engineSwift),
  'bara den slutna token får finnas i en attrapp; allt annat avvisas som trasigt');

// Och sidan har ingen vag att rita ett cover-paket pa: relayets handelselista kanner inte till det.
const relaySource = html.slice(html.indexOf('window.rabbitNativeRelayEvent'));
assert.ok(!/'cover'|"cover"|cover_dummy/.test(relaySource),
  'sidan ska inte känna till cover-paket alls: det som inte finns går inte att rita');

console.log('PASS: open/revoke guard model, stale generations and JS timer cancellation, '
  + 'burn-after-reading countdown and deletion, DOM wipe on Stealth Lock, closed system notices, '
  + 'light theme pushed from native and a chat that reaches the bottom edge, '
  + 'three-stage typing bubble that morphs into the message, an encrypted typing signal, '
  + 'a two-sided folding ticket that keeps real plaintext out of the DOM, '
  + 'a 3x3 pattern pad with measurable physics and one avatar shape everywhere, '
  + 'a symmetric chat header whose four round elements share one size rule, '
  + 'cover traffic that no longer falls silent without a pairing, '
  + 'an export declaration that matches what the app actually does, '
  + 'one burn press model with no clock of its own in the page, '
  + 'decoy packets that cannot reach the interface by any of three routes, '
  + 'and an export answer sent from one place over the API after every upload');

// Inline reader: only geometry crosses the WebView boundary, never decrypted content.
const noteContext = vm.createContext({I: new Proxy({}, {get: () => ''})});
vm.runInContext(html.slice(html.indexOf('function noteHTML('), html.indexOf('/* ETAPP 17: vik upp')), noteContext);
const closedMarkup = noteContext.noteHTML({id:'test', native:true, from:'out', state:'sealed', sentAt:'08:06'});
assert.ok(closedMarkup.includes('1 öppning · lokalt kort · 08:06'));
const openedMarkup = noteContext.noteHTML({state:'opened'});
assert.equal(openedMarkup, '<div class="sys">Engångsanteckning öppnad och raderad</div>');
let frameMessage;
const geometryContext = vm.createContext({inlineNoteID:'test', nativeSend: x => { frameMessage = x; },
  chat: {querySelector: () => ({getBoundingClientRect: () => ({x:20,y:150,width:300,height:340})}),
         getBoundingClientRect: () => ({top:100,bottom:700})}});
vm.runInContext(html.slice(html.indexOf('function reportInlineNoteFrame('), html.indexOf('function showInlineNote(')), geometryContext);
geometryContext.reportInlineNoteFrame();
assert.deepEqual(JSON.parse(JSON.stringify(frameMessage)), {action:'noteFrame',id:'test',x:20,y:150,width:300,height:340,top:100,bottom:700});
geometryContext.inlineNoteID = null; frameMessage = null;
geometryContext.reportInlineNoteFrame(); assert.equal(frameMessage, null);
assert.ok(swift.includes('if notice == .screenshot && contact.isSelfTest == true { return true }'));
assert.ok(!swift.includes('"own": true, "undelivered": true'), 'failed sends cannot create a duplicate screenshot row');
assert.ok(identityViewSwift.includes('Text(identity.ownFingerprint)') &&
  identityViewSwift.includes('identity.inviteURL(inboxQueue: queue)'),
  'the redesigned Identity view still displays the device fingerprint and invitation');
assert.ok(profileEditorSwift.includes('if showsPortrait {'));
const nativeReader = read('App/NativeNoteReader.swift');
assert.ok(nativeReader.includes('plaintext = ""') && nativeReader.includes('.onDisappear { invalidate() }'));
assert.ok(nativeReader.includes('if inline && !protectedNote { open() }'));

// Keyboard placement: UIKit owns the vertical movement; native show/hide signals beat focus heuristics.
{
  const kbSource = cut('/* RABBIT RELAY: Keyboard state sync', "$$('#ttl button')");
  const listeners = {};
  const states = [];
  let insets = 0;
  const msg = {}, pwInput = {};
  const vv = { height: 800, addEventListener(name, fn) { listeners['vv-' + name] = fn; } };
  const styles = {};
  const composer = {
    classList: { toggle(name, active) { assert.equal(name, 'kb-open'); states.push(active); } },
    addEventListener() {},
    style: { setProperty(name, value) { assert.match(name, /^--kb-/); styles[name] = value; } }
  };
  const document = { activeElement: null, addEventListener(name, fn) { listeners[name] = fn; } };
  const context = { composer, msg, window: { innerHeight: 800, visualViewport: vv, addEventListener() {} },
    document, composerEditing: () => [msg,pwInput].includes(document.activeElement),
    syncChatInset() { insets++; }, setTimeout(fn) { fn(); } };
  vm.runInNewContext(kbSource, context);
  document.activeElement = msg;
  listeners.focusin();
  context.window.rabbitNativeKeyboard(true, 0.31, 0);
  document.activeElement = pwInput;
  listeners.focusout();
  listeners.focusin();
  context.window.rabbitNativeKeyboard(false, 0.26, 0);
  // Done remains closed even if WebKit has not yet cleared focusedElement.
  listeners['vv-resize']();
  assert.deepEqual(states, [true, true, true, false, false]);
  assert.equal(styles['--kb-duration'], '0.26s');
  assert.equal(insets, 5);
  assert.match(html, /width:83\.7209%!important/);
  assert.match(html, /width:91\.7548%!important/);
  assert.match(html, /margin-bottom:46\.17px!important/);
  assert.match(html, /\.composer\.kb-open\{[^}]*margin-bottom:12px!important/);
  assert.ok(html.includes("'Hemlig anteckning…'"), 'shortened note placeholder');
  assert.ok(!html.includes("'Skriv en hemlig anteckning…'"), 'old clipped placeholder removed');
  assert.ok(swift.includes('container.keyboardLayoutGuide.usesBottomSafeArea = false'));
  assert.ok(swift.includes('.ignoresSafeArea(.keyboard, edges: .bottom)'));
  assert.ok(swift.includes('container.keyboardLayoutGuide.topAnchor'));
}
// Execute the real button-mode functions: focus alone never swaps the controls; deletion restores them.
{
  function button() {
    return { innerHTML: '', attributes: {}, handlers: {},
      setAttribute(k,v) { this.attributes[k] = v; },
      removeAttribute(k) { delete this.attributes[k]; },
      addEventListener(k,fn) { this.handlers[k] = fn; } };
  }
  const msg = { value: '', focus() { focusCount++; } }, mic = button(), noteButton = button();
  const composer = { dataset: {} }, pw = {};
  const document = { activeElement: msg };
  let focusCount = 0, submitted = 0, prevented = 0;
  const ctx = { msg, mic, noteButton, composer, document, mode: 'text',
    $: key => key === '#mic' ? mic : pw, I:{plus:'PLUS',mic:'MIC',up:'SEND',lock:'LOCK'},
    submit: () => submitted++ };
  vm.runInNewContext(cut('function composerHasText()', 'const syncChatInset'),ctx);
  ctx.setMode('text');
  assert.equal(mic.innerHTML,'MIC'); assert.equal(noteButton.innerHTML,'LOCK');
  noteButton.handlers.pointerdown({preventDefault(){prevented++;}});
  noteButton.handlers.click();
  assert.equal(ctx.mode,'note'); assert.equal(focusCount,1); assert.equal(prevented,1);
  assert.equal(noteButton.innerHTML,'LOCK');
  for (const mode of ['note','text']) {
    ctx.setMode(mode);
    // 5f619f4 explicitly changed the composer to treat whitespace-only input as empty.
    msg.value=' '; ctx.syncComposerButtons();
    assert.equal(composer.dataset.hasText,'false');
    assert.equal(mic.innerHTML,'MIC'); assert.equal(noteButton.innerHTML,'LOCK');
    const before = submitted;
    msg.value=' a '; ctx.syncComposerButtons();
    assert.equal(composer.dataset.hasText,'true');
    assert.equal(mic.innerHTML,'PLUS'); assert.equal(noteButton.innerHTML,'SEND');
    assert.equal(noteButton.attributes['aria-label'], mode === 'note' ? 'Kryptera och skicka' : 'Skicka');
    noteButton.handlers.click();
    assert.equal(submitted,before+1);
    assert.equal(ctx.mode,mode);
    msg.value=''; ctx.syncComposerButtons();
    assert.equal(composer.dataset.hasText,'false');
    assert.equal(mic.innerHTML,'MIC'); assert.equal(noteButton.innerHTML,'LOCK');
  }
  assert.equal(submitted,2);
  assert.ok(!html.includes('id="send"'), 'there must be exactly two side controls');
  assert.ok(!html.includes('class="mic-badge"'));
}
// Discard completion releases every guard, and only relay success creates an outgoing voice row.
{
  const discardSource = cut("} else if (event.event === 'audioDiscarded') {", "} else if (event.event === 'audioCancelled')");
  assert.match(discardSource, /discardingClipID = null; reviewClip = null; pendingVoiceCommit = false/);
  assert.match(discardSource, /setVState\('idle'\)/);
  assert.doesNotMatch(discardSource, /setVState\('shredded'\)/);
  const sendSource = cut("$('#vsSendBtn').addEventListener('click'", 'window.rabbitNativeStopRecording');
  assert.doesNotMatch(sendSource, /addVoice\(/);
  assert.match(sendSource, /pendingVoiceSend = \{cid, clip: reviewClip\}/);
  const relaySource = cut("} else if (ev.event === 'relaySent')", "} else if (ev.event === 'relayMessage')");
  assert.match(relaySource, /const sentRow = addVoice/);
  assert.match(relaySource, /pendingVoiceSend = null;\s*toast\(ev.message/);
  assert.ok(swift.includes('voiceEnvelopes[clipID]'));
  assert.ok(swift.includes('voiceClipID == clipID, let clip = clips[clipID]'));
  assert.ok(engineSwift.includes('CompactVoice.encode(samples, rate: sampleRate)'));
  assert.ok(engineSwift.includes('floats = try compact.decode()'));
}
