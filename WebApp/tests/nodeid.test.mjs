// The node you are on (2026-11-29, the web UI design's "The node you are on"): the page never leaves a doubt which
// machine a tab shows or where an action happens. The tab's title starts with the node's name; the frame's identity
// is on every view (the left column's head, a strip where that column is a drawer); every start surface names the
// node and repeats it in its confirmation and refusal; a long or odd name is elided and inert; a node that sends no
// name falls back in plain words; a page that isn't paired names only its address and this browser's memory.
// Drawn on tests/fakedom.test.mjs's stand-in DOM. Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { installDom, find, findAll, byClass, button } from './fakedom.test.mjs';

installDom();
const { setLanguage, t, TABLES } = await import('../js/i18n.js');
const { createStore } = await import('../js/store.js');
const nodeid = await import('../js/nodeid.js');
const { identity, shownName, tabTitle, subLine, recall, remember, keepsName, REMEMBERED, NAME_LIMIT, SHORT_LIMIT } = nodeid;
const { titled } = await import('../js/notify.js');
const { leftColumn } = await import('../js/views/left.js');
const { nodeIdentity, nodeTag } = await import('../js/views/nodeid.js');
const { framePage } = await import('../js/views/frame.js');
const { identityCard } = await import('../js/views/node.js');
const { newSessionForm, newLeadForm, newProjectForm, projectWords, resumeOrLine } = await import('../js/views/drive.js');
const { ownSessionsView, newProjectView } = await import('../js/views/own.js');

