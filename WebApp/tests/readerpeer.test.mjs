// The reader's page shows the pinned peer (the two-node design's T2b, Q4 (a): linuxhost's https page shows the other
// nodes' cards): WebApp/'s own modules as the reader build runs them (`?reader` here makes js/readerbuild.js's READER
// true, as the endpoint's build makes it a constant), a node that lists `network.peer` (links on) and answers it as the
// node's `ServeReader` projects it: the peers' cards alone. Network draws the peer's card and Sessions' All nodes its
// sessions, read only; nothing acts, nothing reloads; a node that doesn't list the kind (links off) is asked nothing.
// Its own file: READER is read once, when js/readerbuild.js loads. Drawn on tests/fakedom.test.mjs's stand-in DOM.
// Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { installDom, find, findAll, byClass } from './fakedom.test.mjs';

process.env.TZ = 'UTC';
installDom();
globalThis.location = { search: '?reader', hash: '#/network', pathname: '/', hostname: 'linuxhost.tail1234.ts.net', host: 'linuxhost.tail1234.ts.net:47832' };
const { READER, READS } = await import('../js/reader.js');
const { setLanguage } = await import('../js/i18n.js');
const { createStore } = await import('../js/store.js');
const { identity } = await import('../js/nodeid.js');
const { networkView } = await import('../js/views/network.js');
const { ownSessionsView } = await import('../js/views/own.js');
const { createMock } = await import('../js/mock.js');

const text = (node) => node?.textContent || '';
const settle = () => new Promise((resolve) => setImmediate(resolve));
const AT = Date.UTC(2026, 11, 3, 9, 30, 0) / 1000;
const MARKUP = '<img src=x onerror=alert(1)>';
// The Mac's card as linuxhost's node holds it, and as its `ServeReader` sends it to a reader: the card alone.
const CARD = {
  id: 'nMACstable11CNTRL', name: 'devbox.tail1234.ts.net', reachable: true, since: AT - 600, cut: false,
  sessions: [
    { id: 'aaaa2001', project: 'example-site', title: 'example-site: dark mode', state: 'waiting', question: `Ship it? ${MARKUP}`, activity: AT - 60, kind: 'lead' },
    { id: 'aaaa2002', project: 'example-site', title: `<b>tokens</b> sweep`, state: 'working', activity: AT - 20, kind: 'worker' },
  ],
  projects: [{ id: 'example-site', name: 'example-site', folder: 'dev/example-site', lead: 'running', team: 2, cards: 3 }], projectsCut: false,
  cards: [{ project: 'example-site', title: 'Dark mode', column: 'running' }], cardsCut: false,
  load: { load1: 112, load5: 98, cores: 10, memory: 54, running: 2 },
  node: { system: 'macos', commit: '8fbe8aed3c1f0e9d', started: AT - 86400 },
};
const NODE = { node: 'local', home: '/home/dev', notices: [], machine: { name: 'linuxhost', system: 'linux' }, server: { commit: 'f62aef61aaaa', startedAt: '2026-12-03T06:57:00.000Z' },
  web: { state: 'listening', port: 8765, tokens: 1, connections: 1 }, tools: { agents: [], git: true }, plugins: [] };

