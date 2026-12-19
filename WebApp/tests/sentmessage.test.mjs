// What the user sends, as a message (2026-12-06, seen live on build 7: a long message to a lead showed as a small grey
// block inside another box, one paragraph, its numbered points and line breaks gone): your words with the marks a
// reply has, in one bubble, in the Lead view and a session's Chat; a long one folded with Show more; the sent state on
// the message's own footer with Take back a button; the box that grows to about 40% of the screen; and an image from
// this device that goes to the node in the parts `session.attach` takes (checked by the node's own validators,
// wire/validators.js) and reaches the session named by `send` (its typed arguments), in the Lead view's box too. The
// node's side of the same path (the parts written as a file, `send` typing its path, the agent's transcript holding
// the image) is SessionDriveTests' `aPastedImageIsKeptAndTheDraftThatNamesItIsSent`.
// Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { installDom, find, findAll, byClass, FakeNode } from './fakedom.test.mjs';

installDom();
globalThis.matchMedia = () => ({ matches: false, addEventListener() {} });
globalThis.MutationObserver ??= class { observe() {} disconnect() {} };
globalThis.ResizeObserver ??= class { observe() {} unobserve() {} disconnect() {} };
// A canvas as far as the page draws one: a small picture, and an image drawn again (`toBlob`, its size set per test).
let blobSize = 1000;
FakeNode.prototype.getContext = () => ({ drawImage() {} });
FakeNode.prototype.toBlob = function toBlob(done, type) { done({ size: blobSize, type, arrayBuffer: async () => new Uint8Array(blobSize).buffer }); };
globalThis.createImageBitmap = async () => ({ width: 3000, height: 2000, close() {} });

const { setLanguage, t } = await import('../js/i18n.js');
const { createStore } = await import('../js/store.js');
const { chatView } = await import('../js/views/chat.js');
const { projectView } = await import('../js/views/project.js');
const { composer, MAX_HEIGHT } = await import('../js/views/composer.js');
const { validate } = await import('../wire/validators.js');
const { PART } = await import('../js/composing.js');

// `send`'s arguments as the node decodes them (WireKinds.Send.Args, Sources/VibeNode/Live/Wire/ChangeKinds.swift: a
// typed kind, not among the generated shapes): session, text, images (paths), now, when. The first field that fails, or null.
function sendArgsWrong(args) {
  const known = ['session', 'text', 'images', 'now', 'when'];
  const odd = Object.keys(args).find((name) => !known.includes(name));
  if (odd) return `${odd}: not an argument of send`;
  if (typeof args.session !== 'string') return 'session: expected a string';
  if ('text' in args && typeof args.text !== 'string') return 'text: expected a string';
  if ('images' in args && !(Array.isArray(args.images) && args.images.every((path) => typeof path === 'string' && path.startsWith('/')))) return 'images: expected absolute paths';
  if ('now' in args && typeof args.now !== 'boolean') return 'now: expected a bool';
  if ('when' in args && !['step', 'now', 'after', 'interrupt'].includes(args.when)) return 'when: not a way';
  return null;
}
const flush = async (times = 20) => { for (let i = 0; i < times; i++) await new Promise((resolve) => setImmediate(resolve)); };
const key = (input, init = {}) => input.dispatch('keydown', { key: 'Enter', shiftKey: false, altKey: false, metaKey: false, ctrlKey: false, isComposing: false, keyCode: 13, ...init });

// A message with what a long message to a lead holds: a numbered list, a code block, a table and blank lines.
const RICH = [
  'Three things before Thursday:',
  '',
  '1. Ship the webhook retries',
  '2. Move the ledger to the new schema',
  '3. Ask me before touching payouts',
  '',
  '```sh',
  'npm test -- --grep ledger',
  '```',
  '',
  '| Step | Owner |',
  '| --- | --- |',
  '| Retries | worker A |',
  '| Ledger | worker B |',
  '',
  'Thanks,',
  'me',
].join('\n');
const LONG = Array.from({ length: 60 }, (_, i) => `Line ${i + 1} of what I want done.`).join('\n');