const read = (path) => readFileSync(new URL(path, import.meta.url), 'utf8');
const APP = read('../app.js');
const CSS = read('../style.css').replace(/\/\*[\s\S]*?\*\//g, '');
const flush = () => new Promise((resolve) => setImmediate(resolve));

const DEVBOX = { name: 'devbox', system: 'linux' };
const LONG = `rack07-gpu-worker-‮gnp.exe-\u001b[31m-${'x'.repeat(300)}`;

// A storage of its own (the browser's localStorage), for this browser's memory of the node.
function memory() {
  const kept = new Map();
  return { kept, getItem: (key) => kept.get(key) ?? null, setItem: (key, value) => kept.set(key, String(value)), removeItem: (key) => kept.delete(key) };
}

// A store holding a node (its machine as given; null: a node before the field) and the page's rights.
function nodeStore({ machine = DEVBOX, connection = 'live', kinds = ['session.new', 'session.presets', 'session.resume', 'lead', 'project.new', 'set', 'brief'], replies = {} } = {}) {
  const store = createStore();
  const sent = [];
  store.connect({
    request(message) {
      if (message.kind === 'session.presets') return Promise.resolve({ ok: true, result: { presets: [], problems: [] } });
      sent.push(message);
      return Promise.resolve((replies[message.kind] || (() => ({ ok: true, result: {} })))(message.args));
    },
    subscribeChat() {}, unsubscribeChat() {}, resync() {},
  });
  store.setKinds(kinds, null, ['read', 'draft', 'watch', 'act']);
  store.reconcile('node', [{ node: 'local', home: '/home/dev', notices: ['a notice'], web: { acts: { on: true, level: 'trust', since: '2026-11-29T07:00:00.000Z' } },
    server: { commit: 'f62aef61aaaa', startedAt: '2026-11-29T05:00:00.000Z' }, ...(machine === null ? {} : { machine }) }]);
  store.reconcile('sessions', []);
  store.reconcile('leads', []);
  store.setConnection(connection);
  return { store, sent };
}
const appOf = (store, route = { name: 'home' }) => ({ store, ui: { state: { route }, subscribe() {}, go() {} } });
const typed = (el, value, index = 0) => { const input = findAll(el, (node) => node.tag === 'input')[index]; input.value = value; input.dispatch('input'); };

test('the identity: the machine’s name and system from the node, whether it answers, the address; this browser’s memory only while a paired tab connects', () => {
  setLanguage('en');
  const live = identity({ connection: 'live', node: { machine: DEVBOX } }, { host: '192.168.1.20:8765' });
  assert.equal(live.name, 'devbox');
  assert.equal(live.from, 'node');
  assert.equal(live.systemWords, 'Linux');
  assert.equal(live.reach, 'live');
  assert.equal(subLine(live), 'Linux · Connected');
  assert.equal(live.label, 'devbox');
  assert.equal(identity({ connection: 'reconnecting', node: { machine: { name: 'mac', system: 'macos' } } }).reachWords, 'Reconnecting…');
  assert.equal(identity({ connection: 'reconnecting', node: { machine: { name: 'mac', system: 'macos' } } }).systemWords, 'macOS');
  assert.equal(identity({ connection: 'connecting' }, { unreachable: true }).reachWords, 'Not answering');
  // The same name, the same tint and letter; another name, (here) another tint.
  assert.equal(identity({ node: { machine: DEVBOX } }).tint, identity({ node: { machine: DEVBOX } }).tint);
  assert.notEqual(identity({ node: { machine: DEVBOX } }).tint, identity({ node: { machine: { name: 'build-server', system: 'linux' } } }).tint);
  assert.equal(live.initial, 'D');
  // While a paired tab connects (its token), the name this browser last saw here; never on a page that isn't paired.
  const remembered = { name: 'devbox', system: 'linux' };
  assert.equal(identity({ connection: 'connecting', node: null }, { remembered, host: 'h:1' }).from, 'remembered');
  const unpaired = identity({ connection: 'unpaired', node: null }, { remembered, host: '127.0.0.1:8765' });
  assert.equal(unpaired.name, null, 'an unpaired page knows only its address');
  assert.equal(unpaired.label, '127.0.0.1:8765');
  assert.equal(subLine(unpaired), 'Not paired');
  assert.equal(identity({ connection: 'revoked', node: null }, { remembered, host: 'h:1' }).name, null);
  // A system this page doesn't know is no word at all.
  assert.equal(identity({ node: { machine: { name: 'box', system: 'plan9' } } }).systemWords, null);
});

test('the tab’s title starts with the node’s name, the count after it, so two nodes’ tabs differ in the tab bar', () => {
  setLanguage('en');
  const devbox = identity({ node: { machine: DEVBOX } });
  const server = identity({ node: { machine: { name: 'build-server', system: 'linux' } } });
  assert.equal(tabTitle(devbox, 'example-site'), 'devbox — example-site · VibeSwitcher');
  assert.equal(tabTitle(devbox), 'devbox — VibeSwitcher');
  // notify.js's count goes after the name, and comes off again.
  assert.equal(titled(tabTitle(devbox, 'example-site'), 3), 'devbox — (3) example-site · VibeSwitcher');
  assert.equal(titled(titled(tabTitle(devbox, 'example-site'), 3), 2), 'devbox — (2) example-site · VibeSwitcher');
  assert.equal(titled(titled(tabTitle(devbox, 'example-site'), 3), 0), 'devbox — example-site · VibeSwitcher');
  assert.ok(titled(tabTitle(server, 'example-site'), 3).startsWith('build-server — '));
  assert.notEqual(titled(tabTitle(devbox, 'x'), 1).slice(0, 6), titled(tabTitle(server, 'x'), 1).slice(0, 6));
  // A title without a node keeps the old rule.
  assert.equal(titled('VibeSwitcher', 2), '(2) VibeSwitcher');
  // A name can't take the title's separator; a long one leaves the view in sight.
  assert.equal(tabTitle(identity({ node: { machine: { name: 'a — b', system: 'linux' } } }), 'v'), 'a - b — v · VibeSwitcher');
  const long = tabTitle(identity({ node: { machine: { name: 'x'.repeat(200), system: 'linux' } } }), 'example-site');
  assert.ok(long.endsWith('… — example-site · VibeSwitcher') && long.length < 80, long);
  // Without a name, the address the page came from.
  assert.equal(tabTitle(identity({ connection: 'live', node: {} }, { host: '127.0.0.1:8765' }), 'example-site'), '127.0.0.1:8765 — example-site · VibeSwitcher');
  // The page sets it on every route and as the node or the connection changes.
  assert.match(APP, /document\.title = title/);
  assert.match(APP, /viewTitle = [^;]+;\n\s+drawIdentity\(\);/);
  assert.match(APP, /store\.subscribe\('node', drawIdentity\)/);
  assert.match(APP, /store\.subscribe\('connection', drawIdentity\)/);
});

test('the frame’s identity is on every view: the left column’s head (desktop, and the drawer) and a strip over every screen where that column is a drawer', () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const { store } = nodeStore();
    for (const name of ['home', 'project', 'session', 'sessions', 'new', 'node', 'settings', 'stats', 'network', 'mail']) {
      const left = leftColumn(appOf(store, { name, id: 'x', view: 'lead' }), { brief() {} });
      left.render();
      const head = find(left.el, byClass('colhead'));
      const id = find(head, byClass('node-id'));
      assert.ok(id, `${code} ${name}: the identity at the column's head`);
      assert.equal(id.tag, 'a');
      assert.equal(id.getAttribute('href'), '#/network', 'a link to Network (2026-11-29: the chip is the node in the network)');
      assert.equal(find(id, byClass('node-id-name')).textContent, 'devbox');
      assert.equal(find(id, byClass('node-id-sub')).textContent, `Linux · ${TABLES[code].niLive}`);
      assert.ok(find(id, byClass('node-dot')).classList.contains('reach-live'));
      // This node's notices beside it, as visible as the row they replace was.
      assert.equal(find(id, byClass('node-id-notices')).textContent, code === 'en' ? '1 notice' : '1 aviso');
      assert.match(id.getAttribute('aria-label'), /devbox/);
      assert.equal(id.hasAttribute('aria-current'), name === 'network', 'marked while Network shows');
      // The brand gave its place; the foot's This node row is gone (two links to one place).
      assert.equal(find(left.el, byClass('brand')), null);
      assert.equal(find(left.el, (node) => node.dataset?.place === 'thisNode'), null);
    }
  }
  setLanguage('en');
  // The strip: first in the centre, drawn by the page on every route; shown only where the column is a drawer.
  assert.match(APP, /const centre = h\('main', \{ class: 'centre-wrap'[^}]*\}, nodeStrip\.el,/);
  assert.match(APP, /nodeStrip\.update\(id,/);
  assert.match(CSS, /\.node-id-strip \{ display: none; \}/);
  const narrow = CSS.slice(CSS.indexOf('@media (max-width: 900px)'));
  assert.match(narrow, /\.node-id-strip \{ display: flex;/);
  // The strip drawn: the same element.
  const strip = nodeIdentity({ kind: 'strip' });
  strip.update(identity({ connection: 'live', node: { machine: DEVBOX } }), { notices: 2, asked: true });
  assert.ok(strip.el.classList.contains('node-id-strip'));
  assert.equal(find(strip.el, byClass('node-id-notices')).textContent, '2 notices');
  assert.ok(strip.el.classList.contains('asked'));
  // The letter is drawn by the stylesheet, so the words around a tag are the name alone.
  assert.equal(nodeTag(identity({ node: { machine: DEVBOX } })).textContent, 'devbox');
  assert.match(CSS, /\.node-tile\[data-initial\]::before \{ content: attr\(data-initial\); \}/);
});

test('the foot says what each part is about: Everything on <node>, and This page acting for you on it, Turn off saying what it does', () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const { store } = nodeStore();
    const left = leftColumn(appOf(store), { brief() {} });
    left.render();
    const foot = find(left.el, byClass('left-summary'));
    assert.equal(find(foot, byClass('summary-title')).textContent, TABLES[code].lsEverythingOn.replace('{node}', 'devbox'));
    assert.equal(find(foot, byClass('acts-title')).textContent, TABLES[code].lsThisPage);
    assert.equal(find(foot, byClass('acts-words')).textContent, TABLES[code].frActsOn.replace('{node}', 'devbox'));
    const off = find(foot, (node) => node.tag === 'button' && node.textContent === TABLES[code].acTurnOff);
    assert.equal(off.title, TABLES[code].lsTurnOffTitle.replace('{node}', 'devbox'));
  }
  setLanguage('en');
});

