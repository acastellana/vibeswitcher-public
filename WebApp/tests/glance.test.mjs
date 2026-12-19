// One glance (DESIGN-one-glance.md, 2026-12-05): the state vocabulary is closed and every state says itself in words,
// English and Spanish; only what needs the user is warm; today's node values map onto it (a deliberate hold is never
// "Blocked", a tool call's label never reads as a prompt); and the mock's views draw no state as a bare colour. Drawn
// on tests/fakedom.test.mjs's stand-in DOM. Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { installDom, findAll, find, byClass } from './fakedom.test.mjs';

installDom();
const { setLanguage, TABLES } = await import('../js/i18n.js');
const glance = await import('../js/glance.js');
const { STATES, WORDS, WAITS, SECTION_WORDS, STAGE_WORDS, taskNow, sessionNow, leadNow, machineNow, jobNow, waitLine, holdLine, doingWords, sectionOf } = glance;
const { glanceFixture } = await import('../js/mock.js');
const { glanceView, projectItems } = await import('../js/views/glance.js');

const NOW = Date.parse('2026-12-05T12:00:00Z');
const ago = (seconds) => new Date(NOW - seconds * 1000).toISOString();
const LANGUAGES = ['en', 'es'];
const TONES = ['you', 'moving', 'still', 'done'];
const task = (fields) => ({ slug: 't', title: 'A task', status: 'running', since: ago(60), startedAt: ago(600), after: [], ...fields });

// One value of each state, each wait and each job state, as the node (or the design's fields) would send it.
function samples() {
  return [
    ['task working', taskNow(task({ summary: 'Adding the form', where: 'Hub' }), { now: NOW })],
    ['task review', taskNow(task({ status: 'review', review: { where: 'PC' } }), { now: NOW })],
    ['task ready', taskNow(task({ status: 'review', state: 'Ready to merge' }), { now: NOW })],
    ['task merged', taskNow(task({ status: 'done', merged: { at: ago(300) } }), { now: NOW })],
    ['task folded', taskNow(task({ status: 'folded' }), { now: NOW })],
    ['task dropped', taskNow(task({ status: 'abandoned' }), { now: NOW })],
    ['task reverted', taskNow(task({ status: 'reverted' }), { now: NOW })],
    ['task failed', taskNow(task({ status: 'failed', line: 'tests failed' }), { now: NOW })],
    ['task kept', taskNow(task({ status: 'kept' }), { now: NOW })],
    ['task planned', taskNow(task({ status: 'planned', startedAt: null }), { now: NOW })],
    ['task blocked bare', taskNow(task({ status: 'blocked' }), { now: NOW })],
    ['task blocked on', taskNow(task({ status: 'blocked', blocker: 'The API key is missing' }), { now: NOW })],
    ['task hold', taskNow(task({ status: 'blocked', hold: { by: 'lead', why: 'Low value', since: ago(60) } }), { now: NOW })],
    ['task hold no why', taskNow(task({ status: 'blocked', hold: { by: 'you' } }), { now: NOW })],
    ...WAITS.map((on) => [`task wait ${on}`, taskNow(task({ wait: { on, machine: 'Hub', tasks: ['Other'], question: 'Which?', until: '14:00' } }), { now: NOW })]),
    ['task wait unknown', taskNow(task({ wait: { on: 'something new' } }), { now: NOW })],
    ...['queued', 'running', 'done', 'over_budget', 'stopped', 'failed', 'lost', 'new'].map((state) => [`job ${state}`, jobNow({ state, machine: 'PC', since: ago(60), budget: '60m' }, NOW)]),
    ['session working', sessionNow({ status: 'working', detail: 'Bash: npm test', since: ago(60) }, NOW)],
    ['session asks', sessionNow({ status: 'needs-you', prompt: { question: 'Proceed?' }, since: ago(60) }, NOW)],
    ['session idle', sessionNow({ status: 'idle', since: ago(60) }, NOW)],
    ['session paused', sessionNow({ status: 'idle', paused: true, since: ago(60) }, NOW)],
    ['session ended', sessionNow({ status: 'idle', ended: true, since: ago(60) }, NOW)],
    ['session unknown', sessionNow({ status: 'weird', since: ago(60) }, NOW)],
    ['lead working', leadNow({ turn: { state: 'working', doing: 'Agent: Read the survey', since: ago(60) } }, NOW)],
    ['lead asking', leadNow({ turn: { state: 'needsInput', since: ago(60) }, questions: { open: 3 } }, NOW)],
    ['lead failed', leadNow({ turn: { state: 'apiError', error: 'API Error: 401', since: ago(60) } }, NOW)],
    ['lead limit', leadNow({ turn: { state: 'usageLimit', since: ago(60) } }, NOW)],
    ['lead idle', leadNow({ turn: { state: 'idle', since: ago(60) } }, NOW)],
    ['lead team hold', leadNow({ hold: { by: 'lead', why: 'main is red', since: ago(60) }, turn: {} }, NOW)],
    ['machine down', machineNow({ reach: 'down', downSince: ago(300) }, NOW)],
    ...['load', 'sessions', 'memory', 'slots'].map((hold) => [`machine full ${hold}`, machineNow({ reach: 'ok', room: { holds: [hold], load: '53', loadLimit: '48', sessions: 16, sessionLimit: 16, slots: 4, slotLimit: 4 } }, NOW)]),
    ['machine working', machineNow({ reach: 'ok', running: 2, room: { holds: [] } }, NOW)],
    ['machine idle', machineNow({ reach: 'ok', running: 0 }, NOW)],
  ];
}

