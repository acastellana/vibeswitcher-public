// Network (2026-11-29, the web UI design's "The network"): one page that says where this browser is, the nodes it knows
// (one today, said plainly), what each can do, what runs where and what can be done from here; a fact the node doesn't
// send reads "not known", never a guess. Drawn on tests/fakedom.test.mjs's stand-in DOM. Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { installDom, find, findAll, byClass } from './fakedom.test.mjs';

installDom();
const { setLanguage, t, TABLES } = await import('../js/i18n.js');
const { createStore } = await import('../js/store.js');
const { identity, roomWords, memoryWords } = await import('../js/nodeid.js');
const { session: sessionValue, leadsBySession } = await import('../js/wire.js');
const { parseRoute } = await import('../js/ui.js');
const { leftColumn } = await import('../js/views/left.js');
const network = await import('../js/network.js');
const { networkView } = await import('../js/views/network.js');
const { reachOf, reachWords, browserOf, runsWhere, capabilities, ERRANDS } = network;

const APP = readFileSync(new URL('../app.js', import.meta.url), 'utf8');
const SITE = 'local:project:siteSITEsite';
const NOW = Date.now();
const ago = (seconds) => new Date(NOW - seconds * 1000).toISOString();

// A node's value as the node sends it (the contract's §5), with what this page reads.
const NODE = {
  node: 'local', home: '/home/dev', notices: ['a notice'], machine: { name: 'devbox', system: 'linux' },
  server: { commit: 'f62aef61aaaa', startedAt: '2026-11-29T06:57:00.000Z' },
  web: { state: 'listening', port: 8765, tokens: 1, connections: 1, acts: { on: true, level: 'trust', since: '2026-11-29T07:00:00.000Z' } },
  room: { load: '3.1', minutes: 5, loadLimit: '48', sessions: 3, projects: 1, sessionLimit: 16, slots: 0, slotLimit: 4, pressure: null, pressureLimit: 'warning',
    swap: null, swapLimit: '50', raised: [], holds: [], memoryFree: 13_314_867_200, memoryTotal: 33_498_103_808 },
  tools: { agents: [{ agent: 'claude', found: true, version: '2.1.328' }, { agent: 'codex', found: true }], git: true },
  plugins: [{ id: 'shell', title: 'Shell requests' }],
  usage: { account: 'a…@g…com', limits: [], ignored: false },
};

// The sessions as the node writes them; mapped by wire.js as the socket maps them.
const RAW = [
  { id: 'local:aaaa0001', role: 'lead', lead: SITE, agent: 'claude', shownStatus: 'needs-you', status: 'idle', since: ago(240), name: null, task: null, project: 'example-site', cwd: '/home/dev/example-site' },
  { id: 'local:aaaa0002', role: 'worker', lead: SITE, agent: 'claude', shownStatus: 'working', status: 'working', since: ago(720), name: null, task: 'Add dark mode', project: 'add-dark-mode', cwd: '/home/dev/example-site/.vibeswitcher/worktrees/add-dark-mode' },
  { id: 'local:aaaa0003', role: 'verifier', lead: SITE, agent: 'codex', shownStatus: 'working', status: 'working', since: ago(120), name: null, task: 'Check: add dark mode', project: 'add-dark-mode', cwd: '/x' },
  { id: 'local:aaaa0004', role: 'worker', lead: null, agent: 'claude', shownStatus: 'idle', status: 'idle', since: ago(60), name: null, task: 'Orphan', project: 'orphan', cwd: '/y' },
  { id: 'local:aaaa0005', role: null, lead: null, agent: 'codex', shownStatus: 'idle', status: 'idle', since: ago(7200), name: 'notes', task: null, project: 'notes', cwd: '/home/dev/notes' },
];
const LEADS = [{ project: SITE, root: '/home/dev/example-site', session: 'local:aaaa0001', replaced: [], questions: { open: 0, blocking: 0 }, cards: [] }];

function nodeStore({ node = NODE, raw = RAW, until = '2026-11-30T07:57:00.000Z', rights = ['read', 'draft', 'watch', 'act'], kinds = ['set', 'session.new', 'lead'] } = {}) {
  const store = createStore();
  store.connect({ request: () => Promise.resolve({ ok: true, result: {} }), subscribeChat() {}, unsubscribeChat() {}, resync() {} });
  store.setUntil(until);
  store.setKinds(kinds, null, rights);
  store.reconcile('node', [node]);
  store.reconcile('leads', LEADS);
  const leadOf = leadsBySession(new Map(LEADS.map((lead) => [lead.project, lead])));
  store.reconcile('sessions', raw.map((value) => sessionValue(value, leadOf)));
  store.setConnection('live');
  return store;
}
const appOf = (store, host = '127.0.0.1:18791') => ({ store, identity: () => identity(store.state, { host }), ui: { state: { route: { name: 'network' } }, subscribe() {}, go() {} } });
function drawn(store, host) {
  const view = networkView(appOf(store, host));
  view.render();
  return view.el;
}
const sectionOf = (el, key) => find(el, byClass(`network-${key}`));
const text = (node) => node?.textContent || '';