test('every start surface names the node: its title or first line, its folder’s label, its confirmation and its refusal', async () => {
  setLanguage('en');
  // New project: the title names the node, with its tag.
  {
    const { store } = nodeStore();
    const view = newProjectView(appOf(store, { name: 'new' }));
    view.render();
    assert.equal(find(view.el, byClass('node-title')).textContent, 'New project on devbox');
    assert.ok(find(find(view.el, byClass('node-title')), byClass('node-tag')));
    assert.ok(findAll(view.el, byClass('start-label')).some((label) => label.textContent === 'Folder on devbox'), 'the folder is that node’s');
  }
  // New session: its title, its folder's label, its button's title, its confirmation, its refusal.
  {
    const NEW = 'local:0badc0de-4f6a-4c1e-9b7d-2e5a8c0d1f3b';
    let answer;
    const { store } = nodeStore({ replies: { 'session.new': () => new Promise((resolve) => { answer = resolve; }) } });
    const app = appOf(store, { name: 'sessions' });
    const view = ownSessionsView(app);
    view.render();
    assert.equal(find(view.columns.detail, byClass('tc-dtitle')).textContent, 'New session on devbox');
    const form = newSessionForm(app, { folder: () => '' });
    form.update();
    assert.ok(findAll(form.el, byClass('start-label')).some((label) => label.textContent === 'Folder on devbox'));
    assert.equal(findAll(form.el, (node) => node.tag === 'input')[0].title, t('niPathOn', { node: 'devbox' }));
    typed(form.el, '/home/dev/projects/example-api');
    const start = find(form.el, button('Start'));
    assert.equal(start.title, 'Starts it on devbox');
    start.click();
    answer({ ok: true, result: { session: NEW } });
    await flush();
    assert.match(form.el.shownText, /Started on devbox: it opens here/);
  }
  {
    const { store } = nodeStore({ replies: { 'session.new': () => ({ ok: false, error: { code: 'refused', message: 'no folder /nope' } }) } });
    const form = newSessionForm(appOf(store, { name: 'sessions' }), { folder: () => '' });
    typed(form.el, '/nope');
    find(form.el, button('Start')).click();
    await flush();
    assert.match(form.el.shownText, /On devbox: no folder \/nope/);
  }
  // Start a lead: its folder's label and its confirmation.
  {
    const { store } = nodeStore({ replies: { lead: () => ({ ok: true, result: { happened: 'waiting' } }) } });
    const form = newLeadForm(appOf(store, { name: 'new' }));
    form.update([]);
    assert.ok(findAll(form.el, byClass('start-label')).some((label) => label.textContent === 'Folder on devbox'));
    typed(form.el, '/home/dev/projects/shop');
    find(form.el, button('Start the lead')).click();
    await flush();
    assert.match(form.el.shownText, /devbox starts it as soon as its session host is ready/);
  }
  // A brand-new project: Where names the node; what was made, and a refusal, repeat it.
  {
    const { store } = nodeStore({ replies: { 'project.new': () => ({ ok: false, error: { code: 'refused', message: 'the disk is full' } }) } });
    const form = newProjectForm(appOf(store, { name: 'new' }));
    assert.ok(findAll(form.el, byClass('start-label')).some((label) => label.textContent === 'Where on devbox'));
    typed(form.el, 'Shop');
    const make = find(form.el, button('Make'));
    assert.equal(make.title, 'Makes it on devbox');
    make.click();
    await flush();
    assert.match(form.el.shownText, /On devbox: the disk is full/);
  }
  assert.match(projectWords({ made: true, name: 'Shop', folder: '~/projects/shop', lead: 'started' }, { name: 'Shop', folder: 'shop', where: '', node: 'devbox' }), /“Shop” is made in ~\/projects\/shop on devbox/);
  assert.match(projectWords({ made: false, refused: 'exists' }, { name: 'Shop', folder: 'shop', where: '~/projects', node: 'devbox' }), /^On devbox: Nothing was made/);
  // Resume: its button says where, its refusal names the node.
  {
    const { store } = nodeStore({ replies: { 'session.resume': () => ({ ok: true, result: { reopened: [], refused: [{ why: 'its conversation id wasn’t recorded' }] } }) } });
    const parts = resumeOrLine(appOf(store, { name: 'sessions' }), { session: 'local:gone', folder: '/home/dev/notes', name: 'notes', conversation: 'c1' });
    const row = { tag: 'div', children: parts };
    const resume = find(parts[0], button('Resume'));
    assert.equal(resume.title, 'Starts it on devbox');
    resume.click();
    await flush();
    assert.match(parts[0].textContent, /devbox didn’t start it again: its conversation id wasn’t recorded/);
    assert.ok(row);
  }
  // The same in Spanish.
  setLanguage('es');
  {
    const { store } = nodeStore();
    const view = newProjectView(appOf(store, { name: 'new' }));
    view.render();
    assert.equal(find(view.el, byClass('node-title')).textContent, 'Nuevo proyecto en devbox');
  }
  setLanguage('en');
});

