// The Lead view as the user saw it live on their Mac (2026-12-05, project ethpq): the lead had spoken twice and read the
// user's message, yet the default view said "Nothing has passed between you and the lead yet.", Everything held the
// lead's two lines cut short and not the user's message, and nothing said where the lead's answer to it was. Drawn on
// tests/fakedom.test.mjs's stand-in DOM, as tests/leadview.test.mjs draws the Lead view.
// Run: node --test WebApp/tests/seenlive.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import { installDom, find, findAll, byClass } from './fakedom.test.mjs';

process.env.TZ = 'UTC';
installDom();
await import('../js/i18n.js');
globalThis.matchMedia = () => ({ matches: false, addEventListener() {} });

const P = 'local:project:ethpq';
const ROOT = '/home/dev/projects/ethpq';
const at = (minutes) => new Date(Date.UTC(2026, 11, 5, 12, minutes)).toISOString();
// The lead's two lines as the user's screenshot showed them cut ("…other…"): here whole, past every cut the page had.
const PLAN = 'Three tracks now: smallest signature size, the encoder width, and the gas cost cut; other ideas wait until one of these lands, '
  + 'so the team stays small while the machine is this loaded, and each track reports a number the bench can compare.';
const RULE = 'Nothing gets posted, signed, or sent to outside sites or repos without your approval for each one.';
const ASKED = 'tell me what your plan is';
// Written into board.json, which any session can write: never shown as the lead's answer.
const REPLY = 'The plan: the bench first (a Lean project, a rule checker, an upstream ledger), then the three tracks above, one worker each.';

const leadOf = (more = {}) => ({ project: P, root: ROOT, session: 'local:lead', named: null, bound: 'local:lead', replaced: [], held: 0, reportsWaiting: 0,
  notice: null, starting: false, looks: 1, questions: { open: 0, blocking: 0 }, cards: [], told: [], push: null, ...more });
const boardOf = (more = {}) => ({ project: P, root: ROOT, baseBranch: 'main', counts: { attention: 0, running: 1, waiting: 3, done: 0 }, more: 0, unreadable: null,
  tasks: [], answered: [], results: [], decisions: [], ...more });

function fakeApp({ route, lead, board, requests = [] }) {
  const store = {
    state: { node: null, connection: 'live', phrase: null, pageWords: null, sessions: new Map([['local:lead', { id: 'local:lead', status: 'working', agent: 'claude', role: 'lead' }]]),
      leads: new Map([[P, lead]]), boards: new Map([[P, board]]), cards: new Map(), cardKeys: new Map(), acting: new Map(), draftRefused: new Map(), plugins: null },
    acts: () => true, can: () => true, follows: () => true, watches: () => true, subscribe() {}, read: () => Promise.resolve({ ok: false }),
    request: (kind, args, action) => { requests.push({ kind, args, action }); return Promise.resolve({ ok: true, result: { delivery: 'in its inbox' } }); },
    act() {}, cardKey: (id) => id, draftOf: () => null, sessionDraft() {}, chatOf: () => null,
  };
  const ui = { state: { route }, subscribe() {}, go() {}, setPalette() {}, pane: () => 'chat', setPane() {}, inspectorShown: () => false, inspectorWide: () => true, toggleInspector() {} };
  return { store, ui, drawer() {} };
}
const sheet = { open() {}, close() {}, shown: () => false };
const route = (show = 'decisions') => ({ name: 'project', id: P, view: 'lead', show, tab: 'team', task: null, open: [] });

async function drawn({ show = 'decisions', lead = leadOf(), board = boardOf(), requests } = {}) {
  const { projectView } = await import('../js/views/project.js');
  const view = projectView(fakeApp({ route: route(show), lead, board, requests }), { sheet });
  view.render();
  return { view, col: find(view.el, byClass('col')) };
}
// Where each text first shows in the conversation's column (-1: nowhere).
const placeOf = (col, text) => col.shownText.indexOf(text);

const spoken = () => ({
  lead: leadOf({ told: [{ action: 'a1b2c3d4-0000-4000-8000-000000000001', at: at(46), delivered: at(48), text: ASKED }] }),
  board: boardOf({
    decisions: [
      { id: 'd2', at: at(47), text: PLAN, why: 'The bench needs the three numbers first.', summary: null },
      { id: 'd1', at: at(45), text: RULE, why: 'The user’s standing rule.', summary: null },
    ],
    replies: [{ id: 'r1', text: REPLY, at: at(49) }],
  }),
});

