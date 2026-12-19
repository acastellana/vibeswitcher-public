// The roadmap as goals the lead owns (2026-12-05, the user's "how could we improve the roadmap to make it more
// dynamic?"): goals in three bands (Now, Next, Reached) with On hold and Dropped folded at the bottom with their reason,
// the project's goal line and measures as numbers on top, each active goal's next line, measures and open tasks by where
// they stand, merged tasks folded into a count, the recent changes strip, and time said honestly. Drawn on
// tests/fakedom.test.mjs's stand-in DOM, on an injected clock, in both languages through the words tables.
// Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { installDom, find, findAll, byClass } from './fakedom.test.mjs';

process.env.TZ = 'UTC';
installDom();
globalThis.matchMedia = () => ({ matches: false, addEventListener() {} });
const { setLanguage, t } = await import('../js/i18n.js');
const { landingWords } = await import('../js/forecast.js');

const P = 'local:project:site';
const ROOT = '/home/dev/projects/example-site';
const NOW = Date.UTC(2026, 11, 5, 20, 49);
const at = (minutes) => new Date(NOW + minutes * 60e3).toISOString();
const lead = { project: P, root: ROOT, session: 'local:lead', named: null, bound: 'local:lead', replaced: [], held: 0, reportsWaiting: 0, notice: null,
  starting: false, looks: 1, questions: { open: 0, blocking: 0 }, cards: [], told: [] };
const task = (slug, status, extra = {}) => ({ id: slug, slug, title: `Task ${slug}`, status, group: status === 'done' ? 'done' : status === 'planned' ? 'waiting' : 'running',
  state: status, line: '', after: [], checkpoints: [], startedAt: at(-120), ...extra });
const board = (more = {}) => ({ project: P, root: ROOT, baseBranch: 'main', counts: { attention: 0, running: 1, waiting: 0, done: 0 }, more: 0, unreadable: null,
  tasks: [], answered: [], results: [], decisions: [], goals: [], ...more });

function fakeApp({ route, boards }) {
  const store = {
    state: { node: null, connection: 'live', phrase: null, pageWords: null, sessions: new Map(), leads: new Map([[P, lead]]), boards, cards: new Map(),
      cardKeys: new Map(), acting: new Map(), draftRefused: new Map(), plugins: null },
    acts: () => true, can: () => true, follows: () => true, watches: () => true, subscribe() {}, read: () => Promise.resolve({ ok: false }),
    request: () => Promise.resolve({ ok: true, result: {} }), act() {}, cardKey: (id) => id, draftOf: () => null, sessionDraft() {}, chatOf: () => null,
  };
  const ui = { state: { route }, subscribe() {}, go() {}, setPalette() {}, pane: () => 'chat', setPane() {}, inspectorShown: () => false, inspectorWide: () => true, toggleInspector() {} };
  return { store, ui, drawer() {} };
}
const sheet = { open() {}, close() {}, shown: () => false };
const roadRoute = (open = []) => ({ name: 'project', id: P, view: 'roadmap', show: 'decisions', tab: 'team', task: null, open });
const text = (node) => (node?.textContent || '').replace(/\s+/g, ' ').trim();
const norm = (value) => JSON.parse(JSON.stringify(value).replace(/[\u202f\u00a0]/g, ' '));

async function drawn(b, open = []) {
  const { projectView } = await import('../js/views/project.js');
  const view = projectView(fakeApp({ route: roadRoute(open), boards: new Map([[P, b]]) }), { sheet });
  view.render();
  return view;
}

// ---- The symptoms of 2026-12-05, red before this change ----

test('symptom: a goal on hold with no tasks is not listed first; the active goal is', async () => {
  setLanguage('en');
  const b = board({
    goals: [{ id: 'held', title: 'Pay out on a second network', state: 'hold', done: 'A payout lands', reason: 'Waits on the user’s say', toGo: 0, finished: 0 },
      { id: 'live', title: 'One credited result on the site', state: 'open', done: 'A result merged and credited', toGo: 1, finished: 0 }],
    tasks: [task('prove', 'running', { goal: 'live' })],
  });
  const view = await drawn(b);
  const rows = findAll(view.el, byClass('goal-row'));
  assert.ok(rows.length >= 1, 'goal rows drawn');
  assert.match(text(rows[0]), /One credited result/, `the active goal first, not the held one: ${text(rows[0])}`);
});

