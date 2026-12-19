// The pinned peer on the page (2026-12-02, the two-node design's "The pages"): its card on Network and its sessions
// under Sessions' All nodes, read only. What the page's own node sends (`network.peer`) is checked again and fails
// closed; every word of another node is drawn as text, never markup; its rows are never links, never in the page's own
// stores; and a node that doesn't list the kind (links off) is asked nothing and shows nothing of a peer.
// Drawn on tests/fakedom.test.mjs's stand-in DOM. Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { installDom, find, findAll, byClass } from './fakedom.test.mjs';

process.env.TZ = 'UTC';
installDom();
const { setLanguage } = await import('../js/i18n.js');
const { createStore } = await import('../js/store.js');
const { identity } = await import('../js/nodeid.js');
const { pinnedOf, peerWatch, peerBand, MOST_NEEDS } = await import('../js/peer.js');
const { networkView } = await import('../js/views/network.js');
const { ownSessionsView, peerItems } = await import('../js/views/own.js');
const { createMock } = await import('../js/mock.js');

const text = (node) => node?.textContent || '';
const settle = () => new Promise((resolve) => setImmediate(resolve));
const AT = Date.UTC(2026, 11, 2, 14, 3, 0) / 1000;
const PIN = `node ${'4f1c9a2e7b3d5a60'.repeat(4)} nMACstable11CNTRL devbox.tail1234.ts.net`;
const COMPARE = 'compare: 4f1c 9a2e 7b3d 5a60 4f1c 9a2e 7b3d 5a60 4f1c 9a2e 7b3d 5a60 4f1c 9a2e 7b3d 5a60';
const MARKUP = '<img src=x onerror=alert(1)>';
const SESSIONS = [
  { id: 'aaaa1001', project: 'example-api', title: 'example-api: migrate the queue', state: 'waiting', question: `Run it now? ${MARKUP}`, activity: AT - 180, kind: 'lead' },
  { id: 'aaaa1002', project: 'example-api', title: `<b>retry</b> policy`, state: 'working', activity: AT - 40, kind: 'worker' },
  { id: 'aaaa1003', title: 'notes', state: 'idle', activity: AT - 4000, kind: 'plain' },
];
const CARD = { id: 'nHOMEstable22CNTRL', name: 'linuxhost.tail1234.ts.net', open: 'https://linuxhost.tail1234.ts.net:47830/', reachable: true, since: AT, sessions: SESSIONS, cut: false };
const LINKED = { pin: PIN, compare: COMPARE, generation: 3, peer: CARD };
const DOWN = { pin: PIN, compare: COMPARE, generation: 3, peer: { ...CARD, reachable: false, since: AT, sessions: undefined, note: `the link closed ${MARKUP}` } };

const NODE = { node: 'local', home: '/home/dev', notices: [], machine: { name: 'devbox', system: 'linux' }, server: { commit: 'f62aef61aaaa', startedAt: '2026-11-29T06:57:00.000Z' },
  web: { state: 'listening', port: 8765, tokens: 1, connections: 1 }, tools: { agents: [], git: true }, plugins: [] };

// A store whose node lists `kinds` and answers `network.peer` with `answer()`, recording every request it's sent.
function linkStore({ kinds = ['network.peer'], answer = () => ({ ok: true, result: LINKED }) } = {}) {
  const store = createStore();
  const sent = [];
  store.connect({ request: (message) => { sent.push(message); return Promise.resolve(message.kind === 'network.peer' ? answer() : { ok: true, result: { known: false } }); },
    subscribeChat() {}, unsubscribeChat() {}, resync() {} });
  store.setKinds(kinds, null, ['read']);
  store.reconcile('node', [NODE]);
  store.setConnection('live');
  return { store, sent };
}
const appOf = (store, route = { name: 'network' }) => {
  const listeners = [];
  const ui = { state: { route }, subscribe(fn) { listeners.push(fn); }, go() {} };
  return { store, ui, identity: () => identity(store.state, { host: '127.0.0.1:8765' }), goTo(next) { ui.state.route = next; for (const fn of listeners) fn('route'); } };
};
// No element made from a remote word, and no markup written anywhere under `el`.
function assertOnlyText(el) {
  assert.deepEqual(findAll(el, (node) => ['img', 'script'].includes(node.tag) || (node.tag === 'b' && node.textContent === 'retry')).map((node) => node.tag), [], 'a remote word became an element');
  assert.deepEqual(findAll(el, (node) => 'innerHTML' in node || 'outerHTML' in node), [], 'markup was written');
}

