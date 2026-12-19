// A lasting pairing on the page (`web_pairing lasting`, js/lasting.js and the socket): the key this browser makes is
// non-extractable and signs a proof the node's `LastingPairing.message` checks; a lasting confirmation makes it and
// asks the node to keep it, once; a reload, a browser restart and days later each prove it in place of a terminal step;
// the node's `lasting-ended` forgets it; a page with no key sends what it always sent. The browser's IndexedDB is a map
// here (the store takes a stand-in), WebCrypto is Node's own. Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createStore } from '../js/store.js';
import { connectSocket, PROOFS_UNTIL_SAID } from '../js/socket.js';
import { lastingStore, proofText } from '../js/lasting.js';
import { validate } from '../wire/validators.js';
import { setLanguage } from '../js/i18n.js';

const vectors = JSON.parse(readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', 'wire', 'vectors.json'), 'utf8'));
setLanguage('en');
const subtle = globalThis.crypto.subtle;
const HOST = 'localhost:47831';

// This browser profile's IndexedDB record, as a map: what survives a reload and a browser restart.
function profileDB() {
  const records = new Map();
  return { records, get: async () => records.get('key'), put: async (value) => { records.set('key', value); }, delete: async () => { records.delete('key'); } };
}

// Waits until `ready()` holds: asked again at each turn of the event loop, with no count of turns (WebCrypto signs on
// Node's thread pool, which a loaded machine makes slow); a hang is caught by the test's own time limit (`HANG`).
async function until(ready) {
  while (!ready()) await new Promise((resolve) => setImmediate(resolve));
}
// Each test's time limit: a guard against a hang, not a time anything must happen in.
const HANG = { timeout: 300_000 };

const fromBase64url = (text) => Uint8Array.from(Buffer.from(text.replace(/-/g, '+').replace(/_/g, '/'), 'base64'));

// A page of one browser profile (`db`), its tab's storage (`kept`: a reload keeps it, a restart starts empty), at `now`.
async function page({ db, kept = new Map(), now = () => Date.UTC(2026, 11, 5, 9, 0, 0), lasting = lastingStore({ db }), hash = '' }) {
  const store = createStore();
  const sockets = [];
  const timers = [];
  // Who waits for the next socket (`made`): told by the socket's constructor, the event itself.
  let waiting = [];
  const made = (count) => (sockets.length > count ? Promise.resolve() : new Promise((resolve) => waiting.push({ count, resolve })));
  class FakeSocket {
    constructor() {
      this.sent = []; this.readyState = 0; sockets.push(this);
      const ready = waiting.filter((waiter) => sockets.length > waiter.count);
      waiting = waiting.filter((waiter) => sockets.length <= waiter.count);
      for (const waiter of ready) waiter.resolve();
    }
    send(text) { this.sent.push(JSON.parse(text)); }
    close() { this.readyState = 3; this.onclose?.(); }
  }
  const feed = connectSocket(store, {
    url: `ws://${HOST}/ws`, WebSocket: FakeSocket,
    storage: { getItem: (key) => kept.get(key) ?? null, setItem: (key, value) => kept.set(key, value), removeItem: (key) => kept.delete(key) },
    validate, setTimeout: (run) => { timers.push(run); return timers.length; }, clearTimeout: () => {},
    location: { hash, pathname: '/', search: '', host: HOST }, history: { replaceState() {} }, reload: () => {}, log: () => {},
    lasting, now,
  });
  store.connect(feed);
  await feed.start();
  // Its first socket (its proof signed first, when it holds a key), or no credential at all.
  await until(() => sockets.length > 0 || store.state.connection === 'unpaired');
  const opened = () => {
    const socket = sockets[sockets.length - 1];
    socket.readyState = 1;
    socket.onopen();
    return socket;
  };
  const hello = (socket, auth) => {
    const message = structuredClone(vectors['hello.web']);
    message.auth = { ...(message.auth || {}), ...auth };
    message.kinds = ['status', 'board', 'draft', 'web.lasting'];
    socket.onmessage({ data: JSON.stringify(message) });
  };
  const again = async () => {
    const count = sockets.length;
    timers.pop()?.();
    await made(count);
    return opened();
  };
  return { store, sockets, kept, opened, hello, again, feed };
}

test('the key is made non-extractable, kept as the private key object alone, and signs what the node checks', HANG, async () => {
  const db = profileDB();
  const keys = lastingStore({ db });
  assert.equal(await keys.load(), null, 'nothing kept yet');
  const made = await keys.make();
  assert.match(made.id, /^[0-9a-f]{64}$/);
  assert.equal(made.privateKey.extractable, false);
  await assert.rejects(subtle.exportKey('pkcs8', made.privateKey), 'no script can read the private key out');
  await keys.keep(made);
  assert.deepEqual(Object.keys(db.records.get('key')).sort(), ['id', 'privateKey'], 'no text of the key in storage');
  const loaded = await keys.load();
  assert.equal(loaded.id, made.id);

  const raw = fromBase64url(made.publicKey);
  assert.equal(raw.length, 65);
  assert.equal(raw[0], 4, 'X9.63, as the node reads it');
  const id = Buffer.from(await subtle.digest('SHA-256', raw)).toString('hex');
  assert.equal(id, made.id, 'the id is SHA-256 of the public key, as the node computes it');

  const proof = await keys.proof(loaded, HOST, 1_765_000_000_000);
  assert.equal(proof.id, made.id);
  assert.equal(proof.at, 1_765_000_000_000);
  assert.match(proof.nonce, /^[A-Za-z0-9_-]{16,64}$/);
  const publicKey = await subtle.importKey('raw', raw, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['verify']);
  const signed = (origin) => subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, publicKey, fromBase64url(proof.sig),
    new TextEncoder().encode(proofText(origin, proof.id, proof.at, proof.nonce)));
  assert.equal(fromBase64url(proof.sig).length, 64, 'r‖s, as the node reads it');
  assert.equal(await signed(HOST), true);
  assert.equal(await signed('127.0.0.1:47831'), false, 'for its own origin alone');
  assert.equal(proofText('a', 'b', 1, 'c'), 'vibeswitcher-lasting-v1\na\nb\n1\nc');

  await keys.forget();
  assert.equal(await keys.load(), null);
  assert.equal(lastingStore({ db: null, crypto: {} }), null, 'no WebCrypto: no lasting pairing, the page pairs as ever');
});