test('a long or odd machine name is shown inert and cut, and elided in the layout: nothing in it acts, no line breaks', () => {
  setLanguage('en');
  const name = shownName(LONG);
  assert.ok(!/[\u0000-\u001f‮]/.test(name), 'no control or direction character left to act');
  assert.match(name, /\ufffd/, 'shown as a mark instead');
  assert.equal([...name].length, NAME_LIMIT + 1);
  assert.ok(name.endsWith('…'));
  assert.equal(shownName('  \n\t '), null);
  assert.equal(shownName(42), null);
  const id = identity({ connection: 'live', node: { machine: { name: LONG, system: 'linux' } } });
  assert.ok([...id.short].length <= SHORT_LIMIT && id.short.endsWith('…'));
  // The head draws it as text, never markup, and the stylesheet elides it on one line.
  const { store } = nodeStore({ machine: { name: LONG, system: 'linux' } });
  const left = leftColumn(appOf(store), { brief() {} });
  left.render();
  const shown = find(left.el, byClass('node-id-name')).textContent;
  assert.equal(shown, name);
  for (const selector of ['.node-id-name', '.node-tag-name', '.node-card-name']) {
    const body = CSS.match(new RegExp(`${selector.replace('.', '\\.')} \\{([^}]*)\\}`))?.[1] || '';
    assert.match(body, /text-overflow: ellipsis/, selector);
  }
  assert.match(CSS.match(/\.node-id-name \{([^}]*)\}/)[1], /white-space: nowrap/);
  // The labels hold the short form; the whole is on hover.
  const form = newSessionForm(appOf(store, { name: 'sessions' }), { folder: () => '' });
  form.update();
  const label = findAll(form.el, byClass('start-label')).find((one) => one.textContent.startsWith('Folder on'));
  assert.equal(label.textContent, `Folder on ${id.short}`);
  assert.ok(find(left.el, byClass('node-id')).title.includes(name));
});