test('Network is its own place: #/network, a row in the left column’s foot, the node element in every header links to it', () => {
  setLanguage('en');
  assert.deepEqual(parseRoute('#/network'), { name: 'network' });
  const store = nodeStore();
  const left = leftColumn({ store, ui: { state: { route: { name: 'network' } }, subscribe() {}, go() {} } }, { brief() {} });
  left.render();
  const place = find(left.el, (node) => node.dataset?.place === 'nwTitle');
  assert.equal(place.getAttribute('href'), '#/network');
  assert.equal(place.getAttribute('aria-current'), 'page');
  assert.equal(find(left.el, byClass('node-id')).getAttribute('href'), '#/network');
  // The page mounts it, names it in the tab's title and draws it when it shows.
  assert.match(APP, /const network = networkView\(app\);/);
  assert.match(APP, /network: network\.el/);
  assert.match(APP, /name === 'network' \? t\('nwTitle'\)/);
});

test('where you are: this browser, the way it reaches the node, the node; what a node is; the build; whether this tab acts and until when', () => {
  setLanguage('en');
  // The way, from the page's own address and the node's port and system.
  assert.equal(reachOf({ host: '127.0.0.1:8765', nodePort: 8765 }).way, 'loopback');
  assert.deepEqual(reachOf({ host: '127.0.0.1:18791', nodePort: 8765 }), { host: '127.0.0.1:18791', here: '18791', there: '8765', because: 'port', way: 'tunnel' });
  assert.equal(reachOf({ host: 'localhost:8765', nodePort: 8765, browser: 'macos', nodeSystem: 'linux' }).because, 'systems');
  assert.equal(reachOf({ host: '[::1]:8765', nodePort: 8765, browser: 'linux', nodeSystem: 'linux' }).way, 'loopback');
  assert.equal(reachOf({ host: 'devbox.tail1234.ts.net:8765', nodePort: 8765 }).way, 'tailnet');
  assert.equal(reachOf({ host: '192.168.1.20:8765', nodePort: 8765 }).way, 'other');
  assert.equal(reachOf({ host: '' }).way, 'other');
  assert.match(reachWords(reachOf({ host: '127.0.0.1:18791', nodePort: 8765 })).how, /page's port \(18791\) isn't the node's \(8765\)/);
  assert.match(reachWords(reachOf({ host: 'localhost:8765', nodePort: 8765, browser: 'macos', nodeSystem: 'linux' }), { browserWords: 'Mac', nodeWords: 'Linux' }).how, /on Mac and the node on Linux/);
  assert.deepEqual(browserOf({ userAgent: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36' }), { system: 'macos', systemWords: 'Mac', words: 'Mac · Chrome' });
  assert.equal(browserOf({ userAgentData: { platform: 'Linux' }, userAgent: 'x Firefox/133.0' }).words, 'Linux · Firefox');

  const where = sectionOf(drawn(nodeStore()), 'where');
  assert.match(text(find(where, byClass('network-browser'))), /This browser/);
  assert.equal(text(find(where, byClass('network-way'))), 'SSH tunnel or forward');
  assert.match(text(find(where, byClass('network-node'))), /devbox.*Linux · Connected/);
  assert.equal(text(find(where, byClass('network-what'))), 'A node is a machine running VibeSwitcher\'s node. This browser\'s machine is not one unless a node runs on it too: the work shown here runs on devbox, not on this computer.');
  assert.match(text(where), /127\.0\.0\.1:18791/);
  assert.match(text(where), /f62aef6/);
  // This tab acts (Turn off beside it) and until when its pairing runs, in one row.
  const tab = findAll(where, byClass('fact')).find((row) => text(row).startsWith('This tab'));
  assert.ok(find(tab, (node) => node.tag === 'button' && text(node) === 'Turn off'));
  // Until when the node takes this page (the token's end), and how long it acts: not sent, so not known.
  const untils = findAll(tab, byClass('network-until')).map(text);
  assert.match(untils[0], /^This page can read devbox until /);
  assert.equal(untils[1], 'How long it acts: not known (a pairing lasts 12 hours at most)');
});

test('the nodes: one card for the node this page talks to, said as this node; with no list of devices from the node, they read “not known”', () => {
  setLanguage('en');
  const nodes = sectionOf(drawn(nodeStore()), 'nodes');
  assert.equal(text(find(nodes, byClass('section-title'))), 'Nodes (1)');
  const cards = findAll(nodes, byClass('network-card'));
  assert.equal(cards.length, 1, 'one card: no invented list');
  const card = text(cards[0]);
  assert.match(card, /^This node/);
  assert.match(card, /devbox/);
  assert.match(card, /3\.1 · 5-minute average/);
  assert.match(card, /12\.4 GB free of 31\.2 GB/);
  // The worker whose project the node doesn't say counts too: it runs here.
  assert.match(card, /1 lead · 2 workers · 1 verifier · 1 of your own · 1 project/);
  assert.match(card, /Needs youNothing needs you/);
  // This store's node doesn't list `network.peers` (an older node, or a page that may not ask): not known, no list.
  const later = text(find(nodes, byClass('network-later')));
  assert.match(later, /^Your other devices: not known/);
  assert.match(later, /Another node opens in its own tab, from its own address\./);
  // The memory free on This node's reading too; older nodes keep their words.
  assert.equal(memoryWords(NODE.room), '12.4 GB free of 31.2 GB');
  assert.deepEqual(roomWords(NODE.room, 'Linux').facts.find(([label]) => label === 'Memory'), ['Memory', '12.4 GB free of 31.2 GB']);
  const older = { ...NODE.room, memoryFree: undefined, memoryTotal: undefined };
  assert.deepEqual(roomWords(older, 'Linux').facts.find(([label]) => label === 'Memory'), ['Memory', 'Pressure and swap-out not read on Linux']);
});

test('what the node can do: agents with their versions and sign-in, git, plugins, projects, builds and errands, from what the node sends', () => {
  setLanguage('en');
  const can = sectionOf(drawn(nodeStore()), 'can');
  assert.equal(text(find(can, byClass('section-title'))), 'What devbox can do');
  const row = (key) => text(find(can, (node) => node.dataset?.can === key));
  assert.equal(row('claude'), 'Claude CodeInstalled · 2.1.328 · signed in (a…@g…com)');
  assert.equal(row('codex'), 'CodexInstalled · version not known · sign-in not known');
  assert.equal(row('git'), 'gitInstalled');
  assert.equal(row('plugins'), 'Plugins onShell requests');
  assert.match(row('projects'), /^Projectsexample-siteThe node keeps no list of allowed folders/);
  assert.match(row('builds'), /^Builds fornot known/);
  assert.match(row('errands'), /^Errands for other nodesNot yet: this build has no errands\./);
  assert.equal(ERRANDS.length, 6);
  for (const key of ERRANDS) assert.match(row('errands'), new RegExp(t('nwErrand_' + key).replace(/[()]/g, '\\$&')));
  // Missing ones in plain words.
  const missing = capabilities({ tools: { agents: [{ agent: 'claude', found: false }, { agent: 'codex', found: false }], git: false }, plugins: [] }, { projects: [] });
  assert.deepEqual(missing.slice(0, 4).map((one) => one.value.map((part) => part.text).join(' · ')),
    ["Not installed: new leads and workers can't start", 'Not installed (only your own sessions use it)', "Not installed: leads can't start", 'None']);
});

test('keep-awake: whether the node holds the machine awake, for which projects, the setting and the node’s why', () => {
  setLanguage('en');
  const mac = { ...NODE, machine: { name: 'devbox', system: 'macos' },
    keepAwake: { mode: 'onPower', holding: true, projects: ['example-site', 'notes'], why: 'a team works, on power' } };
  const row = (node) => text(find(sectionOf(drawn(nodeStore({ node })), 'can'), (one) => one.dataset?.can === 'awake'));
  assert.equal(row(mac), 'Keeps the machine awakeHolding for example-site, notes · on power onlya team works, on power');
  const idle = { ...mac, keepAwake: { mode: 'onPower', holding: false, projects: [], why: 'on battery: Settings says on power only' } };
  assert.equal(row(idle), 'Keeps the machine awakeNot holding now · on power onlyon battery: Settings says on power only');
  const linux = { ...NODE, keepAwake: { mode: 'onPower', holding: false, projects: [], why: 'this system has no keep-awake (Linux): a node there runs on mains' } };
  assert.match(row(linux), /Not holding now · on power onlythis system has no keep-awake \(Linux\)/);
  setLanguage('es');
  assert.match(row(mac), /^Mantiene la máquina despiertaActivo para example-site, notes · solo con corriente/);
  setLanguage('en');
});

test('a fact the node doesn’t send reads “not known”, never a guess: an older node’s tools, plugins, build, room and pairing end', () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const word = TABLES[code].nwNotKnown;
    const older = { node: 'local', home: '/home/dev', notices: [], machine: { name: 'devbox', system: 'linux' }, server: {}, web: { state: 'listening', port: 8765, tokens: 1, connections: 1 } };
    const el = drawn(nodeStore({ node: older, raw: [], until: null }));
    const can = sectionOf(el, 'can');
    for (const key of ['claude', 'codex', 'git', 'plugins']) {
      const row = find(can, (node) => node.dataset?.can === key);
      assert.equal(text(find(row, byClass('network-unknown'))), word, `${code} ${key}`);
      assert.doesNotMatch(text(row), new RegExp(TABLES[code].nwInstalled), `${code} ${key}: nothing claimed`);
    }
    assert.equal(text(find(find(can, (node) => node.dataset?.can === 'builds'), byClass('network-unknown'))), word);
    assert.equal(text(find(find(can, (node) => node.dataset?.can === 'awake'), byClass('network-unknown'))), word, `${code} awake`);
    const where = sectionOf(el, 'where');
    const unknowns = findAll(where, byClass('network-unknown')).map(text);
    assert.ok(unknowns.length >= 2 && unknowns.every((one) => one === word), `${code}: the build and the pairing's end: ${unknowns}`);
    const card = find(sectionOf(el, 'nodes'), byClass('network-card'));
    assert.ok(findAll(card, byClass('network-unknown')).length >= 2, `${code}: load and memory not known`);
    // The way on the node's own port from this computer's loopback: not known which.
    assert.equal(reachWords(reachOf({ host: '127.0.0.1:8765', nodePort: 8765 })).label, TABLES[code].nwWayLoopback);
    assert.match(reachWords(reachOf({ host: '127.0.0.1:8765', nodePort: 8765 })).how, code === 'en' ? /not known which/ : /no se sabe cuál/);
  }
});

test('what runs where: by node, then project (a worker and a verifier under their lead’s, from the node’s `lead`), then your own; every row a link to its session', () => {
  setLanguage('en');
  // wire.js keeps the node's `lead` for every role as `team` (its `lead` stays a live lead's project).
  const worker = sessionValue(RAW[1], new Map());
  assert.equal(worker.lead, null);
  assert.equal(worker.team, SITE);
  const store = nodeStore();
  const [group] = runsWhere(store.state, ['local']);
  assert.equal(group.node, 'local');
  assert.deepEqual(group.projects.map((one) => [one.name, one.rows.map((row) => row.roleWords)]), [['example-site', ['Lead', 'Worker', 'Verifier']]]);
  assert.deepEqual(group.unplaced.map((row) => row.title), ['Orphan']);
  assert.deepEqual(group.own.map((row) => [row.roleWords, row.title, row.agent]), [['Yours', 'notes', 'Codex']]);
  const runs = sectionOf(drawn(store), 'runs');
  const rows = findAll(runs, byClass('network-row'));
  assert.equal(rows.length, 5);
  for (const row of rows) assert.match(row.getAttribute('href'), /^#\/s\/local%3Aaaaa000\d$/);
  assert.match(text(rows[0]), /^Leadexample-siteClaudeNeeds you · 4m$/);
  assert.match(text(rows[1]), /^WorkerAdd dark modeClaudeWorking · 12m$/);
  assert.deepEqual(findAll(runs, byClass('network-project')).map(text), ['example-site', 'Project not known', 'Your own sessions']);
  // A lead's turn line has its slot: empty and hidden on this build (the first-project branch adds `turn`), shown when sent.
  assert.equal(find(rows[0], byClass('network-turn')).hidden, true);
  const turned = nodeStore({ raw: [{ ...RAW[0], turn: 'Waiting on your answer about the hero' }] });
  assert.equal(text(find(sectionOf(drawn(turned), 'runs'), byClass('network-turn'))), 'Waiting on your answer about the hero');
  // Nothing running says so.
  assert.equal(text(find(sectionOf(drawn(nodeStore({ raw: [] })), 'runs'), byClass('network-empty'))), 'Nothing runs on devbox now.');
  // A second node's sessions (another id part) fall in their own node's group, not this one's.
  const two = createStore();
  two.reconcile('sessions', [sessionValue({ ...RAW[4], id: 'mac:bbbb0001' }, new Map())]);
  assert.deepEqual(runsWhere(two.state, ['local', 'mac']).map((one) => [one.node, one.own.length]), [['local', 0], ['mac', 1]]);
});

test('from here: four buttons that open the screens doing it, never a command to copy; Pair another browser… opens This node’s Web page', () => {
  for (const code of ['en', 'es']) {
    setLanguage(code);
    const here = sectionOf(drawn(nodeStore()), 'here');
    const links = findAll(here, (node) => node.tag === 'a');
    assert.deepEqual(links.map((one) => one.getAttribute('href')), ['#/new', '#/sessions/new', '#/node/notices', '#/node/web']);
    assert.ok(links.every((one) => one.classList.contains('button')), 'buttons');
    assert.equal(text(links[0]), t('niNewProjectOn', { node: 'devbox' }));
    assert.equal(text(links[2]), `${t('nwNotices', { node: 'devbox' })} · 1`);
    assert.equal(text(links[3]), TABLES[code].nwPair);
    assert.equal(findAll(here, (node) => node.tag === 'code').length, 0, 'no command line');
  }
});

test('the node’s news redraws only what the page shows: a session’s activity keeps every element (focus, a click, Turn off’s receipt), its state shows', () => {
  setLanguage('en');
  const store = nodeStore();
  const el = drawn(store);
  const buttons = () => findAll(el, (node) => node.tag === 'button' || (node.tag === 'a' && node.classList.contains('button')));
  const before = buttons();
  const turnOff = find(el, (node) => node.tag === 'button' && text(node) === 'Turn off');
  assert.ok(turnOff && before.length >= 5);
  const leadOf = leadsBySession(new Map(LEADS.map((lead) => [lead.project, lead])));
  // A working worker's tool call: the node sends a sessions delta; the page shows no activity, so nothing is redrawn.
  store.change('sessions', [{ id: RAW[1].id, value: sessionValue({ ...RAW[1], activity: 'Edit pages/hero.html', activitySince: ago(1) }, leadOf) }]);
  const after = buttons();
  assert.equal(after.length, before.length);
  assert.ok(after.every((one, index) => one === before[index]), 'the same elements, not new ones');
  assert.equal(find(el, (node) => node.tag === 'button' && text(node) === 'Turn off'), turnOff);
  // Its state changes: the row says so (and the acting row is still the same element).
  store.change('sessions', [{ id: RAW[1].id, value: sessionValue({ ...RAW[1], shownStatus: 'needs-you', status: 'needs-you' }, leadOf) }]);
  const row = findAll(sectionOf(el, 'runs'), byClass('network-row')).find((one) => one.getAttribute('href').endsWith('0002'));
  assert.match(text(row), /Needs you/);
  assert.equal(find(el, (node) => node.tag === 'button' && text(node) === 'Turn off'), turnOff);
});

test('every word the page shows is in English and Spanish', () => {
  const keys = Object.keys(TABLES.en).filter((key) => key.startsWith('nw') || key === 'roomMemoryFree');
  assert.ok(keys.length > 60, `${keys.length}`);
  for (const key of keys) assert.ok(TABLES.es[key], `es lacks ${key}`);
  setLanguage('es');
  const el = drawn(nodeStore());
  assert.equal(text(find(el, byClass('head-title'))), 'Red');
  assert.equal(text(find(sectionOf(el, 'nodes'), byClass('section-title'))), 'Nodos (1)');
  assert.match(text(sectionOf(el, 'where')), /Un nodo es una máquina que ejecuta el nodo de VibeSwitcher/);
  setLanguage('en');
});

// ---- The user's other devices (`network.peers`; the seamless design's part 3, links only: review I2) ----

// This node's answer: this device and two others, one offline (the shots' fixture: 3 nodes).
const PEERS = { known: true, this: { name: 'devbox.tail1234.ts.net', system: 'linux', online: true }, peers: [
  { name: 'linuxhost.tail1234.ts.net', system: 'linux', online: true },
  { name: 'studio.tail1234.ts.net', system: 'macos', online: false },
] };

// A store whose node lists `network.peers` and answers it with `answer` (a reply), recording every request it's sent.
function peersStore(answer = { ok: true, result: PEERS }) {
  const store = nodeStore({ kinds: ['set', 'session.new', 'lead', 'network.peers'] });
  const sent = [];
  let answered;
  const done = new Promise((resolve) => { answered = resolve; });
  store.connect({ request: (message) => { sent.push(message); const reply = Promise.resolve(answer); reply.then(() => setTimeout(answered)); return reply; },
    subscribeChat() {}, unsubscribeChat() {}, resync() {} });
  store.setConnection('live');
  return { store, sent, done };
}

test('peersOf: fail closed; only MagicDNS names, never this node or the page’s own host, each with its link', () => {
  const { peersOf, peerHref, SERVE_PORT } = network;
  assert.equal(SERVE_PORT, 47830);
  for (const reply of [undefined, { ok: false, error: { code: 'voice' } }, { ok: true, result: { known: false } }, { ok: true, result: { known: true } },
    { ok: true, result: { known: true, peers: 'linuxhost' } }, { ok: true, result: { known: 'yes', peers: [] } }]) {
    assert.deepEqual(peersOf(reply), { known: false }, JSON.stringify(reply));
  }
  const got = peersOf({ ok: true, result: { ...PEERS, peers: [
    ...PEERS.peers,
    { name: 'devbox.tail1234.ts.net', system: 'linux', online: true },
    { name: 'here.tail1234.ts.net', system: 'linux', online: true },
    { name: 'linuxhost.tail1234.ts.net', system: 'linux', online: true },
    { name: 'evil.example.com', system: 'linux', online: true },
    { name: 'javascript:alert(1)//.ts.net', system: 'linux', online: true },
    { name: 'x.tail1234.ts.net/@evil.example', system: 'linux', online: true },
    { name: 'pad.tail1234.ts.net', system: 'plan 9', online: 'yes' },
  ] } }, { here: 'here.tail1234.ts.net' });
  assert.equal(got.known, true);
  assert.equal(got.this.name, 'devbox.tail1234.ts.net');
  assert.deepEqual(got.peers.map((one) => [one.label, one.systemWords, one.online, one.href]), [
    ['linuxhost', 'Linux', true, 'https://linuxhost.tail1234.ts.net:47830/'],
    ['studio', 'Mac', false, 'https://studio.tail1234.ts.net:47830/'],
    ['pad', null, null, 'https://pad.tail1234.ts.net:47830/'],
  ]);
  assert.equal(peerHref('evil.example.com'), null);
  assert.equal(peerHref('LINUXHOST.tail1234.ts.net'), null, 'the node sends names lowercase');
});

test('a peer card links to its own node: this node first, then a card each device with its system, online state and Open', async () => {
  setLanguage('en');
  const { store, done } = peersStore();
  const el = drawn(store);
  await done;
  const nodes = sectionOf(el, 'nodes');
  assert.equal(text(find(nodes, byClass('section-title'))), 'Nodes (3)');
  const cards = findAll(nodes, byClass('network-card'));
  assert.equal(cards.length, 3);
  assert.match(text(cards[0]), /^This node/);
  assert.ok(!find(cards[0], byClass('network-open')), 'this node has no Open: it is the page');
  const peers = findAll(nodes, byClass('network-peer'));
  assert.deepEqual(peers.map((card) => card.getAttribute('aria-label')), ['linuxhost', 'studio']);
  assert.match(text(peers[0]), /linuxhost.*Linux · online/);
  assert.match(text(peers[1]), /studio.*Mac · offline/);
  assert.match(text(peers[0]), /linuxhost\.tail1234\.ts\.net/);
  assert.match(text(peers[0]), /If this device runs a VibeSwitcher node\./);
  const open = find(peers[0], byClass('network-open'));
  assert.equal(open.tag, 'a');
  assert.equal(open.getAttribute('href'), 'https://linuxhost.tail1234.ts.net:47830/');
  assert.equal(open.getAttribute('target'), '_blank');
  assert.equal(open.getAttribute('rel'), 'noopener noreferrer');
  assert.match(text(open), /Open linuxhost’s page/);
  assert.match(text(find(nodes, byClass('network-later'))), /This page reads nothing from them/);
});

test('an unreadable Tailscale status reads “not known”: no list, only this node', async () => {
  setLanguage('en');
  for (const answer of [{ ok: true, result: { known: false } }, { ok: false, error: { code: 'internal', message: 'no' } }]) {
    const { store, done } = peersStore(answer);
    const el = drawn(store);
    await done;
    const nodes = sectionOf(el, 'nodes');
    assert.equal(findAll(nodes, byClass('network-card')).length, 1, JSON.stringify(answer));
    assert.equal(findAll(nodes, byClass('network-peer')).length, 0);
    assert.equal(text(find(nodes, byClass('section-title'))), 'Nodes (1)');
    assert.match(text(find(nodes, byClass('network-peers-unknown'))), /^Your other devices: not known/);
  }
});

test('the page makes no request to another origin: only its own node’s `network.peers`, and links that open on a click', async () => {
  setLanguage('en');
  const tried = [];
  const saved = {};
  for (const name of ['fetch', 'WebSocket', 'XMLHttpRequest', 'EventSource', 'Image']) {
    saved[name] = globalThis[name];
    globalThis[name] = function spy(...args) { tried.push([name, String(args[0])]); throw new Error(`${name} isn't for this page`); };
  }
  saved.sendBeacon = globalThis.navigator?.sendBeacon;
  if (globalThis.navigator) globalThis.navigator.sendBeacon = (url) => { tried.push(['sendBeacon', String(url)]); return false; };
  try {
    const { store, sent, done } = peersStore();
    const el = drawn(store);
    await done;
    assert.deepEqual(sent.map((one) => one.kind), ['network.peers'], 'one read, of its own node, on its own socket');
    assert.deepEqual(tried, []);
    // Nothing the browser loads by itself: no src, no prefetch or preconnect; another origin only as a plain link.
    const loaded = findAll(el, (node) => node.getAttribute?.('src') || node.tag === 'link' || node.tag === 'iframe' || node.tag === 'img');
    assert.deepEqual(loaded, []);
    const away = findAll(el, (node) => /^https?:/.test(node.getAttribute?.('href') || ''));
    assert.ok(away.length === 2 && away.every((node) => node.tag === 'a' && node.getAttribute('rel') === 'noopener noreferrer'));
  } finally {
    for (const [name, value] of Object.entries(saved)) {
      if (name === 'sendBeacon') { if (globalThis.navigator) globalThis.navigator.sendBeacon = value; } else globalThis[name] = value;
    }
  }
});

test('the CSP is unchanged: the page connects to its own node only (no new connect-src for the devices it links)', () => {
  const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
  const csp = html.match(/http-equiv="Content-Security-Policy" content="([^"]+)"/)[1];
  assert.equal(csp.split('; ').find((part) => part.startsWith('connect-src')), "connect-src 'self'");
  assert.ok(!/ts\.net|47830|https:/.test(csp), csp);
});

// ---- The pinned peer's load and leads (T2: the summary's projects, cards, load and node) ----

const { pinnedOf } = await import('../js/peer.js');
const PEER_AT = Math.floor(NOW / 1000);
const PEER_MARKUP = '<img src=x onerror=alert(1)>';
const PEER_CARD = {
  id: 'nHOMEstable22CNTRL', name: 'linuxhost.tail1234.ts.net', open: 'https://linuxhost.tail1234.ts.net:47832/', reachable: true, since: PEER_AT - 600, cut: false,
  sessions: [{ id: 'aaaa1001', project: 'example-api', title: 'example-api: migrate the queue', state: 'waiting', question: 'Now?', activity: PEER_AT - 60, kind: 'lead' }],
  projects: [
    { id: 'example-api', name: 'example-api', folder: 'dev/example-api', lead: 'running', team: 3, cards: 4 },
    { id: 'example-site', name: 'example-site', folder: 'dev/example-site', lead: 'held', team: 0, cards: 1 },
    { id: 'notes', name: 'notes', folder: 'notes', lead: 'none', team: 0, cards: 0 },
  ],
  projectsCut: false,
  cards: [{ project: 'example-api', title: 'Migrate the queue', column: 'running' }, { project: 'example-site', title: 'Dark mode', column: 'planned' }],
  cardsCut: false,
  load: { load1: 231, load5: 187, cores: 16, memory: 38, running: 2 },
  node: { system: 'linux', commit: '8fbe8aed3c1f0e9d', started: PEER_AT - 86400 },
};

// A node with links on whose `network.peer` answers with `peer`; every other read answers empty.
function peerStore(peer) {
  const store = nodeStore({ kinds: ['set', 'session.new', 'lead', 'network.peer'] });
  store.connect({ request: (message) => Promise.resolve(message.kind === 'network.peer' ? { ok: true, result: { generation: 3, peer } } : { ok: true, result: {} }),
    subscribeChat() {}, unsubscribeChat() {}, resync() {} });
  store.setConnection('live');
  return store;
}
async function peerDrawn(peer) {
  const store = peerStore(peer);
  const view = networkView(appOf(store));
  view.render();
  await new Promise((resolve) => setImmediate(resolve));
  view.render();
  return { store, el: view.el, card: find(view.el, byClass('network-pinned')) };
}
const factOf = (card, label) => findAll(card, byClass('fact')).find((row) => text(find(row, (node) => node.tag === 'dt')) === label);

test('the peer\'s card shows its load and leads', async () => {
  setLanguage('en');
  const before = nodeStore();
  const { store, card } = await peerDrawn(PEER_CARD);
  assert.ok(card, 'the pinned card is drawn');
  assert.equal(text(find(factOf(card, 'Load'), (node) => node.tag === 'dd')), '2.31 now, 1.87 over 5 minutes · 16 cores · 38% of memory used');
  assert.equal(text(find(factOf(card, 'System'), (node) => node.tag === 'dd')), 'Linux');
  assert.match(text(factOf(card, 'Build')), /8fbe8ae/);
  // Its leads: each project with one, whether it runs and its open cards; a project with no lead isn't one.
  const leads = findAll(card, byClass('network-pinned-lead')).map(text);
  assert.deepEqual(leads, ['example-api running · 4 open cards', 'example-site not running · 1 open card']);
  assert.equal(find(card, (node) => node.classList?.contains('network-pinned-lead-name') && text(node) === 'example-api').getAttribute('title'), 'dev/example-api');
  // A peer that trimmed projects says so.
  const trimmed = await peerDrawn({ ...PEER_CARD, projectsCut: true });
  assert.match(text(factOf(trimmed.card, 'Leads')), /some left out to fit$/);
  // A peer with no lead says none.
  const none = await peerDrawn({ ...PEER_CARD, projects: [PEER_CARD.projects[2]] });
  assert.equal(text(find(factOf(none.card, 'Leads'), (node) => node.tag === 'dd')), 'none');
  // Down: its load and leads are unknown, never the last ones it sent.
  const down = await peerDrawn({ ...PEER_CARD, reachable: false });
  assert.equal(text(find(factOf(down.card, 'Load'), (node) => node.tag === 'dd')), 'unknown');
  assert.equal(text(find(factOf(down.card, 'Leads'), (node) => node.tag === 'dd')), 'unknown');
  assert.equal(factOf(down.card, 'Build'), undefined);
  assert.equal(findAll(down.card, byClass('network-pinned-lead')).length, 0);
  // The peer's rows stay on its card: none in the page's own stores (sessions, leads, boards), which are this node's alone.
  for (const key of ['sessions', 'leads', 'boards']) {
    assert.deepEqual(JSON.stringify([...(store.state[key]?.keys?.() || [])]), JSON.stringify([...(before.state[key]?.keys?.() || [])]), key);
  }
  // Every word in English and Spanish.
  setLanguage('es');
  const es = await peerDrawn(PEER_CARD);
  assert.equal(text(find(factOf(es.card, 'Carga'), (node) => node.tag === 'dd')), '2.31 ahora, 1.87 en 5 minutos · 16 núcleos · 38 % de la memoria en uso');
  assert.deepEqual(findAll(es.card, byClass('network-pinned-lead')).map(text), ['example-api en marcha · 4 tarjetas abiertas', 'example-site parado · 1 tarjeta abierta']);
  setLanguage('en');
});

test('remote rows render as text', async () => {
  setLanguage('en');
  const name = `<b>api</b>${PEER_MARKUP}`;
  const folder = `dev/${PEER_MARKUP}`;
  const peer = { ...PEER_CARD,
    projects: [{ ...PEER_CARD.projects[0], name, folder },
      // Rows the page's own check leaves out (and says): a folder outside home or climbing out, a lead off the list, markup as an id.
      { ...PEER_CARD.projects[0], id: 'abs', folder: '/etc' }, { ...PEER_CARD.projects[0], id: 'home', folder: '~/dev' },
      { ...PEER_CARD.projects[0], id: 'up', folder: 'dev/../../etc' }, { ...PEER_CARD.projects[0], id: 'boss', lead: 'boss' },
      { ...PEER_CARD.projects[0], id: PEER_MARKUP }],
    cards: [{ project: 'example-api', title: PEER_MARKUP, column: `<i>running</i>` }, { project: '../x', title: 't', column: 'c' }],
    load: { ...PEER_CARD.load, memory: 140 }, node: { ...PEER_CARD.node, commit: `"><script>` } };
  const got = pinnedOf({ ok: true, result: { peer } }).peer;
  assert.deepEqual(got.projects.map((one) => one.id), ['example-api']);
  assert.equal(got.projectsCut, true);
  assert.deepEqual(got.cards, [{ project: 'example-api', title: PEER_MARKUP, column: '<i>running</i>' }]);
  assert.equal(got.cardsCut, true);
  assert.equal(got.load, null, 'a load that isn\'t one is not shown');
  assert.equal(got.node, null, 'a commit that isn\'t one: no facts');
  const { el, card } = await peerDrawn(peer);
  // The name and folder are drawn as the words they are: no element made from them, no markup written.
  const shown = find(card, byClass('network-pinned-lead-name'));
  assert.equal(text(shown), name);
  assert.equal(shown.getAttribute('title'), folder);
  assert.deepEqual(findAll(el, (node) => ['img', 'script', 'i'].includes(node.tag) || (node.tag === 'b' && text(node) === 'api')).map((node) => node.tag), []);
  assert.deepEqual(findAll(el, (node) => 'innerHTML' in node || 'outerHTML' in node), []);
  // Never a link: the peer's rows open nothing here.
  assert.deepEqual(findAll(card, (node) => node.tag === 'a').map((node) => node.getAttribute('href')), [PEER_CARD.open, '#/sessions']);
  assert.equal(text(find(factOf(card, 'Load'), (node) => node.tag === 'dd')), 'unknown');
});

// ---- Several pinned peers (M2: `peers`, every pinned peer's card; `peer` stays the first) ----

test('two pinned cards, each its own', async () => {
  setLanguage('en');
  const studio = { id: 'nSTUDIOstable33CNTRL', name: 'studio.tail1234.ts.net', reachable: false, since: PEER_AT - 60, cut: false, note: 'the link closed' };
  const result = { generation: 3, peer: PEER_CARD, peers: [PEER_CARD, studio] };
  const devices = [{ name: 'linuxhost.tail1234.ts.net', system: 'linux', online: true }, { name: 'studio.tail1234.ts.net', system: 'macos', online: true }, { name: 'laptop.tail1234.ts.net', system: 'macos', online: true }];
  const store = nodeStore({ kinds: ['set', 'session.new', 'lead', 'network.peer', 'network.peers'] });
  store.connect({ request: (message) => Promise.resolve({ ok: true, result: message.kind === 'network.peer' ? result : message.kind === 'network.peers'
    ? { known: true, this: { name: 'devbox.tail1234.ts.net', system: 'linux', online: true }, peers: devices } : {} }), subscribeChat() {}, unsubscribeChat() {}, resync() {} });
  store.setConnection('live');
  const view = networkView(appOf(store));
  view.render();
  await new Promise((resolve) => setImmediate(resolve));
  view.render();
  const cards = findAll(view.el, byClass('network-pinned'));
  assert.deepEqual(cards.map((card) => card.dataset.pinned), [PEER_CARD.id, studio.id], 'one card a pinned node, in the node’s order');
  assert.deepEqual(cards.map((card) => text(find(card, byClass('network-who-name')))), ['linuxhost', 'studio']);
  // Each its own state and rows: one linked with its leads, the other down, all of it unknown.
  assert.deepEqual(cards.map((card) => card.classList.contains('unreachable')), [false, true]);
  assert.deepEqual(cards.map((card) => findAll(card, byClass('network-pinned-lead')).length), [2, 0]);
  assert.match(text(factOf(cards[0], 'Sessions')), /1 session · 1 waits/);
  assert.match(text(factOf(cards[1], 'Sessions')), /unknown/);
  assert.equal(find(cards[0], byClass('network-pinned-note')), null);
  assert.equal(text(find(cards[1], byClass('network-pinned-note'))), 'the link closed');
  // Neither is shown again among the devices, and the title counts this node, both, and the device left.
  assert.deepEqual(findAll(view.el, byClass('network-peer')).map((card) => card.dataset.peer), ['laptop.tail1234.ts.net']);
  assert.match(text(find(view.el, byClass('network-nodes'))), /^Nodes \(4\)/);
});

test('pinnedCard does not render clickable links for credential-bearing peer.open URLs', () => {
  setLanguage('en');
  const store = nodeStore({ kinds: ['set', 'session.new', 'lead', 'network.peer'] });
  const badPeers = [
    { id: 'nCRED1', name: 'cred1.tail1234.ts.net', label: 'cred1', open: 'http://user:pass@localhost:8080/', reachable: true, since: PEER_AT, sessions: [], load: null, node: null, projects: [] },
    { id: 'nCRED2', name: 'cred2.tail1234.ts.net', label: 'cred2', open: 'https://trusted.ts.net@evil.example/', reachable: true, since: PEER_AT, sessions: [], load: null, node: null, projects: [] },
    { id: 'nGOOD1', name: 'good1.tail1234.ts.net', label: 'good1', open: 'https://good1.tail1234.ts.net:47830/', reachable: true, since: PEER_AT, sessions: [], load: null, node: null, projects: [] },
  ];
  const app = {
    ...appOf(store),
    peer: { offered: () => true, want() {}, get: () => ({ known: true, peers: badPeers, peer: badPeers[0] }), subscribe() { return () => {}; } },
  };
  const view = networkView(app);
  view.render();
  const cards = findAll(view.el, byClass('network-pinned'));
  assert.equal(cards.length, 3);
  assert.equal(find(cards[0], byClass('network-open')), null, 'user:pass@ URL must not render an anchor');
  assert.equal(find(cards[1], byClass('network-open')), null, 'user@ URL must not render an anchor');
  assert.equal(find(cards[2], byClass('network-open'))?.getAttribute('href'), 'https://good1.tail1234.ts.net:47830/');
});