// The elements a message's words became: lists, code, tables, paragraphs, line breaks.
function marks(el) {
  const tags = (tag) => findAll(el, (node) => node.tag === tag);
  return { ol: tags('ol').length, li: tags('li').length, pre: tags('pre').length, table: tags('table').length, p: tags('p').length, br: tags('br').length };
}
function assertRich(bubble, where) {
  assert.ok(bubble, `${where}: no message bubble`);
  const got = marks(find(bubble, byClass('bubble')));
  assert.equal(got.ol, 1, `${where}: the numbered points are a list ${JSON.stringify(got)}`);
  assert.equal(got.li, 3, `${where}: its three points`);
  assert.equal(got.pre, 1, `${where}: the code block`);
  assert.equal(got.table, 1, `${where}: the table`);
  assert.ok(got.p >= 2, `${where}: the blank lines part its paragraphs ${JSON.stringify(got)}`);
  assert.ok(got.br >= 1, `${where}: a line break kept (“Thanks,” / “me”)`);
}

// ---- The Lead view ----

const PROJECT = 'local:project:Zx3kQ0aVtLmN';
const LEAD = 'local:7d3c9a10-4f6a-4c1e-9b7d-2e5a8c0d1f3b';
const ROOT = '/home/dev/projects/example-site';
const AT = '2026-12-06T10:00:00.000Z';
function leadWorld({ told = [], kinds = ['tell', 'tell.retract', 'send', 'session.attach', 'session.draft', 'chat.page'], reply = () => ({ ok: true, result: {} }) } = {}) {
  const sent = [];
  const store = createStore();
  store.connect({ request(message) { sent.push({ kind: message.kind, args: message.args }); return Promise.resolve(reply(message.kind, message.args)); },
    subscribeChat() {}, unsubscribeChat() {}, resync() {}, reached: () => new Promise(() => {}) });
  store.setKinds(kinds, null, ['read', 'draft', 'watch', 'act']);
  store.apply({ v: 1, kind: 'snapshot', epoch: 'e', seq: 0, state: { node: { home: '/home/dev', ended: [] },
    sessions: [{ id: LEAD, terminal: 'pts/3', agent: 'claude', cwd: ROOT, status: 'idle', hosted: true, role: 'lead', lead: PROJECT, sendWays: ['step', 'now'] }],
    leads: [{ project: PROJECT, root: ROOT, session: LEAD, questions: { open: 0, blocking: 0 }, cards: [], told }],
    cards: [], boards: [{ project: PROJECT, root: ROOT, tasks: [], counts: {} }] } });
  const app = { store, ui: { state: { route: { name: 'project', id: PROJECT, view: 'lead', show: 'all' } }, subscribe() {}, go() {}, setPane() {} }, later: () => () => {} };
  const view = projectView(app, { sheet: { open() {}, close() {}, shown: () => false } });
  view.render();
  return { view, store, sent, app };
}
const said = (text, extra = {}) => ({ action: 'a1b2c3d4-0000-4000-8000-0000000000a1', at: AT, text, delivered: null, ...extra });
const talk = (view) => find(view.el, byClass('talk'));
const bubbles = (view) => findAll(talk(view), byClass('sent-msg'));

test('the Lead view: your message is one bubble with the marks a reply has (a numbered list, code, a table, its blank lines and breaks), at the reading size', () => {
  setLanguage('en');
  const { view } = leadWorld({ told: [said(RICH)] });
  const [bubble] = bubbles(view);
  assertRich(bubble, 'Lead view');
  assert.ok(!bubble.classList.contains('folded'), 'a list, code and a table in about a dozen lines: not folded (its blank lines and the table’s rule aren’t lines of their own)');
  assert.ok(!findAll(talk(view), (node) => node.classList.contains('note')).length, 'not a note of the left column’s (a raised caption box) around it');
  assert.ok(!findAll(bubble, byClass('mine')).length, 'not a grey pill inside a box');
});

