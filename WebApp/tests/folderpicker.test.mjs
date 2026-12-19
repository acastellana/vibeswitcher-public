// The folder picker (js/views/folderpicker.js; the v2 design's "Browsing the node's folders"): from the folder field of
// New project and New session, the node's folders as `folder.list` gives them. Browse is there only where the page may
// ask (it acts, the node lists the kind, the level isn't `confirm`); it lists the home, goes in and up, and puts the
// folder shown in the field, which stays a typed field; a closed sub-folder and each of the node's refusals say why in
// plain words, and that a path can still be typed; the keys work. In English and Spanish, on tests/fakedom.test.mjs's
// stand-in DOM over the real store, answered by the mock's invented tree (which answers as the node does).
// Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { installDom, find, findAll, byClass } from './fakedom.test.mjs';

installDom();
const { setLanguage, t } = await import('../js/i18n.js');
const { createStore } = await import('../js/store.js');
const { newLeadForm, newSessionForm } = await import('../js/views/drive.js');
const { folderBrowse, browses, nodeCrumb, folderRefusal } = await import('../js/views/folderpicker.js');
const { createMock } = await import('../js/mock.js');

// Every request the page made answered (the mock answers a moment later, as a node does), and what follows drawn.
const pending = [];
const flush = async () => {
  while (pending.length) await pending.shift().catch(() => {});
  await new Promise((resolve) => setImmediate(resolve));
};
const HOME = '/home/dev';
const ACTS = ['read', 'draft', 'watch', 'act'];

// The mock node, started, to answer `folder.list` from its tree.
async function mockNode(options = {}) {
  const kinds = { list: null };
  let ready;
  const snapshot = new Promise((resolve) => { ready = resolve; });
  const mock = createMock({ apply(message) { if (message.kind === 'snapshot') ready(); }, setKinds(list) { kinds.list = list; }, setConnection() {}, chatSnapshot() {}, chatOps() {} },
    { still: true, ...options });
  mock.start();
  await snapshot;
  return { mock, kinds: kinds.list };
}

// The real store over a feed that sends each `folder.list` to the mock (or to `answer`, when the test answers itself).
async function rig({ kinds = ['folder.list', 'lead', 'session.new'], rights = ACTS, level = 'trust', answer = null, mockOptions = {} } = {}) {
  const { mock } = await mockNode(mockOptions);
  const store = createStore({ later: () => () => {} });
  const sent = [];
  store.connect({
    request(message) {
      if (message.kind === 'session.presets') return Promise.resolve({ ok: true, result: { presets: [], problems: [] } });
      sent.push(message);
      if (message.kind !== 'folder.list') return Promise.resolve({ ok: true, result: {} });
      const reply = answer ? answer(message) : mock.request(message);
      if (!answer) pending.push(reply);
      return reply;
    },
    subscribeChat() {}, unsubscribeChat() {}, resync() {},
  });
  store.setKinds(kinds, null, rights);
  store.reconcile('sessions', []);
  store.reconcile('leads', []);
  store.reconcile('node', [{ id: 'local', node: 'local', home: HOME, web: { acts: { level, on: level !== 'off' } } }]);
  const app = { store, ui: { state: { route: { name: 'new' } }, go() {}, subscribe() {} }, later: () => () => {} };
  return { store, app, sent, asked: () => sent.filter((one) => one.kind === 'folder.list').map((one) => one.args) };
}

const field = (el) => find(el, (node) => node.tag === 'input' && node.classList.contains('answer-input') && !node.classList.contains('model-input'));
const browse = (el) => find(el, byClass('folder-browse'));
const panel = (el) => find(el, byClass('folder-picker'));
const rows = (el) => findAll(el, byClass('fp-row'));
const names = (el) => rows(el).map((row) => find(row, byClass('fp-name')).textContent);
const row = (el, name) => rows(el).find((one) => find(one, byClass('fp-name')).textContent === name);
const said = (el) => find(el, byClass('fp-said')).textContent;
const trail = (el) => find(el, byClass('fp-crumbs')).shownText;
const key = (el, name) => find(el, byClass('fp-list')).dispatch('keydown', { key: name });
async function opened(r, typed = '') {
  const form = newLeadForm(r.app);
  if (typed) { field(form.el).value = typed; field(form.el).dispatch('input'); }
  browse(form.el).click();
  await flush();
  return form;
}

