// After the node's restart onto build 7 (2026-12-06): "Start a fresh one" was refused with "accept them in a terminal
// (`vibeswitcher config held … --long`), then start the lead again" while the Accept for those very things was lower on
// the same page; after that Accept nothing started until a second click; and two red refusals stayed under the buttons.
// Here: while the first look holds the lead and the page may accept every hold, one Accept and start does both, in one
// click; a start refused for its first look goes ahead by itself once the page's own Accept settles the last hold; the
// refusals go once their cause is gone; and the mock node answers as the node does (`?first=afterrestart`).
// Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { installDom, find, findAll, byClass } from './fakedom.test.mjs';
import { fakeApp, buttonNamed, flush } from './buttons.test.mjs';

installDom();
const { setLanguage, t } = await import('../js/i18n.js');
const { startHolds, pageMayAccept, acceptThenStart, firstLookRefusal } = await import('../js/acceptstart.js');

const P = 'local:project:Zx3kQ0aVtLmN';
const ROOT = '/home/dev/projects/example-site';
const ended = { project: P, root: ROOT, session: null, named: null, bound: null, replaced: [], held: 0, reportsWaiting: 0, notice: null, starting: false,
  lastStart: null, lastStartAt: null, looks: 0, questions: { open: 0, blocking: 0 }, cards: [], told: [], push: null, endedByRestart: '2026-12-06T07:01:27Z', resumable: false };
const held = (id, extra = {}) => ({ id, kind: 'config', project: P, root: ROOT, open: true, at: '2026-12-06T07:02:00.000Z', seen: id + '-1', blocking: true,
  config: { lastAccept: '2026-12-05T08:00:00.000Z', pageMayAccept: true, items: [
    { name: '~/.vibeswitcher/v2/builds', changedAt: '2026-12-06T06:56:00.000Z', hash: '5d1c0a9e2f47', change: null, outside: true, files: [], sinceAccept: 'changed',
      what: '~/.vibeswitcher/v2/builds changed (the builds folder’s record names build 4cae9b9aea9721b28bb1d448a3281e48cdf7de53 installed on 2026-12-06 06:56, the build this node runs: looks like your install)' }],
  guarded: [{ key: 'test_command', value: 'make check', sinceAccept: 'the same as at your last accept', changed: 'same' }], ...extra } });
const FIRST_LOOK = 'example-site’s first look waits on you (1 thing its config holds): its cards are on this page, and Accept and start there accepts them and starts the lead in one click';

async function view(app) {
  const { projectView } = await import('../js/views/project.js');
  const v = projectView(app, { sheet: { open() {}, close() {}, shown: () => false } });
  v.render();
  return v;
}

test('the holds that keep a lead from starting: its held config, the home’s card it leaves things to, a first head; which the page may accept', () => {
  const own = held('local:card:own', { sharedHome: { card: 'local:card:home', folder: '/home/dev', names: ['~/.claude/settings.json'] } });
  const home = { ...held('local:card:home'), root: '/home/dev' };
  const first = { id: 'local:card:head', kind: 'base', root: ROOT, open: true, blocking: true, base: { fromIs: 'none', branch: 'main' } };
  const moved = { id: 'local:card:moved', kind: 'base', root: ROOT, open: true, blocking: true, base: { fromIs: 'recorded', branch: 'main' } };
  const closed = { ...held('local:card:closed'), open: false };
  const holds = startHolds(new Map([own, home, first, moved, closed].map((card) => [card.id, card])), ROOT);
  assert.deepEqual(holds.cards.map((card) => card.id).sort(), ['local:card:head', 'local:card:home', 'local:card:own']);
  assert.deepEqual(holds.terminal.map((card) => card.id), ['local:card:head'], 'a first head is never a page’s');
  assert.equal(pageMayAccept(held('x', { pageMayAccept: false })), false, 'the node’s own judgement');
  assert.equal(pageMayAccept(held('x'), () => false), false, 'a page that doesn’t act');
  assert.ok(firstLookRefusal({ message: FIRST_LOOK }) && !firstLookRefusal({ message: 'the lead of x runs' }));
  // A card of nothing but what it leaves to the home's card: settled by that card, so the home's is the one hold.
  const left = { ...held('local:card:left', { sharedHome: { card: 'local:card:home', folder: '/home/dev', names: ['~/.claude/settings.json'] } }) };
  left.config = { ...left.config, items: [] };
  const leftHolds = startHolds(new Map([left, home].map((card) => [card.id, card])), ROOT);
  assert.deepEqual(leftHolds.cards.map((card) => card.id), ['local:card:home']);
  assert.deepEqual(leftHolds.terminal, [], 'nothing for a terminal: the home’s card is the page’s to accept');
});

