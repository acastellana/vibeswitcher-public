// The one-glance slice on the real views (DESIGN-one-glance.md, part e; 2026-12-05). What the user saw on a real
// project that day, each drawn here from the mock's `?today` (the same fixture the before and after shots use):
// three tasks the lead put aside read "Blocked" with "waits on something not said"; the header said "Nothing in this
// project needs you" while the lead had two questions for them; "Workers wait: load" stood in red, though the load
// holds merges' tests, not workers; and the lead's tool call read "Allow: Agent: …", like a permission prompt.
// Drawn on tests/fakedom.test.mjs's stand-in DOM over a real store.
// Run: node --test WebApp/tests/oneglance.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { installDom, find, byClass } from './fakedom.test.mjs';

installDom();
globalThis.matchMedia = () => ({ matches: false, addEventListener() {} });
const { setLanguage, t } = await import('../js/i18n.js');
const { createStore } = await import('../js/store.js');
const { createMock } = await import('../js/mock.js');

const SITE = 'local:project:Zx3kQ0aVtLmN';
const HOLD = 'The survey found few people would use these. Put aside until the checkout ships.';

// The mock's snapshot as a node would send it (`options`: the mock's), applied to a real store.
async function todayStore(options = { still: true, today: true }) {
  const snapshot = await new Promise((resolve) => {
    createMock({ apply: resolve, setKinds() {}, setConnection() {}, chatSnapshot() {}, chatOps() {} }, options).start();
  });
  const store = createStore();
  store.apply(snapshot);
  return store;
}
function appOver(store, route) {
  return { store, ui: { state: { route }, subscribe() {}, go() {}, setPalette() {}, pane: () => 'chat', setPane() {}, inspectorShown: () => false,
    inspectorWide: () => true, toggleInspector() {} }, drawer() {} };
}
const leadRoute = (more = {}) => ({ name: 'project', id: SITE, view: 'lead', show: 'decisions', tab: 'team', task: null, open: [], ...more });
const sheet = { open() {}, close() {}, shown: () => false };

async function right(store, route = leadRoute()) {
  const { rightColumn } = await import('../js/views/right.js');
  const view = rightColumn(appOver(store, route));
  view.render();
  return view;
}
async function centre(store, route = leadRoute()) {
  const { projectView } = await import('../js/views/project.js');
  const view = projectView(appOver(store, route), { sheet });
  view.render();
  return view;
}

// ---- 1. Held is not blocked ----

test('held is not blocked: the three tasks the lead put aside are on hold by the lead, its reason said once, grey; never "Blocked"', async () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const store = await todayStore();
    const team = (await right(store)).el.shownText;
    assert.ok(team.includes(t('heldTitle', { n: 3 })), `${code}: the On hold section`);
    const why = t('glHoldWhy', { who: t('glByLead'), why: HOLD });
    assert.equal(team.split(why).length - 1, 1, `${code}: the lead's reason, once for the three`);
    assert.ok(team.includes(t('blockedTitle', { n: 2 })), `${code}: only the two that wait on something are blocked`);
    assert.ok(!team.includes(t('blockedTitle', { n: 5 })));
    // The strip: on hold apart from blocked.
    const head = (await centre(store)).el.shownText;
    assert.ok(head.includes(t('held', { n: 3 })), `${code}: "3 on hold" in the team strip`);
    assert.ok(!head.includes(t('blocked', { n: 5 })));
    // Its card: who held it, why, and what brings it back; no date that "waits on something not said".
    const card = (await right(store, leadRoute({ task: 'old-browsers' }))).el.shownText;
    assert.ok(card.includes(why), `${code}: the card says who and why`);
    assert.ok(card.includes(t('glUnblockHeld')), `${code}: and what brings it back`);
    assert.ok(!card.includes(t('fcNotSaid')), `${code}: never "something not said"`);
  }
  setLanguage('en');
});

