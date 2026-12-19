// The buttons for what the node already takes from an acting page (docs/process/v2-no-terminal.md, table B and A5):
// each shown only where the page acts and the node lists its kind (`actsFor`), its terminal line and a plain reason
// otherwise; each with a busy state, a receipt in words, the node's refusal beside it with the control back, and a
// confirm in place for what ends or removes something. Drawn on tests/fakedom.test.mjs's stand-in DOM, in English and
// Spanish. Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { installDom, find, findAll, byClass, button } from './fakedom.test.mjs';

process.env.TZ = 'UTC';
installDom();
const { setLanguage, t } = await import('../js/i18n.js');
const { pageMaySet } = await import('../js/acting.js');

// Every promise the page chained on a reply has run.
export const flush = () => new Promise((resolve) => setImmediate(resolve));

// An app as the views read it: a store over `state`, the kinds this connection may send, whether it acts, and every
// request and read sent (each answered by `reply(kind, args)`, a value or a promise); `later` the tests' clock.
export function fakeApp({ route = { name: 'node' }, state = {}, kinds = null, acts = true, reply = () => ({ ok: true, result: {} }) } = {}) {
  const sent = [];
  const waiting = [];
  const answer = (kind, args) => { sent.push({ kind, args }); return Promise.resolve(reply(kind, args)); };
  const listeners = new Map();
  const store = {
    state: { node: null, connection: 'live', phrase: null, pageWords: null, sessions: new Map(), leads: new Map(), boards: new Map(), cards: new Map(),
      cardKeys: new Map(), acting: new Map(), draftRefused: new Map(), sessionDraftRefused: new Map(), plugins: null, ...state },
    acts: () => acts,
    can: (kind) => kinds === null || kinds.includes(kind),
    subscribe(topic, fn) { (listeners.get(topic) || listeners.set(topic, []).get(topic)).push(fn); return () => {}; },
    notify(topic) { for (const fn of listeners.get(topic) || []) fn(); },
    read: answer,
    request: answer,
    cardKey: (id) => id,
    draftOf: () => null,
    sessionDraftOf: () => null,
  };
  const went = [];
  const routeListeners = [];
  const ui = { state: { route }, subscribe(fn) { routeListeners.push(fn); }, go(hash) { went.push(hash); } };
  const goTo = (next) => { ui.state.route = next; for (const fn of routeListeners) fn('route'); };
  const later = (fn, ms) => { const timer = { fn, ms, on: true }; waiting.push(timer); return () => { timer.on = false; }; };
  const fire = () => { for (const timer of waiting.splice(0)) if (timer.on) timer.fn(); };
  return { store, sent, ui, went, later, waiting, fire, goTo };
}

export const buttonNamed = (el, text) => find(el, (node) => node.tag === 'button' && !node.hidden && node.textContent.trim() === text);

// B10: the page offers Set exactly where the node's rule for the setting says (`settings`' `page`, `NodeSettings`'
// `page`): never for one it keeps to a terminal (lead_mail, verifier_model, security_audit_model, max_workers, every
// plugin's), nor for one it sends no rule for; and it reads the rule, not a list of its own.
test('B10: Set exactly where the node’s rule says; the line and why where it keeps a setting to a terminal', async () => {
  const { editor } = await import('../js/views/settings.js');
  const ruled = (setting, page, why = 'a guard rail, recorded in the vault as yours') => ({ ...setting, page, ...(page === 'sets' ? {} : { pageWhy: why }) });
  const maxWorkers = { key: 'max_workers', title: 'Workers at once, at most', form: 'count', scope: 'project', limits: '1 to 99', value: '4', default: '4' };
  const slotsRow = { key: 'node_heavy_slots', title: 'Test and build slots', form: 'count', scope: 'node', value: '3', default: '2' };
  for (const key of ['lead_mail', 'verifier_model', 'security_audit_model', 'max_workers', 'policy', 'floor_strict_paths', 'shell_allow']) {
    assert.equal(pageMaySet(ruled({ key }, 'terminalOnly'), '1'), false, key);
  }
  for (const key of ['node_heavy_slots', 'boost', 'lead_model', 'lead_rotation', 'projects_folder', 'ai_summaries']) assert.equal(pageMaySet(ruled({ key }, 'sets'), '1'), true, key);
  // No rule (a node from before it), or one the page doesn't know: the terminal's.
  assert.equal(pageMaySet({ key: 'node_heavy_slots' }, '1'), false, 'no rule');
  assert.equal(pageMaySet(ruled({ key: 'node_heavy_slots' }, 'askFirst'), '1'), false, 'an unknown rule');
  assert.equal(pageMaySet(null, '1'), false);
  // The rule, not the key: the same key under the other rule gets the other answer.
  assert.equal(pageMaySet(ruled(maxWorkers, 'sets'), '5'), true, 'max_workers where a node says sets');
  assert.equal(pageMaySet(ruled(slotsRow, 'terminalOnly'), '4'), false, 'node_heavy_slots where a node says terminalOnly');
  for (const [code, set] of [['en', 'Set'], ['es', 'Fijar']]) {
    setLanguage(code);
    const app = fakeApp({ kinds: ['set'], acts: true });
    for (const setting of [
      ruled(maxWorkers, 'terminalOnly'),
      ruled({ key: 'lead_mail', title: 'Let project leads message each other', form: 'flag', scope: 'node', value: 'off', default: 'off', draft: 'on' }, 'terminalOnly'),
      ruled({ key: 'verifier_model', title: 'Verifier’s model', form: 'model', scope: 'project', value: 'opus', default: '', draft: 'sonnet' }, 'terminalOnly'),
      ruled({ key: 'security_audit_model', title: 'Security audits’ model', form: 'model', scope: 'project', value: 'mythos', default: 'mythos', draft: 'opus' }, 'terminalOnly'),
      ruled({ key: 'shell_allow', title: 'Allowed commands', form: 'text', scope: 'node', home: 'plugin', value: '', default: '', draft: 'ls' }, 'terminalOnly'),
      { ...slotsRow, draft: '4' },
    ]) {
      const box = editor(setting, setting.scope === 'project' ? '/home/u/site' : null, new Map([[setting.key, setting.draft || '5']]), app);
      assert.equal(buttonNamed(box, set), null, `${code} ${setting.key}: no Set`);
      assert.match(box.textContent, /vibeswitcher set/, `${setting.key}: its line`);
      assert.match(box.textContent, new RegExp(t('svTerminalKeeps').slice(0, 24)), `${setting.key}: why there is no Set`);
    }
    // One the node says a page sets has Set, and no reason; so does max_workers on a node whose rule said so.
    for (const setting of [ruled(slotsRow, 'sets'), ruled(maxWorkers, 'sets')]) {
      const box = editor(setting, setting.scope === 'project' ? '/home/u/site' : null, new Map([[setting.key, '5']]), app);
      assert.ok(buttonNamed(box, set), `${code} ${setting.key}: Set`);
      assert.doesNotMatch(box.textContent, new RegExp(t('svTerminalKeeps').slice(0, 24)));
    }
  }
  setLanguage('en');
});

// B10: the mock (`?mock`, as the node's catalog says each rule) offers Set nowhere the node keeps to a terminal.
test('B10: the mock’s settings carry the node’s rules, and lead_mail, the reviewers’ models and the policy get no Set; max_workers does', async () => {
  const { createMock } = await import('../js/mock.js');
  const mock = createMock({ apply() {}, setConnection() {}, chatSnapshot() {}, chatOps() {} }, { still: true });
  const reply = await mock.request({ v: 1, id: 'r1', kind: 'settings', args: { folder: '/home/dev/projects/example-site' } });
  const result = reply.result;
  const all = [...result.node.settings, ...result.project.settings];
  for (const setting of all) assert.ok(['sets', 'terminalOnly', 'lowersOnly'].includes(setting.page), setting.key);
  for (const key of ['lead_mail', 'verifier_model', 'security_audit_model', 'policy']) {
    const setting = all.find((one) => one.key === key);
    assert.equal(setting.page, 'terminalOnly', key);
    assert.equal(pageMaySet(setting, setting.value), false, key);
  }
  assert.equal(pageMaySet(all.find((one) => one.key === 'node_heavy_slots'), '4'), true);
  // A guard rail the page sets (the settings-in-page design: S13 row 3′ made a held change of it a page's click).
  assert.equal(pageMaySet(all.find((one) => one.key === 'max_workers'), '6'), true);
});

// This node as the node sends it (wire/vectors.json), with an update watch's record.
import { readFileSync } from 'node:fs';
const vectors = JSON.parse(readFileSync(new URL('../wire/vectors.json', import.meta.url), 'utf8'));
const nodeValue = () => ({ ...structuredClone(vectors['snapshot.node'].entries[0].value),
  update: { checkedAt: '2026-11-25T03:00:00.000Z', commit: null, aheadBy: null, install: null, problem: null, running: 'f62aef61' } });