test('one intent: Accept and start accepts every hold (the project’s, then the home’s), then starts; a refusal on the way stops it', async () => {
  const own = held('local:card:own', { sharedHome: { card: 'local:card:home' } });
  const home = { ...held('local:card:home'), root: '/home/dev' };
  const sent = [];
  const store = { request: (kind, args) => { sent.push([kind, args.card ?? args.folder]); return Promise.resolve({ ok: true, result: {} }); } };
  const reply = await acceptThenStart(store, { page: [home, own] }, { folder: ROOT });
  assert.equal(reply.ok, true);
  assert.deepEqual(sent, [['config.accept', 'local:card:own'], ['config.accept', 'local:card:home'], ['lead', ROOT]]);
  const refusing = { request: (kind) => Promise.resolve(kind === 'config.accept' ? { ok: false, error: { code: 'changed', message: 'look again' } } : { ok: true }) };
  const stopped = await acceptThenStart(refusing, { page: [own] }, { folder: ROOT });
  assert.equal(stopped.ok, false);
});

test('a project whose lead the restart ended, its first look held: Accept and start, one click sends the accept then the start, no terminal named', async () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const card = held('local:card:own');
    const app = fakeApp({ route: { name: 'project', id: P, view: 'lead' }, kinds: ['lead', 'config.accept'],
      state: { cards: new Map([[card.id, card]]), leads: new Map([[P, ended]]) } });
    const v = await view(app);
    const quiet = find(v.el, byClass('quiet-block'));
    assert.ok(quiet.textContent.includes(t('asAcceptStart')), quiet.textContent);
    assert.equal(buttonNamed(quiet, t('acFreshLead')), null, 'not a start that would be refused');
    assert.doesNotMatch(quiet.textContent, /terminal|vibeswitcher config held/, 'no terminal for what the page does');
    buttonNamed(quiet, t('asAcceptStart')).click();
    await flush();
    await flush();
    assert.deepEqual(app.sent.map((one) => one.kind), ['config.accept', 'lead']);
    assert.deepEqual(app.sent[1].args, { folder: ROOT });
  }
  setLanguage('en');
});

test('a start refused for its first look goes ahead by itself after the card’s own Accept; the stale refusal goes with the hold', async () => {
  const card = held('local:card:own');
  let open = false;
  const app = fakeApp({ route: { name: 'project', id: P, view: 'lead' }, kinds: ['lead', 'config.accept'],
    state: { cards: new Map(), leads: new Map([[P, ended]]) },
    reply: (kind) => (kind === 'lead' && open ? { ok: false, error: { code: 'refused', message: FIRST_LOOK } } : { ok: true, result: {} }) });
  const v = await view(app);
  // The start meets the first look: refused, said under the button; the node draws its card.
  open = true;
  buttonNamed(find(v.el, byClass('quiet-block')), t('acStartLead')).click();
  await flush();
  assert.ok(find(v.el, byClass('quiet-block')).textContent.includes('thing its config holds)'));
  app.store.state.cards.set(card.id, card);
  v.render();
  const quiet = find(v.el, byClass('quiet-block'));
  assert.ok(!quiet.textContent.includes('thing its config holds)'), quiet.textContent + ' the refusal is drawn again with its cause shown: the Accept and start');
  // The card’s own Accept lower on the page: the start the user asked for follows, not a second click.
  const accept = findAll(v.el, (node) => node.tag === 'button' && node.textContent.trim() === t('acAccept')).at(-1);
  assert.ok(accept, 'the card’s own Accept');
  open = false;
  app.store.state.cards.set(card.id, card);
  accept.click();
  card.open = false;
  await flush();
  await flush();
  assert.deepEqual(app.sent.map((one) => one.kind), ['lead', 'config.accept', 'lead'], JSON.stringify(app.sent));
  assert.deepEqual(app.sent.at(-1).args, { folder: ROOT });
  v.render();
  assert.equal(find(v.el, byClass('quiet-block')).textContent.includes('thing its config holds)'), false);
});

