// No state on the page is a colour or a bare word without its reason (the one-glance slice, 2026-12-05). This walks
// the vocabulary (js/glance.js's taskNow, over every task status and the node's variants of it) and then the real
// views over a board with a task in every state: the Team tab's rows and each task's card, the roadmap, the team strip,
// the lead's line, the left column (the machine line, the project rows) and the Network page.
//
// What counts as what here:
// - A state of one thing (a task, the lead, the machine) is drawn as its word and, beside it, its line: on what it
//   works or waits, why it is held or blocked. A task's row: `.task-state` (the word) and `.task-why` (the line), or the
//   held group's one `.held-why` above the rows that share it. A roadmap row: its state's word and a note after it.
// - A count over several things (the team strip's "3 on hold", a project row's "2 in motion", the ring beside it) is
//   an aggregate: its colour comes with its number and its word, never alone; its reasons are a click away.
// - Any element with a colour class (`tone-…`, `tone-text-…`) carries words of its own or sits in a row that does.
// Run: node --test WebApp/tests/glancewalk.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import { installDom, find, findAll, byClass } from './fakedom.test.mjs';

installDom();
globalThis.matchMedia = () => ({ matches: false, addEventListener() {} });
const { setLanguage, t } = await import('../js/i18n.js');
const { taskNow, STATES } = await import('../js/glance.js');
const { createStore } = await import('../js/store.js');
const { createMock } = await import('../js/mock.js');

const SITE = 'local:project:Zx3kQ0aVtLmN';
// The mock's `?today` snapshot (as tests/oneglance.test.mjs takes it), applied to a real store.
async function todayStore() {
  const snapshot = await new Promise((resolve) => {
    createMock({ apply: resolve, setKinds() {}, setConnection() {}, chatSnapshot() {}, chatOps() {} }, { still: true, today: true }).start();
  });
  const store = createStore();
  store.apply(snapshot);
  return store;
}
const appOver = (store, route) => ({ store, ui: { state: { route }, subscribe() {}, go() {}, setPalette() {}, pane: () => 'chat', setPane() {},
  inspectorShown: () => false, inspectorWide: () => true, toggleInspector() {} }, drawer() {} });
const leadRoute = (more = {}) => ({ name: 'project', id: SITE, view: 'lead', show: 'decisions', tab: 'team', task: null, open: [], ...more });

const iso = (minutes) => new Date(Date.now() - minutes * 60000).toISOString();
// One task of each status and of each way the node words one, as BoardValue.task sends them.
function everyState() {
  const base = (slug, status, more = {}) => ({ id: slug, slug, title: `Task ${slug}`, status, since: iso(9), worker: null, verifier: null, branch: null, after: [], blocker: null,
    merged: null, summary: null, line: null, review: 'none', position: 0, createdAt: iso(90), startedAt: status === 'planned' ? null : iso(60), attempts: 1, budgetMin: null,
    overBudget: false, audit: null, checkpoint: null, group: null, state: null, ...more });
  return [
    base('w-bare', 'running', { group: 'running', state: 'Working' }),
    base('w-said', 'running', { group: 'running', state: 'Working', summary: 'Writing the form’s tests' }),
    base('w-stalled', 'running', { group: 'attention', state: 'Stalled', line: 'No output for 20 minutes' }),
    base('w-asks', 'running', { group: 'attention', state: 'Waits on lead', line: 'The worker asked the lead something.' }),
    base('r-audit', 'review', { group: 'running', state: 'In review', line: 'Checking the work' }),
    base('r-ready', 'review', { group: 'running', state: 'Ready to merge' }),
    base('b-bare', 'blocked', { group: 'attention', state: 'Blocked' }),
    base('b-said', 'blocked', { group: 'attention', state: 'Blocked', blocker: 'The API key expired.', line: 'The API key expired.' }),
    base('b-after', 'blocked', { group: 'attention', state: 'Blocked', after: ['w-said'], line: 'Waits on Task w-said' }),
    base('h-held', 'blocked', { group: 'waiting', state: 'On hold', hold: { by: 'lead', why: 'Not before the launch.', since: iso(30) }, line: 'Not before the launch.' }),
    base('p-next', 'planned', { group: 'waiting', state: 'Queued' }),
    base('p-after', 'planned', { group: 'waiting', state: 'Queued', after: ['w-said'] }),
    base('k-kept', 'kept', { group: 'waiting', state: 'Kept', line: 'An experiment the user keeps unmerged' }),
    base('f-said', 'failed', { group: 'attention', state: 'Failed', line: 'Its tests failed twice.' }),
    base('f-bare', 'failed', { group: 'attention', state: 'Failed' }),
    base('d-done', 'done', { group: 'done', state: 'Merged', merged: { commit: 'abc1234', at: iso(5), tested: true } }),
    base('d-folded', 'folded', { group: 'done', state: 'Folded', line: 'Folded into Task w-said' }),
    base('d-dropped', 'abandoned', { group: 'done', state: 'Abandoned', line: 'No longer wanted' }),
    base('d-reverted', 'reverted', { group: 'done', state: 'Reverted', line: 'It broke the build' }),
  ];
}

