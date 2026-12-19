// The endpoint's reader page (contract C of the seamless report; the two-node design's "Readers: trusted page, relayed
// data, revocation that holds"): the build scripts/endpoint-web-build.sh makes of WebApp/ in Resources/endpoint-web/,
// loaded here from that folder, module by module, as an admitted browser loads it; and, on the node's own page, a hello
// that says `reader: true`. Drawn on tests/fakedom.test.mjs's stand-in DOM. Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { installDom, find, findAll, byClass } from './fakedom.test.mjs';

installDom();
const here = dirname(fileURLToPath(import.meta.url));
const BUILD = join(here, '..', '..', 'Resources', 'endpoint-web');
const built = (path) => import(pathToFileURL(join(BUILD, path)).href);
const source = (path) => readFileSync(join(BUILD, path), 'utf8');
const vectors = JSON.parse(readFileSync(join(here, '..', 'wire', 'vectors.json'), 'utf8'));
const vector = (name) => structuredClone(vectors[name]);

// The build's own modules: one instance each, apart from WebApp/'s.
const reader = await built('js/reader.js');
const { createStore } = await built('js/store.js');
const { connectSocket, TOKEN_KEY } = await built('js/socket.js');
const { validate } = await built('wire/validators.js');
const { parseRoute, createUI } = await built('js/ui.js');
const { setLanguage, t } = await built('js/i18n.js');
const { session: sessionValue, leadsBySession } = await built('js/wire.js');
const { identity } = await built('js/nodeid.js');

const SITE = 'local:project:siteSITEsite';
const AT = '2026-12-02T10:00:00.000Z';
const MARKUP = '<img src=x onerror=alert(1)><script>alert(2)</script><b>bold</b>';
const NODE = {
  node: 'local', home: '/home/dev', notices: [], machine: { name: 'linuxhost', system: 'linux' },
  server: { commit: 'f62aef61aaaa', startedAt: AT },
  web: { state: 'listening', port: 8765, tokens: 1, connections: 1, acts: { on: true, level: 'trust', since: AT } },
};
const RAW = [
  { id: 'local:aaaa0001', role: 'lead', lead: SITE, agent: 'claude', shownStatus: 'needs-you', status: 'idle', since: AT, name: null, task: null, project: 'example-site', cwd: '/home/dev/example-site', hosted: true, terminal: 'pts/1', hasTranscript: true },
  { id: 'local:aaaa0002', role: null, lead: null, agent: 'claude', shownStatus: 'working', status: 'working', since: AT, name: MARKUP, task: MARKUP, detail: MARKUP, project: 'example-site', cwd: '/home/dev/example-site', hosted: true, terminal: 'pts/2', hasTranscript: true },
];
const LEADS = [{ project: SITE, root: '/home/dev/example-site', session: 'local:aaaa0001', replaced: [], questions: { open: 1, blocking: 1 }, cards: [] }];

