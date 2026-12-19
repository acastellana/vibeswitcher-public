// A first project on a fresh node from the page alone (the first-use findings of 2026-11-29): F4 the Goal box's room,
// F6 the quiet project's words where the page starts its lead, F8 a lead whose turn failed, F10 a lead at work, F12 a
// session the node didn't start, F13 a question's line that keeps `.tools/`. On tests/fakedom.test.mjs's stand-in DOM.
// Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { installDom, find, findAll, byClass } from './fakedom.test.mjs';

installDom();
globalThis.matchMedia = () => ({ matches: false, addEventListener() {} });
const { setLanguage, t, TABLES } = await import('../js/i18n.js');
const { leadTurn, questionHead, contextOf } = await import('../js/conversation.js');
const { leadTurnLine, plainLeadError } = await import('../js/leadwords.js');
const { projectLine } = await import('../js/views/left.js');
const { newLeadForm, newProjectForm } = await import('../js/views/drive.js');
const { createStore } = await import('../js/store.js');
const CSS = readFileSync(new URL('../style.css', import.meta.url), 'utf8');

const P = 'local:project:site';
const ROOT = '/home/dev/projects/example-site';
const SID = 'local:lead-1';
const leadWith = (turn) => ({ project: P, root: ROOT, session: SID, named: null, bound: SID, replaced: [], held: 0, reportsWaiting: 0, notice: null,
  starting: false, looks: 1, questions: { open: 0, blocking: 0 }, cards: [], told: [], ...(turn ? { turn } : {}) });
const sessions = (status = 'idle', detail = null) => new Map([[SID, { id: SID, status, detail, hosted: true, role: 'lead' }]]);

test('F8: a lead whose last turn failed says so, in plain words, and before anything else moves', () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const error = 'Please run /login · API Error: 401 {"type":"error"}';
    const turn = leadTurn(leadWith({ state: 'apiError', doing: null, error, since: null }), sessions('done'));
    assert.equal(turn.state, 'failed');
    const line = leadTurnLine(turn, 'devbox');
    assert.equal(line.words, t('ltFailed'));
    assert.equal(line.detail, t('ltErrSignIn', { node: 'devbox' }), 'a 401 is "not signed in", named for the node');
    assert.equal(line.title, error, 'the error itself, whole, on hover');
    assert.equal(line.tone, 'blocked');
    // The left column's line: the failure, not "quiet", even with a task in motion.
    assert.deepEqual(projectLine({ waiting: 0, board: null, motion: 1, lead: leadWith(), live: true, turn }), { words: t('ltFailed'), tone: 'blocked' });
    // The too-old CLI of F17, and an error it doesn't know (said as it is, cut).
    assert.equal(plainLeadError('API Error: 400 Claude Code 2.1.183 does not support this model; version 2.1.280 or newer is required', 'devbox'),
      t('ltErrTooOld', { node: 'devbox', have: '2.1.183', need: '2.1.280' }));
    assert.equal(plainLeadError('something odd', 'devbox'), t('ltErrOther', { error: 'something odd' }));
  }
  setLanguage('en');
});

test('F10: a lead at work is working, with what it does, and is counted as moving; it is quiet only when it isn’t', () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const turn = leadTurn(leadWith({ state: 'working', doing: 'Reading Sources/App.swift', error: null, since: '2026-11-29T10:00:00Z' }), sessions('working'));
    assert.deepEqual(leadTurnLine(turn, 'devbox'), { words: t('ltWorking'), detail: 'Reading Sources/App.swift', tone: 'working', live: true });
    assert.deepEqual(projectLine({ waiting: 0, board: null, motion: 0, lead: leadWith(), live: true, turn }), { words: t('ltWorking'), tone: 'working' });
    // A node before `turn`: the lead session's own status says it works.
    const older = leadTurn(leadWith(), sessions('working', 'Running swift test'));
    assert.equal(older.state, 'working');
    assert.equal(older.doing, 'Running swift test');
    // Finished its turn, or no live lead session: nothing to say, and the project is quiet as before.
    const idle = leadTurn(leadWith({ state: 'idle', doing: null, error: null, since: null }), sessions('idle'));
    assert.equal(leadTurnLine(idle, 'devbox'), null);
    assert.equal(projectLine({ waiting: 0, board: null, motion: 0, lead: leadWith(), live: true, turn: idle }).words, t('quiet'));
    assert.equal(leadTurn(leadWith({ state: 'working' }), new Map()).state, null, 'no live session: no turn shown');
  }
  setLanguage('en');
});