test('the Lead view: the sent state is the message’s own footer, and Take back a button there while the lead hasn’t read it', async () => {
  setLanguage('en');
  const { view, sent } = leadWorld({ told: [said('Keep the old name')] });
  const [bubble] = bubbles(view);
  const foot = find(bubble, byClass('sent-foot'));
  assert.ok(foot, 'the footer is inside the bubble');
  assert.match(foot.textContent, new RegExp(t('acToldLead').slice(0, 10)));
  const back = find(foot, byClass('take-back'));
  assert.ok(back, 'Take back on the message itself');
  assert.ok(back.classList.contains('button') && !back.classList.contains('quiet'), `a clear button, not a quiet link: ${back.className}`);
  back.click();
  await flush();
  assert.deepEqual(sent.at(-1), { kind: 'tell.retract', args: { action: said('').action } });
  // Read: no Take back, and the footer says when.
  const read = leadWorld({ told: [said('Keep the old name', { delivered: '2026-12-06T10:05:00.000Z' })] });
  const readFoot = find(bubbles(read.view)[0], byClass('sent-foot'));
  assert.ok(!find(readFoot, byClass('take-back')));
  assert.match(readFoot.textContent, /Read by the lead/);
});

test('the Lead view: a message sent from this tab is the same bubble while it goes, its marks drawn', async () => {
  setLanguage('en');
  const { view, sent } = leadWorld({ reply: () => new Promise(() => {}) });
  const box = find(view.el, (node) => node.tag === 'textarea');
  box.value = RICH;
  box.dispatch('input');
  key(box);
  assert.equal(sent.at(-1).kind, 'tell');
  view.render();
  assertRich(bubbles(view).at(-1), 'Lead view, sending');
});

test('a 60-line message folds past about 12 lines with Show more, and opens and closes with Show more / Show less: Lead view and Chat', async () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const { view } = leadWorld({ told: [said(LONG)] });
    const check = (bubble, where) => {
      assert.ok(bubble.classList.contains('folded'), `${where}: folded`);
      const more = find(bubble, byClass('sent-more'));
      assert.ok(more && !more.hidden, `${where}: Show more`);
      assert.equal(more.textContent, t('smShowMore'));
      assert.equal(more.getAttribute('aria-expanded'), 'false');
      more.click();
      assert.ok(!bubble.classList.contains('folded'), `${where}: opened`);
      assert.equal(more.textContent, t('smShowLess'));
      assert.equal(more.getAttribute('aria-expanded'), 'true');
      more.click();
      assert.ok(bubble.classList.contains('folded'), `${where}: folded again`);
    };
    check(bubbles(view)[0], `Lead view ${code}`);
    // Opened, it stays open as the view draws again.
    find(bubbles(view)[0], byClass('sent-more')).click();
    view.render();
    const { chat } = chatWorld([{ id: 'p-long', type: 'prompt', at: AT, text: LONG, steered: false, fromLead: false, images: [] }]);
    check(find(chat.el, byClass('sent-msg')), `Chat ${code}`);
  }
  setLanguage('en');
  // A short one: no fold, no button.
  const { view } = leadWorld({ told: [said('Ship it.')] });
  assert.ok(!bubbles(view)[0].classList.contains('folded'));
  assert.ok(find(bubbles(view)[0], byClass('sent-more')).hidden);
});

// ---- A session's Chat ----

const SID = 'local:e91d05a3-4f6a-4c1e-9b7d-2e5a8c0d1f3b';
function chatWorld(items = [], { kinds = ['send', 'session.draft', 'session.attach', 'chat.page', 'chat.image'], reply = () => ({ ok: true, result: { session: SID, when: 'step' } }) } = {}) {
  const sent = [];
  const store = createStore();
  store.connect({ request(message) { sent.push({ kind: message.kind, args: message.args }); return Promise.resolve(reply(message.kind, message.args)); },
    subscribeChat() {}, unsubscribeChat() {}, resync() {}, reached: () => new Promise(() => {}) });
  store.setKinds(kinds, null, ['read', 'draft', 'watch', 'act']);
  store.apply({ v: 1, kind: 'snapshot', epoch: 'e', seq: 0, state: { node: { home: '/home/dev', ended: [] },
    sessions: [{ id: SID, terminal: 'pts/7', agent: 'claude', cwd: '/home/dev/x', status: 'idle', hosted: true, sendWays: ['step', 'now'] }], leads: [], cards: [], boards: [] } });
  const chat = chatView({ store, ui: { state: { route: { name: 'session', id: SID } }, subscribe() {}, go() {} }, later: () => () => {} });
  chat.show(SID);
  if (items.length) { store.chatSnapshot(SID, { items, after: null, more: false }); chat.reveal?.(); chat.settle?.(); }
  return { chat, store, sent };
}