test('symptom: a finished task waiting to merge never reads “past its worst case”', () => {
  setLanguage('en');
  const review = task('done-waits', 'review', { state: 'Ready to merge', audit: { verdict: 'passed', open: 0, findings: 0, rounds: 1 }, since: at(-69) });
  const said = landingWords({ basis: 'overdue', overdueMin: 73 }, NOW, { task: review });
  assert.doesNotMatch([said.date, said.range, said.note].join(' '), /worst case/, `said: ${said.date}`);
});

// ---- The bands, the measures, the merged count, the changes strip, honest time (an injected clock) ----

const { goalBands, measureWords, recentChanges, eventWords, goalProblems, bandOf } = await import('../js/roadmap.js');
const { honestTime } = await import('../js/forecast.js');
const realNow = Date.now;

// A project as the mock shows it: one goal reached, two active with measures, one next, two on hold.
function project() {
  const goals = [
    { id: 'credited', title: 'One credited result on the site', state: 'done', done: 'A result merged and credited', evidence: 'PR merged, 640 points',
      stateAt: at(-25), closedAt: at(-25), history: [{ at: at(-300), kind: 'added', text: 'One credited result on the site' }, { at: at(-25), kind: 'reached', text: 'PR merged, 640 points' }] },
    { id: 'three', title: 'Three credited results', state: 'open', done: 'Three results credited', next: 'Proving the second result; the third waits on a model limit',
      measures: [{ name: 'credited results', value: 1, target: 3, unit: null, at: at(-25) }],
      history: [{ at: at(-24), kind: 'active', text: '' }, { at: at(-20), kind: 'measured', text: 'credited results 1 of 3' }] },
    { id: 'faster', title: 'Proofs check in under a minute', state: 'open', done: 'The median check is under 60 s', measures: [{ name: 'median check', value: 74, target: 60, unit: 's', at: at(-60) }] },
    { id: 'payouts', title: 'Pay out on a second network', state: 'planned', done: 'A payout lands' },
    { id: 'mobile', title: 'The site reads on a phone', state: 'hold', done: 'Every page fits 390 px', reason: 'After the results: the user’s call', history: [{ at: at(-90), kind: 'hold', text: 'After the results: the user’s call' }] },
    { id: 'docs', title: 'Docs for contributors', state: 'hold', done: 'A guide is merged', reason: 'Waits on the API settling' },
  ];
  const tasks = [
    task('prove-two', 'running', { goal: 'three', line: 'Running the second proof' }),
    task('third', 'review', { goal: 'three', state: 'Waits for Fable', line: 'Fable’s limit resets Dec 9', wait: { on: 'limit', model: 'Fable', until: new Date(NOW + 4 * 86400e3).toISOString() } }),
    task('ready', 'review', { goal: 'three', state: 'Ready to merge', since: at(-69), forecast: { basis: 'merge', likely: at(-69), waitsOn: 'the merge', worst: null, overdueMin: null, over: false, undated: 0 } }),
    task('asks', 'blocked', { goal: 'faster', group: 'attention', blocker: 'Which machine runs the bench?' }),
    task('slow', 'running', { goal: 'faster', estimate: { likelyMin: 20, worstMin: 40, at: at(-113), by: 'worker' }, forecast: { basis: 'overdue', overdueMin: 73, likely: null, worst: null, over: false, undated: 0 } }),
    task('shipped', 'done', { goal: 'three', group: 'done', merged: { commit: 'abc', at: at(-30), tested: true } }),
    task('shipped2', 'done', { goal: 'credited', group: 'done', merged: { commit: 'def', at: at(-26), tested: true } }),
  ];
  return board({ aim: 'Results credited on the site, every week', measures: [{ name: 'points', value: 640, target: null, unit: null, at: at(-25) }, { name: 'credited results', value: 1, target: 3, unit: null, at: at(-25) }], goals, tasks });
}

const cards = [{ id: 'c1', open: true, question: { task: 'asks', text: 'Which machine runs the bench?' } }];