test('a page with no key sends the auth it always sent: no lasting field, nothing kept', HANG, async () => {
  const db = profileDB();
  const plain = await page({ db, kept: new Map([['vibeswitcher.token', 'tok']]) });
  const socket = plain.opened();
  assert.deepEqual(socket.sent[0].args, { token: 'tok', client: 'webapp' });
  // Confirmed in the terminal with the session's words: no key is made, nothing asked of the node.
  plain.hello(socket, { rights: ['read', 'draft'], token: 'tok' });
  socket.onmessage({ data: JSON.stringify({ v: 1, kind: 'paired', act: 'secret', phrase: 'amber cedar fox', rights: ['read', 'draft', 'watch', 'act'], kinds: ['status'] }) });
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(socket.sent.some((message) => message.kind === 'web.lasting'), false);
  assert.equal(db.records.size, 0);

  // No IndexedDB or WebCrypto at all (`lasting: null`): the same.
  const none = await page({ db, kept: new Map([['vibeswitcher.token', 'tok']]), lasting: null });
  assert.deepEqual(none.opened().sent[0].args, { token: 'tok', client: 'webapp' });
});

test('confirmed with lasting words, the page keeps a key; a reload, a browser restart and 7 days later it is paired again with no terminal step', HANG, async () => {
  const db = profileDB();
  const tab = new Map([['vibeswitcher.token', 'tok']]);
  const first = await page({ db, kept: tab });
  const socket = first.opened();
  first.hello(socket, { rights: ['read', 'draft'], token: 'tok', phrase: 'amber cedar fox' });
  socket.onmessage({ data: JSON.stringify({ v: 1, kind: 'paired', act: 'secret', phrase: 'amber cedar fox', rights: ['read', 'draft', 'watch', 'act'], kinds: ['status', 'web.lasting'], lasting: true }) });
  await until(() => socket.sent.some((message) => message.kind === 'web.lasting'));
  const asked = socket.sent.find((message) => message.kind === 'web.lasting');
  assert.deepEqual(Object.keys(asked.args), ['publicKey'], 'the public half only');
  assert.equal(db.records.size, 0, 'kept here only once the node kept it');
  const id = Buffer.from(await subtle.digest('SHA-256', fromBase64url(asked.args.publicKey))).toString('hex');
  socket.onmessage({ data: JSON.stringify({ v: 1, re: asked.id, ok: true, result: { id } }) });
  await until(() => db.records.size === 1);
  assert.equal(db.records.get('key').id, id);
  assert.equal(first.store.state.lasting, true);
  assert.equal(socket.readyState, 1, 'the paired connection goes on');

  // Its proof, checked as the node checks it.
  const publicKey = await subtle.importKey('raw', fromBase64url(asked.args.publicKey), { name: 'ECDSA', namedCurve: 'P-256' }, false, ['verify']);
  const proved = async (auth, at) => {
    assert.equal(auth.lasting.id, id);
    assert.equal(auth.lasting.at, at);
    assert.equal(auth.act, undefined, 'no secret: it was in the last tab’s memory');
    return subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, publicKey, fromBase64url(auth.lasting.sig),
      new TextEncoder().encode(proofText(HOST, auth.lasting.id, auth.lasting.at, auth.lasting.nonce)));
  };

  // A reload: the tab's token and the proof.
  const reloadAt = Date.UTC(2026, 11, 5, 9, 5, 0);
  const reloaded = await page({ db, kept: tab, now: () => reloadAt });
  const reloadSocket = reloaded.opened();
  const reloadAuth = reloadSocket.sent[0].args;
  assert.equal(reloadAuth.token, 'tok');
  assert.equal(await proved(reloadAuth, reloadAt), true);
  assert.equal(validate('request', reloadSocket.sent[0]), null, 'the wire’s auth');
  reloaded.hello(reloadSocket, { rights: ['read', 'draft', 'watch', 'act'], token: 'tok', act: 'secret2', phrase: 'amber cedar fox', lasting: true });
  assert.equal(reloaded.store.acts(), true, 'it acts, as a confirmed page');
  assert.equal(reloaded.store.state.actsLost, null, 'with nothing to say about a reload');
  assert.equal(reloaded.store.state.phrase, null, 'and no words to type in a terminal');

  // The browser restarted: no tab storage, the profile's key alone; past 12 hours, then 7 days.
  for (const later of [12 * 3600_000 + 60_000, 7 * 24 * 3600_000]) {
    const at = Date.UTC(2026, 11, 5, 9, 0, 0) + later;
    const restarted = await page({ db, kept: new Map(), now: () => at });
    const restartSocket = restarted.opened();
    const auth = restartSocket.sent[0].args;
    assert.equal(auth.token, undefined, 'no token: a new browser session');
    assert.equal(await proved(auth, at), true);
    restarted.hello(restartSocket, { rights: ['read', 'draft', 'watch', 'act'], token: 'tok2', act: 'secret3', phrase: 'amber cedar fox', lasting: true });
    assert.equal(restarted.store.acts(), true);
    assert.equal(restarted.store.state.connection === 'unpaired', false);
  }

  // Each proof is a new nonce.
  const one = await page({ db, kept: new Map() });
  const two = await page({ db, kept: new Map() });
  assert.notEqual(one.opened().sent[0].args.lasting.nonce, two.opened().sent[0].args.lasting.nonce);
});