test('a session’s Chat: your message is the same bubble, with a numbered list, code, a table and its blank lines as elements', () => {
  setLanguage('en');
  const { chat } = chatWorld([{ id: 'p1', type: 'prompt', at: AT, text: RICH, steered: false, fromLead: false, images: [] }]);
  const bubble = find(chat.el, byClass('sent-msg'));
  assertRich(bubble, 'Chat');
  assert.ok(find(bubble, byClass('sent-foot')), 'its footer inside it');
});

// ---- The box ----

test('the box grows with its lines to about 40% of what is in sight (never less than before), then scrolls inside', () => {
  const before = globalThis.innerHeight;
  try {
    globalThis.innerHeight = 1000;
    const box = composer({ label: 'Message', storage: null });
    box.input.scrollHeight = 300;
    box.input.dispatch('input');
    assert.equal(box.input.style.height, '300px', 'past the old 200 px: it grows');
    assert.equal(box.input.style.overflowY, 'hidden');
    box.input.scrollHeight = 2000;
    box.input.dispatch('input');
    assert.equal(box.input.style.height, '400px', '40% of a 1000 px window');
    assert.equal(box.input.style.overflowY, 'auto', 'then it scrolls inside');
    // Above a phone's keyboard: 40% of the part in sight.
    globalThis.visualViewport = { height: 600 };
    box.input.dispatch('input');
    assert.equal(box.input.style.height, '240px');
    // A short window: never less than before.
    globalThis.visualViewport = { height: 300 };
    box.input.dispatch('input');
    assert.equal(box.input.style.height, `${MAX_HEIGHT}px`);
  } finally {
    globalThis.innerHeight = before;
    delete globalThis.visualViewport;
  }
});

// ---- An image from this device ----

// A PNG of `size` bytes as a picked or pasted file: its signature, then filler.
function pngFile(size, name = 'screen.png', type = 'image/png') {
  const bytes = new Uint8Array(size);
  bytes.set([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  for (let i = 8; i < size; i++) bytes[i] = i % 251;
  return { name, type, size, bytes, arrayBuffer: async () => bytes.buffer.slice(0) };
}
const paste = (input, file) => input.dispatch('paste', { clipboardData: { items: [{ kind: 'file', getAsFile: () => file }] } });
const PATH = '/home/dev/.vibeswitcher/attachments/pasted-2026-12-06-100000-ab12.png';
// The node as `Requests.attach` answers: each part checked against the wire's shape, the bytes kept, the path at the last.
function attachingNode(kept) {
  return (kind, args) => {
    if (kind === 'session.attach') {
      const wrong = validate('session.attach.args', args);
      if (wrong) return { ok: false, error: { code: 'bad-args', message: wrong } };
      kept.push(args);
      return { ok: true, result: args.part + 1 < args.parts ? { session: args.session, received: args.part + 1 } : { session: args.session, received: args.parts, path: PATH } };
    }
    if (kind === 'send') {
      const wrong = sendArgsWrong(args);
      return wrong ? { ok: false, error: { code: 'bad-args', message: wrong } } : { ok: true, result: { session: args.session, when: 'step' } };
    }
    return { ok: true, result: {} };
  };
}
function bytesOf(parts) {
  const text = parts.map((part) => atob(part.data)).join('');
  return Uint8Array.from(text, (c) => c.charCodeAt(0));
}

test('an image pasted into a session’s box: its small picture over the box, its bytes to the node in parts as `session.attach` takes them, and `send` names the path the node wrote', async () => {
  setLanguage('en');
  const kept = [];
  const { chat, sent } = chatWorld([], { reply: attachingNode(kept) });
  const input = find(chat.el, (node) => node.tag === 'textarea');
  const file = pngFile(PART * 2 + 500);
  paste(input, file);
  await flush();
  const tray = find(chat.el, byClass('attached'));
  assert.ok(!tray.hidden && find(tray, byClass('attached-thumb')), 'a small picture over the box');
  assert.equal(kept.length, 3, 'three parts of at most 36 KiB each');
  assert.deepEqual([...bytesOf(kept)], [...file.bytes], 'the node gets the image’s bytes, whole and in order');
  input.value = 'What is this error?';
  input.dispatch('input');
  key(input);
  await flush();
  const message = sent.at(-1);
  assert.equal(message.kind, 'send');
  assert.equal(sendArgsWrong(message.args), null);
  assert.deepEqual(message.args.images, [PATH], 'the path the node wrote, which it types in for the agent to read');
  assert.equal(message.args.text, 'What is this error?');
  assert.ok(tray.hidden, 'sent: the box’s pictures go with it');
});

test('the sent message shows its image inside its bubble, as the node’s chat gives it', () => {
  setLanguage('en');
  const { chat } = chatWorld([{ id: 'p-img', type: 'prompt', at: AT, text: 'What is this error?', steered: false, fromLead: false,
    images: [{ id: 'img-1', mediaType: 'image/png', bytes: 73_000 }] }]);
  const bubble = find(chat.el, byClass('sent-msg'));
  const pictures = find(bubble, byClass('sent-images'));
  assert.ok(pictures && !pictures.hidden, 'its pictures, in the bubble');
  assert.ok(find(pictures, byClass('image-holder')) || find(pictures, byClass('image-note')));
});

test('an image too large even made smaller is refused in words before anything is sent; the node’s refusal is said in its words', async () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const kept = [];
    const { chat, sent } = chatWorld([], { reply: attachingNode(kept) });
    const input = find(chat.el, (node) => node.tag === 'textarea');
    blobSize = 7 << 20;
    paste(input, pngFile(9 << 20, 'huge.bmp', 'image/bmp'));
    await flush();
    blobSize = 1000;
    const notice = find(chat.el, byClass('composer-notice'));
    assert.ok(!notice.hidden, code);
    assert.match(notice.textContent, new RegExp(t('chImageTooLarge', { mb: 5 }).slice(0, 12)), `${code}: ${notice.textContent}`);
    assert.ok(!sent.some((one) => one.kind === 'session.attach'), 'nothing sent of it');
    assert.ok(find(chat.el, byClass('attached-item')).classList.contains('failed'));
  }
  setLanguage('en');
  const refusing = chatWorld([], { reply: (kind) => (kind === 'session.attach' ? { ok: false, error: { code: 'refused', message: 'the node’s attachments folder holds 200 MB of images already' } } : { ok: true, result: {} }) });
  paste(find(refusing.chat.el, (node) => node.tag === 'textarea'), pngFile(2000));
  await flush();
  assert.match(find(refusing.chat.el, byClass('composer-notice')).textContent, /attachments folder holds 200 MB/);
});

