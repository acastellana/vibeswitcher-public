// The network, as the Network page reads it (2026-11-29, the web UI design's "The network"): where this browser is,
// the nodes this page knows, what each can do, what runs where. No page in it: views/network.js draws it.
//
// Every fact comes from the node or the page's own address; one the node doesn't send reads "not known" (`notKnown`),
// never a guess. A page knows one node today (`local`, `NodeIds.node`): the reads take a list of nodes and group
// sessions by their id's node part, so a second node (the errands link's `offers`) adds a card and a group, nothing
// else.

import { t } from './i18n.js';
import { projectsOf, waitingPlaces } from './conversation.js';
import { AGENTS, ROLES, lastPart, stateOf } from './words.js';

// The words for a fact the node doesn't send.
export const notKnown = () => t('nwNotKnown');

// The errands design's capabilities (branch v2-errands-design, "The model"): none built in this build. Each one line;
// `screen` is reserved there.
export const ERRANDS = ['browser', 'browserUser', 'system', 'deviceAndroid', 'phoneAndroid', 'screen'];

const SYSTEMS = [
  [/android/i, 'android'], [/iphone|ipad|ios/i, 'ios'], [/mac/i, 'macos'], [/win/i, 'windows'], [/cros/i, 'chromeos'], [/linux|x11/i, 'linux'],
];
export const SYSTEM_WORDS = { macos: 'Mac', linux: 'Linux', windows: 'Windows', android: 'Android', ios: 'iPhone', chromeos: 'ChromeOS' };
const BROWSERS = [[/edg\//i, 'Edge'], [/firefox\//i, 'Firefox'], [/chrome\//i, 'Chrome'], [/safari\//i, 'Safari']];

// This browser, as it says itself: { system: 'macos' | 'linux' | … | null, systemWords: "Mac", words: "Mac · Chrome" }
// (null where it doesn't say). The system
// from the client hints' platform when there are hints, else the user agent; the browser from the user agent.
export function browserOf(nav = globalThis.navigator) {
  const platform = nav?.userAgentData?.platform || '';
  const agent = String(nav?.userAgent || '');
  const system = (SYSTEMS.find(([pattern]) => pattern.test(platform)) || SYSTEMS.find(([pattern]) => pattern.test(agent)) || [])[1] || null;
  const browser = (BROWSERS.find(([pattern]) => pattern.test(agent)) || [])[1] || null;
  const words = [SYSTEM_WORDS[system], browser].filter(Boolean).join(' · ');
  return { system, systemWords: SYSTEM_WORDS[system] || null, words: words || null };
}

const LOOPBACK = /^(127(?:\.\d{1,3}){3}|localhost|\[?::1\]?)$/i;

// How this page reaches the node, from its own address (`host`, `location.host`), the port the node listens on
// (`node.web.port`), this browser's system and the node's:
//   tailnet   a MagicDNS name (`*.ts.net`): the node's tailnet listener takes only its own name as Host
//   tunnel    this computer's loopback address, but a port other than the node's (something forwards it), or this
//             browser on another system than the node's (the loopback reaches it from another machine)
//   loopback  this computer's loopback address on the node's port: the node on this machine, or a tunnel to it, not
//             known which (the node can't tell either: both reach it on loopback)
//   other     anything else: not known how
// { way, host, here (the page's port), there (the node's), because: 'port' | 'systems' | null }.
export function reachOf({ host = '', nodePort = null, browser = null, nodeSystem = null } = {}) {
  let hostname = '';
  let port = '';
  try {
    const url = new URL(`http://${host}`);
    hostname = url.hostname;
    port = url.port || '80';
  } catch { /* an address the URL parser refuses: not known how */ }
  const there = Number.isInteger(nodePort) ? String(nodePort) : null;
  const base = { host: String(host || ''), here: port || null, there, because: null };
  if (!hostname) return { ...base, way: 'other' };
  if (/\.ts\.net\.?$/i.test(hostname)) return { ...base, way: 'tailnet' };
  if (!LOOPBACK.test(hostname)) return { ...base, way: 'other' };
  if (there && port !== there) return { ...base, way: 'tunnel', because: 'port' };
  if (browser && nodeSystem && browser !== nodeSystem) return { ...base, way: 'tunnel', because: 'systems' };
  return { ...base, way: 'loopback' };
}

// The way in a few words (the picture's line) and in a sentence (the facts list's How).
export function reachWords(reach, { browserWords = null, nodeWords = null } = {}) {
  const label = { tailnet: t('nwWayTailnet'), tunnel: t('nwWayTunnel'), loopback: t('nwWayLoopback'), other: t('nwWayOther') }[reach.way];
  const how = reach.way === 'tailnet' ? t('nwHowTailnet')
    : reach.way === 'tunnel' && reach.because === 'port' ? t('nwHowTunnel', { here: reach.here, there: reach.there })
      : reach.way === 'tunnel' ? t('nwHowSystems', { browser: browserWords || '', node: nodeWords || '' })
        : reach.way === 'loopback' ? t('nwHowLoopback')
          : t('nwHowOther', { host: reach.host || notKnown() });
  return { label, how };
}

// The node part of a session's id (`local:<uuid>`: `NodeIds.node`); `local` when it has none.
export const nodeOfSession = (id) => (String(id || '').includes(':') ? String(id).split(':')[0] : 'local');

// The project a session works in: a lead's, a worker's or a verifier's board's (the node's `lead`, kept as `team` by
// wire.js; the mock's sessions carry `lead`), null for one of your own.
export function projectOfSession(session) {
  if (!session.role) return null;
  return (session.team !== undefined ? session.team : session.lead) || null;
}

// Its role in a word: Lead, Worker, Verifier; Yours for one of your own.
export const roleWords = (session) => (session.role ? ROLES[session.role] || session.role : t('nwYours'));

// A session as a row: { id, role, roleWords, title, agent, state, since, turn, href }. `turn`: the lead's turn line
// when the node sends one (the first-project branch adds `turn`; this build has none: the slot stays empty).
export function sessionRow(session) {
  return {
    id: session.id,
    role: session.role || null,
    roleWords: roleWords(session),
    title: session.title || session.name || session.task || lastPart(session.cwd || session.startFolder || '') || session.project || session.id,
    agent: AGENTS[session.agent] || session.agent || '',
    state: stateOf(session),
    since: session.since || null,
    turn: session.role === 'lead' && typeof session.turn === 'string' && session.turn.trim() ? session.turn.trim() : null,
    href: '#/s/' + encodeURIComponent(session.id),
  };
}

const ROLE_ORDER = { lead: 0, worker: 1, verifier: 2 };
const byRole = (a, b) => (ROLE_ORDER[a.role] ?? 3) - (ROLE_ORDER[b.role] ?? 3) || String(a.title).localeCompare(String(b.title));

// What runs where: one group a node (the nodes this page knows), in it one a project (the left column's order, then
// any other a session names), then a team's sessions whose project isn't known, then your own.
// [{ node, projects: [{ project, name, href, rows }], unplaced: [rows], own: [rows] }].
export function runsWhere(state, nodes = ['local']) {
  const projects = projectsOf(state);
  const names = new Map(projects.map((one) => [one.project, one.name]));
  return nodes.map((node) => {
    const groups = new Map(projects.map((one) => [one.project, []]));
    const unplaced = [];
    const own = [];
    for (const session of state.sessions.values()) {
      if (nodeOfSession(session.id) !== node) continue;
      const project = projectOfSession(session);
      const row = sessionRow(session);
      if (project) {
        if (!groups.has(project)) groups.set(project, []);
        groups.get(project).push(row);
      } else if (session.role && session.role !== 'lead') unplaced.push(row);
      else own.push(row);
    }
    return {
      node,
      projects: [...groups].filter(([, rows]) => rows.length).map(([project, rows]) => ({
        project, name: names.get(project) || null, href: '#/p/' + encodeURIComponent(project) + '/lead', rows: rows.sort(byRole),
      })),
      unplaced: unplaced.sort(byRole),
      own: own.sort(byRole),
    };
  });
}

// What a node's card counts: its sessions by role, the projects they work in, what waits on you there and where to go
// first. { leads, workers, verifiers, own, projects, waiting, first }.
export function nodeCounts(state, group, own = (session) => !session.role) {
  const rows = [...group.projects.flatMap((one) => one.rows), ...group.unplaced, ...group.own];
  const count = (role) => rows.filter((row) => row.role === role).length;
  const places = waitingPlaces(state, own);
  const first = places[0] || null;
  return {
    leads: rows.filter((row) => row.role === 'lead').length - group.own.filter((row) => row.role === 'lead').length,
    workers: count('worker'), verifiers: count('verifier'), own: group.own.length,
    projects: group.projects.length,
    waiting: places.reduce((sum, place) => sum + place.count, 0),
    first: first ? (first.kind === 'project' ? '#/p/' + encodeURIComponent(first.id) + '/lead' : first.kind === 'session' ? '#/s/' + encodeURIComponent(first.id) : '#/node') : null,
  };
}

// What a node can do, a row each, from what it really knows: [{ key, label, value, unknown }]. `value` is words;
// `unknown` marks a fact the node doesn't send (drawn as "not known").
export function capabilities(node, { plugins = undefined, projects = [], name = '' } = {}) {
  const tools = node?.tools;
  const agent = (id) => (Array.isArray(tools?.agents) ? tools.agents.find((one) => one?.agent === id) : undefined);
  const rows = [];
  const account = typeof node?.usage?.account === 'string' && node.usage.account ? node.usage.account : null;
  const agentRow = (id, label, missing, signedIn) => {
    const found = agent(id);
    if (!tools || !found) return { key: id, label, value: [{ text: notKnown(), unknown: true }] };
    if (!found.found) return { key: id, label, value: [{ text: t(missing) }] };
    return { key: id, label, value: [
      { text: t('nwInstalled') },
      typeof found.version === 'string' && found.version ? { text: found.version } : { text: t('nwVersionUnknown'), unknown: true },
      signedIn ? { text: t('nwSignedIn', { account: signedIn }) } : { text: t('nwSignInUnknown'), unknown: true },
    ] };
  };
  rows.push(agentRow('claude', t('nwClaude'), 'nwNoClaude', account));
  rows.push(agentRow('codex', t('nwCodex'), 'nwNoCodex', null));
  rows.push({ key: 'git', label: 'git', value: [typeof tools?.git === 'boolean' ? { text: tools.git ? t('nwInstalled') : t('nwNoGit') } : { text: notKnown(), unknown: true }] });
  const on = Array.isArray(node?.plugins) ? node.plugins : Array.isArray(plugins) ? plugins : null;
  rows.push({ key: 'plugins', label: t('nwPluginsOn'), value: [on ? { text: on.length ? on.map((one) => one.title || one.id).join(', ') : t('nwNone') } : { text: notKnown(), unknown: true }] });
  rows.push({ key: 'projects', label: t('nwProjects'), value: [{ text: projects.length ? projects.join(', ') : t('nwNone') }], note: t('nwProjectsRule', { node: name }) });
  rows.push(awakeRow(node));
  rows.push({ key: 'builds', label: t('nwBuildsFor'), value: [{ text: notKnown(), unknown: true }], note: t('nwBuildsForWhy') });
  rows.push({ key: 'errands', label: t('nwErrands'), value: [{ text: t('nwErrandsNotYet') }],
    note: ERRANDS.map((key) => t('nwErrand_' + key)).join(' · ') + ': ' + t('nwNotYet') });
  return rows;
}

// Keep-awake (`node.keepAwake`): whether the node holds the machine awake now, for which projects, and the setting;
// the node's own words why as the note. A node that sends none (a scratch node, an older one): not known.
export function awakeRow(node) {
  const awake = node?.keepAwake;
  const label = t('nwKeepAwake');
  if (!awake || typeof awake.holding !== 'boolean') return { key: 'awake', label, value: [{ text: notKnown(), unknown: true }] };
  const projects = Array.isArray(awake.projects) ? awake.projects.filter((one) => typeof one === 'string') : [];
  const mode = ['always', 'onPower', 'never'].includes(awake.mode) ? t('nwAwakeMode_' + awake.mode) : null;
  return { key: 'awake', label, value: [
    { text: awake.holding ? t('nwAwakeHolding', { projects: projects.join(', ') }) : t('nwAwakeNotHolding') },
    mode ? { text: mode } : null,
  ].filter(Boolean), note: typeof awake.why === 'string' && awake.why ? awake.why : undefined };
}

// The nodes this page knows: this one, today (a page shows one node; the errands link adds its peers here).
export function knownNodes(state) {
  return state?.node ? [{ id: 'local', value: state.node }] : [];
}

// ---- The user's other devices (`network.peers`; the seamless design's part 3, links only: review I2) ----
//
// The page's own node reads its root-only `tailscale status` and names the user's own untagged devices on this tailnet
// (`Tailnet.peers`): a name, a system and whether Tailscale sees it online. The page draws a card a device with a link
// that opens that device's own page, on its own origin, through its own gate; nothing is fetched from another node, so
// no socket crosses origins and the page's CSP stays exact.

// The port a node's page is served on over the tailnet (`tailscale serve`, the seamless design: 47830, never 443).
export const SERVE_PORT = 47830;
// How often the page asks again while Network is shown (the design's "30 s look").
export const PEERS_EVERY = 30_000;

// A MagicDNS name as the node's `Tailnet.name` takes it: lowercase, `<machine>.<tailnet>.ts.net`, labels of letters,
// digits and `-`. Anything else gets no link.
const LABEL = '[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?';
const TS_NAME = new RegExp(`^${LABEL}(?:\\.${LABEL})+\\.ts\\.net$`);
export const isTailnetName = (name) => typeof name === 'string' && name.length <= 253 && TS_NAME.test(name);

// The address that opens a device's own page: `https://<name>:47830/`; null for a name that isn't a MagicDNS name.
export function peerHref(name) {
  return isTailnetName(name) ? `https://${name}:${SERVE_PORT}/` : null;
}

// One device as a card shows it: { name, label (its machine name), system, systemWords, online, href }.
function device(value) {
  if (!value || !isTailnetName(value.name)) return null;
  const system = typeof value.system === 'string' && /^[a-z0-9]{1,16}$/.test(value.system) ? value.system : null;
  return {
    name: value.name,
    label: value.name.split('.')[0],
    system,
    systemWords: system ? SYSTEM_WORDS[system] || system : null,
    online: typeof value.online === 'boolean' ? value.online : null,
    href: peerHref(value.name),
  };
}

// The node's reply (`store.read('network.peers')`) as the page draws it. Fail closed: anything but an answer saying it
// knows, with a list, is `{ known: false }` (not known, no list): a refusal, an older node, a page that may not ask,
// an unreadable status. `here`: the page's own host name, never listed as another device.
// { known: true, this: device | null, peers: [device] } | { known: false }.
export function peersOf(reply, { here = '' } = {}) {
  const result = reply?.ok ? reply.result : null;
  if (!result || result.known !== true || !Array.isArray(result.peers)) return { known: false };
  const own = device(result.this);
  const seen = new Set([own?.name, String(here || '').toLowerCase().replace(/\.$/, '')].filter(Boolean));
  const peers = [];
  for (const value of result.peers) {
    const one = device(value);
    if (!one || seen.has(one.name)) continue;
    seen.add(one.name);
    peers.push(one);
  }
  return { known: true, this: own, peers };
}