test('the node’s lasting-ended forgets the key and says so; a refusal without it keeps the key and tries again until it is admitted', HANG, async () => {
  const db = profileDB();
  const keys = lastingStore({ db });
  const made = await keys.make();
  await keys.keep(made);

  // Ended (revoked, web_pairing off, web_acts off): forgotten, said, and the page goes on with its token alone.
  const ended = await page({ db, kept: new Map([['vibeswitcher.token', 'tok']]) });
  const socket = ended.opened();
  assert.ok(socket.sent[0].args.lasting);
  const bye = { v: 1, kind: 'bye', code: 'lasting-ended', reason: 'this browser’s lasting pairing ended' };
  assert.equal(validate('frame', bye), null, 'the wire’s bye');
  socket.onmessage({ data: JSON.stringify(bye) });
  await until(() => db.records.size === 0);
  assert.equal(ended.store.state.actsLost, 'lastingEnded');
  assert.equal(ended.store.state.lasting, false);
  socket.close();
  const next = await ended.again();
  assert.deepEqual(next.sent[0].args, { token: 'tok', client: 'webapp' }, 'no proof any more');

  // Refused as `auth` (the node starting or updating, its vault not answered): the key stays, and the page tries again
  // for as long as it takes, never saying it isn't paired (no terminal step for a lasting browser).
  await keys.keep(made);
  const starting = await page({ db, kept: new Map() });
  let current = starting.opened();
  for (let refusal = 1; refusal <= PROOFS_UNTIL_SAID; refusal += 1) {
    assert.equal(starting.store.state.lastingSlow, false, `not said yet after ${refusal - 1}`);
    current.onmessage({ data: JSON.stringify({ v: 1, kind: 'bye', code: 'auth', reason: 'not admitted' }) });
    assert.notEqual(starting.store.state.connection, 'unpaired', `refused ${refusal} times, still not sent to a terminal`);
    current.close();
    current = await starting.again();
    assert.ok(current.sent[0].args.lasting, `tried again (${refusal})`);
  }
  // Refused for a while: the tab says so, with what to do if it never pairs (the review's N2), and keeps trying.
  assert.equal(starting.store.state.lastingSlow, true, `said after ${PROOFS_UNTIL_SAID} refusals`);
  // The vault answered at last: paired again, and nothing more said.
  starting.hello(current, { rights: ['read', 'draft', 'watch', 'act'], token: 'tok', act: 'secret', phrase: 'amber cedar fox', lasting: true });
  assert.equal(starting.store.acts(), true);
  assert.equal(starting.store.state.lastingSlow, false);
  assert.equal(db.records.size, 1, 'the key kept');
});

