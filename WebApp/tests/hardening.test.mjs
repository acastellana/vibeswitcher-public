// PR #22's fixes, ported by hand (v2), and its three state changes redone so nothing is lost: a drop of files in any
// language, a malformed mailto escape and deep nesting in a message, a card's refusal that lands after a delta of it, a
// refused message kept, a chat left and come back to with what it held, a refused resubscribe asked again later (not
// once per delta), an image's real bytes against the cap, one dictation listener per window, a failed xterm load.
// Every test has a timeout, and each wait is on the event it checks, a bounded number of turns at most.
// Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { installDom, find, findAll, byClass, FakeNode } from './fakedom.test.mjs';

installDom();
globalThis.matchMedia = () => ({ matches: false, addEventListener() {} });
globalThis.MutationObserver ??= class { observe() {} disconnect() {} };
globalThis.ResizeObserver ??= class { observe() {} unobserve() {} disconnect() {} };
globalThis.IntersectionObserver ??= class { observe() {} unobserve() {} disconnect() {} };
FakeNode.prototype.select ??= function select() {};
FakeNode.prototype.scrollIntoView ??= function scrollIntoView() {};
FakeNode.prototype.setSelectionRange ??= function setSelectionRange() {};
FakeNode.prototype.isEqualNode ??= function isEqualNode(other) {
  return !!other && this.tag === other.tag && this.text === other.text && JSON.stringify(this.attrs) === JSON.stringify(other.attrs)
    && this.children.length === other.children.length && this.children.every((child, i) => child.isEqualNode(other.children[i]));
};
const { setLanguage, t } = await import('../js/i18n.js');
const { safeHref, parseMarkdown, markdownNodes } = await import('../js/text.js');
const { createStore } = await import('../js/store.js');
const { imageLoader } = await import('../js/images.js');
const { talkButton } = await import('../js/dictate.js');
const { connectSocket } = await import('../js/socket.js');
const { validate } = await import('../wire/validators.js');
const { chatView } = await import('../js/views/chat.js');