test('a node that sends no name (an older build) falls back in plain words: the address, and This node says why', () => {
  setLanguage('en');
  const id = identity({ connection: 'live', node: { notices: [] } }, { host: '127.0.0.1:8765' });
  assert.equal(id.name, null);
  assert.equal(id.older, true);
  assert.equal(id.label, '127.0.0.1:8765');
  assert.equal(subLine(id), 'Connected');
  assert.equal(tabTitle(id, 'example-site'), '127.0.0.1:8765 — example-site · VibeSwitcher');
  const card = identityCard();
  card.update(id, { server: { commit: 'f62aef61', startedAt: '2026-11-29T05:00:00.000Z' } });
  assert.equal(find(card.el, byClass('node-card-name')).textContent, 'This node');
  assert.ok(card.el.textContent.includes(t('niOlder', { host: '127.0.0.1:8765' })));
  assert.ok(card.el.textContent.includes('127.0.0.1:8765'));
  // Without even an address (a test's own page): "This node", never an empty name.
  const bare = identity({ connection: 'live', node: {} });
  assert.equal(bare.label, 'This node');
  const { store } = nodeStore({ machine: null });
  const left = leftColumn(appOf(store), { brief() {} });
  left.render();
  assert.equal(find(left.el, byClass('node-id-name')).textContent, 'This node');
  const form = newSessionForm(appOf(store, { name: 'sessions' }), { folder: () => '' });
  form.update();
  assert.ok(findAll(form.el, byClass('start-label')).some((label) => label.textContent === 'Folder on This node'));
});