test('bands: active goals in Now, the planned in Next, the reached in Reached; held and dropped apart, each with its reason', () => {
  setLanguage('en');
  const bands = goalBands(project(), { cards, now: NOW });
  assert.deepEqual(bands.now.map((row) => row.goal.id), ['three', 'faster']);
  assert.deepEqual(bands.next.map((row) => row.goal.id), ['payouts']);
  assert.deepEqual(bands.reached.map((row) => row.goal.id), ['credited']);
  assert.deepEqual(bands.hold.map((row) => row.goal.id), ['mobile', 'docs']);
  assert.equal(bands.unsorted, null);
  // Only the open tasks, by where they stand; the merged folded into a count.
  const three = bands.now[0];
  assert.deepEqual(three.open.map((one) => one.slug), ['prove-two', 'third', 'ready']);
  assert.equal(three.merged, 1);
  assert.deepEqual(three.groups.moving.map((one) => one.task.slug), ['prove-two']);
  assert.deepEqual(bands.now[1].groups.you.map((one) => one.task.slug), ['asks'], 'a question about it: waiting on you');
  // A board from a node before outcomes: open and done read as active and reached.
  assert.equal(bandOf({ state: 'open' }), 'now');
  assert.equal(bandOf({ state: 'done' }), 'reached');
  assert.equal(bandOf({ state: 'something-new' }), 'now', 'a state this page doesn’t know is shown, never lost');
});

test('problems: a wait days off is raised on its goal with what the lead can do; a goal over a dozen tasks; the node’s check', () => {
  setLanguage('en');
  const bands = goalBands(project(), { cards, now: NOW });
  const wait = bands.now[0].problems.find((one) => one.kind === 'wait');
  assert.ok(wait, 'the wait on Fable’s limit, four days off, is a problem of its goal');
  assert.match(wait.text, /“Task third” waits on Fable’s limit until/);
  assert.match(wait.action, /another model|hold/);
  const many = Array.from({ length: 13 }, (_, n) => task(`t${n}`, 'planned', { goal: 'g' }));
  assert.equal(goalProblems({ id: 'g' }, many, NOW).find((one) => one.kind === 'split')?.text, 'This goal holds 13 open tasks: a bin, not a milestone.');
  assert.equal(goalProblems({ id: 'g', check: 'tasksDone' }, [], NOW)[0].text, 'Its tasks are all done: is it reached?');
  // A wait with no date says none: no problem invented.
  assert.equal(goalProblems({ id: 'g' }, [task('x', 'review', { wait: { on: 'limit', model: null, until: null } })], NOW).length, 0);
});

test('measures as numbers, the changes strip newest first, in both languages', () => {
  setLanguage('en');
  assert.deepEqual(measureWords({ name: 'credited results', value: 1, target: 3, unit: null }), { name: 'credited results', value: '1 of 3', reached: false });
  assert.deepEqual(measureWords({ name: 'points', value: 640, target: null, unit: null }), { name: 'points', value: '640', reached: false });
  assert.equal(measureWords({ name: 'median check', value: 74, target: 60, unit: 's' }).value, '74 of 60 s');
  const changes = recentChanges(project(), 3);
  assert.deepEqual(changes.map((one) => one.kind), ['measured', 'active', 'reached']);
  assert.deepEqual(norm(eventWords(changes[2], NOW)), { when: '8:24 PM', kind: 'reached', title: 'One credited result on the site', text: 'PR merged, 640 points' });
  setLanguage('es');
  assert.equal(measureWords({ name: 'resultados', value: 1, target: 3 }).value, '1 de 3');
  assert.equal(eventWords(changes[2], NOW).kind, 'cumplido');
  setLanguage('en');
});

test('honest time: done and waiting to merge since when, on what; taking longer than estimated, the estimate on hover; nothing invented', () => {
  setLanguage('en');
  const ready = task('ready', 'review', { since: at(-69) });
  assert.deepEqual(norm(honestTime(ready, { basis: 'merge', likely: at(-69), waitsOn: 'a held config' }, NOW)), { text: 'done, waiting to merge since 7:40 PM (on: a held config)', hover: '', late: false });
  // A node before the merge basis, still saying overdue on a finished task: the page says what is true.
  assert.equal(norm(honestTime(ready, { basis: 'overdue', overdueMin: 73 }, NOW).text), 'done, waiting to merge since 7:40 PM');
  const slow = task('slow', 'running', { estimate: { likelyMin: 20, worstMin: 40, at: at(-113), by: 'worker' } });
  const said = honestTime(slow, { basis: 'overdue', overdueMin: 73 }, NOW);
  assert.equal(said.text, 'taking longer than estimated: 73 min past the longest we expected');
  assert.match(said.hover, /20–40 min, the worker’s/);
  assert.equal(said.late, true);
  assert.equal(honestTime(slow, { basis: 'estimated', likely: at(30) }, NOW), null, 'a dated landing keeps the forecast’s own words');
  assert.equal(honestTime(task('q', 'review', { since: null }), null, NOW).text, 'done, waiting to merge', 'no date where there is no basis for one');
  setLanguage('es');
  assert.equal(honestTime(ready, { basis: 'merge', likely: at(-69), waitsOn: 'la integración' }, NOW).text, 'hecha, esperando la integración desde 19:40 (a: la integración)');
  assert.equal(honestTime(slow, { basis: 'overdue', overdueMin: 73 }, NOW).text, 'tarda más de lo previsto: 73 min más de lo que esperábamos como máximo');
  setLanguage('en');
});