// A reader's store on a node whose hello lists `kinds` (as `ServeReader.offered` does) next to kinds it doesn't give a
// reader, answering `network.peer` with the card alone and recording every request.
function readerStore({ kinds = ['subscribe', 'unsubscribe', 'chat.page', 'network.peer'], result = { peer: CARD } } = {}) {
  const store = createStore();
  const sent = [];
  store.connect({ request: (message) => { sent.push(message); return Promise.resolve(message.kind === 'network.peer' ? { ok: true, result } : { ok: false, error: { code: 'unknown-kind', message: 'no' } }); },
    subscribeChat() {}, unsubscribeChat() {}, resync() {} });
  store.setKinds([...kinds, 'session.send', 'set', 'network.peers', 'readers.state'], null, ['read', 'draft', 'watch', 'act']);
  store.reconcile('node', [NODE]);
  store.setConnection('live');
  return { store, sent };
}
const appOf = (store, route) => ({ store, ui: { state: { route }, subscribe() {}, go() {} }, identity: () => identity(store.state, { host: globalThis.location.host }) });
// What a reader's page never holds: a form, a field to type in, a way to This node or Settings, a button that acts.
function assertReads(el, where) {
  assert.equal(find(el, (node) => ['form', 'textarea'].includes(node.tag)), null, `${where}: no form or message box`);
  for (const node of findAll(el, (one) => one.tag === 'a')) assert.doesNotMatch(node.getAttribute('href') || '', /^#\/(settings|node|new)/, where);
  assert.equal(find(el, byClass('network-actions')), null, `${where}: no actions`);
  assert.deepEqual(findAll(el, (node) => ['img', 'script'].includes(node.tag) || (node.tag === 'b' && text(node) === 'tokens')).map((node) => node.tag), [], `${where}: a remote word became an element`);
}

test('the reader build asks network.peer: on its reads, sent only to a node that lists it', async () => {
  assert.equal(READER, true);
  assert.deepEqual(READS, ['subscribe', 'unsubscribe', 'chat.page', 'network.peer']);
  const { store } = readerStore();
  assert.equal(store.state.reader, true);
  assert.deepEqual(store.state.kinds, ['subscribe', 'unsubscribe', 'chat.page', 'network.peer'], 'a reader keeps only its reads of what the node lists');
  assert.equal(store.can('network.peer'), true);
  for (const kind of ['network.peers', 'readers.state', 'session.send', 'set']) assert.equal(store.can(kind), false, kind);
  // Links off: the node's hello doesn't list it, and the page doesn't ask it.
  const off = readerStore({ kinds: ['subscribe', 'unsubscribe', 'chat.page'] });
  assert.equal(off.store.can('network.peer'), false);
});

test('the reader’s Network shows the peer’s card read only: its sessions, load and leads, no pin line, nothing that acts', async () => {
  setLanguage('en');
  const { store, sent } = readerStore();
  const view = networkView(appOf(store, { name: 'network' }));
  view.render();
  await settle();
  view.render();
  const card = find(view.el, byClass('network-pinned'));
  assert.ok(card, 'the peer’s card is drawn');
  assert.equal(card.dataset.pinned, 'nMACstable11CNTRL');
  assert.match(text(card), /devbox/);
  assert.match(text(card), /2 sessions/);
  assert.match(text(card), /1 waits for an answer/);
  assert.match(text(card), /example-site running · 3 open cards/);
  assert.match(text(card), /read only/i);
  // This node's own half of the pinning isn't a reader's: no pin line, no need, nothing to compare.
  assert.equal(find(view.el, byClass('network-linking')), null);
  assert.equal(find(view.el, byClass('network-pin-line')), null);
  // Its links: the Sessions list (All nodes) alone; an Open link only when the card carries its own origin.
  assert.deepEqual(findAll(card, (node) => node.tag === 'a').map((node) => node.getAttribute('href')), ['#/sessions']);
  assertReads(view.el, 'Network');
  // Asked as a read: no reload, ever.
  const asked = sent.filter((one) => one.kind === 'network.peer');
  assert.ok(asked.length >= 1);
  assert.ok(asked.every((one) => one.args?.reload === undefined), JSON.stringify(asked));
  assert.deepEqual([...new Set(sent.map((one) => one.kind))], ['network.peer'], 'a reader asks nothing else for it');
});

test('the reader’s Sessions: All nodes lists the peer’s sessions under its name, as text, never links', async () => {
  setLanguage('en');
  const { store } = readerStore();
  const view = ownSessionsView(appOf(store, { name: 'sessions' }), { session: { el: document.createElement('section') } });
  view.render();
  await settle();
  const line = find(view.el, byClass('tc-all-nodes'));
  assert.equal(line.hidden, false, 'All nodes is offered');
  const toggle = find(line, (node) => node.tag === 'input');
  toggle.checked = true;
  toggle.dispatch('change');
  await settle();
  view.render();
  const rows = findAll(view.columns.rows, byClass('tc-row'));
  assert.deepEqual(rows.map((row) => text(find(row, byClass('tc-name')))), ['example-site: dark mode', '<b>tokens</b> sweep']);
  assert.ok(rows.every((row) => !row.hasAttribute('href') && row.classList.contains('remote')), 'rows to read, never links');
  assert.match(text(view.columns.rows), /On devbox \(read only\)/);
  assertReads(view.el, 'Sessions');
  assert.equal(store.state.sessions.size, 0, 'the peer’s rows are never the page’s own sessions');
});

test('links off, the reader’s Network and Sessions show nothing of a peer and ask nothing', async () => {
  const { store, sent } = readerStore({ kinds: ['subscribe', 'unsubscribe', 'chat.page'] });
  const network = networkView(appOf(store, { name: 'network' }));
  network.render();
  await settle();
  network.render();
  assert.equal(find(network.el, byClass('network-pinned')), null);
  const sessions = ownSessionsView(appOf(store, { name: 'sessions' }), { session: { el: document.createElement('section') } });
  sessions.render();
  assert.equal(find(sessions.el, byClass('tc-all-nodes')).hidden, true);
  assert.deepEqual(sent, []);
});

test('the mock answers a reader’s network.peer as the node’s ServeReader does: the peers’ cards alone', async () => {
  const reader = { state: { reader: true }, apply() {}, setConnection() {}, chatSnapshot() {}, chatOps() {} };
  const got = await createMock(reader, { still: true, peer: 'linked' }).request({ kind: 'network.peer', args: {} });
  assert.equal(got.ok, true);
  assert.deepEqual(Object.keys(got.result), ['peer', 'peers']);
  assert.equal(got.result.peer.reachable, true);
  const page = { state: { reader: false }, apply() {}, setConnection() {}, chatSnapshot() {}, chatOps() {} };
  const own = await createMock(page, { still: true, peer: 'linked' }).request({ kind: 'network.peer', args: {} });
  assert.ok(own.result.pin && own.result.compare, 'the node’s own page keeps its half of the pinning');
});