test('the Lead view’s box takes an image too: + and a paste, its small picture, and the message goes to the lead’s session with `send` (tell carries words only)', async () => {
  setLanguage('en');
  const kept = [];
  const { view, sent } = leadWorld({ reply: attachingNode(kept) });
  const plus = find(view.el, byClass('composer-attach'));
  assert.ok(plus && !plus.hidden, 'the + in the lead’s box');
  const input = find(view.el, (node) => node.tag === 'textarea');
  paste(input, pngFile(PART + 10));
  await flush();
  const tray = find(view.el, byClass('attached'));
  assert.ok(!tray.hidden && find(tray, byClass('attached-thumb')));
  assert.equal(kept.length, 2);
  assert.ok(kept.every((part) => part.session === LEAD), 'to the lead’s own session');
  input.value = 'This is the layout I mean';
  input.dispatch('input');
  key(input);
  await flush();
  const message = sent.at(-1);
  assert.equal(message.kind, 'send');
  assert.equal(sendArgsWrong(message.args), null);
  assert.deepEqual(message.args, { session: LEAD, text: 'This is the layout I mean', when: 'step', images: [PATH] });
  view.render();
  const bubble = bubbles(view).at(-1);
  assert.ok(find(find(bubble, byClass('sent-images')), byClass('attached-thumb')), 'the sent message shows its picture');
  // Where the page can't send to the lead's session, it says so instead of keeping an image that can't go.
  const told = leadWorld({ kinds: ['tell', 'session.attach', 'session.draft'] });
  paste(find(told.view.el, (node) => node.tag === 'textarea'), pngFile(2000));
  await flush();
  assert.match(find(told.view.el, byClass('composer-notice')).textContent, /lead’s own session/);
  assert.ok(!told.sent.some((one) => one.kind === 'session.attach'));
});