test('F8, F10: the project view draws the lead’s line under the team strip, and the team column says it in place of “Nothing is moving”', async () => {
  setLanguage('en');
  const { projectView } = await import('../js/views/project.js');
  const { rightColumn } = await import('../js/views/right.js');
  const board = { project: P, root: ROOT, baseBranch: 'main', counts: {}, more: 0, unreadable: null, tasks: [], answered: [], results: [], decisions: [] };
  for (const [turn, words, tone] of [[{ state: 'working', doing: 'Reading README.md', error: null, since: null }, t('ltWorking'), 'tone-working'],
    [{ state: 'apiError', doing: null, error: 'API Error: 401', since: null }, t('ltFailed'), 'tone-blocked']]) {
    const store = {
      state: { node: { machine: { name: 'devbox', system: 'linux' } }, connection: 'live', phrase: null, pageWords: null, sessions: sessions(turn.state === 'working' ? 'working' : 'done'),
        leads: new Map([[P, leadWith(turn)]]), boards: new Map([[P, board]]), cards: new Map(), cardKeys: new Map(), acting: new Map(), draftRefused: new Map(), plugins: null },
      acts: () => true, can: () => true, follows: () => true, watches: () => true, subscribe() {}, read: () => Promise.resolve({ ok: false }),
      request: () => Promise.resolve({ ok: true, result: {} }), act() {}, cardKey: (id) => id, draftOf: () => null, sessionDraft() {}, chatOf: () => null,
    };
    const route = { name: 'project', id: P, view: 'lead', show: 'decisions', tab: 'team', task: null, open: [] };
    const app = { store, ui: { state: { route }, subscribe() {}, go() {}, setPalette() {}, pane: () => 'chat', setPane() {}, inspectorShown: () => false, inspectorWide: () => true, toggleInspector() {} }, drawer() {} };
    const view = projectView(app, { sheet: { open() {}, close() {}, shown: () => false } });
    view.render();
    const now = find(view.el, byClass('lead-now'));
    assert.equal(now.hidden, turn.state === 'apiError');
    const status = now.hidden ? find(view.el, byClass('big')) : now;
    assert.ok(now.classList.contains(tone), `${turn.state}: ${tone}`);
    assert.ok(status.shownText.includes(words), `${turn.state}: “${words}”`);
    if (rightColumn) {
      const right = rightColumn(app, { sheet: { open() {}, close() {}, shown: () => false } });
      right.render?.();
      const said = right.el.shownText;
      assert.ok(said.includes(words), `the team column: “${words}”`);
      assert.ok(!said.includes(t('nothingMoving')), 'never “Nothing is moving” beside a lead that works or stopped');
    }
  }
});

test('F4: the Goal box of Start lead and New project has room for a paragraph and grows', () => {
  setLanguage('en');
  const store = createStore({ later: () => () => {} });
  store.setKinds(['lead', 'project.new'], null, ['read', 'draft', 'watch', 'act']);
  const app = { store, ui: { state: { route: { name: 'new' } }, go() {}, subscribe() {} }, later: () => () => {} };
  for (const form of [newLeadForm(app), newProjectForm(app)]) {
    const goal = find(form.el, (node) => node.tag === 'textarea' && node.classList.contains('lead-goal'));
    assert.ok(Number(goal.attrs.rows) >= 6, `rows ${goal.attrs.rows}`);
  }
  assert.match(CSS, /textarea\.answer-input\.lead-goal \{[^}]*min-height: 9em;[^}]*resize: vertical;/);
});

test('F6: a quiet project whose lead the page starts says “Start it again here”, never “from a terminal”, above its buttons', () => {
  for (const code of ['en', 'es']) {
    assert.ok(TABLES[code].quietWordsActs && !/terminal/i.test(TABLES[code].quietWordsActs), `${code}: the page's words`);
    assert.match(TABLES[code].quietWords, /terminal/i, `${code}: the terminal's words stay for a page that doesn't act`);
  }
});

test('F13: a question’s line keeps a dot inside a word (`.tools/`), and its context keeps the rest', () => {
  const text = 'I found the scripts under `.tools/`, not `scripts/`. Should the workers keep the helpers in `.tools/`, or move them to `scripts/`?';
  const head = questionHead(text);
  assert.equal(head, 'Should the workers keep the helpers in .tools/, or move them to scripts/?');
  assert.ok(!head.startsWith('Tools/'));
  assert.equal(contextOf(text, head), 'I found the scripts under .tools/, not scripts/.');
  assert.equal(questionHead('Use e.g. v2.1.3 here, as the lead suggested before?'), 'Use e.g. v2.1.3 here, as the lead suggested before?');
});

