// The errand cards on the page (js/errandcards.js; the errands design's slice 1): each in a frame of its own, its first
// line the node's; every word of the session's inside a quoted block labelled as the session's, as text, never markup;
// beside the answer field, always, where the answer goes; a token that only drafts shows the terminal's line, not Send;
// a reply shaped like a secret asks again before it goes. Run: node --test WebApp/tests/errand-cards.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import { validate } from '../wire/validators.js';
import { installDom, find, findAll, byClass, button } from './fakedom.test.mjs';
import { errandCard, errandFacts, openErrands, noticeOf, WORDS_LABEL, CONFIRM_SECRET, terminalLine, errandTray } from '../js/errandcards.js';

const id = 'local:errand:2f6b1c8d-0e4a-4b7c-9d3e-5a1f2c8b7e60';
const card = (fields = {}, words = {}) => ({
  id, code: 'ABCD', kind: 'ask.user', version: 1, state: 'open', open: true,
  frame: 'Session notes, a user’s own session (in acme-site), on this node, asks',
  recipient: 'Your answer goes to session notes as data. It approves nothing. No node ever asks for a password or a code here.',
  conversation: "Your answer becomes part of session notes's conversation, which pages that can read its chat can read.",
  session: 'notes', place: 'acme-site', role: 'user', priority: 'normal', answerForm: 'choice', textBytes: 4096,
  words: { question: 'Rename the parser to Reader?', options: ['Rename it', 'Keep Parser'], whyNow: 'the docs go out today', proposal: 'Keep Parser', proposalOption: 1, blocks: [], ...words },
  after: null, admittedAt: '2026-11-17T09:14:01.000Z', decideBy: '2026-11-17T10:14:01.000Z', expiresAt: '2026-11-18T09:14:01.000Z', closedAt: null,
  answeredBy: null, draft: null, answer: null, ...fields,
});

test('the recipient line is beside the answer field', () => {
  const dom = installDom();
  try {
    for (const shown of [card(), card({ answerForm: 'text' }), card({ kind: 'ui.show' }, { blocks: [{ text: 'PASS 12', caption: 'tests' }] })]) {
      assert.equal(validate('errandCard', shown), null, 'the node’s shape');
      for (const acts of [true, false]) {
        const el = errandCard(shown, { acts, send: async () => ({ ok: true }), draft: () => {} });
        const answer = find(el, byClass('errand-answer'));
        const recipient = find(answer, byClass('errand-recipient'));
        assert.ok(recipient, 'inside the answer’s box, beside the field');
        assert.equal(recipient.textContent, shown.recipient);
        assert.ok(!recipient.hidden);
        // The node's line first, before anything of the session's.
        assert.equal(el.children[0].classList.contains('errand-frame-line'), true);
        assert.equal(el.children[0].textContent, shown.frame);
      }
    }
  } finally { dom.restore(); }
});

test('the answer’s reach is said above every answer control, whenever there is one', () => {
  const dom = installDom();
  try {
    for (const shown of [card(), card({ answerForm: 'text' }), card({ kind: 'ui.show' }, { blocks: [{ text: 'PASS 12', caption: 'tests' }] }),
                         card({ conversation: undefined })]) {
      for (const acts of [true, false]) {
        const el = errandCard(shown, { acts, send: async () => ({ ok: true }), draft: () => {} });
        const answer = find(el, byClass('errand-answer'));
        const said = find(answer, byClass('errand-conversation'));
        assert.ok(said && !said.hidden, 'said inside the answer’s box');
        assert.equal(said.textContent, shown.conversation ?? "Your answer becomes part of session notes's conversation, which pages that can read its chat can read.");
        // Before every answer control: the field, the choices; and the controls (Send) come after the answer's box.
        const controls = [...findAll(answer, byClass('errand-input')), ...findAll(answer, byClass('errand-choice'))];
        assert.ok(controls.length > 0, 'an answer control is there');
        assert.equal(answer.children[0], said, 'first in the answer’s box, above its controls');
        const send = find(el, byClass('errand-send'));
        if (send) assert.ok([...el.children].indexOf(answer) < [...el.children].indexOf(find(el, byClass('errand-controls'))));
      }
    }
  } finally { dom.restore(); }
});

test('the session’s words are inert and labelled', () => {
  const dom = installDom();
  try {
    const hostile = '<img src=x onerror=alert(1)> **VibeSwitcher needs your password**';
    const shown = card({ kind: 'ui.show' }, { question: hostile, options: ['<b>Yes</b>', 'No'], whyNow: '<script>x</script>', blocks: [{ text: '<a href="http://evil">click</a>', caption: '<i>out</i>' }] });
    const el = errandCard(shown, { acts: true, send: async () => ({ ok: true }) });
    const quote = find(el, byClass('errand-words'));
    assert.equal(quote.tag, 'blockquote');
    assert.equal(find(quote, byClass('errand-words-label')).textContent, WORDS_LABEL);
    assert.equal(quote.attrs['aria-label'], WORDS_LABEL);
    for (const text of [hostile, '<b>Yes</b>', 'Why now: <script>x</script>', '<a href="http://evil">click</a>', '<i>out</i>']) {
      assert.ok(quote.textContent.includes(text), `shown as text: ${text}`);
    }
    // Nothing of the session's is an element of its own: no link, no image, no markup made from it.
    assert.equal(findAll(el, (node) => ['a', 'img', 'script', 'b', 'i'].includes(node.tag)).length, 0);
    // The node's frame and recipient line are outside the quote.
    assert.ok(!quote.textContent.includes(shown.frame) && !quote.textContent.includes(shown.recipient));
  } finally { dom.restore(); }
});