test('the view: the goal line and measures on top, the changes strip, Now / Next / Reached, held folded with reasons, merged folded with a link', async () => {
  setLanguage('en');
  Date.now = () => NOW;
  try {
    const view = await drawn(project());
    const top = find(view.el, byClass('rm-top'));
    assert.match(text(top), /Results credited on the site, every week/);
    assert.match(text(top), /640 points/);
    assert.match(text(top), /1 of 3 credited results/);
    const strip = find(view.el, byClass('rm-changes'));
    assert.match(text(strip), /^Recent changes\s?8:29\sPM measured · Three credited results: credited results 1 of 3/);
    const heads = findAll(view.el, byClass('rm-band')).map(text);
    assert.deepEqual(heads, ['Now', 'Next', 'Reached']);
    const rows = findAll(view.el, byClass('goal-row')).map(text);
    assert.match(rows[0], /^Three credited results/);
    assert.match(rows[1], /^Proofs check in under a minute/);
    assert.equal(rows.length, 2, 'only the active goals are rows; the rest one line each');
    const facts = findAll(view.el, byClass('rm-facts')).map(text);
    assert.match(facts[0], /Next: Proving the second result/);
    assert.match(facts[0], /waits on Fable’s limit until/);
    const lines = findAll(view.el, byClass('rm-line'));
    assert.match(text(lines.find((one) => one.classList.contains('next'))), /Pay out on a second network/);
    assert.match(text(lines.find((one) => one.classList.contains('reached'))), /One credited result on the site.*PR merged, 640 points · reached 8:24\sPM/);
    const aside = find(view.el, byClass('rm-aside-band'));
    assert.equal(text(aside).replace(/Show them.*/, '').trim(), '2 on hold');
    assert.equal(findAll(view.el, byClass('rm-aside')).length, 0, 'folded at the bottom');
    // Opened: the held goals with their reasons; the active goal's tasks by where they stand and its merged count's link.
    const open = await drawn(project(), ['aside', 'three']);
    assert.match(text(find(open.el, byClass('rm-aside'))), /The site reads on a phone\s?on hold: After the results: the user’s call/);
    const groups = findAll(open.el, byClass('rm-group')).map(text);
    assert.deepEqual(groups, ['Moving', 'Waiting on something named']);
    assert.match(text(find(open.el, byClass('rm-merged'))), /1 task merged: see it on the Team tab/);
    assert.ok(find(find(open.el, byClass('rm-merged')), (node) => String(node.tagName).toLowerCase() === 'a')?.getAttribute('href')?.endsWith('/lead'), 'the Team tab, the lead view’s own');
    assert.match(text(open.el), /done, waiting to merge since 7:40\sPM \(on: the merge\)/);
    assert.doesNotMatch(text(open.el), /worst case/);
  } finally { Date.now = realNow; }
});

test('the view in Spanish: the bands and the words through the table', async () => {
  setLanguage('es');
  Date.now = () => NOW;
  try {
    const view = await drawn(project(), ['faster']);
    assert.deepEqual(findAll(view.el, byClass('rm-band')).map(text), ['Ahora', 'Después', 'Cumplidos']);
    assert.match(text(view.el), /tarda más de lo previsto: 73 min/);
    assert.match(text(find(view.el, byClass('rm-aside-band'))), /2 en pausa/);
    assert.deepEqual(findAll(view.el, byClass('rm-group')).map(text), ['En marcha', 'Esperan algo concreto']);
  } finally { Date.now = realNow; setLanguage('en'); }
});

test('a goal reached is an item in the lead’s feed, with its evidence', async () => {
  setLanguage('en');
  const { leadLines } = await import('../js/conversation.js');
  const lines = leadLines(project()).filter((line) => line.kind === 'goal');
  assert.equal(lines.length, 1);
  assert.equal(lines[0].head, 'One credited result on the site');
  assert.equal(lines[0].full, 'PR merged, 640 points');
  const { projectView } = await import('../js/views/project.js');
  const view = projectView(fakeApp({ route: { name: 'project', id: P, view: 'lead', show: 'decisions', tab: 'team', task: null, open: [] }, boards: new Map([[P, project()]]) }), { sheet });
  view.render();
  const item = find(view.el, byClass('kind-goal'));
  assert.match(text(item), /^Goal reached: One credited result on the site\. PR merged, 640 points/);
  assert.match(item.getAttribute('href'), /roadmap/);
});

