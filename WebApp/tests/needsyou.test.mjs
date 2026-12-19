// What needs the user, as the Lead view says it (2026-12-05, the user's ethpq project: the lead asked three questions,
// one important and two whenever, and a held config stopped its team, while the page said "Nothing in this project
// needs you" and "Needs you 0"). The cause was the node's (no card was made: a node's lead on the Mac didn't post its
// questions, `NodeQuestionPost`); these hold the page to the rest: every open card of the lead's, whatever its priority,
// and a held config each count and show under Needs you, the hold saying what waits on it and the one action that
// settles it. Drawn on tests/fakedom.test.mjs's stand-in DOM, as tests/leadview.test.mjs draws the Lead view.
// Run: node --test WebApp/tests/needsyou.test.mjs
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
const lead = { project: P, root: ROOT, session: 'local:lead', named: null, bound: 'local:lead', replaced: [], held: 0, reportsWaiting: 0, notice: null,
  starting: false, looks: 1, questions: { open: 2, blocking: 0 }, cards: [], told: [], push: null };
const board = { project: P, root: ROOT, baseBranch: 'main', counts: { attention: 0, running: 1, waiting: 3, done: 0 }, more: 0, unreadable: null,
  tasks: [], answered: [], results: [], decisions: [] };

const question = (id, priority, text, minutes) => ({
  id: `local:card:${id}`, kind: 'question', project: P, root: ROOT, open: true, closed: null, notice: null, at: at(minutes), blocking: false, draft: null, seen: id,
  question: { id: `q-${id}`, short: id.slice(0, 8), text, options: ['Yes', 'No'], priority, whyNow: null, version: 1, revisionNote: null, proposal: null, decideBy: null,
    state: 'open', answer: null, answeredVersion: null, withdrawReason: null, task: null },
});
const MERGES = 'How should merges into main be handled?';
const WALLET = 'Which wallet should submissions be signed from?';
const held = {
  id: 'local:card:held-1', kind: 'config', project: P, root: ROOT, open: true, closed: null, notice: null, at: at(50), blocking: true, seen: 'held-1',
  config: { baseBranch: 'main', lastAccept: at(1), floor: null,
    items: [{ name: '~/.vibeswitcher/v2/node/lead/run', changedAt: at(49), size: null, hash: '9e1d4c70b2a5', change: null, outside: true, files: [], sinceAccept: 'changed', shown: 'none' }],
    guarded: [] },
};

function fakeApp(cards) {
  // The lead's `questions.open` as the node counts it: its open question and approval cards (Requests.leadValue).
  const asked = { ...lead, questions: { open: cards.filter((card) => card.open && ['question', 'approval'].includes(card.kind)).length, blocking: 0 } };
  const store = {
    state: { node: null, connection: 'live', phrase: null, pageWords: null, sessions: new Map(), leads: new Map([[P, asked]]), boards: new Map([[P, board]]),
      cards: new Map(cards.map((card) => [card.id, card])), cardKeys: new Map(), acting: new Map(), draftRefused: new Map(), plugins: null },
    acts: () => true, can: () => true, follows: () => true, watches: () => true, subscribe() {}, read: () => Promise.resolve({ ok: false }),
    request: () => Promise.resolve({ ok: true, result: {} }), act() {}, cardKey: (id) => id, draftOf: () => null, sessionDraft() {}, chatOf: () => null,
  };
  const ui = { state: { route: { name: 'project', id: P, view: 'lead', show: 'decisions', tab: 'team', task: null, open: [] } }, subscribe() {}, go() {}, setPalette() {},
    pane: () => 'chat', setPane() {}, inspectorShown: () => false, inspectorWide: () => true, toggleInspector() {} };
  return { store, ui, drawer() {} };
}
const sheet = { open() {}, close() {}, shown: () => false };

async function drawn(cards) {
  const { projectView } = await import('../js/views/project.js');
  const view = projectView(fakeApp(cards), { sheet });
  view.render();
  const dial = find(view.el, byClass('dial'));
  return { view, text: view.el.shownText, asks: Number(findAll(dial, (node) => node.tag === 'small')[0]?.textContent) };
}

test('a lead with one important and one whenever question: Needs you 2, both shown, never "Nothing in this project needs you"', async () => {
  const { text, asks } = await drawn([question('merges01', 'important', MERGES, 46), question('wallet01', 'whenever', WALLET, 47)]);
  assert.equal(asks, 2, text);
  assert.ok(!text.includes('Nothing in this project needs you'), text);
  for (const asked of [MERGES, WALLET]) assert.ok(text.includes(asked), `shown: ${asked}`);
});

test('a held config needs the user: counted, shown with what waits on it and how to settle it', async () => {
  const { view, text, asks } = await drawn([question('merges01', 'important', MERGES, 46), held]);
  assert.equal(asks, 2, text);
  assert.ok(!text.includes('Nothing in this project needs you'), text);
  assert.match(text, /Files changed in ~\/\.vibeswitcher\/v2\/node\/lead/, text);
  assert.match(text, /Until you accept, no worker, audit or merge starts in ethpq/, 'what waits on it');
  const settle = findAll(view.el, (node) => node.tag === 'button' && /Accept/.test(node.textContent)).length
    + (text.includes('vibeswitcher config accept') ? 1 : 0);
  assert.ok(settle > 0, `the accept, here or as its terminal line: ${text}`);
});