test('the vocabulary is closed: every state has its tone, its glyph and its word in English and in Spanish', () => {
  assert.deepEqual(Object.keys(WORDS).sort(), Object.keys(STATES).sort());
  for (const [state, { tone, glyph }] of Object.entries(STATES)) {
    assert.ok(TONES.includes(tone), state);
    assert.ok(glyph && glyph.trim(), `${state} has a glyph`);
  }
  const keys = [...Object.values(WORDS), ...Object.values(SECTION_WORDS), ...STAGE_WORDS];
  for (const code of LANGUAGES) for (const key of keys) assert.ok(typeof TABLES[code][key] === 'string' && TABLES[code][key].trim(), `${code}: ${key}`);
  // Each glance word the English has, the Spanish has.
  assert.deepEqual(Object.keys(TABLES.en).filter((key) => key.startsWith('gl') && !(key in TABLES.es)), []);
});

test('every state has a line: each sample says itself in words, every blank filled, English and Spanish', () => {
  for (const code of LANGUAGES) {
    setLanguage(code);
    const seen = new Set();
    for (const [name, now] of samples()) {
      seen.add(now.state);
      assert.ok(STATES[now.state], `${code} ${name}: ${now.state} is a state`);
      assert.ok(now.word && now.word.trim(), `${code} ${name}: a word`);
      assert.ok(now.line && now.line.trim(), `${code} ${name}: a line`);
      assert.doesNotMatch(now.line + now.word, /\{\w+\}|undefined|null|NaN/, `${code} ${name}: ${now.line}`);
      assert.ok(TONES.includes(now.tone) && now.glyph, `${code} ${name}`);
    }
    assert.deepEqual([...seen].sort(), Object.keys(STATES).sort(), `${code}: every state is reached`);
  }
  setLanguage('en');
});