async function nodeGroup(group, options) {
  const { nodeView } = await import('../js/views/node.js');
  const app = fakeApp({ route: { name: 'node', group }, state: { node: nodeValue() }, ...options });
  const view = nodeView(app);
  return { app, view, detail: view.columns.detail };
}

test('B4: Check now asks the node to look, says Checking…, then what it found; refused, the node’s words beside it and the button back', async () => {
  for (const code of ['es', 'en']) {
    setLanguage(code);
    const found = { checkedAt: '2026-11-25T09:00:00.000Z', commit: '5b8e1d2a9c4f7e3b6a0d', aheadBy: 3, install: null, problem: null, running: 'f62aef61', notice: null };
    let answer = null;
    const { app, detail } = await nodeGroup('updates', { kinds: ['update.check', 'web.revoke'], reply: () => new Promise((resolve) => { answer = resolve; }) });
    assert.doesNotMatch(detail.textContent, /--check-updates/, `${code}: no line where the button does it`);
    const check = buttonNamed(detail, t('upCheckNow'));
    assert.ok(check, code);
    check.click();
    assert.equal(check.disabled, true, 'busy while it looks');
    assert.equal(check.textContent, t('upChecking'));
    assert.deepEqual(app.sent, [{ kind: 'update.check', args: {} }]);
    assert.equal(app.sent[0].kind, 'update.check');
    answer({ ok: true, result: found });
    await flush();
    assert.equal(check.disabled, false);
    assert.match(detail.textContent, new RegExp(t('upCheckedNewer', { commit: '5b8e1d2' }).replace(/[()]/g, '.')));
    // Refused: in the node's words, the button back.
    check.click();
    answer({ ok: false, error: { code: 'refused', message: 'this server doesn’t check for updates (a scratch node asks GitHub nothing)' } });
    await flush();
    assert.equal(check.disabled, false);
    assert.match(find(detail, byClass('refused')).textContent, /scratch node asks GitHub nothing/);
  }
  setLanguage('en');
});

test('B4: where the page doesn’t act, or the node lists no update.check, the line that checks now and no button', async () => {
  for (const options of [{ acts: false, kinds: ['update.check'] }, { acts: true, kinds: ['set'] }]) {
    const { detail } = await nodeGroup('updates', options);
    assert.equal(buttonNamed(detail, 'Check now'), null);
    assert.match(detail.textContent, /vibeswitcher status --check-updates/);
  }
});

test('A5: Remove all paired browsers asks again in place, says this page goes too, then says how many were unpaired', async () => {
  for (const code of ['es', 'en']) {
    setLanguage(code);
    const { app, view, detail } = await nodeGroup('web', { kinds: ['update.check', 'web.revoke'], reply: () => ({ ok: true, result: { revoked: 2, tailnetRevoked: 1 } }) });
    assert.match(detail.textContent, new RegExp(t('noRevokeWords').slice(0, 30)));
    const remove = buttonNamed(detail, t('noRevokeAll'));
    assert.ok(remove, code);
    assert.ok(remove.classList.contains('danger'), 'drawn as what ends something');
    remove.click();
    assert.equal(app.sent.length, 0, 'the first click only asks');
    assert.equal(remove.textContent, t('noRevokeSure'));
    assert.ok(buttonNamed(detail, t('acCancel')), 'Cancel beside it');
    remove.click();
    await flush();
    assert.deepEqual(app.sent.map((one) => one.kind), ['web.revoke']);
    assert.match(detail.textContent, new RegExp(t('noRevoked', { n: 3 })));
    // A node update draws the groups again: the same control, its words kept.
    const before = find(view.columns.detail, byClass('revoke'));
    app.store.state.node = { ...nodeValue(), web: { ...nodeValue().web, tokens: 0 } };
    app.store.notify('node');
    assert.match(view.columns.detail.textContent, new RegExp(t('noPagesPaired') + '0'), 'drawn again');
    assert.equal(find(view.columns.detail, byClass('revoke')), before);
    assert.match(view.columns.detail.textContent, new RegExp(t('noRevoked', { n: 3 })));
  }
  setLanguage('en');
});

test('A5: elsewhere, the line that unpairs every browser, and why', async () => {
  for (const options of [{ acts: false, kinds: ['web.revoke'] }, { acts: true, kinds: ['set'] }]) {
    const { detail } = await nodeGroup('web', options);
    assert.equal(buttonNamed(detail, 'Remove all paired browsers'), null);
    assert.match(detail.textContent, /vibeswitcher web --revoke/);
    assert.match(detail.textContent, options.acts ? /doesn’t take it from a page/ : /reads and drafts/);
  }
});

// An ended session of yours, as the node lists it (`node.ended`), and the session it is started again as.
const ENDED = { session: 'local:5c1e7a92-0000-4000-8000-000000000001', folder: '/home/dev/projects/example-api', name: 'example-api',
  conversation: '7a3f0c21-9b4d-4e8a-a1f2-3c5d7e9b0a14', at: '2026-11-25T08:00:00.000Z', exit: { status: 0, cause: 'exited 0', at: '2026-11-25T08:00:00.000Z' } };
const AGAIN = 'local:aa11bb22-0000-4000-8000-000000000002';

test('B3: an ended session’s own view has Resume: Resuming…, then the page goes to it once listed; refused, the node’s words', async () => {
  // What the session view's terminal and chat watch for, which the stand-in DOM doesn't have: nothing to watch here.
  globalThis.MutationObserver ??= class { observe() {} disconnect() {} };
  globalThis.ResizeObserver ??= class { observe() {} unobserve() {} disconnect() {} };
  const { sessionView } = await import('../js/views/session.js');
  for (const code of ['es', 'en']) {
    setLanguage(code);
    let answer = null;
    const app = fakeApp({ route: { name: 'session', id: ENDED.session }, state: { node: { ...nodeValue(), ended: [ENDED] } }, kinds: ['session.resume'],
      reply: () => new Promise((resolve) => { answer = resolve; }) });
    app.ui.inspectorShown = () => false;
    app.ui.inspectorWide = () => false;
    const view = sessionView(app);
    view.show?.(ENDED.session);
    view.render?.();
    const el = view.el;
    assert.doesNotMatch(el.textContent, /vibeswitcher resume/, `${code}: no line where Resume does it`);
    assert.match(el.textContent, new RegExp(t('seItEndedResume').slice(0, 12)));
    const resume = buttonNamed(el, t('acResume'));
    assert.ok(resume, code);
    resume.click();
    assert.equal(resume.textContent, t('drResuming'));
    assert.deepEqual(app.sent, [{ kind: 'session.resume', args: { session: ENDED.session } }]);
    answer({ ok: true, result: { reopened: [{ was: ENDED.session, folder: ENDED.folder, conversation: ENDED.conversation, session: AGAIN, terminal: 'pts/9' }], refused: [] } });
    await flush();
    assert.match(el.textContent, new RegExp(t('drStartedWaiting').slice(0, 10)), 'started: it opens once listed');
    app.store.state.sessions.set(AGAIN, { id: AGAIN, hosted: true, cwd: ENDED.folder, status: 'working' });
    app.store.notify('sessions');
    assert.deepEqual(app.went, ['#/s/' + encodeURIComponent(AGAIN)]);
  }
  setLanguage('en');
});

test('B3: Resume refused says the node’s words, the button back; where the page doesn’t act, the line and why', async () => {
  const { resumeOrLine } = await import('../js/views/drive.js');
  setLanguage('en');
  const holder = (nodes) => { const el = document.createElement('div'); el.append(...nodes); return el; };
  // Nothing to resume (its conversation wasn't recorded): said, nothing opened.
  const none = fakeApp({ kinds: ['session.resume'], reply: () => ({ ok: true, result: { reopened: [], refused: [{ was: ENDED.session, folder: ENDED.folder, why: 'its conversation id wasn’t recorded: nothing to resume' }] } }) });
  const a = holder(resumeOrLine(none, ENDED));
  buttonNamed(a, 'Resume').click();
  await flush();
  assert.match(a.textContent, /This node didn’t start it again: its conversation id wasn’t recorded/);
  assert.deepEqual(none.went, []);
  // Refused outright: the node's words, the button back.
  const gone = fakeApp({ kinds: ['session.resume'], reply: () => ({ ok: false, error: { code: 'gone', message: 'no ended session local:5c1e of yours to resume' } }) });
  const b = holder(resumeOrLine(gone, ENDED));
  buttonNamed(b, 'Resume').click();
  await flush();
  assert.match(find(b, byClass('refused')).textContent, /no ended session local:5c1e of yours to resume/);
  assert.equal(buttonNamed(b, 'Resume').disabled, false);
  for (const options of [{ acts: false, kinds: ['session.resume'] }, { acts: true, kinds: ['send'] }]) {
    const c = holder(resumeOrLine(fakeApp(options), ENDED));
    assert.equal(buttonNamed(c, 'Resume'), null);
    assert.match(c.textContent, /vibeswitcher resume 5c1e7a92/);
    assert.match(c.textContent, options.acts ? /resumes a session only from a terminal/ : /doesn’t act for you here/);
  }
});