for (const show of ['decisions', 'all']) {
  test(`symptoms 2 and 4 (${show}): the lead's lines whole and the user's message, in order; not "Nothing has passed"; nothing of board.json's as the lead's answer`, async () => {
    const { col } = await drawn({ show, ...spoken() });
    const text = col.shownText;
    assert.ok(!text.includes('Nothing has passed between you and the lead yet'), `the empty line where lines are: ${text}`);
    for (const said of [RULE, PLAN, ASKED]) assert.ok(placeOf(col, said) >= 0, `shown whole: “${said}” in ${text}`);
    assert.equal(placeOf(col, REPLY), -1, `board.json's text is never the lead's answer: ${text}`);
    // Said at 12:45, 12:46 and 12:47.
    const order = [RULE, ASKED, PLAN].map((said) => placeOf(col, said));
    assert.deepEqual([...order].sort((a, b) => a - b), order, 'in the order they were said');
  });
}

test('symptom 4: a message the lead has read says when, and where its answer is, one click away; one on its way says so', async () => {
  const { view, col } = await drawn(spoken());
  assert.match(col.shownText, /Read by the lead 12:48/, col.shownText);
  const link = find(col, byClass('said-answer'));
  assert.ok(link, col.shownText);
  assert.match(link.textContent, /The lead’s answer is in its chat/);
  assert.equal(link.attrs.href, '#/s/local%3Alead');
  assert.ok(view.el, 'drawn');
  const waiting = spoken();
  waiting.lead.told[0].delivered = null;
  const again = await drawn(waiting);
  assert.match(again.col.shownText, /reads it at its next step/, again.col.shownText);
  assert.equal(find(again.col, byClass('said-answer')), null, 'no answer to point to before the lead reads it');
});

test('symptom 4: the dial counts the conversation at its default level', async () => {
  const { view } = await drawn(spoken());
  const dial = find(view.el, byClass('dial'));
  const counts = findAll(dial, (node) => node.tag === 'small').map((node) => node.textContent);
  assert.ok(counts.length >= 2 && Number(counts[1]) >= 3, `Decisions and results counts the lead's lines and the user's: ${counts}`);
});

test('"Nothing has passed between you and the lead yet." only when nothing has', async () => {
  const { col } = await drawn();
  assert.match(col.shownText, /Nothing has passed between you and the lead yet/);
  const told = await drawn({ lead: leadOf({ told: [{ action: 'a1b2c3d4-0000-4000-8000-000000000002', at: at(46), delivered: null, text: ASKED }] }) });
  assert.ok(!told.col.shownText.includes('Nothing has passed'), told.col.shownText);
  assert.ok(told.col.shownText.includes(ASKED), told.col.shownText);
});

test('a message sent from this tab shows once, also when the node tells it back', async () => {
  const requests = [];
  const lead = leadOf();
  const { view, col } = await drawn({ lead, requests });
  const box = find(view.el, byClass('lead-box'));
  const input = find(box, (node) => node.tag === 'textarea');
  input.value = ASKED;
  input.dispatch('input');
  box.dispatch('submit');
  await new Promise((resolve) => setImmediate(resolve));
  const tell = requests.find((one) => one.kind === 'tell');
  assert.ok(tell, `sent: ${JSON.stringify(requests)}`);
  lead.told = [{ action: tell.action || 'a1b2c3d4-0000-4000-8000-000000000003', at: at(46), delivered: null, text: ASKED }];
  view.render();
  assert.equal(col.shownText.split(ASKED).length - 1, 1, col.shownText);
});

test('a message sent from one tab shows in another tab on the same lead, once in each, with its words and its read time', async () => {
  const { projectView } = await import('../js/views/project.js');
  const requests = [];
  const sending = { lead: leadOf(), board: boardOf() };
  const watching = { lead: leadOf(), board: boardOf() };
  const a = projectView(fakeApp({ route: route(), lead: sending.lead, board: sending.board, requests }), { sheet });
  const b = projectView(fakeApp({ route: route(), lead: watching.lead, board: watching.board }), { sheet });
  a.render();
  b.render();
  const box = find(a.el, byClass('lead-box'));
  const input = find(box, (node) => node.tag === 'textarea');
  input.value = ASKED;
  input.dispatch('input');
  box.dispatch('submit');
  await new Promise((resolve) => setImmediate(resolve));
  const tell = requests.find((one) => one.kind === 'tell');
  assert.ok(tell, `sent: ${JSON.stringify(requests)}`);
  // The node's mark of it, with the user's words, reaches every page reading the lead; the lead then reads it.
  const mark = { action: tell.action || 'a1b2c3d4-0000-4000-8000-000000000004', at: at(46), delivered: at(48), text: ASKED };
  sending.lead.told = [mark];
  watching.lead.told = [{ ...mark }];
  a.render();
  b.render();
  for (const [name, view] of [['the tab that sent it', a], ['the other tab', b]]) {
    const col = find(view.el, byClass('col'));
    assert.equal(col.shownText.split(ASKED).length - 1, 1, `${name}: ${col.shownText}`);
    assert.match(col.shownText, /Read by the lead 12:48/, `${name}: ${col.shownText}`);
  }
});

