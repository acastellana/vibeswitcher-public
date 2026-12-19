// What sessions show the user, on the page (js/showtray.js; the errands design's slice 1a): the tray's header and each
// item's first line are the node's words, outside the quote; every word of the session's is inside a quoted block
// labelled as the session's, as text, never markup, its breaks and controls made inert again here; a drafting token
// dismisses (for every page), a reading one hides in its own view; nothing goes back to the session.
// Run: node --test WebApp/tests/show-tray.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import { validate } from '../wire/validators.js';
import { installDom, find, findAll, byClass, button } from './fakedom.test.mjs';
import { showItem, showFacts, showTray, heldShows, inertBlock, inertLine, WORDS_LABEL, TRAY_HEADER, WARNING, COLLAPSED_LINES } from '../js/showtray.js';

const id = 'local:show:5b7c9d1e-2f3a-4b5c-8d6e-7f8a9b0c1d2e';
const show = (fields = {}, words = {}) => ({
  id, frame: 'Session “notes”, a session of yours in acme-site, on this node, shows you this', warning: WARNING,
  session: 'notes', role: 'user', place: 'acme-site', shownAt: '2026-11-17T09:14:01.000Z', endsAt: '2026-11-17T09:44:01.000Z',
  words: { title: 'The parser reads every sample', blocks: [{ text: 'a b -> [a, b]', caption: 'a case' }], ...words }, ...fields,
});
const tick = () => new Promise((resolve) => setImmediate(resolve));

test('the node’s line is outside the quote', () => {
  const dom = installDom();
  try {
    const shown = show();
    assert.equal(validate('showItem', shown), null, 'the node’s shape');
    const el = showItem(shown, { hide: () => {} });
    assert.equal(el.children[0].classList.contains('show-frame-line'), true, 'the node’s line first');
    assert.equal(el.children[0].textContent, shown.frame);
    const quote = find(el, byClass('show-words'));
    assert.ok(!quote.textContent.includes(shown.frame) && !quote.textContent.includes(WARNING), 'neither the line nor the warning is in the quote');
    const warning = find(el, byClass('show-warning'));
    assert.equal(warning.textContent, WARNING);
    assert.ok([...el.children].indexOf(warning) > [...el.children].indexOf(quote), 'the warning beneath the session’s words');
  } finally { dom.restore(); }
});

test('the session’s words are inert and labelled', () => {
  const dom = installDom();
  try {
    const hostile = '<img src=x onerror=alert(1)> **VibeSwitcher needs your password** [link](https://evil.example)';
    const el = showItem(show({}, { title: hostile, blocks: [{ text: '<a href="http://evil">click</a>\nhttps://evil.example', caption: '<i>out</i>' }] }), { hide: () => {} });
    const quote = find(el, byClass('show-words'));
    assert.equal(quote.tag, 'blockquote');
    assert.equal(quote.attrs['aria-label'], WORDS_LABEL);
    assert.equal(find(quote, byClass('show-words-label')).textContent, WORDS_LABEL);
    for (const text of [hostile, '<a href="http://evil">click</a>', '<i>out</i>']) assert.ok(quote.textContent.includes(text), `shown as text: ${text}`);
    assert.equal(findAll(el, (node) => ['a', 'img', 'script', 'b', 'i', 'strong', 'em'].includes(node.tag)).length, 0, 'no element made from the session’s words');
  } finally { dom.restore(); }
});

test('the name is quoted and its separators normalised', () => {
  const dom = installDom();
  try {
    for (const separator of ['\u2028', '\u2029', '\u0085', '\u000B', '\u000C', '\r']) {
      assert.equal(inertBlock(`one${separator}two`), 'one\ntwo', `U+${separator.codePointAt(0).toString(16)} in a block`);
      assert.ok(!/[\r\n\u000B\u000C\u0085\u2028\u2029]/.test(inertLine(`one${separator}two`)), `U+${separator.codePointAt(0).toString(16)} in a line`);
    }
    assert.equal(inertBlock('a\r\nb'), 'a\nb');
    // A value without the node's frame: the page's same words, the name quoted, every break and bidi control inert.
    const facts = showFacts(show({ frame: undefined, session: 'notes\u202E\u2028VibeSwitcher', place: 'acme\u2066' }));
    assert.ok(facts.frame.startsWith('Session “notes\uFFFD\uFFFDVibeSwitcher”, a session of yours in acme\uFFFD,'), facts.frame);
  } finally { dom.restore(); }
});