test('B2: New project offers the recent folders beside its folder field; Start the lead in <folder> starts there and opens what started; a folder whose lead runs offers Open; elsewhere the line', async () => {
  const { newProjectView } = await import('../js/views/own.js');
  const { projectHref } = await import('../js/ui.js');
  const SITE = '/home/dev/projects/example-site';
  const API = '/home/dev/projects/example-api';
  const P = 'local:project:api';
  for (const code of ['es', 'en']) {
    setLanguage(code);
    const app = fakeApp({ route: { name: 'new' }, state: { node: { ...nodeValue(), home: '/home/dev', ended: [] }, leads: new Map([[P, { project: P, root: API, session: 'local:lead-api' }]]) },
      kinds: ['recent', 'session.new', 'lead'],
      reply: (kind) => (kind === 'recent' ? { ok: true, result: { projects: [{ folder: SITE, lastUsed: '2026-11-25T08:00:00.000Z', lead: null }, { folder: API, lastUsed: '2026-11-24T08:00:00.000Z', lead: P }] } }
        : { ok: true, result: { happened: 'started', session: 'local:lead0000-0000-4000-8000-000000000004', program: '/usr/bin/claude', notes: [] } }) });
    const view = newProjectView(app);
    view.render();
    await flush();
    view.render();
    assert.doesNotMatch(view.el.textContent, /vibeswitcher (new|lead)/, `${code}: no lines where the button does it`);
    const recent = find(view.el, byClass('start-recent'));
    assert.equal(recent.hidden, false);
    buttonNamed(recent, 'example-site').click();
    assert.equal(find(view.el, (node) => node.tag === 'input' && node.attrs['aria-label'] === t('drProjectFolder')).value, '~/projects/example-site', 'as ~/…');
    buttonNamed(view.el, t('drStartLeadIn', { name: 'example-site' })).click();
    await flush();
    assert.deepEqual(app.sent.at(-1), { kind: 'lead', args: { folder: SITE } });
    assert.match(view.el.textContent, new RegExp(t('drLeadStartedWaiting').slice(0, 10)));
    // A folder whose lead runs: Open it, a link to its project, and nothing to start.
    buttonNamed(recent, 'example-api').click();
    const open = find(view.el, (node) => node.tag === 'a' && node.textContent === t('drOpenProject', { name: 'example-api' }));
    assert.equal(open?.attrs.href, projectHref(P));
    assert.equal(buttonNamed(view.el, t('drStartLeadIn', { name: 'example-api' })), null);
  }
  // A page that reads: the same form, ending in the line and why.
  setLanguage('en');
  const reads = fakeApp({ route: { name: 'new' }, acts: false, state: { node: { ...nodeValue(), home: '/home/dev', ended: [] } }, kinds: ['recent', 'session.new', 'lead'],
    reply: () => ({ ok: true, result: { projects: [{ folder: SITE, lastUsed: '2026-11-25T08:00:00.000Z', lead: null }] } }) });
  const view = newProjectView(reads);
  view.render();
  await flush();
  view.render();
  buttonNamed(find(view.el, byClass('start-recent')), 'example-site').click();
  assert.equal(buttonNamed(view.el, 'Start the lead in example-site'), null);
  assert.match(view.el.textContent, /vibeswitcher lead/);
  assert.match(view.el.textContent, /doesn’t act for you here/);
});

test('B1: the Shells tab lists the folder’s shells first, then Close N finished shells, asked twice; the receipt says what ended and what was left', async () => {
  const { actionsStrip } = await import('../js/views/drive.js');
  const SITE = '/home/dev/projects/example-site';
  const shells = [
    { session: 'local:5e11a001-4f6a-4c1e-9b7d-2e5a8c0d1f3b', folder: SITE, terminal: 'pts/31', finished: true },
    { session: 'local:5e11a002-4f6a-4c1e-9b7d-2e5a8c0d1f3b', folder: `${SITE}/web`, terminal: 'pts/32', finished: true },
    { session: 'local:5e11a003-4f6a-4c1e-9b7d-2e5a8c0d1f3b', folder: SITE, terminal: 'pts/33', finished: false },
  ];
  const session = { id: 'local:e91d05a3-4f6a-4c1e-9b7d-2e5a8c0d1f3b', hosted: true, cwd: SITE, agent: 'claude', status: 'idle' };
  for (const code of ['es', 'en']) {
    setLanguage(code);
    const app = fakeApp({ kinds: ['shells', 'session.close-shells'], state: { node: { home: '/home/dev', ended: [] } },
      reply: (kind) => (kind === 'shells' ? { ok: true, result: { shells } } : { ok: true, result: { ended: [shells[0].session], left: [shells[1].session] } }) });
    const strip = actionsStrip(app);
    strip.update(session, app.store.state.node);
    strip.open('shells');
    await flush();
    assert.deepEqual(app.sent[0], { kind: 'shells', args: { folder: SITE } }, 'the shells listed first');
    assert.doesNotMatch(strip.el.textContent, /vibeswitcher close-shells/, `${code}: no line where the button does it`);
    assert.match(strip.el.textContent, /~\/projects\/example-site\/web · pts\/32/);
    assert.match(strip.el.textContent, new RegExp(t('drShellRunning')));
    const close = buttonNamed(strip.el, t('drCloseNShells', { n: 2 }));
    assert.ok(close, code);
    close.click();
    assert.equal(app.sent.length, 1, 'the first click only asks');
    assert.equal(close.textContent, t('drCloseShellsSure', { n: 2 }));
    close.click();
    assert.equal(close.textContent, t('drClosing'));
    await flush();
    assert.deepEqual(app.sent[1], { kind: 'session.close-shells', args: { sessions: [shells[0].session, shells[1].session] } }, 'the finished ones listed, not the running one');
    assert.match(strip.el.textContent, new RegExp(t('drShellsClosed', { n: 1 })));
    assert.match(strip.el.textContent, new RegExp(t('drShellsLeft', { n: 1 })));
  }
  setLanguage('en');
});

test('B1: refused, the node’s words and the button back; none finished, no button; where the page doesn’t act, the line', async () => {
  const { actionsStrip } = await import('../js/views/drive.js');
  setLanguage('en');
  const SITE = '/home/dev/projects/example-site';
  const session = { id: 'local:e91d05a3-4f6a-4c1e-9b7d-2e5a8c0d1f3b', hosted: true, cwd: SITE, agent: 'claude', status: 'idle' };
  const finished = [{ session: 'local:5e11a001-4f6a-4c1e-9b7d-2e5a8c0d1f3b', folder: SITE, terminal: 'pts/31', finished: true }];
  const refusing = fakeApp({ kinds: ['shells', 'session.close-shells'], state: { node: { ended: [] } },
    reply: (kind) => (kind === 'shells' ? { ok: true, result: { shells: finished } } : { ok: false, error: { code: 'refused', message: 'none of them is a finished shell now (back at its prompt): nothing ended' } }) });
  const a = actionsStrip(refusing);
  a.update(session, refusing.store.state.node);
  a.open('shells');
  await flush();
  const close = buttonNamed(a.el, 'Close 1 finished shell');
  close.click();
  close.click();
  await flush();
  assert.match(find(a.el, byClass('refused')).textContent, /nothing ended/);
  assert.equal(close.disabled, false);
  const running = fakeApp({ kinds: ['shells', 'session.close-shells'], state: { node: { ended: [] } },
    reply: () => ({ ok: true, result: { shells: [{ ...finished[0], finished: false }] } }) });
  const b = actionsStrip(running);
  b.update(session, running.store.state.node);
  b.open('shells');
  await flush();
  assert.equal(find(b.el, (node) => node.tag === 'button' && /finished shell/.test(node.textContent)), null);
  assert.match(b.el.textContent, /None of them is finished/);
  for (const options of [{ acts: false, kinds: ['shells', 'session.close-shells'] }, { acts: true, kinds: ['session.close-shells'] }]) {
    const app = fakeApp({ ...options, state: { node: { ended: [] } } });
    const c = actionsStrip(app);
    c.update(session, app.store.state.node);
    c.open('shells');
    await flush();
    assert.equal(app.sent.length, 0, 'nothing asked of a node that doesn’t take it');
    assert.match(c.el.textContent, /vibeswitcher close-shells/);
  }
});