// A store as a reader's page holds it: what a node would list for a page that acts, given all the same.
function readerStore(sent = []) {
  const store = createStore();
  store.connect({
    request: (message) => { sent.push(message); return Promise.resolve({ ok: true, result: {} }); }, subscribeChat() {}, unsubscribeChat() {}, resync() {},
    pageChat: () => Promise.resolve({ ok: true, result: { items: [], more: false } }),
    sendBinary: () => { sent.push('binary'); return true; }, onBinary: () => () => {}, onLink: () => () => {},
  });
  store.setKinds(['subscribe', 'unsubscribe', 'chat.page', 'session.send', 'set', 'term.open', 'settings', 'card.answer', 'session.new', 'lead', 'chat.image', 'brief', 'network.peers'], null, ['read', 'draft', 'watch', 'act']);
  store.reconcile('node', [NODE]);
  store.reconcile('leads', LEADS);
  const leadOf = leadsBySession(new Map(LEADS.map((lead) => [lead.project, lead])));
  store.reconcile('sessions', RAW.map((value) => sessionValue(value, leadOf)));
  store.setConnection('live');
  return store;
}
const everything = (el) => findAll(el, () => true);
const hrefs = (el) => everything(el).map((node) => node.getAttribute?.('href')).filter(Boolean);
const tags = (el) => new Set(everything(el).map((node) => node.tag));
// What must never be in a reader's page: a field to type a message in, and a way to Settings, the terminal, This node
// or a start form.
function assertReads(el, where) {
  assert.ok(!tags(el).has('textarea'), `${where}: no message box`);
  assert.equal(find(el, (node) => node.tag === 'form'), null, `${where}: no form`);
  for (const href of hrefs(el)) assert.doesNotMatch(href, /^#\/(settings|node|new|stats|mail|sessions\/new)/, `${where}: ${href}`);
  assert.equal(find(el, (node) => ['composer', 'composer-input', 'terminal-pane', 'terminal-screen', 'answer-input'].some((name) => node.classList?.contains(name))), null, `${where}: no composer or terminal`);
}

test('the reader build is a reader’s by a constant, and its stand-ins hold no message box, terminal, settings or image code', () => {
  assert.equal(reader.READER, true);
  assert.equal(source('js/readerbuild.js').includes('location'), false, 'nothing in the address decides it');
  assert.match(source('js/readerbuild.js'), /^export const READER = true;$/m);
  for (const path of ['js/views/composer.js', 'js/views/terminal.js', 'js/views/settings.js', 'js/views/node.js', 'js/images.js']) {
    assert.equal(source(path), readFileSync(join(here, '..', 'reader', path.slice(3)), 'utf8'), `${path} is the stand-in`);
    assert.doesNotMatch(source(path), /addEventListener|onclick|onSend\(|request\(|fetch\(|createObjectURL|WebSocket|Storage/, `${path} listens to nothing and sends nothing`);
  }
  const files = [];
  const walk = (folder, under = '') => { for (const name of readdirSync(folder)) { const full = join(folder, name); if (statSync(full).isDirectory()) walk(full, under + name + '/'); else files.push(under + name); } };
  walk(BUILD);
  for (const gone of ['js/mock.js', 'js/terminal.js', 'js/termlook.js', 'js/xtermstyle.js', 'js/settings.js', 'js/views/termlook.js', 'js/health.js', 'js/updates.js', 'build.json']) {
    assert.ok(!files.includes(gone), `${gone} isn’t in the build`);
  }
  assert.ok(!files.some((file) => file.startsWith('vendor/') || file.startsWith('reader/') || file.startsWith('tests/')), 'no vendored terminal, no stand-in folder, no test');
  assert.ok(files.includes('index.html') && files.includes('manifest.json') && files.includes('app.js'));
});

test('the reader build shows no composer, settings or terminal entry: the left column, a session, a project’s files, Network', async () => {
  setLanguage('en');
  const sent = [];
  const store = readerStore(sent);
  const ui = {
    state: { route: { name: 'session', id: 'local:aaaa0002' }, inspector: { tab: 'activity', sheet: false }, panes: new Map() },
    subscribe() {}, go() {}, pane: () => 'chat', inspectorShown: () => false, inspectorWide: () => true, toggleInspector() {}, setInspector() {}, setInspectorTab() {}, setPane() {}, showInspector() {},
  };
  const app = { store, ui, identity: () => identity(store.state, { host: 'linuxhost.tail1234.ts.net:47832' }), later: () => () => {}, feed: {} };

  const { leftColumn } = await built('js/views/left.js');
  const left = leftColumn(app, { brief() {} });
  left.render();
  assertReads(left.el, 'the left column');
  assert.equal(find(left.el, (node) => ['settings', 'newProject'].includes(node.dataset?.place)), null, 'no Settings and no New project place');
  assert.ok(find(left.el, (node) => node.dataset?.place === 'nwTitle'), 'Network is there');
  assert.ok(find(left.el, (node) => node.dataset?.place === 'ownSessions'), 'Your own sessions is there');

  const { sessionView } = await built('js/views/session.js');
  const session = sessionView(app);
  session.render?.();
  assertReads(session.el, 'a session');
  const words = everything(session.el).filter((node) => node.tag === 'button').map((node) => node.textContent);
  assert.ok(!words.some((word) => /Terminal/.test(word)), `no Terminal tab: ${words.join(' | ')}`);
  assert.equal(find(session.el, byClass('end-button')), null, 'no rename, pause or end');
  assert.equal(find(session.el, byClass('pane-toggle')), null);

  const { networkView } = await built('js/views/network.js');
  const network = networkView(app);
  network.render();
  assertReads(network.el, 'Network');
  assert.equal(find(network.el, byClass('network-actions')), null, 'no actions from here');
  assert.ok(find(network.el, byClass('network-card')), 'the node’s card is there');

  const { composer } = await built('js/views/composer.js');
  let calls = 0;
  const box = composer({ onSend: () => { calls += 1; }, onInput: () => { calls += 1; } });
  assert.equal(box.el.hidden, true);
  assert.ok(box.el.classList.contains('reader-none'));
  assert.equal(findAll(box.el, (node) => node.tag === 'textarea').length, 0, 'its field is never in the page');
  box.value = 'typed'; box.setMode({ word: 'Send' }); box.refused('why', 'text', () => {}); box.clear();
  assert.equal(box.value, '');
  assert.equal(calls, 0);
  const { terminalView } = await built('js/views/terminal.js');
  const term = terminalView(app);
  term.show('local:aaaa0002'); term.focus(); term.hide({ gone: true });
  assert.equal(term.el.hidden, true);
  assert.equal(everything(term.el).length, 1, 'an empty element');
  assert.deepEqual(sent, [], 'drawing a reader’s page sends nothing');

  // An address that names a screen a reader doesn't have opens home.
  for (const hash of ['#/settings', '#/settings/node/web', '#/settings/terminal', '#/node', '#/node/web', '#/new', '#/stats', '#/mail']) {
    assert.deepEqual(parseRoute(hash), { name: 'home' }, hash);
  }
  assert.deepEqual(parseRoute('#/sessions/new'), { name: 'sessions' });
  assert.deepEqual(parseRoute('#/network'), { name: 'network' });
  assert.equal(parseRoute('#/s/local%3Aaaaa0002').name, 'session');
  // And no terminal pane, whatever is asked.
  globalThis.location = { hash: '#/s/local%3Aaaaa0002', search: '', pathname: '/' };
  const added = globalThis.addEventListener;
  globalThis.addEventListener = () => {};
  try {
    const real = createUI();
    real.setPane('local:aaaa0002', 'terminal');
    assert.equal(real.pane('local:aaaa0002'), 'chat');
  } finally {
    delete globalThis.location;
    if (added) globalThis.addEventListener = added; else delete globalThis.addEventListener;
  }
});

test('a reader’s page never acts: no action leaves it, no read off a reader’s list, whatever the node lists', async () => {
  const sent = [];
  const store = readerStore(sent);
  assert.equal(store.state.reader, true);
  assert.equal(store.acts(), false);
  assert.equal(store.watches(), false);
  assert.deepEqual(store.state.kinds, ['subscribe', 'unsubscribe', 'chat.page']);
  assert.deepEqual(store.state.rights, []);
  for (const kind of ['session.send', 'set', 'term.open', 'settings', 'card.answer', 'session.new', 'lead', 'chat.image', 'brief', 'network.peers', 'seen']) {
    assert.equal(store.can(kind), false, kind);
    assert.equal((await store.request(kind, {})).ok, false, kind);
    assert.equal((await store.read(kind, {})).ok, false, kind);
  }
  assert.equal(store.can('chat.page'), true);
  assert.deepEqual(sent, []);
});

test('a reader’s page sends no message: store.send is refused by the reader guard, and nothing is drawn as sent', async () => {
  const sent = [];
  const store = readerStore(sent);
  const changes = [];
  store.subscribe?.('chat:local:aaaa0002', (change) => changes.push(change));
  const reply = await store.send('local:aaaa0002', 'hello from a reader');
  assert.equal(reply.ok, false);
  assert.equal(reply.error.message, 'This page only reads.');
  assert.deepEqual(sent, [], 'no frame leaves the page');
  const items = store.state.chats?.get?.('local:aaaa0002')?.items ?? [];
  assert.equal(items.some((item) => item.pending), false, 'no pending row for a message never sent');
  assert.deepEqual(changes, []);
});

// A page on a fake socket.
function rig(connect, makeStore, { hash = '#pair=k3J1mZ0vY8q2Xw5rT7uB9A', token = 'kept-token', options = {} } = {}) {
  const store = makeStore();
  const sockets = [];
  const timers = [];
  const kept = new Map(token ? [['vibeswitcher.token', token]] : []);
  const page = { replaced: [], reloads: 0, shared: [], binary: [] };
  class FakeSocket {
    constructor(url) { this.url = url; this.sent = []; this.readyState = 0; sockets.push(this); }
    send(data) { this.sent.push(typeof data === 'string' ? JSON.parse(data) : data); }
    close() { if (this.readyState === 3) return; this.readyState = 3; this.onclose?.(); }
    accept() { this.readyState = 1; this.onopen?.(); }
    say(message) { this.onmessage?.({ data: typeof message === 'string' || message instanceof ArrayBuffer ? message : JSON.stringify(message) }); }
  }
  const feed = connect(store, {
    url: 'wss://linuxhost.tail1234.ts.net:47832/ws', WebSocket: FakeSocket, validate, build: Promise.resolve(null),
    storage: { getItem: (key) => kept.get(key) ?? null, setItem: (key, value) => kept.set(key, value), removeItem: (key) => kept.delete(key) },
    share: { postMessage: (message) => page.shared.push(message) },
    setTimeout: (fn, ms) => { timers.push({ fn, ms }); return timers.length; }, clearTimeout: () => {},
    location: { hash, pathname: '/', search: '' }, history: { replaceState: (state, title, url) => page.replaced.push(url) },
    reload: () => { page.reloads += 1; }, log: () => {}, onHash: () => {}, ...options,
  });
  store.connect(feed);
  feed.onBinary?.((bytes) => page.binary.push(bytes));
  return { store, feed, sockets, socket: () => sockets[sockets.length - 1], timers, kept, page };
}
// A hello as a node sends a page that acts: a token, an acting secret, every right.
const actingHello = (more = {}) => ({
  ...vector('hello.web'), kinds: ['subscribe', 'unsubscribe', 'chat.page', 'session.send', 'set', 'term.open', 'card.answer'],
  auth: { rights: ['read', 'draft', 'watch', 'act'], token: 'fresh-token', act: 'acting-secret', phrase: 'amber falcon', expiresAt: '2026-12-03T10:00:00.000Z' }, ...more,
});

test('the reader build’s socket pairs with nothing and keeps nothing: no code, no token, no secret, no shared acting, only a reader’s streams', async () => {
  const r = rig(connectSocket, createStore);
  await r.feed.start();
  assert.equal(r.sockets.length, 1, 'it connects with no credential');
  assert.equal(r.socket().url, 'wss://linuxhost.tail1234.ts.net:47832/ws');
  r.socket().accept();
  const auth = r.socket().sent[0];
  assert.equal(auth.kind, 'auth');
  assert.deepEqual(Object.keys(auth.args).sort(), ['client'], 'no pair, no token, no act');
  assert.deepEqual(r.page.replaced, [], 'the address is left as it is: no code is read off it');
  r.socket().say(actingHello());
  assert.equal(r.kept.get(TOKEN_KEY), 'kept-token', 'the hello’s token isn’t kept (what the browser held is untouched and unsent)');
  assert.equal(r.store.acts(), false);
  assert.equal(r.store.watches(), false);
  assert.deepEqual(r.store.state.kinds, ['subscribe', 'unsubscribe', 'chat.page']);
  assert.equal(r.store.state.phrase ?? null, null);
  assert.deepEqual(r.page.shared, [], 'nothing is said to other tabs');
  const subscribed = r.socket().sent.filter((message) => message.kind === 'subscribe').map((message) => message.args.collection);
  assert.deepEqual(subscribed, ['node', 'sessions', 'leads', 'cards', 'boards'], 'never the errand cards nor the shows');
  // No binary frame either way, no pairing event, and a bye's verdict isn't a reader's: the page keeps trying.
  assert.equal(r.feed.sendBinary(new Uint8Array([1, 2, 3])), false);
  r.socket().say(new ArrayBuffer(4));
  assert.deepEqual(r.page.binary, []);
  r.socket().say({ v: 1, kind: 'paired', act: 'another-secret', rights: ['read', 'draft', 'watch', 'act'], kinds: ['session.send'] });
  assert.equal(r.store.acts(), false);
  assert.equal(r.store.can('session.send'), false);
  const before = r.socket().sent.length;
  assert.equal((await r.store.request('session.send', { session: 'x', text: 'hello' })).ok, false);
  assert.equal(r.socket().sent.length, before, 'no frame for an action');
  r.socket().say({ v: 1, kind: 'bye', code: 'revoked', reason: 'reads off' });
  assert.notEqual(r.store.state.connection, 'revoked');
  assert.notEqual(r.store.state.connection, 'unpaired');
  r.socket().close();
  assert.equal(r.timers.length > 0, true, 'it tries again');
  assert.equal(r.kept.get(TOKEN_KEY), 'kept-token');
});

test('a reader’s hello (reader: true) hides acting on the node’s own page too, for good', async () => {
  // WebApp/'s own modules: a page that isn't the reader build (no `?reader` here).
  const own = await import('../js/socket.js');
  const { createStore: ownStore } = await import('../js/store.js');
  const { READER } = await import('../js/reader.js');
  assert.equal(READER, false);
  for (const hello of [actingHello({ reader: true }), { ...actingHello(), auth: { ...actingHello().auth, reader: true } }]) {
    const r = rig(own.connectSocket, ownStore, { hash: '', token: 'kept-token' });
    await r.feed.start();
    r.socket().accept();
    assert.equal(r.socket().sent[0].args.token, 'kept-token', 'the node’s own page sends its token as ever');
    r.socket().say(hello);
    if (r.store.state.kinds === null) continue; // the validators refused the frame whole: nothing was taken from it
    assert.equal(r.store.state.reader, true);
    assert.equal(r.store.acts(), false);
    assert.equal(r.store.watches(), false);
    assert.deepEqual(r.store.state.kinds, ['subscribe', 'unsubscribe', 'chat.page']);
    assert.equal(r.kept.get('vibeswitcher.token'), 'kept-token', 'the hello’s token isn’t kept');
    assert.equal(r.store.state.phrase ?? null, null);
    const before = r.socket().sent.length;
    assert.equal((await r.store.request('session.send', { session: 'x', text: 'hello' })).ok, false);
    assert.equal(r.socket().sent.length, before);
    // A later hello that no longer says so doesn't give acting back.
    r.socket().say(actingHello());
    assert.equal(r.store.acts(), false);
    assert.equal(r.store.can('session.send'), false);
  }
  // At least the top-level form is taken (the wire's validators let a hello carry a field they don't know).
  const r = rig(own.connectSocket, ownStore, { hash: '', token: 'kept-token' });
  await r.feed.start();
  r.socket().accept();
  r.socket().say(actingHello({ reader: true }));
  assert.equal(r.store.state.reader, true);
  assert.equal(r.store.acts(), false);
  // And a hello without it is a page that acts, as before.
  const acting = rig(own.connectSocket, ownStore, { hash: '', token: 'kept-token' });
  await acting.feed.start();
  acting.socket().accept();
  acting.socket().say(actingHello());
  assert.equal(acting.store.state.reader, false);
  assert.equal(acting.store.acts(), true);
});

test('remote rows render as text: a session’s name, task and words with markup in them make no element', async () => {
  setLanguage('en');
  const store = readerStore();
  const ui = { state: { route: { name: 'sessions' }, inspector: { tab: 'activity', sheet: false } }, subscribe() {}, go() {}, pane: () => 'chat', inspectorShown: () => false, inspectorWide: () => true, toggleInspector() {}, setInspector() {}, setInspectorTab() {}, setPane() {}, showInspector() {}, setBesideList() {} };
  const app = { store, ui, identity: () => identity(store.state, { host: 'linuxhost.tail1234.ts.net:47832' }), later: () => () => {}, feed: {} };
  const { leftColumn } = await built('js/views/left.js');
  const { networkView } = await built('js/views/network.js');
  const left = leftColumn(app, { brief() {} });
  left.render();
  const network = networkView(app);
  network.render();
  let shown = false;
  for (const el of [left.el, network.el]) {
    assert.ok(!tags(el).has('img') && !tags(el).has('script') && !tags(el).has('iframe'), 'no element made of a row’s words');
    for (const node of everything(el)) {
      for (const [name, value] of Object.entries(node.attrs || {})) assert.doesNotMatch(String(name), /^on/i, `no handler attribute (${name}=${value})`);
      if (node.tag === '#text' && String(node.text).includes('<img')) shown = true;
    }
  }
  assert.ok(shown, 'the words are shown as they are, as text');
  // The node's name on the node-down page comes from the address, as text.
  assert.equal(reader.hostName('linuxhost.tail1234.ts.net'), 'linuxhost');
  assert.equal(reader.hostName('<b>x</b>.ts.net'), '');
  assert.equal(reader.hostName('127.0.0.1'), '');
  const { readerPage } = await built('js/views/frame.js');
  const down = readerPage('down', { name: 'linuxhost', retry: () => {} });
  assert.equal(find(down, (node) => node.tag === 'h1').textContent, 'linuxhost’s node isn’t running');
  assert.equal(t('rdDownTitle', { node: MARKUP }).includes('<img'), true);
  const odd = readerPage('down', { name: MARKUP });
  assert.ok(!tags(odd).has('img') && !tags(odd).has('script'));
  assertReads(down, 'the node-down page');
  const empty = readerPage('empty', {});
  assertReads(empty, 'the empty page');
  assert.deepEqual(hrefs(empty), []);
});

test('no file of the reader build parses a string as markup, evaluates one, or reaches another origin', () => {
  const files = [];
  const walk = (folder, under = '') => { for (const name of readdirSync(folder)) { const full = join(folder, name); if (statSync(full).isDirectory()) walk(full, under + name + '/'); else files.push(under + name); } };
  walk(BUILD);
  const banned = [/\.innerHTML\b/, /\.outerHTML\b/, /insertAdjacentHTML/, /document\.write/, /\beval\(/, /new Function\(/, /DOMParser/, /createContextualFragment/, /srcdoc/, /javascript:/i,
    /\bfetch\(\s*['"`]https?:/, /new WebSocket\(\s*['"`]/, /navigator\.sendBeacon/, /new EventSource/, /XMLHttpRequest/];
  for (const file of files.filter((name) => name.endsWith('.js'))) {
    const text = source(file);
    for (const pattern of banned) assert.doesNotMatch(text, pattern, `${file}: ${pattern}`);
  }
  const page = source('index.html');
  assert.doesNotMatch(page, /<script(?![^>]*\ssrc="app\.js")[^>]*>/, 'one script, the page’s own');
  assert.doesNotMatch(page, /\son[a-z]+=|style="|https?:\/\//, 'no inline handler, no inline style, no other origin');
  assert.match(page, /worker-src 'none'/);
  const manifest = JSON.parse(source('manifest.json'));
  assert.deepEqual(manifest.files.map((file) => file.path).sort(), files.filter((name) => name !== 'manifest.json').sort());
});