test('a blocked task says on what, and the one thing that unblocks it and whose it is', async () => {
  setLanguage('en');
  const store = await todayStore();
  const team = (await right(store)).el.shownText;
  assert.ok(team.includes('Blocked on: The sandbox API key expired, so the payment tests can’t run.'));
  assert.ok(team.includes(t('glWaitTask', { tasks: '“Sync landing-base with main”' })), 'one waits on another task, by name');
  const card = (await right(store, leadRoute({ task: 'payment-webhooks' }))).el.shownText;
  assert.ok(card.includes(t('unblocksIt')) && card.includes(t('glUnblockLead')), 'the lead unblocks it: answers its worker or plans it again');
  // A bare block: said as such, and the action is asking the lead.
  const bare = store.state.boards.get(SITE);
  bare.tasks = bare.tasks.map((task) => (task.slug === 'payment-webhooks' ? { ...task, blocker: null, line: null } : task));
  const said = (await right(store, leadRoute({ task: 'payment-webhooks' }))).el.shownText;
  assert.ok(said.includes(t('glBlockedNoWhy')));
  assert.ok(said.includes(t('glUnblockAsk')));
});

// ---- 2. "Needs you" counts every question ----

test('a lead with open questions and no card on this page never says "Nothing needs you": it counts them and says where they are', async () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const store = await todayStore();
    assert.equal([...store.state.cards.values()].filter((card) => card.project === SITE && card.open).length, 0, 'no card on this page');
    const view = await centre(store);
    const said = view.el.shownText;
    assert.ok(!said.includes(t('nothingHereNeedsYou')), `${code}: never "Nothing in this project needs you"`);
    assert.ok(said.includes(t('thingsHereNeedYou', { n: 2 })), `${code}: its two questions counted`);
    assert.ok(said.includes(t('asksElsewhere', { n: 2 })), `${code}: and where they are`);
    const { leftColumn } = await import('../js/views/left.js');
    const left = leftColumn(appOver(store, leadRoute()), { brief() {} });
    left.render();
    assert.ok(!left.el.shownText.includes(t('nothingNeedsYou')), `${code}: the left column counts them too`);
  }
  setLanguage('en');
});

test('a failed, asking or limited lead keeps the count of what needs the user as the heading while anything does', async () => {
  for (const first of ['failed-without-cards', 'asking-without-cards']) {
    const store = await todayStore({ still: true, first });
    store.state.leads.get(SITE).questions = { open: 2, blocking: 2 };
    const { el } = await centre(store);
    const big = find(el, byClass('big'));
    assert.equal(big.shownText, t('thingsHereNeedYou', { n: 2 }), `${first}: the count first`);
    assert.ok(!/OAuth token has expired/.test(big.shownText));
  }
  const limited = await todayStore({ still: true, first: 'asking-without-cards' });
  const lead = limited.state.leads.get(SITE);
  lead.questions = { open: 1, blocking: 1 };
  lead.turn = { state: 'usageLimit', limitReset: '2999-01-01T00:00:00.000Z', currentLoginLimit: true, otherLogin: false };
  limited.state.sessions.get(lead.session).prompt = null;
  const { el } = await centre(limited);
  assert.equal(find(el, byClass('big')).shownText, t('thingsHereNeedYou', { n: 1 }));
});

// ---- 3. True room words ----

test('the machine line says what the load holds: merge tests, not workers; and it is not in the asking colour', async () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const store = await todayStore();
    const { leftColumn } = await import('../js/views/left.js');
    const left = leftColumn(appOver(store, leadRoute()), { brief() {} });
    left.render();
    const hold = find(left.el, byClass('node-room-hold'));
    assert.equal(hold.hidden, false);
    assert.equal(hold.textContent, t('roomWorkersLoad', { value: code === 'en' ? '53.2' : '53,2', limit: '48' }));
    assert.match(hold.textContent, code === 'en' ? /^Merge tests wait: load 53\.2 over 48$/ : /^Las pruebas de fusión esperan/);
    assert.ok(!/Workers wait|Agentes en espera/.test(left.el.shownText), `${code}: never "Workers wait: load"`);
    // The project's row: what is in motion is what runs; the blocked and the held aren't counted as moving.
    const { standing } = await import('../js/conversation.js');
    const team = standing(store.state.boards.get(SITE));
    assert.ok(team.blocked.length && team.aside.length);
    const said = left.el.shownText;
    assert.ok(!said.includes(t('inMotion', { n: team.motion.length + team.blocked.length })), `${code}: the blocked aren't "in motion"`);
  }
  // Its colour: grey, as what waits is; the asking colour is for what needs the user.
  const css = readFileSync(new URL('../style.css', import.meta.url), 'utf8').replace(/\/\*[\s\S]*?\*\//g, '');
  const rule = css.match(/(^|\n)\.node-room-hold \{([^}]*)\}/)?.[2] || '';
  assert.ok(rule && !/--asked|--needs-you|font-weight/.test(rule), rule);
  setLanguage('en');
});

