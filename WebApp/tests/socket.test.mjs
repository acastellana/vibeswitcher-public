// The live feed against the wire contract (docs/superpowers/specs/2026-11-17-v2-live-wire-contract.md §2 to §4, §10),
// on a scripted socket and clock and the vectors generated from the node's own encoders (wire/vectors.json): pairing,
// the client's four-row table per subscription, reconnecting without losing a row, and every frame validated first.
// Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createStore } from '../js/store.js';
import { connectSocket, TOKEN_KEY, PAIRED_HERE_KEY } from '../js/socket.js';
import { validate } from '../wire/validators.js';
import { showTray } from '../js/showtray.js';
import { createTerminal, frame, FRAME } from '../js/terminal.js';
import { installDom } from './fakedom.test.mjs';

const vectors = JSON.parse(readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', 'wire', 'vectors.json'), 'utf8'));
const vector = (name) => structuredClone(vectors[name]);
const EPOCH = vector('hello.web').epoch;
const LEAD = 'local:3f6c2c1e-8a5b-4c1d-9e0f-2b7a6d5c4e3f';
const CARD = vector('snapshot.cards').entries[0].id;
// The collections a page follows (socket.js): node, sessions, leads, cards, the leads' boards, the errand cards and the shows.
const FOLLOWED = 7;

// A page on a fake socket and clock. `hash`: the address's fragment; `token`: one this tab kept.
function rig({ hash = '#pair=k3J1mZ0vY8q2Xw5rT7uB9A', token = null, build = vector('hello.web').assets, remember = null } = {}) {
  const store = createStore();
  const sockets = [];
  const timers = [];
  const kept = new Map(token ? [[TOKEN_KEY, token]] : []);
  const page = { replaced: [], reloads: 0, warnings: [], renders: [] };
  class FakeSocket {
    constructor(url) { this.url = url; this.sent = []; this.readyState = 0; sockets.push(this); }
    send(text) { this.sent.push(JSON.parse(text)); }
    close() { if (this.readyState === 3) return; this.readyState = 3; this.onclose?.(); }
    // The server's side.
    accept() { this.readyState = 1; this.onopen?.(); }
    say(message) { this.onmessage?.({ data: typeof message === 'string' ? message : JSON.stringify(message) }); }
  }
  const storage = {
    getItem: (key) => kept.get(key) ?? null,
    setItem: (key, value) => kept.set(key, value),
    removeItem: (key) => kept.delete(key),
  };
  const feed = connectSocket(store, {
    url: 'ws://127.0.0.1:47830/ws', WebSocket: FakeSocket, storage, validate, build: Promise.resolve(build),
    setTimeout: (fn, ms) => { timers.push({ fn, ms }); return timers.length; }, clearTimeout: () => {},
    location: { hash, pathname: '/', search: '' },
    history: { replaceState: (state, title, url) => page.replaced.push(url) },
    reload: () => { page.reloads += 1; },
    log: (...args) => page.warnings.push(args.join(' ')),
    remember: remember && { getItem: (key) => remember.get(key) ?? null, setItem: (key, value) => remember.set(key, value), removeItem: (key) => remember.delete(key) },
  });
  store.connect(feed);
  for (const topic of ['sessions', 'leads', 'cards', 'node']) store.subscribe(topic, (changes) => page.renders.push([topic, changes]));
  const socket = () => sockets[sockets.length - 1];
  // The next timer the feed set, run.
  const tick = () => { const timer = timers.shift(); timer.fn(); return timer.ms; };
  // The requests the current socket sent of `kind`.
  const sent = (kind) => socket().sent.filter((message) => message.kind === kind);
  return { store, feed, sockets, socket, timers, tick, sent, kept, page };
}

// Open, hello, and each subscription answered: by a snapshot from the vectors, or as `modes` says.
function serve(r, { epoch = EPOCH, snapshots = {}, hello = {} } = {}) {
  r.socket().accept();
  r.socket().say({ ...vector('hello.web'), epoch, ...hello });
  const subscribes = r.sent('subscribe').slice(-FOLLOWED);
  for (const request of subscribes) {
    const { sub, collection } = request.args;
    const given = snapshots[collection];
    if (given === 'resume') {
      r.socket().say({ v: 1, re: request.id, ok: true, result: { sub, mode: 'resume' } });
      continue;
    }
    r.socket().say({ v: 1, re: request.id, ok: true, result: { sub, mode: 'snapshot' } });
    const snapshot = given || vector('snapshot.' + collection);
    r.socket().say({ ...snapshot, sub, epoch });
  }
}

async function live(options) {
  const r = rig(options);
  await r.feed.start();
  serve(r);
  return r;
}

const statusOf = (r) => r.store.state.sessions.get(LEAD)?.status;

test('thePairCodeLeavesTheAddressBar', async () => {
  const r = rig();
  assert.deepEqual(r.page.replaced, ['/'], 'the fragment is gone before anything is sent');
  await r.feed.start();
  r.socket().accept();
  const auth = r.socket().sent[0];
  assert.equal(auth.kind, 'auth');
  assert.equal(auth.id, '0');
  assert.equal(auth.args.pair, 'k3J1mZ0vY8q2Xw5rT7uB9A');
  assert.equal(auth.args.client, 'webapp');
  assert.equal(auth.args.assets, vector('hello.web').assets);
  assert.equal(validate('frame', auth), null);
});

test('theTokenIsKeptForTheTabOnly', async () => {
  const r = await live();
  assert.equal(r.kept.get(TOKEN_KEY), vector('hello.web').auth.token);
  r.socket().close();
  r.tick();
  r.socket().accept();
  const auth = r.socket().sent[0];
  assert.equal(auth.args.token, vector('hello.web').auth.token, 'the next connection sends the token');
  assert.equal(auth.args.pair, undefined, 'and never the used code');
});

test('a page with neither a code nor a token says it isn’t paired and opens nothing', async () => {
  const r = rig({ hash: '' });
  await r.feed.start();
  assert.equal(r.sockets.length, 0);
  assert.equal(r.store.state.connection, 'unpaired');
});

test('the seven subscriptions are asked after hello, and the page is live once each has its snapshot', async () => {
  const r = rig();
  await r.feed.start();
  r.socket().accept();
  r.socket().say(vector('hello.web'));
  assert.deepEqual(r.sent('subscribe').map((m) => [m.args.sub, m.args.collection]), [['s0', 'node'], ['s1', 'sessions'], ['s2', 'leads'], ['s3', 'cards'], ['s4', 'boards'], ['s5', 'errandCards'], ['s6', 'shows']]);
  for (const message of r.sent('subscribe')) assert.equal(validate('frame', message), null);
  assert.equal(r.store.state.connection, 'connecting', 'no half-loaded list');
  serveSnapshotsOnly(r);
  assert.equal(r.store.state.connection, 'live');
  assert.equal(statusOf(r), 'needs-you', 'the list shows shownStatus');
  assert.equal(r.store.state.sessions.get(LEAD).lead, vector('snapshot.leads').entries[0].id, 'a lead session knows its project');
  assert.equal(r.store.state.node.node, 'local');
  assert.ok(r.store.state.cards.has(CARD));
  assert.deepEqual(r.store.state.kinds, vector('hello.web').kinds);
  assert.equal(r.store.can('answer'), false);
});

function serveSnapshotsOnly(r) {
  for (const request of r.sent('subscribe')) {
    const { sub, collection } = request.args;
    r.socket().say({ v: 1, re: request.id, ok: true, result: { sub, mode: 'snapshot' } });
    r.socket().say({ ...vector('snapshot.' + collection), sub });
  }
}

test('a delta whose prev is mine is applied in place', async () => {
  const r = await live();
  const delta = vector('delta.session-status');
  delta.changes[0].value.shownStatus = 'working';
  r.socket().say(delta);
  assert.equal(statusOf(r), 'working');
  assert.equal(r.store.state.sessions.size, 2, 'nothing else moved');
});

test('aDuplicateDeltaIsDropped', async () => {
  const r = await live();
  r.socket().say(vector('delta.session-status'));
  const delta = vector('delta.session-status');
  delta.changes[0].value.shownStatus = 'idle';
  r.socket().say(delta);
  assert.equal(statusOf(r), 'needs-you', 'seq 42 held already: not applied twice');
  assert.equal(r.sent('subscribe').length, FOLLOWED, 'and it’s no gap');
});

test('aDeltaOutOfOrderIsNeverApplied', async () => {
  const r = await live();
  r.socket().say(vector('delta.session-gone')); // prev 42, and this page holds 41
  assert.ok(r.store.state.sessions.has('local:pts/9'), 'the later delta is not applied');
  r.socket().say(vector('delta.session-status'));
  // The page asked again; the old subscription's 42 may still come, and it does apply (prev = mine).
  assert.ok(r.store.state.sessions.has('local:pts/9'));
});

test('aGapSubscribesAgainWithSince', async () => {
  const r = await live();
  r.socket().say(vector('delta.session-gone'));
  const again = r.sent('subscribe').slice(FOLLOWED);
  assert.equal(again.length, 1);
  assert.deepEqual(again[0].args, { sub: 's1', collection: 'sessions', parts: true, since: { epoch: EPOCH, seq: 41 } });
  // One ask per gap, not one per delta that follows it.
  r.socket().say({ ...vector('delta.session-gone'), prev: 45, seq: 46 });
  assert.equal(r.sent('subscribe').length, FOLLOWED + 1);
  // Answered as a resume: the catch-up delta from 41 applies.
  r.socket().say({ v: 1, re: again[0].id, ok: true, result: { sub: 's1', mode: 'resume' } });
  r.socket().say({ ...vector('delta.session-gone'), prev: 41, seq: 47 });
  assert.equal(r.store.state.sessions.has('local:pts/9'), false);
});

test('aSnapshotIsReconciledByIdInOneRender', async () => {
  const r = await live();
  const before = r.store.state.sessions.get(LEAD);
  r.page.renders.length = 0;
  const snapshot = vector('snapshot.sessions');
  snapshot.seq = 60;
  snapshot.entries = snapshot.entries.filter((entry) => entry.id === LEAD);
  snapshot.entries[0].value.shownStatus = 'working';
  snapshot.entries.push({ id: 'local:pts/12', value: { ...snapshot.entries[0].value, id: 'local:pts/12', terminal: 'pts/12', role: null } });
  r.socket().say({ ...snapshot, sub: 's1' });
  const renders = r.page.renders.filter(([topic]) => topic === 'sessions');
  assert.equal(renders.length, 1, 'one notification for the whole snapshot');
  assert.deepEqual([...r.store.state.sessions.keys()], [LEAD, 'local:pts/12']);
  assert.equal(statusOf(r), 'working');
  assert.notEqual(r.store.state.sessions.get(LEAD), before, 'the value is the new one');
});

test('noRowIsRemovedWhileReconnecting', async () => {
  const r = await live();
  const rows = [...r.store.state.sessions.keys()];
  r.socket().close();
  assert.equal(r.store.state.connection, 'reconnecting');
  assert.deepEqual([...r.store.state.sessions.keys()], rows);
  r.tick();
  r.socket().accept();
  r.socket().say(vector('hello.web'));
  // Each subscription resumes from what it holds.
  const asked = r.sent('subscribe');
  assert.deepEqual(asked.find((m) => m.args.sub === 's1').args.since, { epoch: EPOCH, seq: 41 });
  for (const request of asked) r.socket().say({ v: 1, re: request.id, ok: true, result: { sub: request.args.sub, mode: 'resume' } });
  assert.equal(r.store.state.connection, 'live');
  assert.deepEqual([...r.store.state.sessions.keys()], rows);
});

test('a reconnect tries at 100, 200 and 400 ms, then every second', async () => {
  const r = await live();
  const waits = [];
  for (let i = 0; i < 5; i++) {
    r.socket().close();
    waits.push(r.tick());
  }
  assert.deepEqual(waits, [100, 200, 400, 1000, 1000]);
  r.socket().accept();
  r.socket().say(vector('hello.web'));
  r.socket().close();
  assert.equal(r.tick(), 100, 'a hello starts the count again');
});

test('a server restart is a snapshot of a new epoch, reconciled with no empty frame', async () => {
  const r = await live();
  r.socket().close();
  r.tick();
  r.page.renders.length = 0;
  serve(r, { epoch: '7e2a9d14-5c3b-4f80-8b61-0a9c4d2e6f35' });
  assert.equal(r.store.state.sessions.size, 2);
  for (const [topic, changes] of r.page.renders) assert.ok(changes.every((change) => change.type === 'reset'), `${topic} reconciled whole`);
  assert.equal(r.store.state.connection, 'live');
});

// Snapshots in parts (the contract's §4): the page asks for them on every keyed collection (a chat's snapshot is bounded
// by its own items), holds the parts, and takes them together when the last comes, as one snapshot.
test('the keyed subscriptions ask for snapshots in parts, as the vector does', async () => {
  const r = rig();
  await r.feed.start();
  r.socket().accept();
  r.socket().say(vector('hello.web'));
  assert.ok(r.sent('subscribe').every((m) => m.args.parts === true), 'every keyed collection asks for parts');
  const asked = r.sent('subscribe').find((m) => m.args.collection === 'sessions');
  assert.deepEqual(asked.args, vector('subscribe.parts').args);
});

test('a snapshot in parts is taken whole when its last part comes, nothing before', async () => {
  const r = await live();
  const [first, last] = vector('snapshot.parts');
  // A change the parts replace: a row the new snapshot doesn't hold.
  const lead = vector('snapshot.sessions').entries[0];
  r.socket().say({ ...vector('snapshot.sessions'), sub: 's1', seq: 40,
    entries: [{ id: 'local:pts/40', value: { ...lead.value, id: 'local:pts/40', terminal: 'pts/40', role: null } }] });
  assert.deepEqual([...r.store.state.sessions.keys()], ['local:pts/40']);
  r.page.renders.length = 0;
  r.socket().say({ ...first, sub: 's1', epoch: EPOCH, seq: 41 });
  assert.deepEqual([...r.store.state.sessions.keys()], ['local:pts/40'], 'nothing of a part is shown before the last');
  assert.equal(r.page.renders.filter(([topic]) => topic === 'sessions').length, 0);
  r.socket().say({ ...last, sub: 's1', epoch: EPOCH, seq: 41 });
  assert.deepEqual([...r.store.state.sessions.keys()].sort(), [first.entries[0].id, last.entries[0].id].sort(), 'both parts, the old row gone');
  assert.equal(r.page.renders.filter(([topic]) => topic === 'sessions').length, 1, 'one render for the whole snapshot');
  assert.ok(r.page.warnings.some((w) => w.includes('too large to send') && w.includes('local:pts/9')), 'the withheld entry is said');
  // Deltas go on from its seq.
  const delta = vector('delta.session-status');
  delta.changes[0].value.shownStatus = 'working';
  r.socket().say(delta);
  assert.equal(statusOf(r), 'working');
});

test('a card too large for a part comes withheld whole: its stub takes its place, nothing of what it asks', async () => {
  const r = await live();
  assert.ok(r.store.state.cards.get(CARD).question, 'the whole card first');
  const part = vector('snapshot.parts-card');
  r.socket().say({ ...part, sub: 's3', epoch: EPOCH });
  const card = r.store.state.cards.get(CARD);
  assert.ok(card, 'the card keeps its place');
  assert.equal(card.tooLarge.command, 'vibeswitcher questions');
  assert.equal(card.question, undefined, 'nothing of what it asks, cut or whole');
  assert.equal(card.project, vector('snapshot.cards').entries[0].value.project);
  assert.equal(card.open, true);
  assert.ok(!r.page.warnings.some((w) => w.includes('too large to send')), 'a stub shown is not a warning');
});

test('a part out of its place takes nothing and asks again', async () => {
  const r = await live();
  const before = [...r.store.state.sessions.keys()];
  const [, last] = vector('snapshot.parts');
  const asked = r.sent('subscribe').length;
  r.socket().say({ ...last, sub: 's1', epoch: EPOCH, seq: 41 });
  assert.deepEqual([...r.store.state.sessions.keys()], before, 'a lone last part changes nothing');
  assert.equal(r.sent('subscribe').length, asked + 1);
  assert.equal(r.sent('subscribe').at(-1).args.sub, 's1');
});

test('aCardKeepsItsPlaceAcrossANewCardId', async () => {
  const r = await live();
  const first = vector('snapshot.cards');
  const other = structuredClone(first.entries[0]);
  other.id = 'local:card:00000000-0000-4000-8000-000000000001';
  other.value.id = other.id;
  other.value.question.id = 'q-8';
  r.socket().say({ ...first, sub: 's3', seq: first.seq + 1, entries: [first.entries[0], other] });
  assert.deepEqual([...r.store.state.cards.keys()], [CARD, other.id]);
  // The server restarts: the same question comes back under a new id, after the other card in the server's order.
  r.socket().close();
  r.tick();
  const reposted = structuredClone(first.entries[0]);
  reposted.id = 'local:card:99999999-9999-4999-8999-999999999999';
  reposted.value.id = reposted.id;
  reposted.value.at = '2026-11-17T10:00:00.000Z';
  serve(r, { epoch: '7e2a9d14-5c3b-4f80-8b61-0a9c4d2e6f35', snapshots: { cards: { ...first, seq: 2, entries: [other, reposted] } } });
  assert.deepEqual([...r.store.state.cards.keys()], [reposted.id, other.id], 'it takes the old card’s place');
  assert.equal(r.store.cardKey(reposted.id), CARD, 'and its row’s key');
  assert.equal(r.store.cardKey(other.id), other.id);
});

test('aByeOfAuthStopsRetrying', async () => {
  const r = rig({ hash: '', token: 'stale-token' });
  await r.feed.start();
  r.socket().accept();
  r.socket().say(vector('bye.auth'));
  r.socket().close();
  assert.equal(r.timers.length, 0, 'no retry');
  assert.equal(r.store.state.connection, 'unpaired');
  assert.equal(r.kept.has(TOKEN_KEY), false, 'the refused token is forgotten');
});

test('a bye of revoked stops retrying, and the rows stay readable', async () => {
  const r = await live();
  r.socket().say(vector('bye.revoked'));
  r.socket().close();
  assert.equal(r.timers.length, 0);
  assert.equal(r.store.state.connection, 'revoked');
  assert.equal(r.store.state.sessions.size, 2);
});

test('a bye of stopping reconnects', async () => {
  const r = await live();
  r.socket().say({ v: 1, kind: 'bye', code: 'stopping', reason: 'the node is stopping' });
  r.socket().close();
  assert.equal(r.tick(), 100);
  assert.equal(r.sockets.length, 2);
});

// After a restart of the node (2026-12-06, build 7): a page whose token the new server's vault hasn't answered for yet
// is told `starting`; it keeps its token and connects again with it, never "Not paired".
test('a bye of starting (the node restarting, its vault not answered yet) keeps the token and connects again with it', async () => {
  const r = rig({ hash: '', token: 'kept-token' });
  await r.feed.start();
  r.socket().accept();
  r.socket().say({ v: 1, kind: 'bye', code: 'starting', reason: 'the node is starting: connect again in a moment' });
  r.socket().close();
  assert.notEqual(r.store.state.connection, 'unpaired');
  assert.equal(r.kept.get(TOKEN_KEY), 'kept-token', 'the token is kept');
  assert.equal(r.tick(), 100, 'it connects again');
  r.socket().accept();
  assert.equal(r.socket().sent[0].args.token, 'kept-token', 'with the same token');
});

test('a bye of forgotten (the node’s vault started over) unpairs the page and says why', async () => {
  const r = rig({ hash: '', token: 'kept-token' });
  await r.feed.start();
  r.socket().accept();
  r.socket().say({ v: 1, kind: 'bye', code: 'forgotten', reason: 'the node’s session host started over with a new vault' });
  r.socket().close();
  assert.equal(r.timers.length, 0, 'no retry');
  assert.equal(r.store.state.connection, 'unpaired');
  assert.equal(r.store.state.unpairedWhy, 'vaultForgot');
  assert.equal(r.kept.has(TOKEN_KEY), false);
});

// The user's Chrome restart (2026-12-06): the tab's token went with the browser. A browser that held a confirmed
// pairing here says it ended when the browser closed (the flag is in the origin's lasting storage, never a token).
test('a browser that was paired here and lost its tab’s token says its pairing ended when the browser closed', async () => {
  const remember = new Map();
  const r = await live({ remember });
  assert.equal(remember.has(PAIRED_HERE_KEY), false, 'nothing kept before the terminal confirms the page');
  r.socket().say({ v: 1, kind: 'paired', act: 'c'.repeat(43), rights: ['read', 'draft', 'watch', 'act'], kinds: [] });
  assert.equal(remember.get(PAIRED_HERE_KEY), '1', 'a flag, never the token or the secret');
  assert.ok(![...remember.values()].some((value) => value.includes('c'.repeat(43)) || value === vector('hello.web').auth.token));
  const restarted = rig({ hash: '', remember });
  await restarted.feed.start();
  assert.equal(restarted.sockets.length, 0);
  assert.equal(restarted.store.state.connection, 'unpaired');
  assert.equal(restarted.store.state.unpairedWhy, 'browserClosed');
  const never = rig({ hash: '', remember: new Map() });
  await never.feed.start();
  assert.equal(never.store.state.unpairedWhy, null, 'a browser never paired here: plain "Not paired"');
  const refused = rig({ hash: '', token: 'stale-token', remember });
  await refused.feed.start();
  refused.socket().accept();
  refused.socket().say(vector('bye.auth'));
  assert.equal(remember.has(PAIRED_HERE_KEY), false, 'a pairing the node refused is no pairing that ended with the browser');
});

test('aNewerServersAssetsReloadWhenIdle', async () => {
  const r = rig();
  await r.feed.start();
  serve(r, { hello: { assets: '00000000' } });
  assert.equal(r.page.reloads, 1);
  const same = rig();
  await same.feed.start();
  serve(same);
  assert.equal(same.page.reloads, 0, 'the same build doesn’t');
});

test('anUnknownEventIsSkipped', async () => {
  const r = await live();
  r.socket().say({ v: 1, kind: 'weather', sunny: true });
  assert.equal(r.page.reloads, 0);
  r.socket().say(vector('delta.session-status'));
  assert.equal(r.store.state.sessions.get(LEAD).since, vector('delta.session-status').changes[0].value.since, 'and what follows is taken');
});

test('anUnknownEventMarkedMustReloads', async () => {
  const r = await live();
  r.socket().say({ v: 1, kind: 'weather', must: true });
  assert.equal(r.page.reloads, 1);
});

test('everyFrameReceivedPassesItsValidator', async () => {
  for (const [name, frame] of Object.entries(vectors)) {
    for (const message of Array.isArray(frame) ? frame : [frame]) assert.equal(validate('frame', message), null, name);
  }
  // A frame that fails isn't applied: a session whose status is a number.
  const r = await live();
  const bad = vector('delta.session-status');
  bad.changes[0].value.since = 42;
  r.socket().say(bad);
  assert.equal(r.store.state.sessions.get(LEAD).since, vector('snapshot.sessions').entries[0].value.since);
  assert.equal(r.page.warnings.length, 1);
  r.socket().say('not json');
  assert.equal(r.page.warnings.length, 2);
  // A good one after it still applies: the bad one was dropped, not counted.
  r.socket().say(vector('delta.session-status'));
  assert.equal(r.store.state.sessions.get(LEAD).since, vector('delta.session-status').changes[0].value.since);
});

test('a session’s fields the node doesn’t send stay empty, and its own words show', async () => {
  const r = await live();
  const lead = r.store.state.sessions.get(LEAD);
  assert.equal(lead.title, 'Login fix', 'the task it works on');
  const other = r.store.state.sessions.get('local:pts/9');
  assert.equal(other.title, null, 'nothing invented: the views show its folder');
  assert.equal(other.lead, null);
  assert.equal(other.paused, false);
});

test('a request this page may not send is answered here and never sent', async () => {
  const r = await live();
  const before = r.socket().sent.length;
  const reply = await r.store.request('answer', { card: CARD, answer: 'Yes' });
  assert.equal(reply.ok, false);
  assert.equal(r.socket().sent.length, before);
});

test('aStatusTheNodeCantDateShowsNoDuration', async () => {
  const { session } = await import('../js/wire.js');
  const value = { id: 'local:pts/9', terminal: 'pts/9', agent: 'claude', cwd: '/home/u/notes', status: 'unknown', shownStatus: 'unknown',
    since: '0001-01-01T00:00:00.000Z', role: null, task: null, activity: null, detail: null };
  assert.equal(session(value, new Map()).since, null, 'the start of time is no moment to count from');
  assert.equal(session({ ...value, since: '2026-11-17T09:13:20.000Z' }, new Map()).since, '2026-11-17T09:13:20.000Z');
  // Your name for it heads its row; a pause greys it out.
  assert.equal(session({ ...value, task: 'Fix the build', name: null }, new Map()).title, 'Fix the build');
  assert.equal(session({ ...value, task: 'Fix the build', name: 'Release' }, new Map()).title, 'Release');
  assert.equal(session({ ...value, pausedUntil: null }, new Map()).paused, false);
  assert.equal(session({ ...value, pausedUntil: '2026-11-21T09:00:00.000Z' }, new Map()).paused, true);
});

// ---- Chats (the contract §6) ----

// A live page following the lead's chat: its subscribe, answered with the chat's snapshot vector.
async function chatting() {
  const r = await live();
  r.store.openChat(LEAD);
  const ask = r.sent('subscribe').at(-1);
  r.socket().say({ v: 1, re: ask.id, ok: true, result: { sub: ask.args.sub, mode: 'snapshot' } });
  r.socket().say({ ...vector('snapshot.chat'), sub: ask.args.sub, key: LEAD });
  return { r, ask, chat: r.store.state.chats.get(LEAD) };
}

const ids = (chat) => chat.items.map((item) => item.id);

test('a chat is followed by its session, its snapshot taken and its ops applied in place', async () => {
  const { r, ask, chat } = await chatting();
  assert.deepEqual(ask.args, { sub: 'c1', collection: 'chat', key: LEAD });
  assert.equal(validate('frame', ask), null);
  assert.deepEqual(ids(chat), ['m_01', 'm_02.0']);
  assert.equal(chat.more, true);
  const item = chat.items[1];
  r.socket().say(vector('delta.chat'));
  assert.equal(chat.items[1], item, 'the grown reply is the same item, its text appended');
  assert.equal(item.text, "I'll start by reading the test. It reads the token from the wrong header.");
  assert.deepEqual(ids(chat), ['m_01', 'm_02.0', 'tools:t_07']);
  r.socket().say(vector('delta.chat-set'));
  assert.deepEqual(ids(chat), ['m_01', 'tools:t_07', 'm_09']);
  assert.equal(chat.items[1].tools[0].result.output, 'import Testing\n…');
  assert.equal(chat.items[2].type, 'team');
  assert.deepEqual(r.page.warnings, []);
});

test('aTextOpWhoseOffsetIsntMineIsAGap', async () => {
  const { r, chat } = await chatting();
  const delta = vector('delta.chat');
  delta.ops[0].at = 7;
  r.socket().say(delta);
  assert.deepEqual(ids(chat), ['m_01', 'm_02.0'], 'nothing of the delta is applied: not its add either');
  assert.equal(chat.items[1].text, "I'll start by reading the test.");
  const again = r.sent('subscribe').at(-1);
  assert.deepEqual(again.args, { sub: 'c1', collection: 'chat', key: LEAD, after: 'm_02.0' }, 'the item asked for again, and what follows it');
  // The tail that answers it replaces the item and what followed.
  r.socket().say({ v: 1, re: again.id, ok: true, result: { sub: 'c1', mode: 'tail' } });
  const tail = vector('resume.chat-tail')[2];
  r.socket().say({ ...tail, epoch: EPOCH, seq: 321, after: 'm_02.0',
    items: [{ id: 'm_02.0', type: 'reply', at: null, text: "I'll start by reading the test. It reads the token from the wrong header." }] });
  assert.deepEqual(ids(chat), ['m_01', 'm_02.0']);
  assert.match(chat.items[1].text, /wrong header\.$/);
});

test('aChatTailReplacesFromItsItemOn', async () => {
  const { r, chat } = await chatting();
  r.socket().say(vector('delta.chat'));
  r.socket().close();
  assert.deepEqual(ids(chat), ['m_01', 'm_02.0', 'tools:t_07'], 'reconnecting: every item stays');
  r.tick();
  const restarted = vector('resume.chat-tail')[2].epoch;
  r.socket().accept();
  r.socket().say({ ...vector('hello.web'), epoch: restarted });
  const ask = r.sent('subscribe').find((message) => message.args.collection === 'chat');
  assert.deepEqual(ask.args, { sub: 'c1', collection: 'chat', key: LEAD, since: { epoch: EPOCH, seq: 320 }, after: 'tools:t_07' });
  r.socket().say({ v: 1, re: ask.id, ok: true, result: { sub: 'c1', mode: 'tail' } });
  r.socket().say(vector('resume.chat-tail')[2]);
  assert.deepEqual(ids(chat), ['m_01', 'm_02.0', 'tools:t_07', 'm_03.0'], 'nothing lost, nothing twice');
  assert.equal(chat.items[2].tools[0].result.output, 'import Testing\n…', 'the item `after` as it is now');
  // The next delta follows the tail's seq, in the new epoch.
  r.socket().say({ ...vector('delta.chat-set'), prev: 2, seq: 3, ops: [{ op: 'remove', id: 'm_03.0' }] });
  assert.deepEqual(ids(chat), ['m_01', 'm_02.0', 'tools:t_07']);
});

test('a chat no longer shown is let go, keeps its items, and resumes when shown again', async () => {
  const { r, chat } = await chatting();
  r.store.closeChat(LEAD);
  const left = r.sent('unsubscribe').at(-1);
  assert.deepEqual(left.args, { sub: 'c1' });
  r.socket().say({ ...vector('delta.chat') });
  assert.deepEqual(ids(chat), ['m_01', 'm_02.0'], 'a late event of a chat let go is dropped');
  r.store.openChat(LEAD);
  const back = r.sent('subscribe').at(-1);
  assert.deepEqual(back.args, { sub: 'c1', collection: 'chat', key: LEAD, since: { epoch: EPOCH, seq: 318 }, after: 'm_02.0' });
  r.socket().say({ v: 1, re: back.id, ok: true, result: { sub: 'c1', mode: 'resume' } });
  r.socket().say(vector('delta.chat'));
  assert.deepEqual(ids(chat), ['m_01', 'm_02.0', 'tools:t_07']);
});

test('older items page in before the first, once at a time, while there are more', async () => {
  const { r, chat } = await chatting();
  r.store.pageChat(LEAD);
  r.store.pageChat(LEAD);
  const pages = r.sent('chat.page');
  assert.equal(pages.length, 1, 'one page asked at a time');
  assert.deepEqual(pages[0].args, { session: LEAD, before: 'm_01', limit: 200 });
  assert.equal(validate('frame', pages[0]), null);
  r.socket().say({ ...vector('chat.page')[1], re: pages[0].id });
  await new Promise((resolve) => setImmediate(resolve));
  assert.deepEqual(ids(chat), ['m_00.0', 'm_01', 'm_02.0']);
  assert.equal(chat.more, false);
  r.store.pageChat(LEAD);
  assert.equal(r.sent('chat.page').length, 1, 'nothing more to ask for');
});

test('a new session’s chat before its transcript: no conversation yet, nothing logged, and followed once there is one', async () => {
  const sessions = vector('snapshot.sessions');
  sessions.entries[0].value.hasTranscript = false;
  const r = rig();
  await r.feed.start();
  serve(r, { snapshots: { sessions } });
  r.store.openChat(LEAD);
  const ask = r.sent('subscribe').at(-1);
  r.socket().say({ v: 1, re: ask.id, ok: false, error: { code: 'gone', message: 'no such session, or it has no transcript' } });
  await new Promise((resolve) => setImmediate(resolve));
  const chat = r.store.state.chats.get(LEAD);
  assert.equal(chat.loaded, true, 'shown as a conversation with nothing in it yet');
  assert.deepEqual(ids(chat), []);
  assert.deepEqual(r.page.warnings, []);
  // A change that isn't its transcript asks nothing.
  const asked = r.sent('subscribe').length;
  const other = vector('delta.session-status');
  other.changes[0].value.hasTranscript = false;
  r.socket().say(other);
  assert.equal(r.sent('subscribe').length, asked);
  // Its transcript written: followed again, from nothing.
  const written = vector('delta.session-status');
  written.prev = 42;
  written.seq = 43;
  r.socket().say(written);
  const again = r.sent('subscribe').at(-1);
  assert.equal(r.sent('subscribe').length, asked + 1);
  assert.deepEqual(again.args, { sub: 'c1', collection: 'chat', key: LEAD });
  r.socket().say({ v: 1, re: again.id, ok: true, result: { sub: 'c1', mode: 'snapshot' } });
  r.socket().say({ ...vector('snapshot.chat'), sub: 'c1', key: LEAD });
  assert.deepEqual(ids(chat), ['m_01', 'm_02.0']);
  // Another refusal (a session the node doesn't know) is still logged.
  r.store.openChat('local:00000000-0000-4000-8000-000000000000');
  const unknown = r.sent('subscribe').at(-1);
  r.socket().say({ v: 1, re: unknown.id, ok: false, error: { code: 'gone', message: 'no such session, or it has no transcript' } });
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(r.page.warnings.length, 1);
});

test('every chat frame the page reads passes its validator', () => {
  for (const name of ['snapshot.chat', 'delta.chat', 'delta.chat-set']) {
    const frame = vector(name);
    assert.equal(validate('frame', frame), null, name);
  }
  assert.equal(validate('reply.chat.page', vector('chat.page')[1]), null);
});

test('“Try again now” (the design review’s D21): retryNow opens the node’s socket at once while it waits between two tries, never reloads, never doubles an attempt', async () => {
  const r = rig();
  await r.feed.start();
  assert.equal(r.sockets.length, 1);
  assert.equal(r.feed.retryNow(), false, 'an attempt is open: nothing to hurry');
  r.socket().close();
  assert.equal(r.timers.length, 1, 'the next try is waiting');
  assert.equal(r.feed.retryNow(), true);
  assert.equal(r.sockets.length, 2, 'a new socket, now');
  assert.equal(r.page.reloads, 0, 'the page is never reloaded (the node out of reach would take it away)');
  assert.equal(r.feed.retryNow(), false, 'and not a second one while that is open');
});

test('F24: a new #pair= address opened in an open tab is taken: off the address bar, and the connection opened again with its code', async () => {
  let hashed = null;
  const store = createStore();
  const sockets = [];
  class FakeSocket {
    constructor(url) { this.url = url; this.sent = []; this.readyState = 0; sockets.push(this); }
    send(text) { this.sent.push(JSON.parse(text)); }
    close() { if (this.readyState === 3) return; this.readyState = 3; this.onclose?.(); }
    accept() { this.readyState = 1; this.onopen?.(); }
  }
  const location = { hash: '', pathname: '/', search: '' };
  const replaced = [];
  const feed = connectSocket(store, {
    url: 'ws://127.0.0.1:47830/ws', WebSocket: FakeSocket, storage: { getItem: () => null, setItem() {}, removeItem() {} }, validate, build: Promise.resolve(null),
    setTimeout: () => 1, clearTimeout: () => {}, location, history: { replaceState: (state, title, url) => { replaced.push(url); location.hash = ''; } },
    reload: () => {}, log: () => {}, onHash: (fn) => { hashed = fn; },
  });
  store.connect(feed);
  await new Promise((resolve) => setImmediate(resolve));
  const before = sockets.length;
  location.hash = '#pair=N3wC0de9xYz';
  hashed();
  assert.deepEqual(replaced, ['/'], 'taken off the address bar');
  assert.equal(sockets.length, before + 1, 'a connection opened with it');
  sockets.at(-1).accept();
  assert.deepEqual(sockets.at(-1).sent[0].args.pair, 'N3wC0de9xYz');
  // Any other fragment (a route) changes nothing here.
  location.hash = '#/settings';
  hashed();
  assert.equal(sockets.length, before + 1);
});

// Round seven's finding 4: a page that read shows and comes back without the right to (its subscription refused) forgets
// the ones it held: none is left in the store for the tray to draw, and none is resumed from.
test('a page that comes back without the right to read shows forgets the ones it held', async () => {
  const r = rig();
  await r.feed.start();
  // A reading token's hello lists show.list (the node's `Principal.page(.read).kinds`; the vector's list is a sample).
  serve(r, { hello: { kinds: [...vector('hello.web').kinds, 'show.list', 'show.dismiss'] } });
  assert.equal(r.store.state.shows.size, 1, 'the snapshot’s show held');
  assert.equal(r.store.can('show.list'), true);
  r.socket().close();
  r.tick();
  r.socket().accept();
  const kinds = vector('hello.web').kinds.filter((kind) => kind !== 'show.list' && kind !== 'show.dismiss');
  r.socket().say({ ...vector('hello.web'), kinds });
  for (const request of r.sent('subscribe').slice(-FOLLOWED)) {
    const { sub, collection } = request.args;
    if (collection === 'shows') {
      assert.ok(request.args.since, 'it asked to resume');
      r.socket().say({ v: 1, re: request.id, ok: false, error: { code: 'voice', message: 'this connection may not read shows: a page whose token reads does' } });
      continue;
    }
    r.socket().say({ v: 1, re: request.id, ok: true, result: { sub, mode: 'resume' } });
  }
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(r.store.state.shows.size, 0, 'no show left held');
  assert.equal(r.store.follows('shows'), false);
  assert.equal(r.store.can('show.list'), false);
  assert.equal(r.store.state.connection, 'live');
});

// Round eight's item 4: a populated, fully subscribed page that receives a terminal bye (its access refused or revoked)
// forgets every show it held, the right to list them, its follow of them and where it would resume; and its tray, drawn
// as the page draws it, is empty and hidden.
for (const code of ['auth', 'revoked']) {
  test(`a terminal bye of ${code} empties the shows and their tray`, async () => {
    const dom = installDom();
    try {
      const r = rig();
      await r.feed.start();
      serve(r, { hello: { kinds: [...vector('hello.web').kinds, 'show.list', 'show.dismiss'] } });
      assert.equal(r.store.state.connection, 'live');
      assert.equal(r.store.state.shows.size, 1, 'the snapshot’s show held');
      const tray = showTray({ store: r.store });
      for (const topic of ['shows', 'connection']) r.store.subscribe(topic, tray.update);
      tray.update();
      assert.equal(tray.el.hidden, false, 'the tray drawn while the page reads');
      const words = vector('snapshot.shows').entries[0].value.words.title;
      assert.ok(tray.el.textContent.includes(words));
      r.socket().say(vector('bye.' + code));
      r.socket().close();
      assert.equal(r.timers.length, 0, 'no retry');
      assert.equal(r.store.state.shows.size, 0, 'no show left held');
      assert.equal(r.store.can('show.list'), false);
      assert.equal(r.store.follows('shows'), false);
      assert.equal(tray.el.hidden, true, 'the tray hidden');
      assert.equal(tray.el.children.length, 0, 'nothing of it drawn');
      assert.ok(!tray.el.textContent.includes(words));
    } finally { dom.restore(); }
  });
}

test('a tray draws nothing while the page is signed out', () => {
  const dom = installDom();
  try {
    const state = { shows: new Map([['local:show:1', { id: 'local:show:1', session: 's', role: 'user', place: 'p', words: { title: 'SEEN', blocks: [] } }]]), kinds: ['show.list'], follows: ['shows'], connection: 'live' };
    const store = { state, can: (kind) => state.kinds.includes(kind), follows: (name) => state.follows.includes(name), request: async () => ({ ok: true }) };
    const tray = showTray({ store });
    assert.equal(tray.el.hidden, false);
    for (const connection of ['unpaired', 'revoked']) {
      state.connection = connection;
      tray.update();
      assert.equal(tray.el.hidden, true, connection);
      assert.equal(tray.el.children.length, 0, connection);
    }
  } finally { dom.restore(); }
});

// Round nine's item B: the first part of a shows snapshot in parts, the connection lost before its last part, then the
// reconnect refused for good (bye.auth before hello): nothing of the shows is left in memory, not even the parts held for
// the snapshot that never finished; and a dismissal still waiting is answered, not left hanging.
test('a terminal bye forgets a shows snapshot whose last part never came', async () => {
  const r = rig();
  await r.feed.start();
  serve(r, { hello: { kinds: [...vector('hello.web').kinds, 'show.list', 'show.dismiss'] } });
  assert.equal(r.store.state.shows.size, 1);
  const show = vector('snapshot.shows').entries[0];
  const dismissed = r.feed.request({ v: 1, id: '9', kind: 'show.dismiss', args: { show: show.id }, action: '2b8f1c3d-5e6a-4b7c-9d0e-1f2a3b4c5d61' });
  // A fresh snapshot in parts begins: its first part only.
  const first = { ...vector('snapshot.shows'), sub: 's6', epoch: EPOCH, seq: 7, part: 0, final: false,
    entries: [{ ...show, id: 'local:show:6a7b8c9d-0e1f-4a2b-8c3d-4e5f6a7b8c9d', value: { ...show.value, id: 'local:show:6a7b8c9d-0e1f-4a2b-8c3d-4e5f6a7b8c9d' } }] };
  r.socket().say(first);
  assert.equal(r.feed.partsHeld('shows'), 1, 'the first part held');
  r.socket().close();
  r.tick();
  r.socket().accept();
  r.socket().say(vector('bye.auth'));
  r.socket().close();
  assert.equal(r.timers.length, 0, 'no retry');
  assert.equal(r.feed.partsHeld('shows'), 0, 'no part of the unfinished snapshot left');
  assert.equal(r.store.state.shows.size, 0);
  const answer = await dismissed;
  assert.equal(answer.ok, false, 'the waiting dismissal answered');
});

test('terminal bye resolves pending non-show actions and rejects subsequent actions instead of hanging', async () => {
  for (const code of ['auth', 'revoked', 'forgotten', 'version']) {
    const r = rig();
    await r.feed.start();
    serve(r, { hello: { kinds: [...vector('hello.web').kinds, 'send'] } });
    const pending = r.feed.request({ v: 1, id: '42', kind: 'send', args: { session: 's1', text: 'hi' }, action: '2b8f1c3d-5e6a-4b7c-9d0e-1f2a3b4c5d62' });
    r.socket().say({ v: 1, kind: 'bye', code, reason: `ended:${code}` });
    const reply = await pending;
    assert.equal(reply.ok, false, `bye.${code} resolves pending action`);
    assert.equal(reply.error.code, code);
    const after = await r.feed.request({ v: 1, id: '43', kind: 'send', args: { session: 's1', text: 'after' }, action: '2b8f1c3d-5e6a-4b7c-9d0e-1f2a3b4c5d63' });
    assert.equal(after.ok, false, `post-bye.${code} action resolves immediately`);
    assert.equal(after.error.code, 'not-yet');
    if (code === 'version') assert.equal(r.page.reloads, 1);
  }
});

test('feed.stop() resolves in-flight action promises cleanly under async ws.onclose without hanging', async () => {
  const store = createStore();
  const sockets = [];
  const timers = [];
  class AsyncCloseSocket {
    constructor(url) { this.url = url; this.sent = []; this.readyState = 0; sockets.push(this); }
    send(text) { this.sent.push(JSON.parse(text)); }
    // Real browser WebSocket: close() does NOT fire onclose synchronously.
    close() { this.readyState = 3; }
    accept() { this.readyState = 1; this.onopen?.(); }
    say(message) { this.onmessage?.({ data: JSON.stringify(message) }); }
  }
  const feed = connectSocket(store, {
    url: 'ws://127.0.0.1:47830/ws', WebSocket: AsyncCloseSocket,
    storage: { getItem: () => 'token', setItem() {}, removeItem() {} }, validate,
    build: Promise.resolve(null),
    setTimeout: (fn, ms) => { timers.push({ fn, ms }); return timers.length; },
    clearTimeout: () => {},
    location: { hash: '', pathname: '/', search: '' }, history: { replaceState() {} }, reload: () => {}, log: () => {},
  });
  store.connect(feed);
  const links = [];
  feed.onLink((how) => links.push(how));
  await feed.start();
  const ws = sockets[0];
  ws.accept();
  ws.say({ ...vector('hello.web'), kinds: [...vector('hello.web').kinds, 'send'] });
  const pending = feed.request({ v: 1, id: 'stop-a1', kind: 'send', args: { session: 's1', text: 'hi' }, action: '2b8f1c3d-5e6a-4b7c-9d0e-1f2a3b4c5d64' });
  feed.stop();
  // Delayed browser onclose after stop() must be a no-op (detached).
  ws.onclose?.();
  const reply = await pending;
  assert.equal(reply.ok, false, 'pending action resolves instead of hanging');
  assert.equal(reply.error.code, 'not-yet');
  assert.deepEqual(links, ['up', 'down']);
  assert.equal(timers.length, 0, 'no reconnect or subscribe backoff timers scheduled');
});

test('terminal bye while subscribe requests are in-flight schedules 0 backoff timers and logs 0 refusal warnings', async () => {
  const store = createStore();
  const sockets = [];
  const timers = [];
  const logs = [];
  class FakeSocket {
    constructor(url) { this.url = url; this.sent = []; this.readyState = 0; sockets.push(this); }
    send(text) { this.sent.push(JSON.parse(text)); }
    close() { if (this.readyState === 3) return; this.readyState = 3; this.onclose?.(); }
    accept() { this.readyState = 1; this.onopen?.(); }
    say(message) { this.onmessage?.({ data: JSON.stringify(message) }); }
  }
  const feed = connectSocket(store, {
    url: 'ws://127.0.0.1:47830/ws', WebSocket: FakeSocket,
    storage: { getItem: () => 'token', setItem() {}, removeItem() {} }, validate,
    build: Promise.resolve(null),
    setTimeout: (fn, ms) => { timers.push({ fn, ms }); return timers.length; },
    clearTimeout: () => {},
    location: { hash: '', pathname: '/', search: '' }, history: { replaceState() {} }, reload: () => {},
    log: (...args) => logs.push(args.join(' ')),
  });
  store.connect(feed);
  await feed.start();
  const ws = sockets[0];
  ws.accept();
  // hello dispatches 7 subscribe requests into pending; none have replied yet.
  ws.say(vector('hello.web'));
  assert.equal(ws.sent.filter((m) => m.kind === 'subscribe').length, 7);
  // Terminal bye('revoked') arrives while all 7 subscribes are still pending.
  ws.say({ v: 1, kind: 'bye', code: 'revoked', reason: 'revoked' });
  await new Promise((resolve) => setImmediate(resolve));
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(timers.length, 0, 'zero orphan subscribe backoff timers scheduled');
  assert.deepEqual(logs, [], 'zero spurious refusal warnings logged');
  assert.ok(store.state.follows.includes('errandCards'), 'errandCards not falsely marked missing');
  assert.ok(!store.state.follows.includes('shows'), 'shows forgotten by forgetShows');
});

test('onHash replacing an active authenticated socket tears down cleanly: linked down->up, 7 subscribes, fails stale reads, reopens terminal', async () => {
  let hashed = null;
  const store = createStore();
  const sockets = [];
  const timers = [];
  const logs = [];
  class AsyncCloseSocket {
    constructor(url) { this.url = url; this.sent = []; this.readyState = 0; sockets.push(this); }
    send(text) { this.sent.push(JSON.parse(text)); }
    close() { this.readyState = 3; }
    accept() { this.readyState = 1; this.onopen?.(); }
    say(message) { this.onmessage?.({ data: typeof message === 'string' ? message : JSON.stringify(message) }); }
  }
  const location = { hash: '', pathname: '/', search: '' };
  const feed = connectSocket(store, {
    url: 'ws://127.0.0.1:47830/ws', WebSocket: AsyncCloseSocket,
    storage: { getItem: () => 'token-1', setItem() {}, removeItem() {} }, validate,
    build: Promise.resolve(null),
    setTimeout: (fn, ms) => { timers.push({ fn, ms }); return timers.length; },
    clearTimeout: () => {},
    location, history: { replaceState: () => { location.hash = ''; } }, reload: () => {},
    log: (...args) => logs.push(args.join(' ')),
    onHash: (fn) => { hashed = fn; },
  });
  store.connect(feed);
  const links = [];
  feed.onLink((how) => links.push(how));
  await feed.start();
  const ws1 = sockets[0];
  ws1.accept();
  const hello = { ...vector('hello.web'), kinds: [...vector('hello.web').kinds, 'mail', 'term.open', 'term.close'] };
  ws1.say(hello);
  assert.equal(ws1.sent.filter((m) => m.kind === 'subscribe').length, FOLLOWED);

  // Open a live terminal on ws1 (stream 7) and start an in-flight non-action read.
  const term = createTerminal({ feed, can: (kind) => store.can(kind), log: () => {} });
  term.attach({ reset() {}, write() {}, resize() {} });
  term.show('s1', { cols: 80, rows: 24 });
  const open1 = ws1.sent.find((m) => m.kind === 'term.open');
  assert.ok(open1);
  ws1.say({ v: 1, re: open1.id, ok: true, result: { stream: 7, readOnly: false } });
  await new Promise((resolve) => setImmediate(resolve));
  ws1.onmessage({ data: frame(FRAME.replayed, 7).buffer });
  assert.equal(term.state.phase, 'live');
  assert.equal(term.state.stream, 7);

  const staleRead = feed.request({ v: 1, id: 'read-1', kind: 'mail', args: {} });
  assert.ok(ws1.sent.some((m) => m.id === 'read-1'));

  // Replace active authenticated ws1 via #pair= hashchange while all 7 subscribes & read-1 are still in flight.
  location.hash = '#pair=NEWCODE123';
  hashed();
  assert.equal(ws1.readyState, 3, 'old socket closed');
  assert.equal(ws1.onclose, null, 'old socket handlers detached');
  assert.deepEqual(links, ['up', 'down'], 'linked(down) emitted on socket replacement');
  assert.equal(term.state.phase, 'reconnecting', 'terminal leaves live phase on replacement');
  assert.equal(term.state.stream, null);

  const readReply = await staleRead;
  assert.equal(readReply.ok, false, 'stale non-action read failed immediately');
  assert.equal(readReply.error.code, 'not-yet');

  const ws2 = sockets[1];
  assert.ok(ws2, 'replacement socket opened');
  ws2.accept();
  ws2.say(hello);
  await new Promise((resolve) => setImmediate(resolve));

  assert.deepEqual(links, ['up', 'down', 'up']);
  assert.equal(ws2.sent.filter((m) => m.kind === 'subscribe').length, FOLLOWED, 'exactly 7 subscribes on ws2 (not 14)');
  assert.equal(ws2.sent.some((m) => m.id === 'read-1'), false, 'stale non-action read must not leak onto ws2');
  assert.equal(ws2.sent.some((m) => m.kind === 'term.open'), true, 'terminal reopens on ws2');
  assert.equal(timers.length, 0, 'no orphan subscribe backoff timers');
  assert.deepEqual(logs, [], 'no spurious subscribe refusal warnings');
});