// A project's held card whose held things all belong to the home folder's card (`config.sharedHome`: the node leaves
// them to that card, which accepts them once for every project). Its own accept would clear nothing: the page leads the
// user to the home's card instead, never offers an Accept there.
const HOME = '/home/dev';
const HOME_CARD = 'local:card:home-held';
const homeCard = { id: HOME_CARD, kind: 'config', project: 'local:project:home', root: HOME, open: true, closed: null, notice: null, at: at(49), blocking: true, seen: 'home-1',
  config: { baseBranch: null, lastAccept: at(1), floor: null, holdsEvery: true, holds: null, pageMayAccept: true, summary: 'Claude Code’s settings',
    items: [{ name: '~/.claude/settings.json', changedAt: at(48), size: 1480, hash: '3b7f0e21a9c4', change: 'hooks.PostToolUse added', outside: true, files: [], sinceAccept: 'changed', shown: 'none' }],
    guarded: [] } };
const leftToHome = { ...held, id: 'local:card:ethpq-held', config: { ...held.config, items: [], pageMayAccept: true, summary: null,
  sharedHome: { names: ['~/.claude/settings.json'], card: HOME_CARD, folder: HOME } } };
const articles = (view) => findAll(view.el, (node) => node.tag === 'article' && node.classList.contains('held-config'));
const acceptIn = (node) => findAll(node, (one) => one.tag === 'button' && /^Accept/.test(one.textContent)).length;

test('a project card that leaves its held things to the home folder\'s card: no Accept that clears nothing; the home\'s card shown here, one click away', async () => {
  const { view, text } = await drawn([leftToHome, homeCard]);
  const [own, home] = ['ethpq-held', 'home-held'].map((id) => articles(view).find((node) => node.attrs?.['data-card'] === `local:card:${id}`));
  assert.ok(own, `the project's card is drawn: ${text}`);
  assert.ok(home, `the home folder's card is drawn in this project's Needs you: ${text}`);
  assert.equal(acceptIn(own), 0, `no Accept on the project's card: ${own.shownText}`);
  assert.match(own.shownText, /home folder/, own.shownText);
  assert.match(own.shownText, /~\/\.claude\/settings\.json/, 'names what the home\'s card holds');
  assert.ok(findAll(own, (one) => one.tag === 'button' && /Go to that card/.test(one.textContent)).length === 1, own.shownText);
  assert.equal(acceptIn(home), 1, `the home's card keeps its Accept: ${home.shownText}`);
});

test('the home folder\'s card not on this page: the project card says so and gives the line that shows it, no Accept', async () => {
  const { view } = await drawn([leftToHome]);
  const own = articles(view).find((node) => node.attrs?.['data-card'] === 'local:card:ethpq-held');
  assert.ok(own);
  assert.equal(acceptIn(own), 0, own.shownText);
  assert.match(own.shownText, /vibeswitcher config held \/home\/dev --long/, own.shownText);
});

test('a project card with its own held things and some left to the home\'s: its Accept stays, and it names the rest and where', async () => {
  const both = { ...leftToHome, config: { ...leftToHome.config, items: held.config.items } };
  const { view } = await drawn([both, homeCard]);
  const own = articles(view).find((node) => node.attrs?.['data-card'] === 'local:card:ethpq-held');
  assert.equal(acceptIn(own), 1, own.shownText);
  assert.match(own.shownText, /home folder/, own.shownText);
});

test('the home folder\'s card a project waits on is counted with that project, not again under This node', async () => {
  const { waitingPlaces } = await import('../js/conversation.js');
  // No question open on the lead (its `questions.open` counts question and approval cards: none here).
  const state = { leads: new Map([[P, { ...lead, questions: { open: 0, blocking: 0 } }]]), boards: new Map([[P, board]]), sessions: new Map(), cards: new Map([[leftToHome.id, leftToHome], [HOME_CARD, homeCard]]) };
  const places = waitingPlaces(state, () => false);
  assert.deepEqual(places.map((place) => [place.kind, place.count]), [['project', 2]], JSON.stringify(places));
});

test('the project card follows the home folder\'s card: drawn before it came, it says Go to that card once it is here; closed, the terminal line again', async () => {
  const { projectView } = await import('../js/views/project.js');
  const app = fakeApp([leftToHome]);
  const view = projectView(app, { sheet });
  view.render();
  const own = () => articles(view).find((node) => node.attrs?.['data-card'] === 'local:card:ethpq-held');
  const go = () => findAll(own(), (one) => one.tag === 'button' && /Go to that card/.test(one.textContent)).length;
  assert.equal(go(), 0, own().shownText);
  app.store.state.cards.set(HOME_CARD, homeCard);
  view.render();
  assert.equal(go(), 1, `the home's card came: ${own().shownText}`);
  app.store.state.cards.set(HOME_CARD, { ...homeCard, open: false, closed: 'accepted' });
  view.render();
  assert.equal(go(), 0, `the home's card closed: ${own().shownText}`);
  assert.match(own().shownText, /vibeswitcher config held \/home\/dev --long/);
});