// ---- 4. The lead in plain words ----

test('the lead at work says its tool call in words, never "Allow: …"; a lead that asks keeps its question as it is', async () => {
  setLanguage('en');
  const store = await todayStore();
  for (const el of [(await centre(store)).el, (await right(store)).el]) {
    const now = find(el, byClass('lead-now'));
    assert.ok(now.shownText.includes('Running a helper agent: Read the site’s research problems'), now.shownText);
    assert.ok(!now.shownText.includes('Allow:'));
  }
  store.state.leads.get(SITE).turn = { state: 'needsInput', doing: 'Allow: Bash: rm -rf build', error: null, since: new Date().toISOString() };
  const asking = find((await centre(store)).el, byClass('stop-recovery'));
  assert.ok(asking.shownText.includes('Allow: Bash: rm -rf build'), 'a real prompt stays as the agent wrote it');
  // In Spanish, through the words table.
  setLanguage('es');
  const es = find((await centre(await todayStore())).el, byClass('lead-now')).shownText;
  assert.ok(es.includes(t('glToolAgent', { what: 'Read the site’s research problems' })) && !es.includes('Allow:'), es);
  setLanguage('en');
});

// ---- The briefing at the top of the project, not a button in a corner ----

test('the project says itself in one sentence at the top of its view, with Brief me beside it, one click to the briefing', async () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const store = await todayStore();
    const { projectView } = await import('../js/views/project.js');
    let briefed = 0;
    const app = { ...appOver(store, leadRoute()), brief: () => { briefed += 1; } };
    const view = projectView(app, { sheet });
    view.render();
    const line = find(view.el, byClass('glance-line'));
    assert.equal(line.hidden, false);
    // Right under the header, before the team strip and the conversation.
    const order = view.el.children.map((child) => child.attrs.class);
    assert.equal(order.indexOf('glance-line'), order.findIndex((name) => /centre-head/.test(name || '')) + 1, `${code}: ${order}`);
    assert.equal(find(line, byClass('glance-words')).textContent,
      [`${t('glTasksMoving', { n: 2 })}.`, t('glSentenceYou', { n: 2 }), t('glSentenceAside', { n: 3 })].join(' '));
    const button = find(line, byClass('glance-brief'));
    assert.ok(button.shownText.includes(t('briefMe')));
    button.click();
    assert.equal(briefed, 1, `${code}: it opens the briefing`);
  }
  setLanguage('en');
});

test('the cardless screenshot projects show the sign-in error or link to their open question', async () => {
  // The failed lead's heading is plain words: the error is a transcript's text, which stays out of it (the line under the
  // header names the sign-in error and what to do).
  for (const [first, words] of [['failed-without-cards', /^The lead stopped: its last turn failed$/], ['asking-without-cards', /The lead asked a question/]]) {
    const store = await todayStore({ still: true, first });
    assert.equal(store.state.leads.get(SITE).questions.open, 0);
    assert.ok(![...store.state.cards.values()].some((card) => card.project === SITE && card.open));
    const { el } = await centre(store);
    const big = find(el, byClass('big'));
    assert.ok(big.classList.contains('asked'));
    assert.match(big.shownText, words);
    assert.ok(!/OAuth token has expired/.test(big.shownText), 'no transcript text in the heading');
    if (first === 'failed-without-cards') assert.match(find(el, byClass('stop-recovery')).shownText, /sign-in error/);
    if (first === 'asking-without-cards') {
      const session = store.state.leads.get(SITE).session;
      const prompt = store.state.sessions.get(session).prompt.question;
      const recovery = find(el, byClass('stop-recovery'));
      assert.ok(recovery.shownText.includes(prompt));
      assert.equal(find(recovery, (node) => node.tag === 'a').getAttribute('href'), '#/s/' + encodeURIComponent(session));
    }
  }
});