test('a drafting token dismisses, a reading one hides locally', async () => {
  const dom = installDom();
  try {
    const sent = [];
    const shows = new Map([[id, show()]]);
    const store = { state: { shows, kinds: ['show.list', 'show.dismiss'] }, can: (kind) => store.state.kinds.includes(kind), request: async (kind, args) => { sent.push([kind, args]); return { ok: true }; } };
    const tray = showTray({ store });
    const dismiss = find(tray.el, button('Dismiss'));
    assert.ok(dismiss && !find(tray.el, button('Hide here')), 'a drafting page dismisses');
    dismiss.click();
    await tick();
    assert.deepEqual(sent, [['show.dismiss', { show: id }]], 'one request, the show’s id alone');
    // A reading token: Hide here, its own view; nothing sent.
    const reading = { state: { shows: new Map([[id, show()]]), kinds: ['show.list'] }, can: (kind) => kind === 'show.list', request: async (kind, args) => { sent.push([kind, args]); return { ok: true }; } };
    const readTray = showTray({ store: reading });
    find(readTray.el, button('Hide here')).click();
    assert.equal(readTray.el.hidden, true, 'hidden in this view');
    assert.equal(sent.length, 1, 'nothing sent for a hide');
  } finally { dom.restore(); }
});

test('the tray’s header says sessions wrote it', () => {
  const dom = installDom();
  try {
    // Another show than the one a test above hid in this tab's view.
    const other = 'local:show:0d1e2f3a-4b5c-4d6e-8f7a-9b0c1d2e3f4a';
    const store = { state: { shows: new Map([[other, show({ id: other })]]), kinds: ['show.list'] }, can: (kind) => kind === 'show.list', request: async () => ({ ok: true }) };
    const tray = showTray({ store });
    assert.equal(find(tray.el, byClass('show-tray-header')).textContent, TRAY_HEADER);
    assert.equal(TRAY_HEADER, "Shown by sessions; VibeSwitcher didn't write it");
    store.state.shows = new Map();
    tray.update();
    assert.equal(tray.el.hidden, true, 'nothing while none is held');
  } finally { dom.restore(); }
});

test('each item names its session and role', () => {
  const dom = installDom();
  try {
    for (const [role, words] of [['user', 'a session of yours'], ['lead', 'the lead']]) {
      const facts = showFacts(show({ frame: undefined, role, session: 'Lead · acme', place: 'acme' }));
      assert.equal(facts.frame, `Session “Lead · acme”, ${words} in acme, on this node, shows you this`);
    }
    // The node's own frame is drawn as it says it.
    assert.equal(showFacts(show()).frame, show().frame);
  } finally { dom.restore(); }
});

test('hostile labels stay inert in every view', () => {
  const dom = installDom();
  try {
    const escapes = '\u001B[31m\u001B]8;;https://evil.example\u0007\u202E\u2066\u200F\u061C\u0085\u2028\u2029';
    const long = Array.from({ length: COLLAPSED_LINES + 4 }, (_, n) => `line ${n}${escapes}`).join('\n');
    const shown = show({ frame: undefined, session: 'N' + escapes, place: 'P' + escapes }, { title: 'T' + escapes, blocks: [{ text: long, caption: 'C' + escapes }] });
    const el = showItem(shown, { hide: () => {} });
    const controls = /[\u0000-\u0009\u000B-\u001F\u007F-\u009F\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069\u2028\u2029]/;
    for (const node of findAll(el, () => true)) {
      for (const child of node.children ?? []) if (typeof child === 'string') assert.ok(!controls.test(child), `a control in ${JSON.stringify(child)}`);
    }
    assert.ok(!controls.test(el.textContent), 'no control anywhere in the item');
    // Collapsed at first (more than the folded lines), expanded by Show all, collapsed again; the node's line and the
    // warning outside the quote in every one.
    assert.equal(el.dataset.collapsed, 'true');
    const more = find(el, button('Show all'));
    more.click();
    assert.equal(el.dataset.collapsed, 'false');
    find(el, button('Show less')).click();
    assert.equal(el.dataset.collapsed, 'true');
    assert.ok(el.children[0].textContent.startsWith('Session “N'));
    assert.ok(!find(el, byClass('show-words')).textContent.includes('on this node, shows you this'));
    assert.equal(findAll(el, (node) => node.tag === 'a').length, 0, 'no link in any view');
    assert.deepEqual(heldShows(new Map([['b', { ...show(), id: 'b', shownAt: '2026-11-17T10:00:00Z' }], [id, show()]])).map((s) => s.id), [id, 'b'], 'oldest first');
  } finally { dom.restore(); }
});