test('Browse is beside the folder field only where the page may ask: it acts, the node lists the kind, and the level is not confirm', async () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const acting = await rig();
    for (const form of [newLeadForm(acting.app), newSessionForm(acting.app, { folder: () => '' })]) {
      assert.equal(browse(form.el).hidden, false);
      assert.equal(browse(form.el).textContent, t('fpBrowse'));
      assert.equal(browse(form.el).getAttribute('aria-expanded'), 'false');
      assert.equal(panel(form.el).hidden, true, 'closed until asked for');
    }
    assert.equal(acting.asked().length, 0, 'nothing is asked of the node before Browse is pressed');
    // An older node (it lists no folder.list), a page that only reads and drafts (the tailnet's, the phone's), and the
    // level confirm: today's typed field, no button.
    for (const [why, options] of [['an older node', { kinds: ['lead', 'session.new'] }], ['a reading page', { rights: ['read', 'draft'] }],
      ['a watching page', { rights: ['read', 'draft', 'watch'] }], ['the level confirm', { level: 'confirm' }]]) {
      const r = await rig(options);
      assert.equal(browses(r.app), false, why);
      for (const form of [newLeadForm(r.app), newSessionForm(r.app, { folder: () => '' })]) {
        assert.equal(browse(form.el).hidden, true, `${why}: no dead button`);
        assert.equal(panel(form.el).hidden, true);
        const path = field(form.el);
        path.value = '~/projects/example-site';
        path.dispatch('input');
        assert.equal(path.value, '~/projects/example-site', `${why}: the field is typed as before`);
      }
      assert.equal(r.asked().length, 0, why);
    }
  }
  setLanguage('en');
});

test('a page that stops acting loses Browse, and an open picker closes; acting again brings it back', async () => {
  const r = await rig();
  const form = await opened(r);
  assert.equal(panel(form.el).hidden, false);
  r.store.setKinds(['folder.list', 'lead'], null, ['read', 'draft']);
  form.update([]);
  assert.equal(browse(form.el).hidden, true);
  assert.equal(panel(form.el).hidden, true);
  r.store.setKinds(['folder.list', 'lead'], null, ACTS);
  form.update([]);
  assert.equal(browse(form.el).hidden, false);
});