test('This node leads with the identity before health: name, system, the address it is served from, the build; one node a page', () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const card = identityCard();
    card.update(identity({ connection: 'live', node: { machine: DEVBOX } }, { host: '192.168.1.20:8765' }), { server: { commit: 'f62aef61aaaa', startedAt: '2026-11-29T05:00:00.000Z' } });
    assert.equal(find(card.el, byClass('node-card-name')).textContent, 'devbox');
    const facts = findAll(card.el, (node) => node.tag === 'dt').map((one) => one.textContent);
    assert.deepEqual(facts, [TABLES[code].niSystem, TABLES[code].niAddress, TABLES[code].noBuild]);
    assert.ok(card.el.textContent.includes('192.168.1.20:8765'));
    assert.ok(card.el.textContent.includes('f62aef6'));
    assert.ok(card.el.textContent.includes(TABLES[code].niOnePerPage));
  }
  setLanguage('en');
  // The list leads with it, over its search (twocol's `lede`).
  assert.match(read('../js/views/node.js'), /twoColumns\(app, \{[^}]*lede: card\.el \}\)/);
  assert.match(read('../js/views/twocol.js'), /h\('header', \{ class: 'tc-head' \}[^\n]+\n\s+lede,\n\s+h\('div'/);
});

test('a page that isn’t paired names only what it knows: the address it came from, and this browser’s memory said as such', () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const fresh = framePage('unpaired', { node: { host: '127.0.0.1:8765', remembered: null } });
    const line = find(fresh, byClass('frame-node'));
    assert.ok(line, 'which node, before any code');
    assert.ok(line.textContent.includes('127.0.0.1:8765'));
    assert.equal(find(line, byClass('frame-node-kept')), null, 'a browser that never paired here: the address alone');
    assert.ok(line.textContent.includes(TABLES[code].niUnpairedKnows));
    assert.ok(fresh.textContent.includes(TABLES[code].niOnePerPage));
    const kept = framePage('revoked', { node: { host: '127.0.0.1:8765', remembered: { name: 'devbox', system: 'linux' } } });
    assert.equal(find(kept, byClass('frame-node-kept')).textContent, TABLES[code].niLastPaired.replace('{kept}', 'devbox, Linux'));
    assert.equal(find(kept, byClass('frame-node-kept')).title, TABLES[code].niKeptWhy);
  }
  setLanguage('en');
  // The memory: kept from a paired page, read back as untrusted (inert, cut), forgotten on revoke from here.
  const storage = memory();
  remember({ name: 'devbox', system: 'linux' }, storage);
  assert.deepEqual(recall(storage), { name: 'devbox', system: 'linux' });
  storage.setItem(REMEMBERED, JSON.stringify({ name: LONG, system: '<b>' }));
  assert.equal(recall(storage).name, shownName(LONG));
  assert.equal(recall(storage).system, null);
  storage.setItem(REMEMBERED, '{not json');
  assert.equal(recall(storage), null);
  remember(null, storage);
  assert.equal(storage.kept.has(REMEMBERED), false);
  // Kept only from a live page with the node's own name; never again once the user revoked here, though the revoked
  // page still holds the node's last value and its connection changes after (the blind check's scenario).
  const devbox = (connection) => identity({ connection, node: { machine: DEVBOX } });
  assert.equal(keepsName(devbox('live'), { connection: 'live', kept: null }), true);
  assert.equal(keepsName(devbox('live'), { connection: 'live', kept: DEVBOX }), false, 'nothing new to keep');
  assert.equal(keepsName(devbox('live'), { connection: 'live', kept: { name: 'devbox', system: 'macos' } }), true);
  assert.equal(keepsName(devbox('revoked'), { connection: 'revoked', kept: null }), false, 'revoked: the node value left over isn’t kept');
  assert.equal(keepsName(devbox('reconnecting'), { connection: 'reconnecting', kept: null }), false);
  assert.equal(keepsName(devbox('live'), { connection: 'live', kept: null, forgotten: true }), false, 'revoked from here: never kept again');
  assert.equal(keepsName(identity({ connection: 'connecting', node: null }, { remembered: DEVBOX }), { connection: 'connecting', kept: null }), false, 'memory is never kept as if the node said it');
  assert.match(APP, /if \(keepsName\(id, \{ connection: store\.state\.connection, kept: remembered, forgotten \}\)\) app\.remember/);
  assert.match(APP, /if \(!machine\) forgotten = true;/);
  // The memory is shown only where the tab holds its token (a pairing code in its address, the mock), and says it is memory.
  assert.match(APP, /remembered: paired\(\) \? remembered : null/);
  const head = nodeIdentity({ kind: 'head' });
  head.update(identity({ connection: 'connecting', node: null }, { remembered: DEVBOX }));
  assert.ok(head.el.title.includes(t('niRememberedHere')));
  assert.ok(head.el.classList.contains('remembered'));
  assert.match(read('../js/views/node.js'), /kind: 'web\.revoke'[^\n]+\n[^\n]+done: \(\) => \(app\.remember \? app\.remember\(null\) : remember\(null\)\)/);
  // The page asks the node nothing for it: the frame page is given the address and the memory, from app.js alone.
  assert.match(APP, /node: \{ host: location\.host, remembered \}/);
});