test('pinnedOf fails closed: a refusal, an older node or anything that isn’t exactly a card shows no peer', () => {
  for (const reply of [undefined, { ok: false, error: { code: 'unknown-kind' } }, { ok: true }, { ok: true, result: 'yes' }, { ok: true, result: [] }]) {
    assert.deepEqual(pinnedOf(reply), { known: false }, JSON.stringify(reply));
  }
  const got = pinnedOf({ ok: true, result: LINKED });
  assert.equal(got.known, true);
  assert.equal(got.pin, PIN);
  assert.equal(got.compare, COMPARE);
  assert.equal(got.peer.label, 'linuxhost');
  assert.equal(got.peer.sessions.length, 3);
  // A card whose id or name isn't a pin's, or with no word on whether it is reachable: no peer at all.
  for (const peer of [{ ...CARD, name: 'evil.example.com' }, { ...CARD, name: 'javascript:alert(1)//.ts.net' }, { ...CARD, id: '../x' }, { ...CARD, reachable: 'yes' },
    { ...CARD, since: -1 }, 'linuxhost', []]) {
    assert.equal(pinnedOf({ ok: true, result: { ...LINKED, peer } }).peer, null, JSON.stringify(peer));
  }
  // Open is the pinned name's own origin or nothing.
  for (const open of ['https://evil.example.com/', 'https://linuxhost.tail1234.ts.net.evil.example:47830/', 'javascript:alert(1)', 'https://linuxhost.tail1234.ts.net:47830/x',
    'http://linuxhost.tail1234.ts.net:47830/', 'https://linuxhostXtail1234.ts.net:47830/']) {
    assert.equal(pinnedOf({ ok: true, result: { ...LINKED, peer: { ...CARD, open } } }).peer.open, null, open);
  }
  // A row that isn't exactly a session is left out and said (cut); an unreachable card has no sessions, whatever came.
  const odd = pinnedOf({ ok: true, result: { ...LINKED, peer: { ...CARD, sessions: [...SESSIONS, { ...SESSIONS[0], state: 'owned' }, { ...SESSIONS[0], id: 'local:x y' }, { ...SESSIONS[0], title: 7 }, null] } } });
  assert.equal(odd.peer.sessions.length, 3);
  assert.equal(odd.peer.cut, true);
  assert.equal(pinnedOf({ ok: true, result: { ...LINKED, peer: { ...CARD, reachable: false } } }).peer.sessions, null, 'down: unknown, never the last ones');
  // A pin line or fingerprint that isn't one is not shown.
  const bad = pinnedOf({ ok: true, result: { pin: `${PIN}\nnode x`, compare: COMPARE } });
  assert.equal(bad.pin, null);
  assert.equal(bad.compare, null);
  assert.deepEqual(['waiting', 'working', 'idle', 'ended'].map(peerBand), ['needs-you', 'working', 'rest', 'rest']);
});

const STUDIO = { id: 'nSTUDIOstable33CNTRL', name: 'studio.tail1234.ts.net', reachable: true, since: AT - 600, cut: false,
  sessions: [{ id: 'aaaa1001', title: 'render queue', state: 'working', activity: AT - 30, kind: 'plain' }] };

test('a reply with a peer that isn’t exactly a card shows none of it', async () => {
  setLanguage('en');
  const ids = (result) => pinnedOf({ ok: true, result }).peers.map((one) => one.id);
  assert.deepEqual(ids({ ...LINKED, peers: [CARD, STUDIO] }), [CARD.id, STUDIO.id]);
  // Anything that isn't a card is left out whole; the others stay, each its own.
  for (const odd of [{ ...STUDIO, name: 'evil.example.com' }, { ...STUDIO, id: '../x' }, { ...STUDIO, reachable: 'yes' }, { ...STUDIO, since: -1 }, 'studio', null, [], [STUDIO], 7]) {
    assert.deepEqual(ids({ ...LINKED, peers: [odd, CARD] }), [CARD.id], JSON.stringify(odd));
  }
  // One card a pinned node: a second under the same id isn't one.
  assert.deepEqual(pinnedOf({ ok: true, result: { ...LINKED, peers: [CARD, { ...STUDIO, id: CARD.id }] } }).peers.map((one) => one.name), [CARD.name]);
  // `peers` there and not a list: no peer, whatever `peer` says. Not there (an older node): the one `peer`.
  for (const peers of [{ 0: CARD }, 'x', 7, true]) assert.deepEqual(ids({ ...LINKED, peers }), [], JSON.stringify(peers));
  assert.deepEqual(ids(LINKED), [CARD.id]);
  assert.deepEqual(ids({ ...LINKED, peer: null, peers: [] }), []);

  // Drawn: nothing of the odd one's, on Network or under All nodes.
  const { store } = linkStore({ answer: () => ({ ok: true, result: { ...LINKED, peers: [{ ...STUDIO, reachable: 'yes', note: 'odd words' }, CARD] } }) });
  const view = networkView(appOf(store));
  view.render();
  await settle();
  view.render();
  assert.deepEqual(findAll(view.el, byClass('network-pinned')).map((card) => card.dataset.pinned), [CARD.id]);
  assert.doesNotMatch(text(view.el), /studio|odd words/);
});