test('opening lists the home with the node’s name; a click goes in; the breadcrumbs go up; Use puts the folder in the field', async () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const r = await rig();
    const form = await opened(r);
    assert.deepEqual(r.asked(), [{}], 'the home, asked with no folder');
    assert.equal(browse(form.el).getAttribute('aria-expanded'), 'true');
    assert.equal(panel(form.el).hidden, false);
    assert.deepEqual(names(form.el).slice(0, 6), ['Archive', 'backups-locked', 'dev', 'nas', 'photos', 'projects']);
    assert.match(trail(form.el), new RegExp(`^${t('fpThisNode')}~$`), 'the node’s name, then the home');
    assert.equal(find(form.el, byClass('fp-use')).textContent, t('fpUse', { folder: '~' }));
    assert.match(panel(form.el).shownText, new RegExp(t('fpNote').slice(0, 30)), 'what isn’t listed, and that a path can be typed');

    row(form.el, 'projects').click();
    await flush();
    assert.deepEqual(r.asked().at(-1), { folder: `${HOME}/projects` });
    assert.deepEqual(names(form.el), ['empty-idea', 'example-api', 'example-docs', 'example-payouts', 'example-site', 'notes']);
    assert.match(row(form.el, 'example-site').shownText, new RegExp(`${t('fpRepository')}.*${t('fpProject')}`), 'a repository, and a project already (a lead runs there)');
    assert.match(row(form.el, 'example-api').shownText, new RegExp(t('fpRepository')));
    assert.doesNotMatch(row(form.el, 'example-api').shownText, new RegExp(t('fpProject')));
    assert.doesNotMatch(row(form.el, 'empty-idea').shownText, new RegExp(t('fpRepository')));
    assert.match(trail(form.el), /~projects$/);

    row(form.el, 'example-site').click();
    await flush();
    assert.deepEqual(names(form.el), ['pages', 'scripts', 'web']);
    assert.equal(find(form.el, byClass('fp-use')).textContent, t('fpUse', { folder: '~/projects/example-site' }));
    // Up by a breadcrumb: the home's.
    find(form.el, (node) => node.classList?.contains('fp-crumb') && node.textContent === '~').click();
    await flush();
    assert.deepEqual(r.asked().at(-1), {});
    assert.equal(names(form.el)[0], 'Archive');
    // In again, and picked.
    row(form.el, 'dev').click();
    await flush();
    row(form.el, 'vibeswitcher').click();
    await flush();
    find(form.el, byClass('fp-use')).click();
    assert.equal(field(form.el).value, '~/dev/vibeswitcher', 'the folder shown is in the field, with ~ for the home');
    assert.equal(panel(form.el).hidden, true, 'and the picker is closed');
    assert.equal(browse(form.el).getAttribute('aria-expanded'), 'false');
    assert.equal(find(form.el, (node) => node.tag === 'button' && node.classList.contains('start-button')).textContent, t('drStartLeadIn', { name: 'vibeswitcher' }));
  }
  setLanguage('en');
});

test('New session: the folder picked goes in its field, and the node is asked for that folder’s presets as for a typed one', async () => {
  const r = await rig({ kinds: ['folder.list', 'session.new', 'session.presets'] });
  const form = newSessionForm(r.app, { folder: () => '' });
  browse(form.el).click();
  await flush();
  row(form.el, 'dev').click();
  await flush();
  find(form.el, byClass('fp-use')).click();
  assert.equal(field(form.el).value, '~/dev');
  assert.equal(find(form.el, (node) => node.tag === 'button' && node.classList.contains('start-button')).disabled, false);
});

test('the typed path still works: nothing is asked for it, the picker starts where it points, and a path the node does not list starts at the home', async () => {
  const typed = await rig();
  const form = newLeadForm(typed.app);
  field(form.el).value = '/srv/projects/api';
  field(form.el).dispatch('input');
  assert.equal(typed.asked().length, 0, 'a typed path asks the node nothing');
  assert.equal(find(form.el, (node) => node.tag === 'button' && node.classList.contains('start-button')).textContent, t('drStartLeadIn', { name: 'api' }), 'a folder outside the home is typed, as before');

  // The field points inside the home: the picker opens there.
  const inside = await rig();
  const there = await opened(inside, '~/dev/experiments');
  assert.deepEqual(inside.asked(), [{ folder: `${HOME}/dev/experiments` }]);
  assert.deepEqual(names(there.el), ['spike-queue', 'spike-render']);
  // Outside the home: the home, with no refusal asked for. Inside it but not listed (not there, hidden): asked, then the home.
  const outside = await rig();
  const elsewhere = await opened(outside, '/srv/projects/api');
  assert.deepEqual(outside.asked(), [{}]);
  assert.equal(said(elsewhere.el), '');
  assert.equal(field(elsewhere.el).value, '/srv/projects/api', 'the field keeps what was typed until a folder is used');
  for (const path of ['~/dev/gone', '~/.ssh']) {
    const r = await rig();
    const start = await opened(r, path);
    await flush();
    assert.deepEqual(r.asked(), [{ folder: HOME + path.slice(1) }, {}], path);
    assert.equal(names(start.el)[0], 'Archive');
    assert.equal(said(start.el), '', `${path}: opening says nothing of a refusal`);
  }
});