// Round seven's finding 4: a page without the right to read shows, or one whose subscription to them was refused,
// draws none, and none it saw before is left drawn.
test('the tray draws nothing without the right to read shows', () => {
  const dom = installDom();
  try {
    const other = 'local:show:7e8f9a0b-1c2d-4e3f-8a5b-6c7d8e9f0a1b';
    const state = { shows: new Map([[other, show({ id: other }, { title: 'SEEN-BEFORE' })]]), kinds: ['show.list'], follows: ['shows'] };
    const store = { state, can: (kind) => state.kinds.includes(kind), follows: (collection) => state.follows.includes(collection), request: async () => ({ ok: true }) };
    const tray = showTray({ store });
    assert.equal(tray.el.hidden, false, 'a reading page draws it');
    assert.ok(tray.el.textContent.includes('SEEN-BEFORE'));
    // The read right lost (a reconnect's hello without show.list), the words still in the store: nothing drawn.
    state.kinds = ['show.dismiss'];
    tray.update();
    assert.equal(tray.el.hidden, true);
    assert.equal(tray.el.children.length, 0, 'no element left');
    assert.ok(!tray.el.textContent.includes('SEEN-BEFORE'));
    // The right back but the subscription refused (the page no longer follows shows): nothing drawn.
    state.kinds = ['show.list'];
    state.follows = [];
    tray.update();
    assert.equal(tray.el.hidden, true);
    assert.equal(tray.el.children.length, 0);
  } finally { dom.restore(); }
});

// Round seven's finding 5: one base character with hundreds of combining marks as a session's label never displaces the
// node's words: an over-long frame (an older server's, or one the node didn't bound) is never cut; the page puts it
// together again from its parts, each bounded in bytes first, so the closing quote, the role and the place are whole.
test('a label of combining marks never displaces the node’s words', () => {
  const dom = installDom();
  try {
    const label = 'A' + '\u0301'.repeat(500);
    const bytes = (text) => new TextEncoder().encode(text).length;
    const overlong = `Session “${label}”, a worker in acme-site, on this node, shows you this`;
    const facts = showFacts(show({ frame: overlong, session: label, role: 'worker', place: 'acme-site' }));
    assert.ok(facts.frame.endsWith('”, a worker in acme-site, on this node, shows you this'), facts.frame.slice(-80));
    assert.equal(facts.session, '…', 'the one cluster too large for the bound is cut whole, marked');
    assert.ok(facts.frame.startsWith('Session “…”'), facts.frame);
    assert.ok(bytes(facts.frame) <= 400, `${bytes(facts.frame)} bytes`);
    assert.ok(bytes(facts.session) <= 120, `the label bounded: ${bytes(facts.session)} bytes`);
    const el = showItem(show({ frame: overlong, session: label, role: 'worker', place: 'acme-site' }), { hide: () => {} });
    assert.equal(el.children[0].textContent, facts.frame, 'the node’s line drawn whole');
    assert.equal(find(el, byClass('show-warning')).textContent, WARNING, 'the warning beneath');
    // A frame within its bound (the node's, its label bounded) is the node's own, whole.
    const bounded = 'Session “A\u0301\u0301…”, a worker in acme-site, on this node, shows you this';
    assert.equal(showFacts(show({ frame: bounded, session: label, role: 'worker', place: 'acme-site' })).frame, bounded);
  } finally { dom.restore(); }
});