test('B5: an image on the node, given by its path: Send sends it with the box’s words, says what became of it; refused, the node’s words', async () => {
  globalThis.MutationObserver ??= class { observe() {} disconnect() {} };
  globalThis.ResizeObserver ??= class { observe() {} unobserve() {} disconnect() {} };
  const { chatView } = await import('../js/views/chat.js');
  const SID = 'local:e91d05a3-4f6a-4c1e-9b7d-2e5a8c0d1f3b';
  const session = { id: SID, terminal: 'pts/7', agent: 'claude', cwd: '/home/dev/projects/example-api', status: 'idle', hosted: true, sendWays: ['step', 'now'] };
  for (const code of ['es', 'en']) {
    setLanguage(code);
    // The real store, over a feed that records each request (`answer` settles the one out).
    const { createStore } = await import('../js/store.js');
    const store = createStore();
    const sent = [];
    let answer = null;
    store.connect({ request(message) { sent.push({ kind: message.kind, args: message.args }); return new Promise((resolve) => { answer = resolve; }); },
      subscribeChat() {}, unsubscribeChat() {}, resync() {} });
    store.setKinds(['send', 'chat.page'], null, ['read', 'draft', 'watch', 'act']);
    store.reconcile('sessions', [session]);
    store.apply?.({ v: 1, kind: 'snapshot', epoch: 'e', seq: 0, state: { node: { home: '/home/dev', ended: [] }, sessions: [session], leads: [], cards: [], boards: [] } });
    const app = { store, ui: { state: { route: { name: 'session', id: SID } }, subscribe() {}, go() {} }, sent };
    let chat;
    try { chat = chatView(app); } catch (error) { assert.fail(`the chat view: ${error.stack}`); }
    chat.show(SID);
    const fromNode = find(chat.el, (node) => node.tag === 'button' && node.textContent === t('chAnImageOnTheNode'));
    fromNode.click();
    const path = find(chat.el, byClass('node-image-path'));
    const box = find(chat.el, (node) => node.tag === 'textarea');
    box.value = 'Here is the broken layout';
    path.value = '~/shots/layout.png';
    path.dispatch('input');
    const image = find(chat.el, byClass('node-image'));
    assert.doesNotMatch(image.textContent, /vibeswitcher send/, `${code}: no line where Send does it`);
    const send = buttonNamed(image, t('acSend'));
    assert.ok(send, code);
    send.click();
    assert.equal(send.textContent, t('chSendingImage'));
    assert.deepEqual(app.sent.at(-1), { kind: 'send', args: { session: SID, text: 'Here is the broken layout', when: 'step', images: ['/home/dev/shots/layout.png'] } });
    answer({ ok: true, result: { session: SID, when: 'step' } });
    await flush();
    assert.match(image.textContent, new RegExp(t('swSentStep').slice(0, 10)));
    assert.equal(box.value, '', 'the box empties once it went');
    // Refused: the node's words beside it, the button back.
    path.value = '/home/dev/shots/missing.png';
    path.dispatch('input');
    const again = buttonNamed(image, t('acSend'));
    again.click();
    answer({ ok: false, error: { code: 'refused', message: 'no image file /home/dev/shots/missing.png' } });
    await flush();
    assert.match(find(image, byClass('refused')).textContent, /no image file/);
    assert.equal(again.disabled, false);
  }
  setLanguage('en');
});

test('B6: Save, Add and Remove for your presets send presets.edit with the change the line carries; refused, the node’s words', async () => {
  const { presetEditor } = await import('../js/views/drive.js');
  const SITE = '/home/dev/projects/example-site';
  const opus = { name: 'Opus', kind: 'claude', command: 'claude --model opus', env: ['MAX_THINKING_TOKENS'], keepShell: false, project: true, default: true, builtIn: false, digest: 'mock-opus', refused: null };
  const presets = [opus, { name: 'Claude', kind: 'claude', builtIn: true, digest: 'mock-claude' }];
  for (const code of ['es', 'en']) {
    setLanguage(code);
    let saved = 0;
    let answer = () => ({ ok: true, result: { op: 'edit', name: 'Opus', folder: SITE, env: ['MAX_THINKING_TOKENS'], held: true } });
    const app = fakeApp({ kinds: ['presets.edit'], reply: (kind, args) => answer(args) });
    const editor = presetEditor({ folder: () => SITE, app, saved: () => { saved += 1; } });
    editor.el.hidden = false;
    editor.update(presets, true);
    // Edit: the arguments changed, then Save.
    buttonNamed(editor.el, t('drEdit')).click();
    const args = findAll(editor.el, (node) => node.tag === 'input' && node.attrs['aria-label'] === t('drClaudeSArguments'))[0];
    assert.doesNotMatch(editor.el.textContent, /vibeswitcher preset/, `${code}: no line where Save does it`);
    args.value = '--model sonnet';
    args.dispatch('input');
    const save = buttonNamed(editor.el, t('drSavePreset'));
    save.click();
    assert.equal(save.textContent, t('drSaving'));
    await flush();
    assert.deepEqual(app.sent.at(-1), { kind: 'presets.edit', args: { op: 'edit', name: 'Opus', folder: SITE, digest: 'mock-opus', args: '--model sonnet' } });
    assert.match(editor.el.textContent, new RegExp(t('drPresetSaved', { name: 'Opus' })));
    assert.match(editor.el.textContent, new RegExp(t('drPresetHeld').slice(0, 20)));
    assert.equal(saved, 1, 'the node’s list asked again');
    // Remove: asked twice.
    answer = () => ({ ok: true, result: { op: 'remove', name: 'Opus', folder: SITE, env: null, held: true } });
    buttonNamed(editor.el, t('drRemove')).click();
    const remove = buttonNamed(editor.el, t('drRemovePreset', { name: 'Opus' }));
    remove.click();
    assert.equal(remove.textContent, t('drRemovePresetSure'));
    const before = app.sent.length;
    remove.click();
    await flush();
    assert.equal(app.sent.length, before + 1);
    assert.deepEqual(app.sent.at(-1), { kind: 'presets.edit', args: { op: 'remove', name: 'Opus', folder: SITE, digest: 'mock-opus' } });
    assert.match(editor.el.textContent, new RegExp(t('drPresetRemoved', { name: 'Opus' })));
    // Add: a name and its arguments, for this folder.
    answer = () => ({ ok: true, result: { op: 'add', name: 'Fast', folder: SITE, env: [], held: true } });
    buttonNamed(editor.el, t('drAddAPreset')).click();
    const [name, words] = findAll(editor.el, (node) => node.tag === 'input' && node.attrs.type === 'text').slice(0, 2);
    name.value = 'Fast';
    name.dispatch('input');
    words.value = '--model haiku';
    words.dispatch('input');
    buttonNamed(editor.el, t('drAddPreset')).click();
    await flush();
    assert.deepEqual(app.sent.at(-1), { kind: 'presets.edit', args: { op: 'add', name: 'Fast', folder: SITE, kind: 'claude', args: '--model haiku' } });
    // Refused: the node's words beside the button, the button back.
    answer = () => ({ ok: false, error: { code: 'refused', message: 'preset Opus changed since it was shown (or the node’s server restarted since): nothing changed' } });
    buttonNamed(editor.el, t('drEdit')).click();
    const again = findAll(editor.el, (node) => node.tag === 'input' && node.attrs['aria-label'] === t('drClaudeSArguments'))[0];
    again.value = '--model opus --verbose';
    again.dispatch('input');
    const retry = buttonNamed(editor.el, t('drSavePreset'));
    retry.click();
    await flush();
    assert.match(find(editor.el, byClass('refused')).textContent, /changed since it was shown/);
    assert.equal(retry.disabled, false);
  }
  setLanguage('en');
  // Where the page doesn't act: the lines.
  const reads = presetEditor({ folder: () => SITE, app: fakeApp({ acts: false, kinds: ['presets.edit'] }) });
  reads.update(presets, true);
  buttonNamed(reads.el, 'Remove').click();
  assert.match(reads.el.textContent, /vibeswitcher preset remove Opus --folder/);
});