test('the live identity and This node show the sampled room and the work each limit holds', () => {
  const room = { load: '5.2', minutes: 5, loadLimit: '24', sessions: 8, projects: 4, sessionLimit: 12,
    slots: 1, slotLimit: 2, pressure: null, pressureLimit: 'warning', swap: null, swapLimit: null, raised: ['sessions'], holds: [], loadWaitMin: '20' };
  const node = { machine: DEVBOX, room };
  const card = identityCard();
  const strip = nodeIdentity({ kind: 'strip' });
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const live = () => identity({ connection: 'live', node });
    room.load = '5.2';
    room.holds = [];
    strip.update(live());
    assert.equal(find(strip.el, byClass('node-room')).textContent,
      code === 'en' ? 'load 5.2 · 8 team sessions across 4 projects' : 'carga 5,2 · 8 sesiones del equipo en 4 proyectos');
    assert.equal(find(strip.el, byClass('node-room-hold')).hidden, true);
    room.load = '35';
    room.holds = ['load', 'slots'];
    strip.update(live());
    const hold = find(strip.el, byClass('node-room-hold'));
    assert.equal(hold.hidden, false);
    // The load holds merges' tests, not new workers (the one-glance slice, 2026-12-05: "Workers wait: load" was wrong).
    assert.equal(hold.textContent, code === 'en' ? 'Merge tests wait: load 35 above 24; they run anyway after 20 min. Nothing for you to do'
      : 'Las pruebas de fusión esperan: carga 35 superior a 24; se ejecutan igualmente tras 20 min. No tienes que hacer nada');
    // The slots hold too: not only a wait that ends by itself, so it isn't marked as one.
    assert.equal(hold.classList.contains('waits'), false);
    card.update(live(), node);
    for (const words of [hold.textContent, t('roomHoldSlots', { limit: 2 }), t('roomBoost'), t('roomMinutes', { n: 5 }),
      t('roomNoMemory', { system: 'Linux' }), t('roomLimit', { n: 12 })]) assert.ok(card.el.textContent.includes(words), words);
    assert.ok(!card.el.textContent.includes(t('roomLimit', { n: t('roomWarning') })));
    const head = nodeIdentity();
    head.update(live());
    assert.equal(find(head.el, byClass('node-room')).textContent, code === 'en' ? 'load 35 · 8 sessions' : 'carga 35 · 8 sesiones');
    assert.equal(find(head.el, byClass('node-room-hold')).textContent, code === 'en' ? 'Merge tests wait: load 35 over 24' : 'Las pruebas de fusión esperan: carga 35 sobre 24');
    assert.ok(head.el.title.includes(hold.textContent));
    strip.update(identity({ connection: 'reconnecting', node }));
    assert.equal(find(strip.el, byClass('node-room')).hidden, true);
    strip.update(identity({ connection: 'live', node: { machine: DEVBOX } }));
    assert.equal(hold.hidden, true);
  }
  setLanguage('en');
});