test('the mock node (`?first=afterrestart`) refuses a reopen with no conversation kept and a start while the first look holds, in the node’s words, and starts after the accept', async () => {
  const { createMock } = await import('../js/mock.js');
  let shown = null;
  const ready = new Promise((resolve) => { shown = resolve; });
  const store = { apply() { shown(); }, setConnection() {}, chatSnapshot() {}, chatOps() {}, setKinds() {} };
  const mock = createMock(store, { still: true, first: 'afterrestart' });
  mock.start();
  await ready;
  const ask = (kind, args) => mock.request({ kind, args, action: crypto.randomUUID() });
  const reopen = await ask('lead', { folder: '~/projects/example-site', resume: true });
  assert.equal(reopen.ok, false);
  assert.match(reopen.error.message, /kept no conversation/);
  const start = await ask('lead', { folder: '~/projects/example-site' });
  assert.equal(start.ok, false);
  assert.ok(firstLookRefusal(start.error) && !/terminal \(/.test(start.error.message), start.error.message);
  const accepted = await ask('config.accept', { card: 'local:card:af7e0000-0000-4000-8000-0000000af7e0', seen: 'after-1' });
  assert.equal(accepted.ok, true);
  const again = await ask('lead', { folder: '~/projects/example-site' });
  assert.equal(again.ok, true, JSON.stringify(again));
});

// The security review of 2026-12-06 (I1): Accept and start is a batch the page makes of single accepts, so it says, as
// each card's own Accept does, how much of what it takes the page can't show whole, beside the button that takes it.
test('Accept and start says beside it how many held things the page can’t show whole, and that it accepts all of it', async () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const partly = held('local:card:own');
    partly.config.items = [{ ...partly.config.items[0], shown: 'none' }, { ...partly.config.items[0], name: '~/.claude/settings.json', shown: 'whole' }];
    const app = fakeApp({ route: { name: 'project', id: P, view: 'lead' }, kinds: ['lead', 'config.accept'],
      state: { cards: new Map([[partly.id, partly]]), leads: new Map([[P, ended]]) } });
    const quiet = find((await view(app)).el, byClass('quiet-block'));
    assert.ok(quiet.textContent.includes(t('asNotWhole', { n: 1, m: 2 })), quiet.textContent);
    const whole = held('local:card:own');
    whole.config.items = [{ ...whole.config.items[0], shown: 'whole' }];
    const wholeApp = fakeApp({ route: { name: 'project', id: P, view: 'lead' }, kinds: ['lead', 'config.accept'],
      state: { cards: new Map([[whole.id, whole]]), leads: new Map([[P, ended]]) } });
    const quietWhole = find((await view(wholeApp)).el, byClass('quiet-block'));
    assert.ok(!quietWhole.textContent.includes(t('asNotWhole', { n: 1, m: 1 }).slice(0, 20)) && quietWhole.textContent.includes(t('asAcceptStart')), quietWhole.textContent);
  }
  setLanguage('en');
});

// I1 and N1: bound to what the user saw. A card not drawn on the page (the home's among them) is never accepted by it;
// holds that changed after the button was drawn send nothing; a button drawn just after a change waits a moment.
test('Accept and start sends nothing for a card not on the page, nor once the holds changed since it was drawn', async () => {
  const own = held('local:card:own', { sharedHome: { card: 'local:card:home' } });
  const home = { ...held('local:card:home'), root: '/home/dev' };
  const sent = [];
  const store = { request: (kind, args) => { sent.push(kind); return Promise.resolve({ ok: true, result: {} }); } };
  const holds = { cards: [own, home], page: [own, home], terminal: [], notWhole: 0 };
  const unshown = await acceptThenStart(store, holds, { folder: ROOT }, () => {}, { shown: (card) => card.id !== home.id });
  assert.equal(unshown.why, 'unshown');
  assert.deepEqual(sent, [], 'the home’s card not drawn here: nothing accepted, not even the project’s');
  const moved = await acceptThenStart(store, holds, { folder: ROOT }, () => {}, { now: () => ({ ...holds, cards: [own, { ...home, seen: 'home-2' }] }) });
  assert.equal(moved.why, 'changed');
  const recounted = await acceptThenStart(store, holds, { folder: ROOT }, () => {}, { now: () => ({ ...holds, notWhole: 1 }) });
  assert.equal(recounted.why, 'changed', 'what the page can’t show of them counted again');
  assert.deepEqual(sent, []);

  // On the page: the card changes after the button was drawn and before the click.
  const card = held('local:card:own');
  const app = fakeApp({ route: { name: 'project', id: P, view: 'lead' }, kinds: ['lead', 'config.accept'],
    state: { cards: new Map([[card.id, card]]), leads: new Map([[P, ended]]) } });
  const v = await view(app);
  const button = buttonNamed(find(v.el, byClass('quiet-block')), t('asAcceptStart'));
  app.store.state.cards.set(card.id, { ...card, seen: 'local:card:own-2' });
  button.click();
  await flush();
  assert.deepEqual(app.sent, [], 'nothing sent for what the user didn’t see');
  v.render();
  const again = find(v.el, byClass('quiet-block'));
  assert.ok(again.textContent.includes(t('asJustChanged')), again.textContent);
  assert.equal(buttonNamed(again, t('asAcceptStart')).disabled, true, 'drawn just after the holds changed: a moment before it takes a click');
});

// N3: an ok reply that started nothing (the lead waits, runs without its role) is said as the node said it.
test('Accept and start says what the start’s reply said, not "starting" for a start that waits', async () => {
  const card = held('local:card:own');
  const app = fakeApp({ route: { name: 'project', id: P, view: 'lead' }, kinds: ['lead', 'config.accept'],
    state: { cards: new Map([[card.id, card]]), leads: new Map([[P, ended]]), node: { name: 'devbox' } },
    reply: (kind) => (kind === 'lead' ? { ok: true, result: { happened: 'waiting', session: null } } : { ok: true, result: {} }) });
  const v = await view(app);
  buttonNamed(find(v.el, byClass('quiet-block')), t('asAcceptStart')).click();
  await flush();
  await flush();
  const quiet = find(v.el, byClass('quiet-block'));
  assert.ok(!quiet.textContent.includes(t('asStarted')), quiet.textContent);
  assert.deepEqual(app.sent.map((one) => one.kind), ['config.accept', 'lead']);
});
