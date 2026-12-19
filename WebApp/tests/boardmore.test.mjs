// A board past what the node sends (the readiness report's B25 and gap B6): the node sends at most 150 tasks of a board
// (BoardValue.mostTasks; fewer when they pass its 240 KiB) and counts the rest in the value's `more`, its `counts` the
// shown tasks'. The page says so where it counts the team: the team strip, the Team tab and the roadmap each draw "and N
// more", with the line that lists them all (`vibeswitcher board FOLDER`), and say that their counts cover the tasks
// shown. A board the node sent whole says nothing of the kind. Drawn on tests/fakedom.test.mjs's stand-in DOM.
// Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { installDom, find, findAll, byClass } from './fakedom.test.mjs';

process.env.TZ = 'UTC';
installDom();
globalThis.matchMedia = () => ({ matches: false, addEventListener() {} });
const { setLanguage } = await import('../js/i18n.js');
const { projectView } = await import('../js/views/project.js');
const { rightColumn } = await import('../js/views/right.js');

const P = 'local:project:big';
const ROOT = '/home/dev/projects/example-big';
const at = (minutes) => new Date(Date.UTC(2026, 11, 3, 9, 0) + minutes * 60000).toISOString();
const lead = { project: P, root: ROOT, session: 'local:lead', named: null, bound: 'local:lead', replaced: [], held: 0, reportsWaiting: 0, notice: null,
  starting: false, looks: 1, questions: { open: 0, blocking: 0 }, cards: [], told: [] };

// A lead's board of 400 tasks as the node sends it: the ones that need someone first (BoardValue's groups: running,
// then waiting), 150 of them in `tasks`, the other 250 counted in `more`, `counts` the shown tasks' by group.
function boardOf400() {
  const all = Array.from({ length: 400 }, (_, n) => {
    const running = n < 12;
    return { id: `t${n}`, slug: `task-${n}`, title: `Task ${n} of the big board`, status: running ? 'running' : 'planned', group: running ? 'running' : 'waiting',
      state: running ? 'running' : 'planned', line: '', after: [], checkpoints: [], startedAt: at(n % 60) };
  });
  const tasks = all.slice(0, 150);
  const counts = { attention: 0, running: tasks.filter((task) => task.group === 'running').length, waiting: tasks.filter((task) => task.group === 'waiting').length, done: 0 };
  return { project: P, root: ROOT, baseBranch: 'main', counts, more: all.length - tasks.length, unreadable: null, tasks, answered: [], results: [], decisions: [], goals: [] };
}

function fakeApp({ route, board }) {
  const store = {
    state: { node: { home: '/home/dev' }, connection: 'live', phrase: null, pageWords: null, sessions: new Map(), leads: new Map([[P, lead]]), boards: new Map([[P, board]]),
      cards: new Map(), cardKeys: new Map(), acting: new Map(), draftRefused: new Map(), plugins: null },
    acts: () => true, can: () => true, follows: () => true, watches: () => true, subscribe() {}, read: () => Promise.resolve({ ok: false }),
    request: () => Promise.resolve({ ok: true, result: {} }), act() {}, cardKey: (id) => id, draftOf: () => null, sessionDraft() {}, chatOf: () => null,
  };
  const ui = { state: { route }, subscribe() {}, go() {}, setPalette() {}, pane: () => 'chat', setPane() {}, inspectorShown: () => false, inspectorWide: () => true, toggleInspector() {} };
  return { store, ui, drawer() {} };
}
const sheet = { open() {}, close() {}, shown: () => false };
const route = (view) => ({ name: 'project', id: P, view, show: 'decisions', tab: 'team', task: null, open: [] });
const text = (node) => node.textContent.replace(/\s+/g, ' ');

test('a board of 400 tasks: the team strip says 250 more, the line that lists them, and that its counts are the 150 shown', () => {
  setLanguage('en');
  const view = projectView(fakeApp({ route: route('lead'), board: boardOf400() }), { sheet });
  view.render();
  const strip = find(view.el, byClass('team-strip'));
  assert.ok(strip, 'the team strip is drawn');
  const more = find(strip, byClass('board-more'));
  assert.ok(more, `the strip says what the node didn't send: ${text(strip)}`);
  assert.match(text(more), /and 250 more/);
  assert.match(more.title, /150 tasks shown/, 'its counts cover the tasks shown');
  assert.match(more.title, /vibeswitcher board ~\/projects\/example-big/);
});

test('a board of 400 tasks: the Team tab draws "and 250 more", the line that lists them all, and that its counts cover the 150 shown', () => {
  setLanguage('en');
  const right = rightColumn(fakeApp({ route: route('lead'), board: boardOf400() }));
  right.render();
  const more = find(right.el, byClass('board-more'));
  assert.ok(more, `the Team tab says what the node didn't send: ${text(right.el)}`);
  assert.match(text(more), /and 250 more: vibeswitcher board ~\/projects\/example-big/);
  assert.match(text(more), /counts above cover the 150 tasks shown/);
  const command = find(more, (node) => node.tag === 'code');
  assert.equal(command?.textContent, 'vibeswitcher board ~/projects/example-big', 'the line is one to copy into a terminal');
});

test('a board of 400 tasks: the roadmap says it too', () => {
  setLanguage('en');
  const view = projectView(fakeApp({ route: route('roadmap'), board: boardOf400() }), { sheet });
  view.render();
  const more = findAll(view.el, byClass('board-more')).find((node) => node.tag !== 'span');
  assert.ok(more, `the roadmap says what the node didn't send: ${text(view.el)}`);
  assert.match(text(more), /and 250 more: vibeswitcher board ~\/projects\/example-big/);
});

test('in Spanish too', () => {
  setLanguage('es');
  const right = rightColumn(fakeApp({ route: route('lead'), board: boardOf400() }));
  right.render();
  const more = find(right.el, byClass('board-more'));
  assert.ok(more);
  assert.match(text(more), /y 250 más: vibeswitcher board ~\/projects\/example-big/);
  setLanguage('en');
});

test('a board the node sent whole says nothing of more', () => {
  setLanguage('en');
  const whole = { ...boardOf400(), more: 0 };
  whole.tasks = whole.tasks.slice(0, 40);
  const view = projectView(fakeApp({ route: route('lead'), board: whole }), { sheet });
  view.render();
  assert.equal(findAll(view.el, byClass('board-more')).length, 0);
  const right = rightColumn(fakeApp({ route: route('lead'), board: whole }));
  right.render();
  assert.equal(findAll(right.el, byClass('board-more')).length, 0);
  const road = projectView(fakeApp({ route: route('roadmap'), board: whole }), { sheet });
  road.render();
  assert.equal(findAll(road.el, byClass('board-more')).length, 0);
});