test('a refused folder, a closed one, an empty one and a cut list each say why in plain words, and that a path can be typed', async () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const r = await rig();
    const form = await opened(r);
    // A folder the node can't read: the node's sentence, in the page's language; the listing stays.
    row(form.el, 'backups-locked').click();
    await flush();
    assert.equal(said(form.el), t('fpUnreadable'));
    assert.ok(find(form.el, byClass('fp-said')).classList.contains('refused'));
    assert.deepEqual(names(form.el).slice(0, 3), ['Archive', 'backups-locked', 'dev'], 'what was listed stays, to go elsewhere');
    // Another disk, and a name the page can't show exactly: listed dimmed, with why; a click asks the node nothing.
    const before = r.asked().length;
    const nas = row(form.el, 'nas');
    assert.equal(nas.getAttribute('aria-disabled'), 'true');
    assert.match(nas.shownText, new RegExp(t('fpClosedMount')));
    nas.click();
    assert.equal(said(form.el), t('fpClosedMountWhy'));
    const odd = rows(form.el).find((one) => one.shownText.includes('report-final'));
    assert.match(odd.shownText, new RegExp(t('fpClosedName')));
    odd.click();
    assert.equal(said(form.el), t('fpClosedNameWhy'));
    assert.equal(r.asked().length, before, 'a closed folder is never asked for');
    // A folder with more sub-folders than the node lists says the list is cut.
    row(form.el, 'photos').click();
    await flush();
    assert.equal(rows(form.el).length, 500);
    assert.equal(said(form.el), t('fpMore'));
    // An empty folder says so, and can still be used.
    find(form.el, (node) => node.classList?.contains('fp-crumb') && node.textContent === '~').click();
    await flush();
    row(form.el, 'projects').click();
    await flush();
    row(form.el, 'empty-idea').click();
    await flush();
    assert.equal(rows(form.el).length, 0);
    assert.equal(said(form.el), t('fpEmpty'));
    assert.equal(find(form.el, byClass('fp-use')).disabled, false);
    for (const words of [t('fpUnreadable'), t('fpClosedMountWhy'), t('fpClosedNameWhy'), t('fpMore'), t('fpNotListed'), t('fpSlow'), t('fpNote')]) {
      assert.match(words, code === 'en' ? /type|typ/ : /escrib/, `${words}: a path can still be typed`);
    }
  }
  setLanguage('en');

  // The node's other answers, and a page that stopped acting meanwhile.
  for (const [error, words] of [
    [{ code: 'refused', message: "The node's disk didn't answer in time. You can still type the path." }, t('fpSlow')],
    [{ code: 'refused', message: 'Two folder listings are under way: ask again in a moment.' }, t('fpBusy')],
    [{ code: 'refused', message: "The page lists only folders inside your home that aren't hidden, links or other disks. A folder elsewhere: type its path." }, t('fpNotListed')],
    [{ code: 'acts-ended', message: 'this page doesn’t act now' }, `${t('acEnded')} ${t('fpTypeInstead')}`],
    [{ code: 'refused', message: 'words this page has never seen' }, `words this page has never seen ${t('fpTypeInstead')}`],
  ]) {
    assert.equal(folderRefusal(error), words);
    const r = await rig({ answer: () => Promise.resolve({ ok: false, error }) });
    const form = await opened(r);
    assert.equal(said(form.el), words);
    assert.equal(rows(form.el).length, 0);
    assert.match(trail(form.el), /~$/, 'the breadcrumbs still say where the home is');
  }
  // The mock's ?refuse=folder.list: a slow disk.
  const slow = await rig({ mockOptions: { refuse: ['folder.list'] } });
  assert.equal(said((await opened(slow)).el), t('fpSlow'));
});