test('a paste that holds words too (cells from a spreadsheet: their text and a picture of them) pastes the words; nothing is attached', async () => {
  setLanguage('en');
  const kept = [];
  const { view } = leadWorld({ reply: attachingNode(kept) });
  const input = find(view.el, (node) => node.tag === 'textarea');
  let prevented = false;
  input.dispatch('paste', { preventDefault() { prevented = true; }, clipboardData: { items: [
    { kind: 'string', type: 'text/plain', getAsFile: () => null }, { kind: 'file', type: 'image/png', getAsFile: () => pngFile(2000) }] } });
  await flush();
  assert.equal(prevented, false, 'the browser pastes the words');
  assert.equal(kept.length, 0, 'no picture of them sent');
  assert.ok(find(view.el, byClass('attached')).hidden);
});

test('a message with an image the node refuses: its picture back in the box and still in the refused message, each its own', async () => {
  setLanguage('en');
  const kept = [];
  const node = attachingNode(kept);
  const { view } = leadWorld({ reply: (kind, args) => (kind === 'send' ? { ok: false, error: { code: 'refused', message: 'the lead’s session ended' } } : node(kind, args)) });
  const input = find(view.el, (node) => node.tag === 'textarea');
  paste(input, pngFile(3000));
  await flush();
  input.value = 'Look at this';
  input.dispatch('input');
  key(input);
  await flush();
  view.render();
  const inTray = find(find(view.el, byClass('attached')), byClass('attached-thumb'));
  const inMessage = find(bubbles(view).at(-1), byClass('attached-thumb'));
  assert.ok(inTray, 'the picture is back over the box, for Try again');
  assert.ok(inMessage, 'the refused message still shows it');
  assert.notEqual(inTray, inMessage);
});

test('the box’s CSS cap is the script’s: never under 200 px, else 40% of the viewport (a short window clips nothing)', async () => {
  const { readFileSync } = await import('node:fs');
  const css = readFileSync(new URL('../style.css', import.meta.url), 'utf8');
  const rule = css.match(/\.composer-input \{([^}]*)\}/)[1];
  assert.match(rule, /max-height: max\(200px, 40dvh\)/);
  assert.equal(MAX_HEIGHT, 200);
});

test('sentBubble shares a single ResizeObserver across bubbles and unobserves on dispose', async () => {
  const { sentBubble } = await import('../js/views/sent.js');
  const prevRO = globalThis.ResizeObserver;
  const prevCS = globalThis.getComputedStyle;
  let constructed = 0;
  let callback = null;
  const observedEls = [];
  const unobservedEls = [];
  try {
    globalThis.ResizeObserver = class {
      constructor(cb) { constructed += 1; callback = cb; }
      observe(el) { observedEls.push(el); }
      unobserve(el) { unobservedEls.push(el); }
    };
    globalThis.getComputedStyle = () => ({ lineHeight: '20px' });
    const created = [];
    for (let i = 0; i < 20; i += 1) {
      const b = sentBubble({ key: () => `k${i}` });
      b.set('short');
      Object.defineProperty(b.el, 'isConnected', { value: true, configurable: true });
      b.text.scrollHeight = 40;
      created.push(b);
    }
    assert.equal(constructed, 1, 'exactly one ResizeObserver created for 20 bubbles');
    assert.equal(observedEls.length, 20);
    // Trigger resize for only bubble 5 with tall content.
    created[5].text.scrollHeight = 500;
    callback([{ target: created[5].el }]);
    assert.equal(created[5].el.classList.contains('folded'), true);
    assert.equal(created[0].el.classList.contains('folded'), false);
    // Dispose unobserves and removes callback entry.
    created[5].dispose();
    assert.deepEqual(unobservedEls, [created[5].el]);
    // Swapping globalThis.ResizeObserver later still unobserves earlier bubbles on their original observer.
    const secondUnobserved = [];
    globalThis.ResizeObserver = class {
      observe() {}
      unobserve(el) { secondUnobserved.push(el); }
    };
    const laterBubble = sentBubble({ key: () => 'later' });
    created[0].dispose();
    assert.deepEqual(unobservedEls, [created[5].el, created[0].el]);
    assert.deepEqual(secondUnobserved, []);
    laterBubble.dispose();
    assert.deepEqual(secondUnobserved, [laterBubble.el]);
  } finally {
    globalThis.ResizeObserver = prevRO;
    globalThis.getComputedStyle = prevCS;
  }
});