test('a message whose tell is still waiting on its reply shows once: the node\'s line, not the tab\'s own note too', async () => {
  const { projectView } = await import('../js/views/project.js');
  const requests = [];
  const lead = leadOf();
  const app = fakeApp({ route: route(), lead, board: boardOf(), requests });
  // The node answers a tell when the lead takes its first word or at its bound (15 s): here, not yet.
  app.store.request = (kind, args, action) => { requests.push({ kind, args, action }); return new Promise(() => {}); };
  const view = projectView(app, { sheet });
  view.render();
  const box = find(view.el, byClass('lead-box'));
  const input = find(box, (node) => node.tag === 'textarea');
  input.value = ASKED;
  input.dispatch('input');
  box.dispatch('submit');
  const tell = requests.find((one) => one.kind === 'tell');
  assert.ok(tell, `sent: ${JSON.stringify(requests)}`);
  // The node's mark, with the words, comes at once.
  lead.told = [{ action: tell.action, at: at(46), delivered: null, text: ASKED }];
  view.render();
  const col = find(view.el, byClass('col'));
  assert.equal(col.shownText.split(ASKED).length - 1, 1, col.shownText);
});

test('the lead\'s answer the node keeps (its sealed post) shows under the message as the lead\'s, whole, and the chat link gives way to it', async () => {
  const seen = spoken();
  seen.lead.replies = [{ id: 'r1', text: REPLY, at: at(49) }];
  const { col } = await drawn(seen);
  const text = col.shownText;
  assert.ok(placeOf(col, ASKED) >= 0 && placeOf(col, REPLY) > placeOf(col, ASKED), `under the message: ${text}`);
  const line = find(col, byClass('kind-reply'));
  assert.ok(line, text);
  assert.match(line.shownText, /^The lead: /, line.shownText);
  assert.equal(find(col, byClass('said-answer')), null, 'no chat link once its answer is here');
  // One that came before the message doesn't answer it: the link stays.
  const before = spoken();
  before.lead.replies = [{ id: 'r0', text: 'An earlier word.', at: at(44) }];
  const again = await drawn(before);
  assert.ok(find(again.col, byClass('said-answer')), again.col.shownText);
});

test('a question the lead withdrew because of the user\'s message stays at the default level; one overtaken is left to Everything', async () => {
  // As the board's value carries them (`answered`: answered and withdrawn questions, the reason in `why`).
  const question = (id, text, why, minutes) => ({ id, text, state: 'withdrawn', why, at: at(minutes), answer: null, version: 1 });
  const board = boardOf({ answered: [
    question('q-merges', 'How should merges into main be handled?', 'Answered by your message: audit first.', 40),
    question('q-old', 'Use the old ledger?', 'Overtaken: the new ledger landed.', 41),
  ] });
  const { col } = await drawn({ board });
  assert.ok(col.shownText.includes('How should merges into main be handled?'), col.shownText);
  assert.ok(!col.shownText.includes('Use the old ledger?'), col.shownText);
  const all = await drawn({ show: 'all', board });
  assert.ok(all.col.shownText.includes('Use the old ledger?'), all.col.shownText);
});

test('the chat link says where an answer is for each read message: an answer posted between its read and the next message\'s answers it, not the next one', async () => {
  const lead = leadOf({ told: [
    { action: 'a1b2c3d4-0000-4000-8000-0000000000a1', at: at(1), delivered: at(2), text: 'first message' },
    { action: 'a1b2c3d4-0000-4000-8000-0000000000b2', at: at(4), delivered: at(6), text: 'second message' },
  ], replies: [{ id: 'r-a', text: 'Answer to the first.', at: at(5) }] });
  const { col } = await drawn({ lead });
  const notes = findAll(col, (node) => node.classList?.contains('said-msg'));
  const linkIn = (text) => !!find(notes.find((note) => note.shownText.includes(text)), byClass('said-answer'));
  assert.equal(linkIn('first message'), false, 'answered at 12:05, after its read at 12:02 and before the second was read');
  assert.equal(linkIn('second message'), true, 'read at 12:06, no answer after: its answer is in the chat');
});

test('a withdrawn question shows at the default level when the lead had just read a message of the user\'s, not when the user wrote after it', async () => {
  const withdrawn = (id, text, why, minutes) => ({ id, text, state: 'withdrawn', why, at: at(minutes), answer: null, version: 1 });
  const board = boardOf({ answered: [
    withdrawn('q-settled', 'How should merges into main be handled?', 'Settled: audit first.', 32),
    withdrawn('q-old', 'Use the old ledger?', 'Overtaken: the new ledger landed.', 10),
  ] });
  const lead = leadOf({ told: [{ action: 'a1b2c3d4-0000-4000-8000-0000000000c3', at: at(29), delivered: at(30), text: 'audit first, then merge' }] });
  const { col } = await drawn({ lead, board });
  assert.ok(col.shownText.includes('How should merges into main be handled?'), `withdrawn 2 minutes after the lead read the user: ${col.shownText}`);
  assert.ok(!col.shownText.includes('Use the old ledger?'), `withdrawn before the user wrote: ${col.shownText}`);
});