test('the vocabulary: every task, in every status the node sends, has a word and a line that says more than the word, in English and Spanish', () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const tasks = everyState();
    const titles = Object.fromEntries(tasks.map((one) => [one.slug, one.title]));
    for (const task of tasks) {
      const now = taskNow(task, { titles });
      assert.ok(STATES[now.state], `${code} ${task.slug}: ${now.state} is one of the states`);
      assert.ok(now.word && now.line, `${code} ${task.slug}: ${JSON.stringify(now)}`);
      assert.notEqual(now.line.trim(), now.word.trim(), `${code} ${task.slug}: its line isn't its word again`);
      assert.ok(!/undefined|null|\{\w+\}/.test(now.word + now.line), `${code} ${task.slug}: ${now.word} · ${now.line}`);
    }
  }
  setLanguage('en');
});

async function storeWithEveryState() {
  const store = await todayStore();
  const board = store.state.boards.get(SITE);
  board.tasks = [...board.tasks, ...everyState().map((task, position) => ({ ...task, position: 100 + position }))];
  board.goals = [];
  return store;
}

// The text of an element and of its row: the closest ancestor that is a row of its kind.
const rowOf = (node, classes) => {
  for (let at = node; at; at = at.parentNode) if (classes.some((name) => at.classList?.contains(name))) return at;
  return null;
};
// Every coloured element drawn (shown) under `el`.
const toned = (el) => findAll(el, (node) => !node.hidden && (node.classList?.names || []).some((name) => /^tone-/.test(name)));

test('the Team tab: every task row says its state and its reason; every card says on what it waits and what unblocks it', async () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const store = await storeWithEveryState();
    const { rightColumn } = await import('../js/views/right.js');
    const view = rightColumn(appOver(store, leadRoute()));
    view.render();
    const rows = findAll(view.el, byClass('task-row2'));
    assert.ok(rows.length >= 12, `${code}: ${rows.length} rows`);
    for (const row of rows) {
      const word = find(row, byClass('task-state'));
      const why = find(row, byClass('task-why'));
      assert.ok(word?.textContent, `${code}: a row with no state word: ${row.shownText}`);
      const held = word.dataset.state === 'hold' && find(view.el, byClass('held-why'))?.textContent;
      assert.ok(why?.textContent || held, `${code}: "${word.textContent}" with no reason: ${row.shownText}`);
    }
    for (const el of toned(view.el)) assert.ok(rowOf(el, ['task-row2', 'lead-now', 'col-note'])?.shownText.trim() || el.shownText.trim(), `${code}: a colour alone`);
    // Each blocked or held task's card: on what, and the one thing that unblocks it.
    for (const slug of ['b-bare', 'b-said', 'b-after', 'h-held']) {
      const card = rightColumn(appOver(store, leadRoute({ task: slug })));
      card.render();
      const said = find(card.el, byClass('tdet')).shownText;
      assert.ok(said.includes(t('unblocksIt')), `${code} ${slug}: ${said}`);
    }
  }
  setLanguage('en');
});

test('the roadmap and the team strip: every row its state and a note; every count its number and its word', async () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const store = await storeWithEveryState();
    const { projectView } = await import('../js/views/project.js');
    const view = projectView(appOver(store, { ...leadRoute(), view: 'roadmap', open: ['queue'] }), { sheet: { open() {}, close() {}, shown: () => false } });
    view.render();
    const rows = findAll(view.el, byClass('road-row'));
    assert.ok(rows.length >= 12, `${code}: ${rows.length} roadmap rows`);
    for (const row of rows) {
      const small = find(row, (node) => node.tag === 'small')?.textContent || '';
      const note = find(row, byClass('road-note'))?.textContent || '';
      const [, ...after] = small.split(' · ');
      assert.ok(note.trim() || after.join('').trim(), `${code}: a bare state on the roadmap: ${row.shownText}`);
    }
    for (const part of findAll(view.el, byClass('strip-part'))) assert.match(part.shownText, /\d+\s+\p{L}/u, `${code}: a count with its word`);
    for (const el of toned(view.el)) {
      assert.ok(rowOf(el, ['road-row', 'strip-part', 'lead-now', 'goal-row'])?.shownText.trim() || el.shownText.trim(), `${code}: a colour alone`);
    }
  }
  setLanguage('en');
});

test('the left column and Network: the machine line says what waits and why; nothing coloured without its words', async () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const store = await storeWithEveryState();
    const { leftColumn } = await import('../js/views/left.js');
    const left = leftColumn(appOver(store, leadRoute()), { brief() {} });
    left.render();
    const hold = find(left.el, byClass('node-room-hold'));
    assert.ok(!hold.hidden && /:\s*\S/.test(hold.textContent), `${code}: what waits, and why: ${hold.textContent}`);
    for (const row of findAll(left.el, (node) => node.tag === 'a' && node.classList.contains('project'))) {
      assert.ok(find(row, byClass('project-line')).textContent.trim(), `${code}: a project's ring with no words`);
    }
    for (const el of toned(left.el)) assert.ok(rowOf(el, ['project', 'summary-line', 'node-id'])?.shownText.trim() || el.shownText.trim(), `${code}: a colour alone in the left column`);
    const { networkView } = await import('../js/views/network.js');
    const network = networkView(appOver(store, { name: 'network' }));
    network.render?.();
    for (const el of toned(network.el)) assert.ok(rowOf(el, ['network-row', 'network-card', 'fact'])?.shownText.trim() || el.shownText.trim(), `${code}: a colour alone on Network`);
    for (const dot of findAll(network.el, byClass('node-dot'))) assert.ok(dot.parentNode.shownText.trim(), `${code}: a reach dot with no words`);
  }
  setLanguage('en');
});
