// Every setting from the page (docs/superpowers/specs/2026-11-29-v2-settings-in-page-design.md): at `web_acts trust`,
// every setting the node lets a page set (its rule `sets`, class (a)) has a control in the page that changes it, with no
// command to copy, and the page says what the node answered: the value now and the one before. On
// tests/fakedom.test.mjs's stand-in DOM, over the mock's catalog (the node's shape). Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { installDom, find, findAll, byClass, button } from './fakedom.test.mjs';

process.env.TZ = 'UTC';
installDom();
const { setLanguage, t } = await import('../js/i18n.js');
const { settingsView, editor, nowWas } = await import('../js/views/settings.js');
const { createMock } = await import('../js/mock.js');
const settle = () => new Promise((resolve) => setImmediate(resolve));

const SITE = '/home/dev/projects/example-site';

// The mock's catalog, as `settings` answers it: the node's and the site's project's.
async function catalog() {
  const mock = createMock({ apply() {}, setConnection() {}, chatSnapshot() {} }, { still: true });
  const node = await mock.request({ v: 1, id: '1', kind: 'settings', args: {} });
  const site = await mock.request({ v: 1, id: '2', kind: 'settings', args: { folder: SITE } });
  mock.stop();
  return [...node.result.node.settings.map((one) => ({ setting: one, folder: null })),
    ...site.result.project.settings.map((one) => ({ setting: one, folder: SITE }))];
}

// An app that acts for you (`set` listed), its requests answered as the node answers `set`: the value and the one before.
function actingApp() {
  const sent = [];
  const store = {
    state: { node: null, connection: 'live', sessions: new Map(), leads: new Map(), boards: new Map(), cards: new Map() },
    acts: () => true,
    can: (kind) => kind === 'set',
    subscribe() {},
    request: (kind, args) => { sent.push({ kind, args }); return Promise.resolve({ ok: true, result: { key: args.key, value: args.value, was: 'before' } }); },
  };
  return { store, sent };
}

// A value the setting takes, other than the one it has.
function another(setting) {
  switch (setting.form) {
    case 'flag': return setting.value === 'on' ? 'off' : 'on';
    case 'choice': return setting.choices.find((one) => one !== setting.value);
    case 'count': return /^(\d+) to/.exec(setting.limits || '')?.[1] ?? '1';
    case 'number': return '2';
    case 'model': return 'sonnet';
    case 'folder': return '~/work';
    case 'paths': return 'src/**';
    default: return 'one rule';
  }
}

const copies = (el) => findAll(el, byClass('copy-button'));

test('every setting a page sets (class a) has a control that sets it from the page, and no command', async () => {
  const all = await catalog();
  const plain = all.filter(({ setting }) => setting.page === 'sets');
  // The settings of class (a) in the node's catalog (NodeSettings: `page: .sets`), max_workers among them (the lead's
  // answer of 2026-11-29): none left out of the page.
  assert.deepEqual(plain.map(({ setting }) => setting.key).sort(), ['ai_summaries', 'boost', 'boost_heavy_slots', 'boost_load_threshold', 'boost_max_sessions',
    'boost_max_workers', 'ignore_usage_limits', 'lead_advisor', 'lead_model', 'lead_rotation', 'load_threshold', 'max_workers', 'merge_load_wait_min', 'node_heavy_slots',
    'node_max_sessions', 'projects_folder', 'prompt_audit', 'prompt_audit_days', 'wait_alert_minutes', 'worker_advisor']);
  for (const code of ['en', 'es']) {
    setLanguage(code);
    for (const { setting, folder } of plain) {
      const app = actingApp();
      const value = another(setting);
      const box = editor(setting, folder, new Map([[setting.key, value]]), app);
      assert.deepEqual(copies(box), [], `${setting.key}: no line to copy`);
      assert.doesNotMatch(box.textContent, /vibeswitcher set/, setting.key);
      find(box, button(t('acSet'))).click();
      await settle();
      assert.deepEqual(app.sent, [{ kind: 'set', args: { ...(folder ? { folder } : {}), key: setting.key, value } }], setting.key);
      // The node's answer said beside Set: the value now and the one before.
      assert.match(box.textContent, new RegExp(t('svNowWas', { value, was: 'before' }).replace(/[.*+?^${}()|[\]\\]/g, '\\$&')), setting.key);
    }
  }
  setLanguage('en');
});

test('max_workers, a guard rail, is set from the page like the other plain settings', async () => {
  const all = await catalog();
  const { setting, folder } = all.find(({ setting: one }) => one.key === 'max_workers');
  assert.equal(setting.page, 'sets');
  assert.ok(setting.guardRail, 'still marked as a guard rail');
  const app = actingApp();
  const box = editor(setting, folder, new Map([[setting.key, '6']]), app);
  find(box, button('Set')).click();
  await settle();
  assert.deepEqual(app.sent, [{ kind: 'set', args: { folder: SITE, key: 'max_workers', value: '6' } }]);
  assert.match(box.textContent, /Now: 6\. Was: before\./);
});

test('the receipt says the value now and the one before, kept on the row once Settings reads the values again', async (ctx) => {
  assert.equal(nowWas({ value: '8', was: '6' }), 'Now: 8. Was: 6.');
  assert.equal(nowWas({ value: '', was: 'x' }), `Now: ${t('svEmpty')}. Was: x.`);
  assert.equal(nowWas({ value: 'first line\nsecond', was: 'old' }), 'Now: first line. Was: old.', 'a long text by its first line');
  assert.equal(nowWas({}), '', 'an older node that says neither: nothing');
  // The view: Set on node_heavy_slots, then the settings read again: the row keeps the receipt.
  const mock = createMock({ apply() {}, setConnection() {}, chatSnapshot() {} }, { still: true });
  ctx.after(() => mock.stop());
  // Each request's reply, awaited by the test: the event it waits on (the mock answers after its latency).
  const sent = [];
  let replies = [];
  const answered = async () => { while (replies.length) { const now = replies; replies = []; await Promise.all(now); await settle(); } };
  const store = {
    state: { node: null, connection: 'live', phrase: null, pageWords: null, sessions: new Map(), leads: new Map(), boards: new Map(), cards: new Map(),
      cardKeys: new Map(), acting: new Map(), draftRefused: new Map() },
    acts: () => true,
    can: () => true,
    subscribe() {},
    read: (kind, args) => { sent.push(kind); const reply = mock.request({ v: 1, id: String(sent.length), kind, args }); replies.push(reply); return reply; },
    request: (kind, args) => { sent.push(kind); const reply = mock.request({ v: 1, id: String(sent.length), kind, args }); replies.push(reply); return reply; },
  };
  const listeners = [];
  const ui = { state: { route: { name: 'settings', id: null, section: 'machine-wide-limits' } }, subscribe(fn) { listeners.push(fn); }, go() {} };
  const app = { store, ui };
  ctx.after(() => { ui.state.route = { name: 'home' }; for (const fn of listeners) fn('route'); });
  const view = settingsView(app);
  await answered();
  const row = () => find(view.columns.detail, (node) => node.dataset?.key === 'node_heavy_slots');
  assert.ok(row(), view.columns.detail.textContent.slice(0, 300));
  find(row(), button('Change')).click();
  const field = find(row(), byClass('setting-input'));
  field.value = '5';
  field.dispatch('input');
  find(row(), button('Set')).click();
  await answered();
  assert.ok(sent.includes('set'), sent.join());
  assert.match(row().textContent, /Now: 5\. Was: 3\./, row().textContent);
  assert.match(find(row(), byClass('setting-value')).textContent, /^5$/, 'the row shows the value now');
});