test('All nodes: each pinned node’s sessions in its own group, the same session id on two of them two rows', async () => {
  setLanguage('en');
  const { store } = linkStore({ answer: () => ({ ok: true, result: { ...LINKED, peers: [CARD, STUDIO] } }) });
  const app = appOf(store, { name: 'sessions' });
  const view = ownSessionsView(app, { session: { el: document.createElement('section') } });
  view.render();
  const toggle = find(find(view.el, byClass('tc-all-nodes')), (node) => node.tag === 'input');
  toggle.checked = true;
  toggle.dispatch('change');
  await settle();
  view.render();
  // The list in its order: a heading, then its rows.
  const shown = findAll(view.columns.rows, (node) => ['tc-group', 'tc-name'].some((name) => node.classList?.contains(name))).map(text);
  assert.deepEqual(shown, ['On linuxhost (read only)', 'example-api: migrate the queue', '<b>retry</b> policy', 'notes', 'On studio (read only)', 'render queue']);
  assert.ok(findAll(view.columns.rows, byClass('tc-row')).every((row) => !row.hasAttribute('href')), 'rows to read, never links');
  assert.deepEqual(Object.keys(app.peer.remote), [CARD.id, STUDIO.id], 'each under its own pinned id');
  assert.equal(store.state.sessions.size, 0);
});

test('links off: a node that doesn’t list network.peer is asked nothing, and Network and Sessions show nothing of a peer', async () => {
  setLanguage('en');
  const { store, sent } = linkStore({ kinds: [] });
  const network = networkView(appOf(store));
  network.render();
  await settle();
  assert.deepEqual(sent.filter((one) => one.kind === 'network.peer'), []);
  assert.equal(find(network.el, byClass('network-pinned')), null);
  assert.equal(find(network.el, byClass('network-linking')), null);
  const own = ownSessionsView(appOf(store, { name: 'sessions' }), { session: { el: document.createElement('section') } });
  own.render();
  assert.equal(find(own.el, byClass('tc-all-nodes')).hidden, true, 'no All nodes switch');
  assert.deepEqual(sent.filter((one) => one.kind === 'network.peer'), []);
});

test('Network: the linked peer’s card says its pinned name, since when, how many sessions; and this node’s pin line to compare', async () => {
  setLanguage('en');
  const { store, sent } = linkStore();
  const view = networkView(appOf(store));
  view.render();
  await settle();
  view.render();
  assert.deepEqual(sent.filter((one) => one.kind === 'network.peer').length, 1, 'one read of its own node');
  const card = find(view.el, byClass('network-pinned'));
  assert.equal(card.classList.contains('unreachable'), false);
  assert.equal(text(find(card, byClass('network-who-name'))), 'linuxhost');
  assert.equal(text(find(card, byClass('network-who-line'))), 'Linked since 14:03');
  assert.match(text(card), /Sessions3 sessions · 1 waits for an answer/);
  assert.equal(find(card, byClass('network-open')).getAttribute('href'), 'https://linuxhost.tail1234.ts.net:47830/');
  assert.equal(find(card, byClass('network-open')).getAttribute('rel'), 'noopener noreferrer');
  assert.match(text(card), /Read only/);
  const linking = find(view.el, byClass('network-linking'));
  assert.equal(text(find(linking, byClass('network-pin-line'))), PIN);
  assert.equal(text(find(linking, byClass('network-pin-compare'))), COMPARE);
  // Nothing of the peer's is in the page's own stores.
  assert.equal(store.state.sessions.size, 0);
});