test('an open tab with a lasting key proves it at every connection, never with the secret of an earlier one', HANG, async () => {
  const db = profileDB();
  const keys = lastingStore({ db });
  await keys.keep(await keys.make());
  const tab = await page({ db, kept: new Map() });
  const first = tab.opened();
  assert.ok(first.sent[0].args.lasting, 'the load proves the key');
  tab.hello(first, { rights: ['read', 'draft', 'watch', 'act'], token: 'tok', act: 'secret', phrase: 'amber cedar fox', lasting: true });
  assert.equal(tab.store.acts(), true);

  // A reconnect without a reload (the node restarted or updated, the network blinked): the proof again, with the tab's
  // token, and no secret: typing on a lasting pairing alone is the proven pairing's, which a restarted node doesn't know.
  first.close();
  const second = await tab.again();
  assert.ok(second.sent[0].args.lasting, 'the proof');
  assert.equal(second.sent[0].args.token, 'tok');
  assert.equal(second.sent[0].args.act, undefined, 'not the secret in memory');
  tab.hello(second, { rights: ['read', 'draft', 'watch', 'act'], token: 'tok', act: 'secret2', phrase: 'amber cedar fox', lasting: true });
  assert.equal(tab.store.acts(), true);
  assert.equal(tab.store.state.actsLost, null);

  // A sibling tab's secret isn't taken in place of the proof.
  second.close();
  const third = await tab.again();
  assert.ok(third.sent[0].args.lasting);
  assert.equal(third.sent[0].args.act, undefined);

  // Refused (`auth`: a node starting) or revoked on a proof: the proof next, not "unpaired"; a revoke drops the token.
  let current = third;
  for (const code of ['auth', 'revoked']) {
    current.onmessage({ data: JSON.stringify({ v: 1, kind: 'bye', code, reason: 'no' }) });
    assert.notEqual(tab.store.state.connection, 'unpaired');
    assert.notEqual(tab.store.state.connection, 'revoked');
    current.close();
    current = await tab.again();
    assert.ok(current.sent[0].args.lasting, `${code}: the proof next`);
    assert.equal(current.sent[0].args.act, undefined);
  }
  assert.equal(current.sent[0].args.token, undefined, 'the revoked token dropped');
  tab.hello(current, { rights: ['read', 'draft', 'watch', 'act'], token: 'tok3', act: 'secret3', phrase: 'amber cedar fox', lasting: true });
  assert.equal(tab.store.acts(), true);

  // A page waiting for a new code's words keeps showing them: no proof instead.
  const coded = await page({ db, kept: new Map([['vibeswitcher.token', 'tok']]) });
  const socket = coded.opened();
  coded.hello(socket, { rights: ['read', 'draft'], token: 'tok', phrase: 'amber cedar fox' });
  assert.notEqual(socket.readyState, 3);
});