test('a held load still reads above a fractional limit after formatting', () => {
  setLanguage('en');
  const { holds } = nodeid.roomWords({ load: '24.03', loadLimit: '24.01', holds: ['load'] });
  assert.deepEqual(holds, ['Merge tests wait: load 24.03 above 24.01, up to their time limit. Nothing for you to do']);
  // And the machine line's short words, which the column shows (the one-glance slice): never "load 48 over 48".
  assert.equal(nodeid.roomWords({ load: '48.04', loadLimit: '48', holds: ['load'] }).shortHold, 'Merge tests wait: load 48.04 over 48');
});

// The user's node, 2026-12-05: the load sat at 75 to 170 for hours over its limit of 24, and the page said only
// 'Workers wait: load', in the warm colour. The load holds merge tests alone (new workers start at any load), for at
// most merge_load_wait_min, and needs no one: the words say what waits, for how long, and that it isn't yours to do.
test('a load hold says merge tests wait, that they run anyway, and that it needs no one', () => {
  setLanguage('en');
  const words = nodeid.roomWords({ load: '120', loadLimit: '24', loadWaitMin: '20', holds: ['load'] });
  assert.deepEqual(words.holds, ['Merge tests wait: load 120 above 24; they run anyway after 20 min. Nothing for you to do']);
  assert.equal(words.shortHold, 'Merge tests wait: load 120 over 24');
  assert.equal(words.holdWaits, true);
  for (const said of [words.shortHold, ...words.holds]) assert.ok(!/workers/i.test(said), said);
  const strip = nodeIdentity({ kind: 'strip' });
  strip.update(identity({ connection: 'live', node: { machine: DEVBOX, room: { load: '120', loadLimit: '24', loadWaitMin: '20', holds: ['load'] } } }));
  assert.equal(find(strip.el, byClass('node-room-hold')).classList.contains('waits'), true);
  // A hold that won't end by itself (every team place in use) isn't marked as a wait that ends by itself.
  assert.equal(nodeid.roomWords({ load: '1', loadLimit: '24', sessionLimit: 10, holds: ['sessions'] }).holdWaits, false);
});