test('Network: down, the card greys, says unreachable since when and its sessions unknown; a note is text', async () => {
  setLanguage('en');
  const { store } = linkStore({ answer: () => ({ ok: true, result: DOWN }) });
  const view = networkView(appOf(store));
  view.render();
  await settle();
  view.render();
  const card = find(view.el, byClass('network-pinned'));
  assert.equal(card.classList.contains('unreachable'), true);
  assert.equal(text(find(card, byClass('network-who-line'))), 'Unreachable since 14:03');
  assert.match(text(card), /Sessionsunknown/);
  assert.equal(text(find(card, byClass('network-pinned-note'))), `the link closed ${MARKUP}`);
  assertOnlyText(view.el);
  setLanguage('es');
  const es = networkView(appOf(store));
  es.render();
  await settle();
  es.render();
  assert.equal(text(find(find(es.el, byClass('network-pinned')), byClass('network-who-line'))), 'Inalcanzable desde las 14:03');
  setLanguage('en');
});

test('Network: what this node still needs is said in its words, and no peer or line is drawn', async () => {
  setLanguage('en');
  const { store } = linkStore({ answer: () => ({ ok: true, result: { needs: `Tailscale's root-owned copy isn't there ${MARKUP}` } }) });
  const view = networkView(appOf(store));
  view.render();
  await settle();
  view.render();
  assert.equal(find(view.el, byClass('network-pinned')), null);
  assert.equal(text(find(view.el, byClass('network-link-needs'))), `Tailscale's root-owned copy isn't there ${MARKUP}`);
  assert.equal(find(view.el, byClass('network-pin-line')), null);
  assertOnlyText(view.el);
});

// The blind check's finding: every refusal of the Mac's root-owned Tailscale ends with the line to run again, about
// 3,600 characters, and a page that kept only 2,000 of `needs` showed nothing at all.
test('Network: a need as long as the Mac’s own (its words, then the line to run) is shown, the line apart', async () => {
  setLanguage('en');
  const line = `sudo -k /bin/sh -c '${'x'.repeat(3600)} ${MARKUP}'`;
  const why = 'Tailscale was updated: the running one is 1.106.0, the root-owned copy is 1.104.7. No link until the copy is made again.\nRun this line in a terminal (it asks for your password), then try again:';
  assert.ok(`${why}\n${line}`.length < MOST_NEEDS);
  assert.equal(pinnedOf({ ok: true, result: { needs: `${why}\n${line}` } }).needs, `${why}\n${line}`);
  const { store } = linkStore({ answer: () => ({ ok: true, result: { needs: `${why}\n${line}` } }) });
  const view = networkView(appOf(store));
  view.render();
  await settle();
  view.render();
  assert.equal(text(find(view.el, byClass('network-link-needs'))), why);
  assert.equal(text(find(view.el, byClass('network-link-run'))), line);
  assertOnlyText(view.el);
  // Past the limit it is no answer the page shows: nothing of it, rather than a line cut short.
  assert.equal(pinnedOf({ ok: true, result: { needs: 'x'.repeat(MOST_NEEDS + 1) } }).needs, null);
});

test('All nodes: the peer’s sessions under its name, in the bands, as text and never links; off, only this node’s', async () => {
  setLanguage('en');
  const peer = pinnedOf({ ok: true, result: LINKED }).peer;
  const items = peerItems(peer, '');
  assert.deepEqual(items.map((item) => `${item.group} / ${item.title} / ${item.sub}`), [
    `On linuxhost (read only) / example-api: migrate the queue / Needs you · Run it now? ${MARKUP}`,
    'On linuxhost (read only) / <b>retry</b> policy / Working',
    'On linuxhost (read only) / notes / Idle']);
  assert.ok(items.every((item) => item.href === null), 'no address: nothing of another node is opened from here');
  assert.deepEqual(peerItems(peer, 'retry').map((item) => item.title), ['<b>retry</b> policy']);
  assert.deepEqual(peerItems(pinnedOf({ ok: true, result: DOWN }).peer, '').map((item) => `${item.title} / ${item.sub}`), ['Sessions unknown / unreachable since 14:03']);
  assert.deepEqual(peerItems(null, ''), []);

  const { store, sent } = linkStore();
  const view = ownSessionsView(appOf(store, { name: 'sessions' }), { session: { el: document.createElement('section') } });
  view.render();
  await settle();
  const line = find(view.el, byClass('tc-all-nodes'));
  assert.equal(line.hidden, false);
  assert.deepEqual(sent.filter((one) => one.kind === 'network.peer'), [], 'not asked until All nodes is on');
  assert.deepEqual(findAll(view.columns.rows, byClass('tc-row')), []);
  const toggle = find(line, (node) => node.tag === 'input');
  toggle.checked = true;
  toggle.dispatch('change');
  await settle();
  view.render();
  const rows = findAll(view.columns.rows, byClass('tc-row'));
  assert.deepEqual(rows.map((row) => text(find(row, byClass('tc-name')))), ['example-api: migrate the queue', '<b>retry</b> policy', 'notes']);
  assert.ok(rows.every((row) => !row.hasAttribute('href') && row.classList.contains('remote')), 'rows to read, never links');
  assert.match(text(view.columns.rows), /On linuxhost \(read only\)/);
  assertOnlyText(view.el);
  assert.equal(store.state.sessions.size, 0, 'the peer’s rows are never the page’s own sessions');
  // Enter in the search opens the first link: never a peer's row.
  let went = null;
  view.columns.search.dispatch('keydown', { key: 'Enter', preventDefault() { went = 'prevented'; } });
  assert.equal(went, null, 'no row to open: the peer’s aren’t links');
  toggle.checked = false;
  toggle.dispatch('change');
  assert.deepEqual(findAll(view.columns.rows, byClass('tc-row')), []);
});