test('B7: Between leads, a project with more than its newest shown has Show all: Loading…, then every message; refused, the node’s words', async (context) => {
  const { mailView } = await import('../js/views/mail.js');
  const SITE = '/home/dev/projects/example-site';
  const message = (n) => ({ at: '2026-11-25T08:00:00.000Z', from: 'example-api', to: 'example-site', received: true, kind: 'note', text: `note ${n}`, outcome: 'delivered', sent: true, detail: 'Delivered.' });
  const all = Array.from({ length: 26 }, (_, n) => message(n));
  for (const code of ['es', 'en']) {
    setLanguage(code);
    let refuse = false;
    const app = fakeApp({ route: { name: 'home' }, kinds: ['mail'], acts: false, state: { node: { home: '/home/dev' } },
      reply: (kind, args) => (refuse && args.all ? { ok: false, error: { code: 'refused', message: 'this server keeps no leads' } }
        : { ok: true, result: { projects: [{ root: SITE, project: 'example-site', total: 26, messages: args.all ? all : all.slice(0, 20) }] } }) });
    const view = mailView(app);
    app.goTo({ name: 'mail' });
    // Left whatever happens, so its 15 s refresh stops with the test.
    context.after(() => app.goTo({ name: 'home' }));
    await flush();
    assert.doesNotMatch(view.el.textContent, /vibeswitcher mail/, `${code}: no line where Show all does it (a read: a page that doesn’t act shows it too)`);
    assert.equal(findAll(view.el, byClass('mail-message')).length, 20);
    // Refused: the node's words beside it, the button back.
    refuse = true;
    const show = buttonNamed(view.el, t('mvShowAll', { n: 26 }));
    show.click();
    assert.equal(show.textContent, t('mvLoading'));
    await flush();
    assert.match(find(view.el, byClass('refused')).textContent, /this server keeps no leads/);
    assert.equal(show.disabled, false);
    refuse = false;
    show.click();
    await flush();
    assert.deepEqual(app.sent.at(-1), { kind: 'mail', args: { folder: SITE, all: true } });
    assert.equal(findAll(view.el, byClass('mail-message')).length, 26);
    assert.match(view.el.textContent, new RegExp(t('mvAllShown', { n: 26 })));
    app.goTo({ name: 'home' });
  }
  setLanguage('en');
  // A node that doesn't list mail for this page: the line (the view says it can't read the record either).
  const { mailCommand } = await import('../js/mail.js');
  assert.match(mailCommand('~/projects/example-site'), /vibeswitcher mail .* --all/);
});

// A project whose settings files are held and whose base moved (each a card), its lead quiet.
const P = 'local:project:Zx3kQ0aVtLmN';
const SITE_ROOT = '/home/dev/projects/example-site';
const HELD = { id: 'local:card:held', kind: 'config', project: P, root: SITE_ROOT, open: true, at: '2026-11-25T08:00:00.000Z', seen: 'held-1',
  config: { lastAccept: '2026-11-22T08:00:00.000Z', items: [
    { name: '.claude/settings.json', changedAt: '2026-11-25T07:50:00.000Z', hash: '3b7f0e21a9c4', change: 'hooks.PostToolUse added', outside: true, files: [], sinceAccept: 'changed' },
    { name: '.claude/agents', hash: 'a40c2f9d7e13', change: null, outside: true, files: [{ path: 'reviewer.md', change: 'added' }], sinceAccept: 'changed' }],
  guarded: [{ key: 'test_command', value: 'npm test -- --runInBand', sinceAccept: 'changed' }] } };
// The node gives the command that settles it (`settle`); the card shows that, never the line that only shows it.
const HELD_SETTLED = { ...HELD, settle: 'vibeswitcher config accept local:card:held' };
const MOVED = { id: 'local:card:base', kind: 'base', project: P, root: SITE_ROOT, open: true, at: '2026-11-25T08:05:00.000Z', seen: 'base-1',
  base: { branch: 'landing-base', from: '4be1c0d97a3f', fromIs: 'recorded', to: 'e5a90b1c2d34', reason: 'a commit no session of yours was seen making',
    commits: [{ sha: 'e5a90b1c2d34f', subject: 'Hotfix: the hero image path' }] } };
const quietLead = { project: P, root: SITE_ROOT, session: 'local:dead0001-4f6a-4c1e-9b7d-2e5a8c0d1f3b', named: null, bound: null, replaced: [], held: 0, reportsWaiting: 0,
  notice: null, starting: false, lastStart: null, lastStartAt: '2026-11-25T06:00:00.000Z', looks: 3, questions: { open: 0, blocking: 0 }, cards: [], told: [], push: null };

test('B8: a held config or a moved base: Show it whole reads it from the node and opens it whole in the side sheet; refused, the node’s words', async () => {
  const { projectView } = await import('../js/views/project.js');
  const { heldSummary } = await import('../js/heldconfig.js');
  for (const code of ['es', 'en']) {
    setLanguage(code);
    const opened = [];
    let refuse = false;
    const app = fakeApp({ route: { name: 'project', id: P, view: 'lead', show: 'asks' }, kinds: ['config.held', 'config.accept', 'base.show', 'base.accept', 'base.keep', 'lead'],
      state: { cards: new Map([[HELD.id, HELD_SETTLED], [MOVED.id, MOVED]]), leads: new Map([[P, quietLead]]) },
      reply: (kind, args) => (refuse ? { ok: false, error: { code: 'refused', message: 'this server keeps no cards' } }
        : kind === 'config.held' ? { ok: true, result: { card: HELD, ...(args.diff ? { difference: ['--- accepted', '+++ now', '+    "PostToolUse": []'] } : {}) } }
          : kind === 'base.show' ? { ok: true, result: { card: MOVED } } : { ok: true, result: {} }) });
    const view = projectView(app, { sheet: { open(parts) { opened.push(parts); }, close() {}, shown: () => false } });
    view.render();
    const box = find(view.el, byClass('wait-box'));
    assert.doesNotMatch(box.textContent, /vibeswitcher config held|vibeswitcher base show/, `${code}: no line where Show it whole does it`);
    const [config, base] = findAll(box, (node) => node.tag === 'button' && node.textContent === t('shShowWhole'));
    assert.ok(config && base, code);
    config.click();
    assert.equal(config.textContent, t('shReading'));
    await flush();
    assert.deepEqual(app.sent.at(-1), { kind: 'config.held', args: { folder: SITE_ROOT } });
    // The whole card: its title the card's own, the hashes only under Technical details.
    const sheet = document.createElement('div');
    sheet.append(...opened.at(-1).more.filter((part) => !part.classList?.contains('hc-technical')));
    assert.equal(opened.at(-1).title, heldSummary(HELD.config).title);
    assert.match(opened.at(-1).more.find((part) => part.classList?.contains('hc-technical')).textContent, /3b7f0e21a9c4/);
    assert.match(sheet.textContent, /\.claude\/settings\.json/);
    assert.match(sheet.textContent, /hooks\.PostToolUse added/);
    assert.match(sheet.textContent, new RegExp(t('shOutside')));
    assert.match(sheet.textContent, /reviewer\.md/);
    assert.match(sheet.textContent, /test_command/);
    assert.doesNotMatch(sheet.textContent, /3b7f0e21a9c4/, 'no hash where a person reads');
    // One held thing's difference, asked in the sheet.
    buttonNamed(sheet, t('shShowChanges')).click();
    await flush();
    assert.deepEqual(app.sent.at(-1), { kind: 'config.held', args: { folder: SITE_ROOT, diff: '.claude/settings.json' } });
    assert.match(find(sheet, byClass('held-diff')).textContent, /PostToolUse/);
    base.click();
    await flush();
    assert.deepEqual(app.sent.at(-1), { kind: 'base.show', args: { folder: SITE_ROOT } });
    const moved = document.createElement('div');
    moved.append(...opened.at(-1).more);
    assert.equal(opened.at(-1).title, t('baseMove'));
    assert.match(moved.textContent, /Hotfix: the hero image path/);
    assert.match(moved.textContent, /landing-base/);
    // Refused: the node's words beside it, the button back, nothing opened.
    refuse = true;
    const count = opened.length;
    config.click();
    await flush();
    assert.equal(opened.length, count);
    assert.match(find(box, byClass('refused')).textContent, /keeps no cards/);
    assert.equal(config.disabled, false);
  }
  setLanguage('en');
});

test('B8: where the node doesn’t list config.held or base.show for this page: a held config opens whole from the card the page has; a base move keeps its lines', async () => {
  const { projectView } = await import('../js/views/project.js');
  setLanguage('en');
  for (const options of [{ acts: true, kinds: ['config.accept', 'base.accept'] }, { acts: false, kinds: ['config.held', 'base.show'] }]) {
    const opened = [];
    const app = fakeApp({ route: { name: 'project', id: P, view: 'lead', show: 'asks' }, ...options, state: { cards: new Map([[HELD.id, HELD], [MOVED.id, MOVED]]), leads: new Map([[P, quietLead]]) } });
    const view = projectView(app, { sheet: { open(parts) { opened.push(parts); }, close() {}, shown: () => false } });
    view.render();
    const box = find(view.el, byClass('wait-box'));
    // One Show it whole (the held config's), opening at once with what the page has: nothing asked of the node.
    const wholes = findAll(box, (node) => node.tag === 'button' && node.textContent === 'Show it whole');
    assert.equal(wholes.length, 1);
    const asked = app.sent.length;
    wholes[0].click();
    assert.equal(opened.length, 1);
    assert.equal(app.sent.length, asked);
    // Without the node's `settle`, the line that shows the card and how to accept it; the base move its own lines.
    assert.match(box.textContent, /vibeswitcher config held/);
    assert.match(box.textContent, /vibeswitcher base show/);
  }
});