test('the keyboard: arrows choose, Enter or → goes in, Backspace or ← goes up, Escape closes and gives the keyboard back to Browse', async () => {
  const r = await rig();
  const form = await opened(r);
  const list = find(form.el, byClass('fp-list'));
  assert.equal(list.getAttribute('role'), 'listbox');
  assert.equal(list.getAttribute('tabindex'), '0');
  const chosen = () => rows(form.el).findIndex((one) => one.getAttribute('aria-selected') === 'true');
  assert.equal(chosen(), 0);
  key(form.el, 'ArrowDown');
  key(form.el, 'ArrowDown');
  assert.equal(chosen(), 2);
  assert.equal(list.getAttribute('aria-activedescendant'), rows(form.el)[2].id);
  key(form.el, 'ArrowUp');
  key(form.el, 'ArrowUp');
  key(form.el, 'ArrowUp');
  assert.equal(chosen(), 0, 'it stops at the first');
  key(form.el, 'End');
  assert.equal(chosen(), rows(form.el).length - 1);
  key(form.el, 'Home');
  key(form.el, 'ArrowDown');
  key(form.el, 'ArrowDown');
  key(form.el, 'Enter');
  await flush();
  assert.deepEqual(r.asked().at(-1), { folder: `${HOME}/dev` });
  key(form.el, 'ArrowRight');
  await flush();
  assert.deepEqual(r.asked().at(-1), { folder: `${HOME}/dev/api-server` });
  key(form.el, 'Backspace');
  await flush();
  assert.deepEqual(r.asked().at(-1), { folder: `${HOME}/dev` });
  key(form.el, 'ArrowLeft');
  await flush();
  assert.deepEqual(r.asked().at(-1), {}, 'up to the home');
  const count = r.asked().length;
  key(form.el, 'Backspace');
  await flush();
  assert.equal(r.asked().length, count, 'never above the home');
  // The list keeps the keyboard in an empty folder too: it is always drawn (no rule of the stylesheet hides it when it
  // is empty), so Backspace still goes up from there.
  const css = readFileSync(join(dirname(fileURLToPath(import.meta.url)), '../style.css'), 'utf8');
  assert.doesNotMatch(css, /\.fp-list:empty/);
  assert.match(css, /\.fp-list \{[^}]*min-height/);
  // A key the list doesn't take is left to the page.
  let prevented = 0;
  list.dispatch('keydown', { key: 'a', preventDefault() { prevented += 1; } });
  list.dispatch('keydown', { key: 'ArrowDown', preventDefault() { prevented += 1; } });
  assert.equal(prevented, 1);
  let focused = 0;
  browse(form.el).focus = () => { focused += 1; };
  panel(form.el).dispatch('keydown', { key: 'Escape' });
  assert.equal(panel(form.el).hidden, true);
  assert.equal(focused, 1, 'the keyboard goes back to Browse');
  assert.equal(field(form.el).value, '', 'closing picks nothing');
});

test('a reply that comes after the picker closed, or after another folder was asked for, draws nothing', async () => {
  const waiting = [];
  const r = await rig({ answer: (message) => new Promise((resolve) => waiting.push({ message, resolve })) });
  const form = newLeadForm(r.app);
  // The keyboard goes to the list when its first listing is drawn, not before (there is nothing to choose until then).
  let focused = 0;
  find(form.el, byClass('fp-list')).focus = () => { focused += rows(form.el).length ? 1 : 100; };
  browse(form.el).click();
  assert.equal(focused, 0, 'not before the node answered');
  panel(form.el).dispatch('keydown', { key: 'Escape' });
  waiting[0].resolve({ ok: true, result: { root: HOME, folder: HOME, folders: [{ name: 'late' }], more: false } });
  await flush();
  assert.equal(rows(form.el).length, 0);
  browse(form.el).click();
  waiting[1].resolve({ ok: true, result: { root: HOME, folder: HOME, folders: [{ name: 'one' }, { name: 'two' }], more: false } });
  await flush();
  assert.equal(focused, 1, 'once, with the rows drawn');
  row(form.el, 'one').click();
  row(form.el, 'two').click();
  waiting[2].resolve({ ok: true, result: { root: HOME, folder: `${HOME}/one`, folders: [{ name: 'in-one' }], more: false } });
  waiting[3].resolve({ ok: true, result: { root: HOME, folder: `${HOME}/two`, folders: [{ name: 'in-two' }], more: false } });
  await flush();
  assert.deepEqual(names(form.el), ['in-two'], 'only the last folder asked for is drawn');
  // What the node sends is text, never markup, and a row without a name is left out.
  find(form.el, (node) => node.classList?.contains('fp-crumb') && node.textContent === '~').click();
  waiting[4].resolve({ ok: true, result: { root: HOME, folder: HOME, folders: [{ name: '<img src=x onerror=alert(1)>' }, { repository: true }, null], more: false } });
  await flush();
  assert.deepEqual(names(form.el), ['<img src=x onerror=alert(1)>']);
  assert.equal(findAll(form.el, (node) => node.tag === 'img').length, 0);
});