test('the watch asks only while a view wants it, and a refusal clears what it had', async () => {
  let answer = { ok: true, result: LINKED };
  const { store, sent } = linkStore({ answer: () => answer });
  const watch = peerWatch(store, { every: 3_600_000, doc: { hidden: false } });
  assert.deepEqual(watch.remote, {});
  watch.want('network', true);
  watch.want('sessions', true);
  await settle();
  assert.equal(sent.length, 1, 'two views, one read');
  assert.deepEqual(Object.keys(watch.remote), ['nHOMEstable22CNTRL'], 'under the pinned node’s id');
  answer = { ok: false, error: { code: 'unknown-kind', message: 'this server doesn’t take network.peer' } };
  watch.ask();
  await settle();
  assert.deepEqual(watch.get(), { known: false });
  assert.deepEqual(watch.remote, {});
  watch.want('network', false);
  watch.want('sessions', false);
});

test('the mock lists and answers network.peer only with ?peer (a node with links on), as the page reads it', async () => {
  const quiet = { apply() {}, setConnection() {}, chatSnapshot() {}, chatOps() {} };
  const off = createMock(quiet, { still: true });
  assert.equal((await off.request({ kind: 'network.peer', args: {} })).ok, false);
  for (const [peer, check] of [
    ['linked', (got) => got.peer.reachable && got.peer.sessions.length === 3 && got.pin && got.compare],
    ['two', (got) => got.peers.length === 2 && got.peers[0].reachable && got.peers[1].name !== got.peers[0].name && got.peer === got.peers[0]],
    ['down', (got) => got.peer && !got.peer.reachable && got.peer.sessions === null && got.peer.note],
    ['none', (got) => got.pin && got.peer === null],
    ['needs', (got) => got.needs && !got.pin && got.peer === null]]) {
    const mock = createMock(quiet, { still: true, peer });
    const got = pinnedOf(await mock.request({ kind: 'network.peer', args: {} }));
    assert.equal(got.known, true, peer);
    assert.ok(check(got), `${peer}: ${JSON.stringify(got)}`);
  }
});

test('out-of-range or NaN peer timestamps never throw RangeError or render 1970/00:00, and unsafe peer.open is omitted', async () => {
  setLanguage('en');
  const badPeer = {
    id: 'nBAD',
    name: 'bad.ts.net',
    label: 'bad',
    reachable: true,
    since: 1e20,
    open: 'javascript:alert(1)',
    node: { system: 'linux', commit: 'abc1234', started: Infinity },
    load: null,
    projects: [],
    sessions: [
      { id: 's1', title: 'first', state: 'working', activity: -1e20, question: null },
      { id: 's2', title: 'second', state: 'idle', activity: Number.NaN, question: null },
    ],
    cut: false,
    note: null,
  };
  const items = peerItems(badPeer, '');
  assert.equal(items.length, 2);
  for (const item of items) {
    assert.equal(item.since, null);
    assert.equal(item.meta, '');
  }
  const downItems = peerItems({ ...badPeer, reachable: false, since: Number.NaN, sessions: null }, '');
  assert.equal(downItems.length, 1);
  assert.doesNotMatch(downItems[0].sub, /00:00|1970/);

  const { store } = linkStore({
    peer: null,
  });
  const fakeWatch = {
    offered: () => true,
    want() {},
    subscribe() {},
    get: () => ({ known: true, peers: [badPeer], peer: badPeer }),
  };
  const view = networkView({ ...appOf(store, { name: 'network' }), peer: fakeWatch });
  view.render();
  await settle();
  const card = find(view.el, byClass('network-pinned'));
  assert.ok(card, 'pinned card rendered without throwing');
  assert.doesNotMatch(text(card), /00:00|1970/);
  assert.equal(find(card, byClass('network-open')), null, 'unsafe peer.open anchor omitted');
});