test('only what needs you is warm; what moves is blue; what is held or waits is grey; merged is green', () => {
  setLanguage('en');
  for (const [name, now] of samples()) {
    assert.equal(now.tone === 'you', now.you, `${name}: warm exactly when it needs you`);
    if (now.you) continue;
    if (['working', 'review'].includes(now.state)) assert.equal(now.tone, 'moving', name);
    if (['waiting', 'hold', 'blocked', 'ready', 'idle', 'ended', 'full', 'failed'].includes(now.state)) assert.equal(now.tone, 'still', name);
    if (now.state === 'merged') assert.equal(now.tone, 'done', name);
  }
  const warm = samples().filter(([, now]) => now.you).map(([name]) => name).sort();
  assert.deepEqual(warm, ['job lost', 'lead asking', 'lead failed', 'machine down', 'session asks', 'task wait you']);
});

test('today’s values: a hold is a hold with its reason, a wait names what it waits on, a bare block says the lead hasn’t said', () => {
  setLanguage('en');
  const titles = { first: 'Sync with main' };
  // The lead's deliberate set-aside (the owner's "Blocked, 3"): on hold, by the lead, in its words, grey.
  const held = taskNow(task({ status: 'blocked', hold: { by: 'lead', why: 'The survey found few would use it.' } }), { now: NOW });
  assert.equal(held.state, 'hold');
  assert.equal(held.line, 'On hold by the lead: The survey found few would use it.');
  assert.equal(held.tone, 'still');
  // Blocked after another task: waiting, for that task by name.
  assert.equal(taskNow(task({ status: 'blocked', after: ['first'] }), { titles, now: NOW }).line, 'Waiting for “Sync with main” to merge first');
  // Blocked with nothing said: blocked, and it says so (the node's part d sends why).
  const bare = taskNow(task({ status: 'blocked' }), { now: NOW });
  assert.equal(bare.state, 'blocked');
  assert.match(bare.line, /hasn’t said/);
  // A question about it open: it waits on you, whatever its status.
  const asked = taskNow(task({ status: 'blocked', slug: 'q' }), { cards: [{ id: 'c', open: true, at: ago(60), question: { task: 'q', text: 'Units or revenue?\nmore' } }], now: NOW });
  assert.equal(asked.line, 'Waiting for your answer: Units or revenue?');
  assert.equal(asked.action, 'answer');
  // A slot: where, and why.
  assert.equal(waitLine({ on: 'slot', machine: 'Mac', detail: 'its load 53 is over its limit 48' }), 'Waiting for a free slot on Mac: its load 53 is over its limit 48');
  assert.equal(holdLine({ by: 'you' }), 'On hold by you, with no reason given');
  // Kept (today's set-aside, its reason the node's line): a hold by the lead, in its words.
  assert.equal(taskNow(task({ status: 'kept', line: 'Not worth it before launch' }), { now: NOW }).line, 'On hold by the lead: Not worth it before launch');
  // Queued after another task.
  assert.equal(taskNow(task({ status: 'planned', after: ['first'], startedAt: null }), { titles, now: NOW }).line, 'Queued: starts after “Sync with main”');
});

test('a tool call’s label reads as what the agent does, never as a permission prompt', () => {
  setLanguage('en');
  assert.equal(doingWords('Allow: Agent: Read <site> research problems'), 'Running a helper agent: Read <site> research problems');
  assert.equal(doingWords('Bash: npm test'), 'Running a command: npm test');
  assert.equal(doingWords('Thinking about the plan'), 'Thinking about the plan');
  const lead = leadNow({ turn: { state: 'working', doing: 'Allow: Agent: Read the survey', since: ago(60) }, questions: { open: 2 } }, NOW);
  assert.doesNotMatch(lead.line, /^Allow/);
  // A working lead with open questions still carries them (the owner's "Nothing needs you" while three were open).
  assert.equal(lead.state, 'working');
  assert.equal(lead.asks, 2);
  // Its own line first, when the node sends one.
  assert.equal(leadNow({ says: 'Planning the next batch', turn: { state: 'working', doing: 'Read x' } }, NOW).line, 'Planning the next batch');
});