test('F12: a claude in a terminal the node didn’t start (ssh) is counted apart from the node’s own sessions', async () => {
  const { leftColumn } = await import('../js/views/left.js');
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const store = {
      state: { node: { machine: { name: 'devbox', system: 'linux' } }, connection: 'live', phrase: null, pageWords: null,
        sessions: new Map([['local:ssh', { id: 'local:ssh', status: 'idle', hosted: false, role: null, terminal: 'pts/2', cwd: '/home/dev' }]]),
        leads: new Map(), boards: new Map(), cards: new Map(), cardKeys: new Map(), acting: new Map(), draftRefused: new Map(), plugins: null },
      acts: () => true, can: () => true, follows: () => true, watches: () => true, subscribe() {}, read: () => Promise.resolve({ ok: false }),
      request: () => Promise.resolve({ ok: true, result: {} }), act() {}, cardKey: (id) => id,
    };
    const left = leftColumn({ store, ui: { state: { route: { name: 'project', id: 'none' } }, subscribe() {}, go() {} } }, { brief() {} });
    left.render();
    const count = find(left.el, byClass('place-count'));
    assert.equal(count.textContent, `${t('frOwnNone')} · ${t('owElsewhere', { n: 1 })}`, 'none of the node’s, one elsewhere');
    store.state.sessions.set('local:mine', { id: 'local:mine', status: 'idle', hosted: true, role: null, cwd: '/home/dev/x' });
    left.render();
    assert.equal(count.textContent, `${t('owCount', { n: 1 })} · ${t('owElsewhere', { n: 1 })}`);
  }
  setLanguage('en');
});

test('F22: a project whose lead the node’s restart ended stays listed, says so, and its page offers Resume and Start fresh where the node kept its conversation, else one start', async () => {
  const { projectView } = await import('../js/views/project.js');
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const kept = { ...leadWith(), session: null, endedByRestart: '2026-11-29T10:00:00Z', resumable: true };
    for (const lead of [kept, { ...kept, resumable: false }]) {
    assert.deepEqual(projectLine({ waiting: 0, board: null, motion: 0, lead, live: false, turn: leadTurn(lead, new Map()) }), { words: t('ltRestartEnded'), tone: 'quiet' });
    const store = {
      state: { node: { home: '/home/dev', machine: { name: 'devbox', system: 'linux' } }, connection: 'live', phrase: null, pageWords: null, sessions: new Map(),
        leads: new Map([[P, lead]]), boards: new Map(), cards: new Map(), cardKeys: new Map(), acting: new Map(), draftRefused: new Map(), plugins: null },
      acts: () => true, can: () => true, follows: () => true, watches: () => true, subscribe() {}, read: () => Promise.resolve({ ok: false }),
      request: () => Promise.resolve({ ok: true, result: {} }), act() {}, cardKey: (id) => id, draftOf: () => null, sessionDraft() {}, chatOf: () => null,
    };
    const route = { name: 'project', id: P, view: 'lead', show: 'decisions', tab: 'team', task: null, open: [] };
    const app = { store, ui: { state: { route }, subscribe() {}, go() {}, setPalette() {}, pane: () => 'chat', setPane() {}, inspectorShown: () => false, inspectorWide: () => true, toggleInspector() {} }, drawer() {} };
    const view = projectView(app, { sheet: { open() {}, close() {}, shown: () => false } });
    view.render();
    const quiet = find(view.el, byClass('quiet-block'));
    assert.equal(quiet.hidden, false);
    assert.ok(quiet.shownText.includes(t('quietRestart', { time: '' }).split('(')[0]), quiet.shownText);
    assert.ok(!quiet.shownText.includes(t('quietNote')), 'no terminal note above buttons that start it here (F6)');
    const { button } = await import('./fakedom.test.mjs');
    if (lead.resumable) {
      assert.ok(find(quiet, button(t('acResumeLead'))) && find(quiet, button(t('acFreshLead'))), 'Resume and Start fresh, as buttons');
    } else {
      // 2026-12-06: "Start it again in its conversation" was offered with no conversation kept, and failed.
      assert.equal(find(quiet, button(t('acResumeLead'))), null, 'no conversation kept: no reopen offered');
      assert.ok(find(quiet, button(t('acStartLead'))), 'one start, fresh');
      assert.equal(find(quiet, button(t('acFreshLead'))), null);
      assert.ok(quiet.shownText.includes(t('quietWordsFresh').slice(0, 40)), quiet.shownText);
    }
    }
  }
  setLanguage('en');
});