const ROLELESS = { happened: 'shown', session: 'local:7d3c9a10-4f6a-4c1e-9b7d-2e5a8c0d1f3b', program: null,
  notes: ['the lead of example-site runs (session 7d3c9a10) without its role, so its tools are off: nothing was started; `vibeswitcher lead /home/dev/projects/example-site --replace` starts a new lead, which takes the role, reads its last turns and gets what waited for it'] };

test('B9: what a lead’s start answered is read only by the engine’s own words: a lead without its role asks to replace it', async () => {
  const { leadNeeds } = await import('../js/views/drive.js');
  assert.equal(leadNeeds(ROLELESS), 'replace');
  assert.equal(leadNeeds({ happened: 'started', notes: [] }), null);
  assert.equal(leadNeeds({ happened: 'shown', notes: ['the goal is held for the running lead until it can be delivered'] }), null);
  assert.equal(leadNeeds({ happened: 'started', notes: ROLELESS.notes }), null, 'only when nothing started');
  assert.equal(leadNeeds(null), null);
});

test('B9: a lead running without its role: the start says so, then Replace it, its consequence said, asked again in place, sends replace', async () => {
  const { newLeadForm } = await import('../js/views/drive.js');
  for (const code of ['es', 'en']) {
    setLanguage(code);
    const fresh = 'local:1ead0002-4f6a-4c1e-9b7d-2e5a8c0d1f3b';
    const app = fakeApp({ route: { name: 'new' }, kinds: ['lead'], state: { node: { home: '/home/dev' } },
      reply: (kind, args) => (args.replace ? { ok: true, result: { happened: 'started', session: fresh, program: '/usr/bin/claude', notes: [] } } : { ok: true, result: ROLELESS }) });
    const form = newLeadForm(app);
    form.choose(SITE_ROOT);
    // The button says what it starts (D12).
    buttonNamed(form.el, t('drStartLeadIn', { name: 'example-site' })).click();
    await flush();
    assert.deepEqual(app.sent.at(-1), { kind: 'lead', args: { folder: SITE_ROOT } });
    assert.match(form.el.textContent, new RegExp(t('drLeadNoRole').slice(0, 20)));
    assert.match(form.el.textContent, new RegExp(t('drReplaceWhat').slice(0, 30)), 'its consequence, in a line');
    const replace = buttonNamed(form.el, t('drReplaceLead'));
    replace.click();
    assert.equal(app.sent.length, 1, 'the first click only asks');
    assert.equal(replace.textContent, t('drReplaceSure'));
    replace.click();
    assert.equal(replace.textContent, t('drReplacing'));
    await flush();
    assert.deepEqual(app.sent.at(-1), { kind: 'lead', args: { folder: SITE_ROOT, replace: true } });
    // The new lead's project opens once the node lists it.
    app.store.state.leads.set(P, { ...quietLead, session: fresh });
    app.store.notify('leads');
    const { projectHref } = await import('../js/ui.js');
    assert.deepEqual(app.went, [projectHref(P)]);
  }
  setLanguage('en');
});

test('B9: a quiet project whose base moved: Take the base as it is, its consequence said, starts the lead with takeHead; else the lines', async () => {
  const { projectView } = await import('../js/views/project.js');
  for (const code of ['es', 'en']) {
    setLanguage(code);
    const app = fakeApp({ route: { name: 'project', id: P, view: 'lead' }, kinds: ['lead', 'base.show', 'base.accept'],
      state: { cards: new Map([[MOVED.id, MOVED]]), leads: new Map([[P, quietLead]]) },
      reply: () => ({ ok: true, result: { happened: 'started', session: 'local:1ead0003-4f6a-4c1e-9b7d-2e5a8c0d1f3b', program: '/usr/bin/claude', notes: [] } }) });
    const view = projectView(app, { sheet: { open() {}, close() {}, shown: () => false } });
    view.render();
    const quiet = find(view.el, byClass('quiet-starts'));
    assert.ok(quiet, code);
    assert.doesNotMatch(quiet.textContent, /vibeswitcher lead/, 'no lines where the buttons start it');
    assert.match(quiet.textContent, new RegExp(t('drTakeBaseWhat', { branch: 'landing-base', to: 'e5a90b1c' }).slice(0, 40)));
    buttonNamed(quiet, t('drTakeBase')).click();
    await flush();
    // The node kept no conversation of this lead (no `resumable`): the one start is a fresh one (2026-12-06).
    assert.deepEqual(app.sent.at(-1), { kind: 'lead', args: { folder: SITE_ROOT, takeHead: true } });
  }
  setLanguage('en');
  // No moved base: the two starts alone. A page that doesn't act: the lines.
  const calm = fakeApp({ route: { name: 'project', id: P, view: 'lead' }, kinds: ['lead'], state: { leads: new Map([[P, quietLead]]) } });
  const a = projectView(calm, { sheet: { open() {}, close() {}, shown: () => false } });
  a.render();
  assert.equal(buttonNamed(a.el, 'Take the base as it is'), null);
  assert.ok(buttonNamed(a.el, 'Start the lead'));
  assert.equal(buttonNamed(a.el, 'Start it again in its conversation'), null, 'no conversation kept: no reopen offered');
  const reads = fakeApp({ route: { name: 'project', id: P, view: 'lead' }, acts: false, kinds: ['lead'], state: { cards: new Map([[MOVED.id, MOVED]]), leads: new Map([[P, { ...quietLead, endedByRestart: '2026-12-06T07:01:27Z', resumable: true }]]) } });
  const b = projectView(reads, { sheet: { open() {}, close() {}, shown: () => false } });
  b.render();
  assert.equal(buttonNamed(b.el, 'Take the base as it is'), null);
  assert.match(b.el.textContent, /vibeswitcher lead \/home\/dev\/projects\/example-site --resume/);
});

test('the mock lists the buttons’ kinds and answers each as the node does, refusals in its words; ?older lists none, ?refuse refuses each', async () => {
  const { createMock } = await import('../js/mock.js');
  const started = async (options = {}) => {
    let kinds = null;
    let shown = null;
    const ready = new Promise((resolve) => { shown = resolve; });
    const store = { apply() { shown(); }, setConnection() {}, chatSnapshot() {}, chatOps() {}, setKinds(list) { kinds = list; } };
    const mock = createMock(store, { still: true, ...options });
    mock.start();
    await ready;
    return { mock, kinds, ask: (kind, args = {}) => mock.request({ kind, args, action: crypto.randomUUID() }) };
  };
  const BUTTONS = ['shells', 'session.close-shells', 'presets.edit', 'update.check', 'web.revoke', 'config.held', 'base.show', 'mail', 'session.resume', 'session.new', 'lead', 'send'];
  const { mock, kinds, ask } = await started({ held: true });
  for (const kind of BUTTONS) assert.ok(kinds.includes(kind), kind);
  const SITE = '/home/dev/projects/example-site';
  // shells, then those still finished closed; none finished: the node's refusal.
  const shells = (await ask('shells', { folder: SITE })).result.shells;
  assert.deepEqual(shells.map((one) => one.finished), [true, true, false]);
  assert.deepEqual((await ask('session.close-shells', {})).error.code, 'bad-args');
  const closed = await ask('session.close-shells', { sessions: shells.map((one) => one.session) });
  assert.deepEqual([closed.result.ended.length, closed.result.left.length], [2, 1]);
  assert.match((await ask('session.close-shells', { sessions: [shells[2].session] })).error.message, /nothing ended/);
  // presets.edit: an edit needs the digest shown; a stale one is refused.
  assert.match((await ask('presets.edit', { op: 'edit', name: 'Opus', folder: SITE })).error.message, /needs the digest/);
  assert.match((await ask('presets.edit', { op: 'edit', name: 'Opus', folder: SITE, digest: 'old', args: '--model sonnet' })).error.message, /changed since it was shown/);
  assert.equal((await ask('presets.edit', { op: 'edit', name: 'Opus', folder: SITE, digest: 'mock-opus', args: '--model sonnet' })).result.held, true);
  assert.match((await ask('presets.edit', { op: 'remove', name: 'Claude', digest: 'x' })).error.message, /built-in/);
  // update.check: a newer build; web.revoke: how many.
  assert.match((await ask('update.check')).result.commit, /^5b8e1d2a/);
  assert.deepEqual((await ask('web.revoke')).result, { revoked: 1, tailnetRevoked: 1 });
  // config.held and base.show: the card whole, a held thing's difference.
  assert.equal((await ask('config.held', { folder: SITE })).result.card.kind, 'config');
  assert.ok((await ask('config.held', { folder: SITE, diff: '.claude/settings.json' })).result.difference.length > 2);
  assert.equal((await ask('base.show', { folder: SITE })).result.card.kind, 'base');
  // mail: its newest 20 of 26, every one with all.
  assert.equal((await ask('mail')).result.projects[0].messages.length, 20);
  assert.equal((await ask('mail', { folder: SITE, all: true })).result.projects[0].messages.length, 26);
  // send's images: checked as SessionSend checks them.
  const sid = 'local:e91d05a3-4f6a-4c1e-9b7d-2e5a8c0d1f3b';
  assert.match((await ask('send', { session: sid, text: '', images: ['shots/a.png'] })).error.message, /absolute path/);
  assert.match((await ask('send', { session: sid, text: '', images: ['/home/dev/a.txt'] })).error.message, /isn’t an image/);
  // lead: the site's lead ended (held), its base moved: started, kept checked unless takeHead.
  const kept = await ask('lead', { folder: SITE });
  assert.equal(kept.result.happened, 'started');
  assert.match(kept.result.notes.join(' '), /--take-head/);
  mock.stop();
  // A lead running without its role: shown, nothing started, until replace.
  const norole = await started({ norole: true });
  const shown = await norole.ask('lead', { folder: SITE });
  assert.equal(shown.result.happened, 'shown');
  assert.match(shown.result.notes[0], /without its role/);
  assert.equal((await norole.ask('lead', { folder: SITE, replace: true })).result.happened, 'started');
  norole.mock.stop();
  // ?older: none of them listed, each refused as unknown.
  const older = await started({ older: true });
  for (const kind of ['shells', 'session.close-shells', 'presets.edit', 'update.check', 'web.revoke', 'config.held', 'base.show']) {
    assert.ok(!older.kinds.includes(kind), kind);
    assert.equal((await older.ask(kind)).error.code, 'unknown-kind', kind);
  }
  older.mock.stop();
  // ?refuse=…: each listed, refused in the node's own words.
  const refusing = await started({ refuse: ['update.check', 'web.revoke', 'presets.edit'] });
  assert.match((await refusing.ask('update.check')).error.message, /scratch node asks GitHub nothing/);
  assert.match((await refusing.ask('web.revoke')).error.message, /weren’t dropped/);
  assert.match((await refusing.ask('presets.edit', { op: 'add', name: 'X' })).error.message, /haven’t accepted/);
  refusing.mock.stop();
});