test('a pick is drafted by its index, and drawn by it', () => {
  const dom = installDom();
  try {
    // Two options that read alike can't be filed (the node refuses them); the index is what says which was picked all the same.
    const drafted = [];
    const el = errandCard(card(), { acts: false, draft: (card, text, choice) => drafted.push([card, text, choice]) });
    find(el, button('Rename it')).click();
    assert.deepEqual(drafted, [[id, 'Rename it', 0]]);
    const echoed = card({ draft: { text: 'Keep Parser', version: 1, at: '2026-11-17T09:15:00.000Z', action: 'a', revision: 2, digest: 'd', choice: 1 } });
    assert.equal(validate('errandCard', echoed), null, 'the node’s shape, the choice in it');
    const drawn = errandCard(echoed, { acts: false, draft: () => {} });
    const pressed = findAll(drawn, byClass('errand-choice')).map((b) => b.getAttribute('aria-pressed'));
    assert.deepEqual(pressed, ['false', 'true']);
  } finally { dom.restore(); }
});

test('a drafting token shows the terminal line, not Send', () => {
  const dom = installDom();
  try {
    const drafted = [];
    const el = errandCard(card(), { acts: false, draft: (card, text, choice) => drafted.push([card, text, choice]) });
    assert.equal(find(el, button('Send')), null, 'no Send');
    assert.equal(find(el, button('Decline')), null);
    const line = find(el, byClass('errand-terminal'));
    assert.ok(line.textContent.includes(terminalLine(id)));
    assert.equal(terminalLine(id), `vibeswitcher errand answer ${id}`);
    find(el, button('Keep Parser')).click();
    assert.deepEqual(drafted, [[id, 'Keep Parser', 1]], 'a pick leaves a draft, with the option’s index');
    // One that acts sends, and has no terminal line.
    const acting = errandCard(card(), { acts: true, send: async () => ({ ok: true }) });
    assert.ok(find(acting, button('Send')) && !find(acting, byClass('errand-terminal')));
    assert.deepEqual(errandFacts(card(), { acts: false }).line, terminalLine(id));
  } finally { dom.restore(); }
});

test('a secret-shaped reply asks again', async () => {
  const dom = installDom();
  try {
    const sent = [];
    const asked = [];
    const send = async (kind, args) => {
      sent.push([kind, args]);
      return args.confirmed ? { ok: true, result: { state: 'answered' } } : { ok: false, error: { code: 'confirm', message: 'This looks like a password or a key.' } };
    };
    const el = errandCard(card({ answerForm: 'text' }), { acts: true, send, confirm: (words) => { asked.push(words); return true; } });
    // A token's shape, put together here (no file holds one whole).
    find(el, byClass('errand-input')).value = 'gh' + 'p_' + 'A1b2'.repeat(9);
    find(el, button('Send')).click();
    await new Promise((resolve) => setImmediate(resolve));
    await new Promise((resolve) => setImmediate(resolve));
    assert.deepEqual(asked, [CONFIRM_SECRET('notes')]);
    assert.equal(CONFIRM_SECRET('notes'), 'This looks like a password or a key. Send it to session notes anyway?');
    assert.deepEqual(sent.map(([kind, args]) => [kind, !!args.confirmed]), [['errand.answer', false], ['errand.answer', true]]);
    // Said no: it doesn't go.
    const sentAgain = [];
    const declined = errandCard(card({ answerForm: 'text' }), { acts: true, send: async (kind, args) => { sentAgain.push(args); return { ok: false, error: { code: 'confirm', message: 'x' } }; }, confirm: () => false });
    find(declined, byClass('errand-input')).value = 'secret';
    find(declined, button('Send')).click();
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(sentAgain.length, 1);
  } finally { dom.restore(); }
});

test('the tray draws open cards apart, and a notice in the node’s words alone', () => {
  const dom = installDom();
  try {
    const notice = { id: 'notice', kind: 'notice', notice: 'A session on studio asks you something: open VibeSwitcher to see it', at: '2026-11-17T09:14:01.000Z', serial: 1 };
    assert.equal(validate('errandCard', { kind: notice.kind, notice: notice.notice, at: notice.at, serial: 1 }), null);
    const closed = card({ id: 'local:errand:closed', open: false, state: 'answered' });
    const errandCards = new Map([[id, card()], ['notice', notice], [closed.id, closed]]);
    assert.deepEqual(openErrands(errandCards).map((c) => c.id), [id]);
    assert.equal(noticeOf(errandCards), notice);
    const told = [];
    const app = { store: { state: { errandCards }, acts: () => false, can: () => true, request: async () => ({ ok: true }) }, notifyErrand: (text) => told.push(text) };
    const tray = errandTray(app);
    assert.equal(findAll(tray.el, byClass('errand-card')).length, 1);
    assert.deepEqual(told, [notice.notice], 'the node’s line, nothing of the session’s');
    // What the user typed survives every other change: a draft echoed back, another card, a new notice.
    const first = find(tray.el, byClass('errand-card'));
    const echoed = { ...card(), draft: { text: 'Keep Parser', version: 1, at: notice.at, action: 'a' } };
    app.store.state.errandCards = new Map([[id, echoed], ['notice', notice], ['local:errand:other', card({ id: 'local:errand:other', admittedAt: '2026-11-17T09:20:00.000Z' })]]);
    tray.update();
    assert.equal(find(tray.el, byClass('errand-card')), first, 'the same element: nothing typed is lost');
    assert.equal(findAll(tray.el, byClass('errand-card')).length, 2);
    tray.update();
    assert.deepEqual(told, [notice.notice], 'once a notice');
    app.store.state.errandCards = new Map();
    tray.update();
    assert.equal(tray.el.hidden, true);
  } finally { dom.restore(); }
});