test('the mock holds the brief’s project: two working (Mac, Hub with its last line), a slot wait, a question, three held with why, one in review, one merged', () => {
  setLanguage('en');
  const data = glanceFixture(NOW);
  const shop = data.projects[0];
  const items = projectItems(shop, NOW);
  const of = (state) => items.filter((item) => item.now.state === state);
  assert.deepEqual(of('working').map((item) => item.where).sort(), ['Hub', 'Mac']);
  assert.ok(of('working').find((item) => item.where === 'Hub').task.last);
  assert.deepEqual(items.filter((item) => item.now.on === 'slot').length, 1);
  assert.deepEqual(items.filter((item) => item.now.you).map((item) => item.task.slug), ['search-ranking']);
  assert.equal(of('hold').length, 3);
  for (const item of of('hold')) assert.match(item.now.line, /^On hold by the lead: \S/);
  assert.equal(of('review').length, 1);
  assert.equal(of('merged').length, 1);
  assert.equal(data.machines.length, 3);
  // Machines by role only: no real machine's name.
  assert.deepEqual(data.machines.map((one) => one.name), ['Mac', 'Hub', 'PC']);
});

// Every element that carries a tone holds words; every state mark holds its word.
function assertNoBareColour(el, where) {
  const toned = findAll(el, (node) => [...(node.attrs.class || '').split(/\s+/)].some((name) => name.startsWith('gl-tone-')));
  assert.ok(toned.length > 5, `${where}: toned marks drawn (${toned.length})`);
  for (const node of toned) {
    const word = find(node, byClass('gl-word'));
    assert.ok(word && word.textContent.trim(), `${where}: a ${node.attrs.class} with no word`);
    assert.ok(STATES[node.attrs['data-state']], `${where}: ${node.attrs['data-state']} is a state`);
  }
}

test('the mock draws no state as a bare colour: the project, a row open, every machine, English and Spanish', () => {
  for (const code of LANGUAGES) {
    setLanguage(code);
    const data = glanceFixture(NOW);
    const view = glanceView({}, data, { now: () => NOW });
    view.render({ name: 'glance', id: data.projects[0].project, open: null });
    assertNoBareColour(view.el, `${code} project`);
    const text = view.el.textContent;
    for (const key of ['glSecYou', 'glSecMoving', 'glSecWaiting', 'glSecAside', 'glSecDone']) assert.ok(text.includes(TABLES[code][key]), `${code}: ${key}`);
    // The three held tasks are one row, their reason said once.
    const aside = findAll(view.el, byClass('gl-aside'));
    assert.equal(aside.length, 1);
    assert.equal(text.split(data.projects[0].tasks[4].hold.why).length - 1, 1);
    // A row open: its goal, its last line, its terminal and chat, and what can be done; an action says what it would do.
    view.render({ name: 'glance', id: data.projects[0].project, open: 'image-resize' });
    const detail = find(view.el, byClass('gl-detail'));
    assert.ok(detail);
    assert.match(detail.textContent, /41 passing/);
    const stop = find(detail, (node) => node.attrs['data-act'] === 'stop');
    stop.click();
    assert.match(find(detail, byClass('gl-said')).textContent, code === 'en' ? /nothing was sent/ : /no se envió nada/);
    view.render({ name: 'glance', id: null, open: null });
    assertNoBareColour(view.el, `${code} node`);
    assert.equal(findAll(view.el, byClass('gl-machine')).length, 3);
  }
  setLanguage('en');
});

test('a section is what its items are: you first, then moving, waiting, set aside, done', () => {
  setLanguage('en');
  const order = samples().map(([, now]) => sectionOf(now));
  assert.ok(order.every((one) => glance.SECTIONS.includes(one)));
  assert.equal(sectionOf(taskNow(task({ wait: { on: 'you' } }), { now: NOW })), 'you');
  assert.equal(sectionOf(taskNow(task({ hold: { by: 'lead', why: 'x' } }), { now: NOW })), 'aside');
});