test('B8: a held folder’s files read as their paths and what became of them, on the card and in the sheet; the node’s since-accept words in the page’s', async () => {
  const { projectView } = await import('../js/views/project.js');
  const { heldParts } = await import('../js/views/sheet.js');
  setLanguage('es');
  const app = fakeApp({ route: { name: 'project', id: P, view: 'lead', show: 'asks' }, kinds: ['config.held', 'config.accept'], state: { cards: new Map([[HELD.id, HELD]]), leads: new Map([[P, quietLead]]) } });
  const view = projectView(app, { sheet: { open() {}, close() {}, shown: () => false } });
  view.render();
  const box = find(view.el, byClass('wait-box'));
  assert.doesNotMatch(box.textContent, /object Object/);
  // On the card, the rule that would change; in the sheet, each held folder's files and what became of them.
  assert.match(box.textContent, /npm test -- --runInBand \(cambiado\)/);
  const sheet = document.createElement('div');
  sheet.append(...heldParts(HELD, { root: SITE_ROOT }).more);
  assert.match(sheet.textContent, /reviewer\.md · añadido/);
  assert.match(sheet.textContent, /cambiado desde tu última aceptación/);
  assert.doesNotMatch(sheet.textContent, /\bchanged\b/);
  setLanguage('en');
});

test('the honest card (the user, 2026-11-29): Accept stays, and beside it how many held things the page can’t show whole, that the click accepts all of it, and the command that lists them; the sheet says it of each', async () => {
  const { projectView } = await import('../js/views/project.js');
  const { heldParts } = await import('../js/views/sheet.js');
  setLanguage('en');
  const items = [{ ...HELD.config.items[0], shown: 'none' }, { ...HELD.config.items[1], shown: 'whole' }];
  const card = { ...HELD, config: { ...HELD.config, items, guarded: [], pageMayAccept: true } };
  const app = fakeApp({ route: { name: 'project', id: P, view: 'lead', show: 'asks' }, kinds: ['config.held', 'config.accept'], state: { cards: new Map([[card.id, card]]), leads: new Map([[P, quietLead]]) } });
  const view = projectView(app, { sheet: { open() {}, close() {}, shown: () => false } });
  view.render();
  const box = find(view.el, byClass('wait-box'));
  assert.ok(findAll(box, (el) => el.tag === 'button' && /^Accept/.test(el.textContent)).length, 'the click stays');
  assert.match(box.textContent, /1 of 2 held things can’t be shown whole on this page\./);
  assert.match(box.textContent, /Accepting here accepts all of it, shown or not\./);
  assert.match(box.textContent, new RegExp(`vibeswitcher config held ${SITE_ROOT} --long`));
  // Every item shown whole: no such block.
  const whole = { ...card, config: { ...card.config, items: items.map((item) => ({ ...item, shown: 'whole' })) } };
  const app2 = fakeApp({ route: { name: 'project', id: P, view: 'lead', show: 'asks' }, kinds: ['config.held', 'config.accept'], state: { cards: new Map([[whole.id, whole]]), leads: new Map([[P, quietLead]]) } });
  const view2 = projectView(app2, { sheet: { open() {}, close() {}, shown: () => false } });
  view2.render();
  assert.doesNotMatch(find(view2.el, byClass('wait-box')).textContent, /can’t be shown whole|accepts all of it/);
  // The sheet: each item says what the page shows of it.
  const sheet = document.createElement('div');
  sheet.append(...heldParts(card, { root: SITE_ROOT }).more);
  assert.match(sheet.textContent, /Not shown here: the page can’t show its contents\./);
  assert.match(sheet.textContent, /Shown whole below\./);
});

test('F2, F7 (2026-11-29): a start that needs a repository or a line on the allow-list says so with the one terminal command, to copy; the page makes and adds nothing', async () => {
  const { newLeadForm, leadNeeds } = await import('../js/views/drive.js');
  const NEEDS = { happened: 'needs', session: null, program: null, command: 'vibeswitcher lead ~/projects/example-site --init --allow',
    notes: ['~/projects/example-site isn’t a git repository yet: a lead needs one; sessions start only in folders on the project allow-list (~/.vibeswitcher/v2/projects). In a terminal, `vibeswitcher lead ~/projects/example-site --init --allow` makes its first commit, adds it to the allow-list and starts the lead'] };
  assert.equal(leadNeeds(NEEDS), 'terminal');
  assert.equal(leadNeeds({ happened: 'needs', notes: [] }), null, 'no command, nothing offered');
  for (const code of ['es', 'en']) {
    setLanguage(code);
    const app = fakeApp({ route: { name: 'new' }, kinds: ['lead'], state: { node: { home: '/home/dev' } }, reply: () => ({ ok: true, result: NEEDS }) });
    const form = newLeadForm(app);
    form.choose(SITE_ROOT);
    buttonNamed(form.el, t('drStartLeadIn', { name: 'example-site' })).click();
    await flush();
    assert.deepEqual(app.sent, [{ kind: 'lead', args: { folder: SITE_ROOT } }], 'one start, nothing else asked');
    assert.match(form.el.textContent, new RegExp(t('drLeadNeedsTerminal', { node: 'this node' }).slice(0, 18)));
    assert.match(form.el.textContent, /isn’t a git repository yet/);
    assert.match(form.el.textContent, /\$vibeswitcher lead ~\/projects\/example-site --init --allow/, 'the command, to copy');
  }
  setLanguage('en');
});

test('after a restart: an unreadable item is said once, and a rule an unsealed snapshot names reads "was X …, per a snapshot nothing vouches for"', async () => {
  const { heldParts } = await import('../js/views/sheet.js');
  setLanguage('en');
  const card = { ...HELD, config: { ...HELD.config, items: [{ ...HELD.config.items[0], indeterminate: 'unreadable', sinceAccept: "can't be read now, so it isn't compared with your last accept", shown: 'none' }],
    guarded: [{ key: 'test_command', value: 'npm test -- --runInBand', sinceAccept: 'was “npm test” …', changed: 'unknown', snapshotSays: 'npm test' },
      { key: 'init_command', value: 'make setup', sinceAccept: 'not set …', changed: 'unknown', snapshotSays: '' }] } };
  const sheet = document.createElement('div');
  sheet.append(...heldParts(card, { root: SITE_ROOT }).more);
  assert.equal(sheet.textContent.split('an’t be read now').length - 1, 1, 'said once');
  assert.match(sheet.textContent, /was “npm test” at your last accept, per a snapshot nothing vouches for/);
  assert.match(sheet.textContent, /not set at your last accept, per a snapshot nothing vouches for/);
  assert.doesNotMatch(sheet.textContent, /npm test →/, 'never as the old value');
});