test('the node’s name is what the page has today, and a frame’s own identity element is taken as it is', async () => {
  const r = await rig();
  assert.equal(nodeCrumb(r.app).textContent, t('fpThisNode'));
  r.store.reconcile('node', [{ id: 'local', node: 'local', home: HOME, machine: { name: 'build-server', system: 'linux' } }]);
  assert.equal(nodeCrumb(r.app).textContent, 'build-server', 'a node that names itself is named');
  const identity = { tag: 'given' };
  assert.equal(nodeCrumb({ ...r.app, nodeIdentity: () => identity }), identity);
  const picker = folderBrowse(r.app, { current: () => '', pick() {} });
  assert.ok(picker.button && picker.panel && typeof picker.update === 'function');
});

test('the page’s English words for the node’s refusals are the node’s own sentences', () => {
  setLanguage('en');
  const swift = readFileSync(join(dirname(fileURLToPath(import.meta.url)), '../../Sources/VibeNode/Server/FolderListRequest.swift'), 'utf8');
  for (const [name, key] of [['notListed', 'fpNotListed'], ['unreadable', 'fpUnreadable'], ['slow', 'fpSlow'], ['busy', 'fpBusy']]) {
    const sentence = new RegExp(`static let ${name} = "([^"]+)"`).exec(swift)?.[1];
    assert.ok(sentence, name);
    assert.equal(t(key), sentence, name);
    assert.equal(folderRefusal({ code: 'refused', message: sentence }), sentence);
    assert.doesNotMatch(sentence, /\//, 'no path in a refusal');
  }
});

test('the mock lists folder.list (not with ?older) and answers as the node does: folders only, one sentence for everything it does not list', async () => {
  const { mock, kinds } = await mockNode();
  assert.ok(kinds.includes('folder.list'));
  const home = await mock.request({ kind: 'folder.list', args: {} });
  assert.equal(home.result.root, HOME);
  assert.equal(home.result.folder, HOME);
  assert.equal(home.result.more, false);
  for (const one of home.result.folders) assert.deepEqual(Object.keys(one).filter((field) => !['name', 'repository', 'project', 'closed'].includes(field)), [], 'a name and its marks, nothing else');
  assert.deepEqual(home.result.folders.find((one) => one.name === 'nas'), { name: 'nas', closed: 'mount' });
  const refusals = new Set();
  for (const folder of ['/etc', '/home/other', `${HOME}/gone`, `${HOME}/dev/gone`, `${HOME}/.ssh`, `${HOME}/dev/../dev`, `${HOME}/nas`, `${HOME}x`]) {
    const reply = await mock.request({ kind: 'folder.list', args: { folder } });
    assert.equal(reply.ok, false, folder);
    refusals.add(JSON.stringify(reply.error));
  }
  assert.equal(refusals.size, 1, 'the same answer whether or not the folder is there');
  const photos = await mock.request({ kind: 'folder.list', args: { folder: `${HOME}/photos` } });
  assert.equal(photos.result.folders.length, 500);
  assert.equal(photos.result.more, true);
  const { kinds: older } = await mockNode({ older: true });
  assert.ok(!older.includes('folder.list'));
});