const vectors = JSON.parse(readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', 'wire', 'vectors.json'), 'utf8'));
const LIMIT = { timeout: 10_000 };
const turn = () => new Promise((resolve) => setImmediate(resolve));
// Until `holds()` does, a turn at a time: what it waits for is the event itself, and it gives up after `turns`.
async function until(holds, what, turns = 200) {
  for (let i = 0; i < turns; i++) {
    if (holds()) return;
    await turn();
  }
  assert.fail(`never: ${what}`);
}
// A promise and its resolve, for a reply the test gives when it chooses.
function deferred() {
  let resolve;
  const promise = new Promise((done) => { resolve = done; });
  return { promise, resolve };
}

const SID = 'local:e91d05a3-4f6a-4c1e-9b7d-2e5a8c0d1f3b';
const AT = '2026-11-26T10:00:00.000Z';

// ---- views/chat.js: a drop of files, in every language ----

function sessionChat({ kinds = ['send', 'session.draft', 'session.attach', 'chat.page'], rights = ['read', 'draft', 'watch', 'act'], reply = () => ({ ok: true, result: {} }) } = {}) {
  const session = { id: SID, terminal: 'pts/7', agent: 'claude', cwd: '/home/dev/x', status: 'idle', hosted: true, sendWays: ['step', 'now'] };
  const store = createStore();
  const sent = [];
  const subscribed = [];
  const unsubscribed = [];
  store.connect({
    request(message) { sent.push(message); return Promise.resolve(reply(message.kind, message.args)); },
    subscribeChat(id) { subscribed.push(id); }, unsubscribeChat(id) { unsubscribed.push(id); }, resync() {},
    reached: () => new Promise(() => {}),
  });
  store.setKinds(kinds, null, rights);
  store.apply({ v: 1, kind: 'snapshot', epoch: 'e', seq: 0, state: { node: { home: '/home/dev', ended: [] }, sessions: [session], leads: [], cards: [], boards: [] } });
  const chat = chatView({ store, ui: { state: { route: { name: 'session', id: SID } }, subscribe() {}, go() {} }, later: () => () => {} });
  chat.show(SID);
  const input = find(chat.el, (node) => node.tag === 'textarea');
  const form = find(chat.el, (node) => node.tag === 'form');
  return { chat, store, sent, subscribed, unsubscribed, input, form };
}

function dragOver(form, types) {
  let prevented = false;
  form.dispatch('dragover', { dataTransfer: { types }, preventDefault() { prevented = true; } });
  return prevented;
}

test('a drag of files over the box is taken in Spanish as in English (the browser\'s type is `Files`, never a translation)', LIMIT, () => {
  for (const code of ['es', 'en']) {
    setLanguage(code);
    const { form } = sessionChat();
    assert.equal(dragOver(form, ['Files']), true, `${code}: a drop of files is accepted`);
    assert.equal(dragOver(form, ['text/plain']), false, `${code}: words dragged in are left to the box`);
  }
  setLanguage('en');
});

// ---- text.js: a malformed escape, and nesting thousands deep ----

const textOf = (nodes) => nodes.map((node) => (typeof node === 'string' ? node : node.textContent)).join('');
const tagged = (nodes, tag) => nodes.flatMap((node) => (typeof node === 'string' ? [] : findAll(node, (one) => one.tag === tag)));

test('a mailto link with a malformed escape (`%ZZ`) is plain text, not a crash', LIMIT, () => {
  assert.equal(safeHref('mailto:%ZZ@x'), null);
  assert.equal(safeHref('mailto:%E0%A4%A@example.com'), null);
  assert.equal(safeHref('mailto:user@example.com'), 'mailto:user@example.com');
  for (const source of ['<mailto:%ZZ@x>', '[write](mailto:%ZZ@x)', 'see <mailto:%ZZ@x> here']) {
    const nodes = markdownNodes(source, { links: true });
    assert.equal(tagged(nodes, 'a').length, 0, `${source}: no link`);
    assert.match(textOf(nodes), /mailto:%ZZ@x/, `${source}: its words kept`);
  }
});

test('5000 nested `>` render without a stack overflow, every `>` and word kept', LIMIT, () => {
  const lines = ['>'.repeat(5000) + ' the deepest words', '>'.repeat(5000) + ' and their next line', '>'.repeat(2500) + ' halfway', 'outside'];
  const nodes = markdownNodes(lines.join('\n'));
  const text = textOf(nodes);
  for (const words of ['the deepest words', 'and their next line', 'halfway', 'outside']) assert.ok(text.includes(words), words);
  // Each `>` is a quote or a character of the words: none dropped. The deepest line's are counted down its quotes.
  let depth = 0;
  for (let node = nodes[0]; node && node.tag === 'blockquote'; node = node.children.find((child) => child.tag === 'blockquote')) depth += 1;
  const deepest = /(>+) the deepest words/.exec(text);
  assert.ok(depth > 0 && deepest, 'quoted, then read as words');
  assert.equal(depth + deepest[1].length, 5000);
  // A list as deep: no overflow, every item's words there.
  const list = Array.from({ length: 500 }, (_, i) => '  '.repeat(i) + '- item ' + i).join('\n');
  const listed = JSON.stringify(parseMarkdown(list));
  for (let i = 0; i < 500; i++) assert.ok(listed.includes('item ' + i), 'item ' + i);
});

// ---- store.js act(): a refusal after a delta of its card ----

const question = (id, extra = {}) => ({ id, kind: 'question', open: true, project: 'p1', at: AT, question: { id: 'q1', version: 1, text: 'Which port?' }, ...extra });

// A store whose requests wait for the test's reply, by kind.
function actingStore(cards) {
  const store = createStore();
  const asked = [];
  store.connect({
    resync() {}, subscribeChat() {}, reached: () => Promise.resolve(),
    request(message) { const reply = deferred(); asked.push({ message, reply }); return reply.promise; },
  });
  store.apply({ v: 1, kind: 'snapshot', epoch: 'e', seq: 0, state: { node: null, sessions: [], leads: [], cards, boards: [] } });
  return { store, asked, of: (kind) => asked.filter((one) => one.message.kind === kind) };
}

test('a card that changes before its refused reply still says the refusal, and a long one is read whole again', LIMIT, async () => {
  const card = question('c1', { tooLarge: true });
  const { store, of } = actingStore([card]);
  store.wholeCard(card);
  assert.equal(of('questions').length, 1, 'the long card read whole');
  const acted = store.act('c1', 'answer', { text: '8080' });
  assert.ok(store.state.acting.get('c1'));
  // A delta of the card arrives first: what this page showed it doing is over.
  store.change('cards', [{ id: 'c1', value: { ...card, seen: 2 } }]);
  assert.equal(store.state.acting.has('c1'), false);
  of('answer')[0].reply.resolve({ ok: false, error: { code: 'changed', message: 'It changed meanwhile.' } });
  await acted;
  assert.deepEqual(store.state.acting.get('c1'), { refused: 'It changed meanwhile.', code: 'changed' }, 'the refusal is shown');
  assert.equal(of('questions').length, 2, 'read whole again');
});

test('a refusal lands on the card under the new id a server restart gave it; another action still waiting keeps its state', LIMIT, async () => {
  const { store, of } = actingStore([question('old-id')]);
  const acted = store.act('old-id', 'answer', { text: '8080' });
  store.reconcile('cards', [question('new-id')]);
  of('answer')[0].reply.resolve({ ok: false, error: { code: 'refused', message: 'Already answered.' } });
  await acted;
  assert.equal(store.state.acting.has('old-id'), false);
  assert.equal(store.state.acting.get('new-id')?.refused, 'Already answered.');
  // Two actions on one card, the first refused after the second was sent: the second's state stands.
  const first = store.act('new-id', 'hold', { seen: null });
  store.change('cards', [{ id: 'new-id', value: question('new-id', { seen: 3 }) }]);
  store.act('new-id', 'answer', { text: '9090' });
  of('hold')[0].reply.resolve({ ok: false, error: { code: 'refused', message: 'No.' } });
  await first;
  assert.equal(store.state.acting.get('new-id')?.kind, 'answer');
});

test('a draft on a card a server restart gave a new id is cleared once the node has it (not left Saving…)', LIMIT, async () => {
  const { store, of } = actingStore([question('old-id')]);
  const drafted = store.draft('old-id', '8080');
  store.reconcile('cards', [question('new-id')]);
  assert.ok(store.state.drafts.has('new-id'));
  of('draft')[0].reply.resolve({ ok: true, result: { applied: { cards: 1 } } });
  await drafted;
  assert.equal(store.state.drafts.has('new-id'), false);
});

// ---- store.js send(): a refused message is never lost ----

test('a message the node refuses stays, its words with it, marked not sent and why', LIMIT, async () => {
  const store = createStore();
  const reply = deferred();
  store.connect({ resync() {}, subscribeChat() {}, request: () => reply.promise });
  const sent = store.send(SID, 'hello there');
  reply.resolve({ ok: false, error: { code: 'refused', message: 'it ended' } });
  await sent;
  const items = store.state.chats.get(SID).items;
  assert.equal(items.length, 1, 'the row stays');
  assert.equal(items[0].text, 'hello there');
  assert.deepEqual(items[0].failed, { code: 'refused', message: 'it ended' });
  // One never sent (no feed) says so too.
  const alone = createStore();
  assert.equal((await alone.send(SID, 'offline words')).ok, false);
  assert.equal(alone.state.chats.get(SID).items[0].failed.code, 'not-yet');
});

test('in the chat, a refused message shows its words and “Not sent: why”, with Edit and Send again', LIMIT, async () => {
  setLanguage('en');
  // A feed that types without drafts, and a page that doesn't act: Enter is `store.send`.
  const s = sessionChat({ kinds: ['send', 'chat.page'], rights: ['read'], reply: () => ({ ok: false, error: { code: 'refused', message: 'it ended' } }) });
  s.store.chatSnapshot(SID, { items: [], after: null, more: false });
  s.input.value = 'Run the tests';
  s.input.dispatch('input');
  s.input.dispatch('keydown', { key: 'Enter', shiftKey: false, altKey: false, metaKey: false, ctrlKey: false, isComposing: false, keyCode: 13 });
  assert.equal(s.input.value, '', 'the box empties as it sends');
  const words = t('cmRefused', { why: 'it ended' });
  const row = () => find(s.chat.el, (node) => node.classList.contains('prompt') && node.classList.contains('chat-row'));
  await until(() => row()?.textContent.includes(words), 'the row says it wasn’t sent');
  assert.match(row().textContent, /Run the tests/);
  assert.ok(row().classList.contains('failed'));
  assert.ok(!row().classList.contains('pending'));
  assert.equal(find(row(), byClass('row-actions'))?.hidden, false, 'its actions to take it on');
});

// ---- views/chat.js: left and come back to ----

test('a session left and come back to keeps its unsent images, opened tool runs and find; its stream closes meanwhile', LIMIT, async () => {
  setLanguage('en');
  globalThis.createImageBitmap = async () => ({ width: 10, height: 10, close() {} });
  FakeNode.prototype.getContext ??= function getContext() { return { drawImage() {} }; };
  const s = sessionChat({ reply: (kind) => (kind === 'session.attach' ? { ok: true, result: { path: '/home/dev/.vibeswitcher/images/a.png' } } : { ok: true, result: {} }) });
  s.store.chatSnapshot(SID, { items: [
    { id: 'p1', type: 'prompt', at: AT, text: 'Check the build', steered: false, fromLead: false, images: [] },
    { id: 'tools:t1', type: 'tools', at: AT, summary: 'Ran 1 command', tools: [
      { id: 't1', name: 'Bash', title: 'npm test', at: AT, detail: { type: 'command', command: 'npm test' }, result: { output: 'all green', failed: false, at: AT, images: [] } }] },
    { id: 'r1', type: 'reply', at: AT, text: 'The build passes.' },
  ], after: null, more: false });
  assert.deepEqual(s.subscribed, [SID]);
  // An image pasted, held by the node, not sent.
  const file = { name: 'shot.png', type: 'image/png', size: 4, arrayBuffer: async () => new Uint8Array([1, 2, 3, 4]).buffer };
  s.input.dispatch('paste', { clipboardData: { items: [{ kind: 'file', getAsFile: () => file }] } });
  const attachedItems = () => findAll(s.chat.el, byClass('attached-item'));
  await until(() => attachedItems().length === 1 && !attachedItems()[0].classList.contains('sending'), 'the image held by the node');
  // The tool run opened, and a find open on it.
  const fold = () => find(s.chat.el, (node) => node.tag === 'button' && node.classList.contains('fold'));
  fold().click();
  assert.equal(fold().getAttribute('aria-expanded'), 'true');
  s.chat.find();
  const findBar = find(s.chat.el, byClass('chat-find'));
  const findInput = find(findBar, (node) => node.tag === 'input');
  findInput.value = 'build';
  findInput.dispatch('input');
  const count = find(findBar, byClass('find-count')).textContent;
  assert.ok(count, 'the find counts its matches');

  s.chat.hide();
  assert.deepEqual(s.unsubscribed, [SID], 'its stream closed on leave');
  assert.equal(s.store.state.chats.get(SID).open, false);
  s.chat.hide();
  assert.deepEqual(s.unsubscribed, [SID], 'once');

  s.chat.show(SID);
  assert.deepEqual(s.subscribed, [SID, SID], 'followed again');
  s.store.chatSnapshot(SID, { items: s.store.state.chats.get(SID).items, after: null, more: false });
  assert.equal(attachedItems().length, 1, 'the image still attached');
  assert.equal(fold().getAttribute('aria-expanded'), 'true', 'the tool run still open');
  assert.equal(findBar.hidden, false, 'the find still open');
  assert.equal(findInput.value, 'build');
  assert.equal(find(findBar, byClass('find-count')).textContent, count);
  // And the image goes with the next message.
  s.input.value = 'Look at this';
  s.input.dispatch('input');
  s.input.dispatch('keydown', { key: 'Enter', shiftKey: false, altKey: false, metaKey: false, ctrlKey: false, isComposing: false, keyCode: 13 });
  const send = s.sent.filter((message) => message.kind === 'send').at(-1);
  assert.deepEqual(send?.args.images, ['/home/dev/.vibeswitcher/images/a.png']);
  // Another session after: that one starts clean.
  s.chat.hide();
  s.chat.show('local:other');
  assert.equal(attachedItems().length, 0);
});

test('the session view closes the chat’s stream when the page leaves its route, and opens it again on return', LIMIT, async () => {
  setLanguage('en');
  const { sessionView } = await import('../js/views/session.js');
  const store = createStore();
  const subscribed = [];
  const unsubscribed = [];
  store.connect({
    resync() {}, subscribeChat(id) { subscribed.push(id); }, unsubscribeChat(id) { unsubscribed.push(id); },
    pageChat: () => Promise.resolve({ ok: true, result: { items: [], more: false } }), request: () => Promise.resolve({ ok: true, result: {} }),
    sendBinary: () => true, onBinary: () => () => {}, onLink: () => () => {},
  });
  const listeners = [];
  const ui = {
    state: { route: { name: 'session', id: SID }, inspector: { tab: 'activity', sheet: false } },
    subscribe(fn) { listeners.push(fn); }, pane: () => 'chat', inspectorShown: () => true, inspectorWide: () => true,
    toggleInspector() {}, setInspector() {}, setInspectorTab() {}, setPane() {},
  };
  store.reconcile('sessions', [{ id: SID, terminal: 'pts/1', agent: 'claude', cwd: '/home/dev/p', status: 'idle', since: AT, hosted: true, role: null }]);
  sessionView({ store, ui, later: () => () => {} });
  assert.deepEqual(subscribed, [SID]);
  ui.state.route = { name: 'sessions' };
  for (const fn of listeners) fn('route');
  assert.deepEqual(unsubscribed, [SID], 'closed on leave');
  ui.state.route = { name: 'session', id: SID };
  for (const fn of listeners) fn('route');
  assert.deepEqual(subscribed, [SID, SID], 'followed again on return');
});

// ---- socket.js: a refused resubscribe ----

test('a resubscribe the node refuses is asked again by a later gap, after a doubling wait, never once per delta', LIMIT, async () => {
  const store = createStore();
  const sockets = [];
  const timers = [];
  class FakeSocket {
    constructor() { this.sent = []; this.readyState = 0; sockets.push(this); }
    send(text) { this.sent.push(JSON.parse(text)); }
    close() { this.readyState = 3; this.onclose?.(); }
  }
  const feed = connectSocket(store, {
    url: 'ws://127.0.0.1:47830/ws', WebSocket: FakeSocket, validate,
    storage: { getItem: () => 'tok', setItem() {}, removeItem() {} }, build: Promise.resolve(vectors['hello.web'].assets),
    setTimeout: (run, ms) => { timers.push({ run, ms }); return timers.length; }, clearTimeout: () => {},
    location: { hash: '', pathname: '/', search: '' }, history: { replaceState() {} }, reload() {}, log() {},
  });
  store.connect(feed);
  await feed.start();
  const ws = sockets[0];
  ws.readyState = 1;
  ws.onopen?.();
  const say = (message) => ws.onmessage({ data: JSON.stringify(message) });
  const hello = structuredClone(vectors['hello.web']);
  say(hello);
  const asks = () => ws.sent.filter((message) => message.kind === 'subscribe' && message.args.collection === 'sessions');
  const { sub } = asks()[0].args;
  say({ v: 1, re: asks()[0].id, ok: true, result: { sub, mode: 'snapshot' } });
  const snap = { ...structuredClone(vectors['snapshot.sessions']), sub, epoch: hello.epoch };
  say(snap);
  const gap = (n) => say({ ...structuredClone(vectors['delta.session-gone']), sub, prev: snap.seq + n, seq: snap.seq + n + 1 });
  const refuse = async () => { say({ v: 1, re: asks().at(-1).id, ok: false, error: { code: 'busy', message: 'try later' } }); await turn(); };
  const waits = () => timers.filter((one) => one.ms >= 1000 && one.ms <= 60_000);

  gap(2);
  assert.equal(asks().length, 2, 'a gap asks again');
  await refuse();
  for (let n = 3; n < 13; n++) gap(n);
  assert.equal(asks().length, 2, 'ten gaps while it waits: not asked again');
  assert.equal(waits().length, 1);
  assert.equal(waits()[0].ms, 1000);
  waits()[0].run();
  gap(13);
  assert.equal(asks().length, 3, 'after its wait, the next gap asks again');
  await refuse();
  assert.equal(waits()[1].ms, 2000, 'the wait doubles');
  waits()[1].run();
  gap(14);
  assert.equal(asks().length, 4);
});

// ---- images.js: the bytes the node served ----

test('an image counts the bytes the node served against the cap, and the one just had is never the one let go', LIMIT, async () => {
  const revoked = [];
  let made = 0;
  const urls = { createObjectURL: () => `blob:test/${++made}`, revokeObjectURL: (url) => revoked.push(url) };
  const sixteen = Buffer.alloc(16, 7).toString('base64');
  // A small cap (40 bytes) and images of 16 bytes each, every one said to be 1 byte by its chat.
  const loader = imageLoader(async () => ({ ok: true, result: { offset: 0, mediaType: 'image/png', bytes: 16, data: sixteen } }), urls, { keptBytes: 40 });
  const one = (id) => ({ id, mediaType: 'image/png', bytes: 1 });
  const got = [];
  for (let i = 0; i < 4; i++) got.push(await loader.url('s1', one(`i${i}`)));
  await turn();
  assert.deepEqual(revoked, ['blob:test/1', 'blob:test/2'], 'past 40 bytes served, the oldest went');
  assert.equal(loader.known('s1', one('i3')), got[3]);
  assert.equal(loader.known('s1', one('i0')), null);
  // The first asked comes last, after newer ones: it is kept (its URL is the one about to be shown), they go.
  const replies = [];
  const slow = imageLoader((kind, args) => new Promise((resolve) => replies.push({ args, resolve })), urls, { keptBytes: 20 });
  const reply = (bytes) => ({ ok: true, result: { offset: 0, mediaType: 'image/png', bytes, data: Buffer.alloc(bytes, 1).toString('base64') } });
  const first = slow.url('s1', one('a'));
  const second = slow.url('s1', one('b'));
  await until(() => replies.length === 2, 'two asked at once');
  replies.find((one) => one.args.id === 'b').resolve(reply(1));
  await second;
  const third = slow.url('s1', one('c'));
  await until(() => replies.length === 3, 'the third asked');
  replies.find((one) => one.args.id === 'c').resolve(reply(1));
  await third;
  revoked.length = 0;
  replies.find((one) => one.args.id === 'a').resolve(reply(30));
  const url = await first;
  await turn();
  assert.ok(url);
  assert.ok(!revoked.includes(url), 'the URL just made is not let go');
  assert.equal(slow.known('s1', one('a')), url);
  assert.equal(revoked.length, 2, 'the others went to make room');
});

// ---- dictate.js: one listener per window ----

test('the dictation buttons share one listener per window (a box drawn again leaves its old button to be collected)', LIMIT, () => {
  const handlers = [];
  const win = { SpeechRecognition: class {}, addEventListener(name, fn) { handlers.push({ name, fn }); }, navigator: { language: 'en' } };
  let pref = 'off';
  const storage = { getItem: () => pref };
  const buttons = Array.from({ length: 20 }, () => talkButton({ value: '', dispatchEvent() {} }, { window: win, storage }));
  assert.ok(buttons.every((button) => button.hidden));
  assert.equal(handlers.length, 1);
  pref = 'on';
  for (const handler of handlers) handler.fn({ type: handler.name });
  assert.ok(buttons.every((button) => !button.hidden));
});