test('a pairing confirmed in a terminal reconnects with its secret, as ever, even where a key the node no longer keeps is left', HANG, async () => {
  // A key kept once, then dropped by the node while no tab was open (web_pairing off, a revoke): still in the profile.
  const db = profileDB();
  const keys = lastingStore({ db });
  await keys.keep(await keys.make());
  const tab = await page({ db, kept: new Map(), hash: '#pair=CODE' });
  const first = tab.opened();
  assert.deepEqual(first.sent[0].args, { pair: 'CODE', client: 'webapp' }, 'a pairing address: no proof');
  tab.hello(first, { rights: ['read', 'draft'], token: 'tok', phrase: 'amber cedar fox' });
  first.onmessage({ data: JSON.stringify({ v: 1, kind: 'paired', act: 'secret', phrase: 'amber cedar fox', rights: ['read', 'draft', 'watch', 'act'], kinds: ['status'] }) });
  // Its reconnect: the token and the secret the terminal's confirmation gave, not the stale key's proof (which the node
  // would answer with lasting-ended, the confirmed pairing lost with it).
  first.close();
  const second = await tab.again();
  assert.deepEqual(second.sent[0].args, { token: 'tok', act: 'secret', client: 'webapp' });
  assert.equal(db.records.size, 1, 'the key untouched');
});

test('a lasting confirmation whose key the node kept proves it at its next connection', HANG, async () => {
  const db = profileDB();
  const tab = await page({ db, kept: new Map(), hash: '#pair=CODE' });
  const first = tab.opened();
  tab.hello(first, { rights: ['read', 'draft'], token: 'tok', phrase: 'amber cedar fox' });
  first.onmessage({ data: JSON.stringify({ v: 1, kind: 'paired', act: 'secret', phrase: 'amber cedar fox', rights: ['read', 'draft', 'watch', 'act'], kinds: ['status', 'web.lasting'], lasting: true }) });
  await until(() => first.sent.some((message) => message.kind === 'web.lasting'));
  const asked = first.sent.find((message) => message.kind === 'web.lasting');
  const id = Buffer.from(await subtle.digest('SHA-256', fromBase64url(asked.args.publicKey))).toString('hex');
  first.onmessage({ data: JSON.stringify({ v: 1, re: asked.id, ok: true, result: { id } }) });
  await until(() => db.records.size === 1 && tab.store.state.lasting === true);
  // The node restarted (its marks of the lasting browser's pairing gone with it): the reconnect proves the key.
  first.close();
  const second = await tab.again();
  assert.ok(second.sent[0].args.lasting, 'the proof');
  assert.equal(second.sent[0].args.act, undefined);
  assert.equal(second.sent[0].args.token, 'tok');
});

test('a level raised under a proven tab (its secret sent again) leaves it proving at its next connection', HANG, async () => {
  const db = profileDB();
  const keys = lastingStore({ db });
  await keys.keep(await keys.make());
  const tab = await page({ db, kept: new Map() });
  const first = tab.opened();
  assert.ok(first.sent[0].args.lasting);
  tab.hello(first, { rights: ['read', 'draft', 'watch'], token: 'tok', act: 'secret', phrase: 'amber cedar fox', lasting: true });
  // web_acts raised: the node sends `paired` again on the open connection, with the same secret.
  first.onmessage({ data: JSON.stringify({ v: 1, kind: 'paired', act: 'secret', rights: ['read', 'draft', 'watch', 'act'], kinds: ['status'] }) });
  first.close();
  const second = await tab.again();
  assert.ok(second.sent[0].args.lasting, 'still the proof (a restarted node marks its pairing again)');
  assert.equal(second.sent[0].args.act, undefined);
});

// The Mac window (Vibe Node.app) supplies its own store, its key the app's: the page takes it whole and never makes
// or keeps a key of its own (docs/superpowers/specs/2026-12-08-v2-mac-window.md).
test('the window’s own store stands in for the browser’s', async () => {
  const native = { load: async () => null, proof: async () => null };
  assert.equal(lastingStore({ native, db: profileDB() }), native);
  const before = globalThis.__vibeWindowLasting;
  globalThis.__vibeWindowLasting = native;
  try { assert.equal(lastingStore(), native, 'read from the window’s injected global by default'); }
  finally { if (before === undefined) delete globalThis.__vibeWindowLasting; else globalThis.__vibeWindowLasting = before; }
  assert.notEqual(lastingStore({ db: profileDB() }), native, 'a browser with no global makes its own');
});