test('why a task runs over: its cause on the task, counted on its goal, in both languages', async () => {
  const { overCauses } = await import('../js/roadmap.js');
  const { overrunWords } = await import('../js/forecast.js');
  setLanguage('en');
  const over = (slug, cause, why) => task(slug, 'running', { goal: 'g', forecast: { basis: 'overdue', overdueMin: 20 }, overrun: cause ? { cause, why, by: 'lead', at: at(-5) } : null });
  const slow = over('slow', 'stuck', 'The cache misses on large proofs');
  assert.equal(honestTime(slow, { basis: 'overdue', overdueMin: 73 }, NOW).text, 'taking longer than estimated: 73 min past the longest we expected · stuck: The cache misses on large proofs');
  const open = [over('a', 'slot', 'two audits ahead'), over('b', 'slot', 'one audit ahead'), slow, over('d', null), task('e', 'running', { goal: 'g' })];
  assert.equal(overCauses(open), '4 tasks over their estimates: 2 waiting on a merge or audit slot, 1 stuck, 1 why not said yet');
  assert.equal(overCauses([slow]), '1 task over its estimate: 1 stuck');
  assert.equal(overCauses([task('e', 'running', { goal: 'g' })]), null, 'none over: nothing said');
  const back = task('back', 'running', { goal: 'g', forecast: { basis: 'estimated', likely: at(20) }, overrun: { cause: 'stuck', why: 'was', by: 'lead', at: at(-60) } });
  assert.equal(overCauses([back]), null, 'a new estimate put it back inside its worst case: its old cause isn’t counted');
  assert.equal(goalProblems({ id: 'g' }, open, NOW)[0].kind, 'over');
  assert.equal(overrunWords({ cause: 'something-new', why: 'a line' }), 'a line', 'a cause this page doesn’t know: its line alone');
  setLanguage('es');
  assert.equal(overCauses([slow]), '1 tarea pasada de su estimación: 1 atascada');
  assert.equal(overrunWords({ cause: 'slot', why: 'dos auditorías delante' }), 'esperando turno de integración o de auditoría: dos auditorías delante');
  setLanguage('en');
});

test('where a goal’s time went, from its tasks’ clocks, in both languages', async () => {
  const { timeWords } = await import('../js/roadmap.js');
  setLanguage('en');
  assert.equal(timeWords({ working: 370, you: 40, review: 60, machines: 0 }), 'Where the time went: 6 h 10 min working · 40 min waiting on you · 1 h on review or merge');
  assert.equal(timeWords(null), null);
  assert.equal(timeWords({ working: 0, you: 0, review: 0, machines: 0 }), null);
  setLanguage('es');
  assert.equal(timeWords({ working: 25, you: 0, review: 0, machines: 90 }), 'En qué se fue el tiempo: 25 min trabajando · 1 h 30 min esperando máquinas');
  setLanguage('en');
  Date.now = () => NOW;
  try {
    const board = project();
    board.goals[1].time = { working: 370, you: 40, review: 65, machines: 25 };
    const view = await drawn(board);
    assert.match(text(find(view.el, byClass('rm-time'))), /^Where the time went: 6 h 10 min working · 40 min waiting on you · 1 h 5 min on review or merge · 25 min on machines$/);
  } finally { Date.now = realNow; }
});

test('a goal reached or dropped while tasks under it are open: they are unsorted, never hidden', () => {
  setLanguage('en');
  const board = project();
  board.tasks.push(task('left-over', 'running', { goal: 'credited', line: 'Still proving a variant' }));
  board.goals.push({ id: 'old', title: 'An old plan', state: 'dropped', done: 'x', reason: 'Replaced' });
  board.tasks.push(task('orphan', 'blocked', { goal: 'old', blocker: 'Which variant?' }));
  const bands = goalBands(board, { cards, now: NOW });
  assert.deepEqual(bands.unsorted?.open.map((one) => one.slug), ['left-over', 'orphan']);
  assert.equal(bands.reached[0].open.length, 0);
  assert.equal(bands.reached[0].merged, 1, 'its merged task still counted');
  assert.equal(bands.dropped[0].open.length, 0);
});