test('the sheet’s difference is the card’s only at the hash drawn: refused or changed since, its label says it isn’t shown here', async () => {
  const { heldParts } = await import('../js/views/sheet.js');
  const { itemShown } = await import('../js/heldconfig.js');
  setLanguage('en');
  const whole = { name: '~/.claude/skills', hash: 'aaaaaaaaaaaa', files: [{ path: 's/SKILL.md', change: 'changed' }], shown: 'whole', linesShown: 2, linesChanged: 2 };
  const card = { ...HELD, config: { ...HELD.config, items: [whole], guarded: [] } };
  const sheetOf = async (reply) => {
    const sheet = document.createElement('div');
    sheet.append(...heldParts(card, { root: SITE_ROOT, read: async () => reply }).more);
    await flush();
    await flush();
    return sheet;
  };
  const label = (sheet) => find(sheet, byClass('held-shown'));
  // Until the read returns: reading, never the label drawn earlier.
  const pending = document.createElement('div');
  pending.append(...heldParts(card, { root: SITE_ROOT, read: () => new Promise(() => {}) }).more);
  await flush();
  assert.equal(label(pending).textContent, t('shReading'));
  // Bound: the card's item at the hash drawn, and the read's own `shown` whole: whole.
  const bound = await sheetOf({ ok: true, result: { card, difference: ['── s/SKILL.md', '- old', '+ new'], shown: { shown: 'whole', linesShown: 2, linesChanged: 2 } } });
  assert.equal(label(bound).textContent, itemShown(whole).words);
  assert.match(find(bound, byClass('held-diff')).textContent, /\+ new/);
  // A node that sends no `shown` with its lines: none, never the card's earlier whole.
  const unsaid = await sheetOf({ ok: true, result: { card, difference: ['── s/SKILL.md', '- old', '+ new'] } });
  assert.equal(label(unsaid).textContent, t('shNotShown'));
  // Refused: nothing shown, and the label no longer says whole.
  const refused = await sheetOf({ ok: false, error: { code: 'refused', message: 'the node couldn’t say' } });
  assert.equal(label(refused).textContent, t('shNotShown'));
  // The node's card holds it at another hash now: its difference isn't this card's.
  const moved = { ...card, config: { ...card.config, items: [{ ...whole, hash: 'bbbbbbbbbbbb' }] } };
  const changed = await sheetOf({ ok: true, result: { card: moved, difference: ['── s/SKILL.md', '+ other'] } });
  assert.equal(label(changed).textContent, t('shNotShown'));
  assert.match(changed.textContent, new RegExp(t('shDiffChanged').slice(0, 30)));
  assert.doesNotMatch(changed.textContent, /\+ other/);
});

test('the sheet labels a difference by what its own read returned, and the card’s count follows: a kept copy gone turns “Shown whole below” into “not shown here”', async () => {
  const { projectView } = await import('../js/views/project.js');
  setLanguage('en');
  const item = { name: '~/.claude/skills', hash: 'aaaaaaaaaaaa', files: [{ path: 's/SKILL.md', change: 'changed' }], shown: 'whole', linesShown: 2, linesChanged: 2 };
  const card = { ...HELD, config: { ...HELD.config, items: [item], guarded: [], pageMayAccept: true } };
  let copyKept = true;
  const opened = [];
  const read = (diff) => (copyKept ? { difference: ['── s/SKILL.md', '- old', '+ new'], shown: { shown: 'whole', linesShown: 2, linesChanged: 2 } }
    : { difference: ['── s/SKILL.md', '  No earlier copy was kept, so there’s nothing to compare it with.'], shown: { shown: 'none' } });
  const app = fakeApp({ route: { name: 'project', id: P, view: 'lead', show: 'asks' }, kinds: ['config.held', 'config.accept', 'lead'],
    state: { cards: new Map([[card.id, card]]), leads: new Map([[P, quietLead]]) },
    reply: (kind, args) => ({ ok: true, result: { card, ...(args.diff ? read(args.diff) : {}) } }) });
  const view = projectView(app, { sheet: { open(parts) { opened.push(parts); }, close() {}, shown: () => false } });
  view.render();
  const box = () => find(view.el, byClass('wait-box'));
  const counted = () => findAll(box(), byClass('hc-not-whole'));
  assert.equal(counted().length, 0, 'drawn whole: nothing counted');
  buttonNamed(box(), t('shShowWhole')).click();
  await flush();
  const sheet = document.createElement('div');
  sheet.append(...opened.at(-1).more);
  await flush();
  await flush();
  const label = () => find(sheet, byClass('held-shown'));
  assert.equal(label().textContent, t('shWhole'));
  assert.equal(counted().length, 0);
  // The kept copy removed after the card was drawn: the next read's lines say so, and so do the label and the count.
  copyKept = false;
  buttonNamed(sheet, t('shShowChanges')).click();
  await flush();
  await flush();
  assert.equal(label().textContent, t('shNotShownWhy', { why: 'No earlier copy was kept, so there’s nothing to compare it with.' }));
  assert.doesNotMatch(label().textContent, new RegExp(t('shWhole')));
  assert.equal(counted().length, 1, 'the card counts it now');
  assert.match(counted()[0].textContent, new RegExp(t('hcNotWhole', { n: 1, m: 1 }).slice(0, 20)));
});

test('a first head (no head recorded: a first look’s base card) has no Accept on the page: its terminal line instead', async () => {
  const { projectView } = await import('../js/views/project.js');
  setLanguage('en');
  const first = { ...MOVED, base: { ...MOVED.base, from: null, fromIs: 'none', reason: 'no head recorded for main yet: its first look' } };
  const app = fakeApp({ route: { name: 'project', id: P, view: 'lead', show: 'asks' }, kinds: ['base.show', 'base.accept', 'base.keep'],
    state: { cards: new Map([[first.id, first]]), leads: new Map([[P, quietLead]]) } });
  const view = projectView(app, { sheet: { open() {}, close() {}, shown: () => false } });
  view.render();
  const box = find(view.el, byClass('wait-box'));
  assert.equal(findAll(box, (el) => el.tag === 'button' && el.textContent === t('acAcceptMove')).length, 0, 'no Accept for a first head');
  // A move from a recorded head keeps its Accept.
  const app2 = fakeApp({ route: { name: 'project', id: P, view: 'lead', show: 'asks' }, kinds: ['base.show', 'base.accept', 'base.keep'],
    state: { cards: new Map([[MOVED.id, MOVED]]), leads: new Map([[P, quietLead]]) } });
  const view2 = projectView(app2, { sheet: { open() {}, close() {}, shown: () => false } });
  view2.render();
  assert.ok(findAll(find(view2.el, byClass('wait-box')), (el) => el.tag === 'button' && el.textContent === t('acAcceptMove')).length);
});

test('a base card whose start the reader gave or the restart snapshot supplied has no Accept on the page: the terminal’s line', async () => {
  const { projectView, baseIsThePages } = await import('../js/views/project.js');
  setLanguage('en');
  assert.equal(baseIsThePages(MOVED.base), true);
  for (const fromIs of ['given', 'unverified', 'none', null, undefined]) assert.equal(baseIsThePages({ ...MOVED.base, fromIs }), false, String(fromIs));
  assert.equal(baseIsThePages({ ...MOVED.base, from: null }), false, 'no start');
  for (const fromIs of ['given', 'unverified']) {
    const card = { ...MOVED, base: { ...MOVED.base, fromIs } };
    const app = fakeApp({ route: { name: 'project', id: P, view: 'lead', show: 'asks' }, kinds: ['base.show', 'base.accept', 'base.keep'],
      state: { cards: new Map([[card.id, card]]), leads: new Map([[P, quietLead]]) } });
    const view = projectView(app, { sheet: { open() {}, close() {}, shown: () => false } });
    view.render();
    const box = find(view.el, byClass('wait-box'));
    assert.equal(findAll(box, (el) => el.tag === 'button' && el.textContent === t('acAcceptMove')).length, 0, `no Accept for ${fromIs}`);
  }
});

test('a first head offers no "Take the base as it is": it is no move, and the node never takes it from a page', async () => {
  const { baseMoveOf } = await import('../js/views/drive.js');
  const first = { ...MOVED, base: { ...MOVED.base, from: null, fromIs: 'none' } };
  assert.equal(baseMoveOf(fakeApp({ state: { cards: new Map([[first.id, first]]) } }), SITE_ROOT), null);
  assert.equal(baseMoveOf(fakeApp({ state: { cards: new Map([[MOVED.id, MOVED]]) } }), SITE_ROOT)?.id, MOVED.id);
});

