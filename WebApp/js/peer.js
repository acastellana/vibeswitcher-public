// The pinned peers (`network.peer`; the two-node design's "The pages"): the other nodes this one is linked with, as this
// page's own node holds their cards. A card's rows are its peer's: they stay here (`remote`, under the pinned node's id),
// never in the page's own stores (`state.sessions`, the boards, routing), never merged with them, never a link to a
// session. Every text in it is a remote node's and an agent's: the views write it with `textContent` (dom.js's `h`
// and `setText`), never as markup.
//
// The page's own node already checked and masked each card (its closed schema, its own redaction and live codes); the
// page checks its shape again and fails closed: a peer in the reply that isn't exactly a card shows nothing of itself.

import { isTailnetName, PEERS_EVERY } from './network.js';

export const PEER_STATES = ['working', 'waiting', 'idle', 'ended'];
const KINDS = ['lead', 'worker', 'plain'];
const ID = /^[A-Za-z0-9_-]{1,64}$/;
const STABLE_ID = /^[A-Za-z0-9]{4,40}$/;
const PIN_LINE = /^node [0-9a-f]{64} [A-Za-z0-9]{4,40} [a-z0-9.-]{1,253}$/;
const COMPARE = /^compare: [0-9a-f]{4}(?: [0-9a-f]{4}){15}$/;
// A trust file's most peers (`TrustFile.mostPeers`).
const MOST_PEERS = 4;
const MOST_SESSIONS = 100;
const MOST_PROJECTS = 32;
const MOST_CARDS = 200;
export const PEER_LEADS = ['running', 'held', 'none'];
const SYSTEMS = ['macos', 'linux'];
const COMMIT = /^[0-9a-f]{7,40}$/;
// What this node still needs: its words and, after a newline, the one line to run in a terminal. The Mac's line for
// Tailscale's root-owned copy is about 3,600 characters (`MacNodeSetup.tailscaleCopyLine`); TwoNodesRunbookTests
// holds this limit above the node's longest.
export const MOST_NEEDS = 8000;

const words = (value, most) => (typeof value === 'string' && value.length > 0 && value.length <= most ? value : null);
const seconds = (value) => (Number.isSafeInteger(value) && value >= 0 ? value : null);

// One of the peer's sessions as a row shows it, or null for anything that isn't exactly one.
function session(value) {
  if (!value || typeof value !== 'object' || !ID.test(value.id || '') || typeof value.title !== 'string' || value.title.length > 400) return null;
  if (!PEER_STATES.includes(value.state) || !KINDS.includes(value.kind) || seconds(value.activity) === null) return null;
  if (value.project != null && !ID.test(value.project)) return null;
  if (value.question != null && words(value.question, 600) === null) return null;
  return { id: value.id, project: value.project ?? null, title: value.title, state: value.state, question: value.question ?? null,
    activity: value.activity, kind: value.kind };
}

// One of the peer's projects (its name, its folder under that node's home, its lead and how many open cards), or null.
function project(value) {
  if (!value || typeof value !== 'object' || !ID.test(value.id || '') || words(value.name, 200) === null) return null;
  const folder = words(value.folder, 400);
  if (folder === null || folder.startsWith('/') || folder.startsWith('~') || folder.includes('..')) return null;
  if (!PEER_LEADS.includes(value.lead) || seconds(value.team) === null || seconds(value.cards) === null) return null;
  return { id: value.id, name: value.name, folder, lead: value.lead, team: value.team, cards: value.cards };
}

// One of the peer's open cards (its project's id, title and column), or null.
function boardCard(value) {
  if (!value || typeof value !== 'object' || !ID.test(value.project || '') || words(value.title, 400) === null || words(value.column, 100) === null) return null;
  return { project: value.project, title: value.title, column: value.column };
}

// The peer's load (averages in hundredths, cores, memory used in percent, sessions running), or null.
function load(value) {
  if (!value || typeof value !== 'object') return null;
  const fields = ['load1', 'load5', 'cores', 'memory', 'running'];
  if (fields.some((key) => seconds(value[key]) === null) || value.memory > 100) return null;
  return Object.fromEntries(fields.map((key) => [key, value[key]]));
}

// The peer's facts (its system, its build's commit, when its server started), or null.
function facts(value) {
  if (!value || typeof value !== 'object' || seconds(value.started) === null) return null;
  if (value.system != null && !SYSTEMS.includes(value.system)) return null;
  if (value.commit != null && !COMMIT.test(value.commit)) return null;
  return { system: value.system ?? null, commit: value.commit ?? null, started: value.started };
}

// At most `most` rows of `values` that `check` takes; whether any was left out.
function rows(values, most, check) {
  if (!Array.isArray(values)) return { rows: null, cut: false };
  const kept = [];
  let cut = values.length > most;
  for (const one of values.slice(0, most)) {
    const row = check(one);
    if (row) kept.push(row); else cut = true;
  }
  return { rows: kept, cut };
}

// The peer's card: its id and name are the pin's (the node took them from root's trust file, never from the link).
// `open` is kept only when it is exactly the pinned name's own origin, `https://<name>:<port>/`.
function card(value) {
  if (!value || typeof value !== 'object' || !STABLE_ID.test(value.id || '') || !isTailnetName(value.name)) return null;
  if (typeof value.reachable !== 'boolean' || seconds(value.since) === null) return null;
  const open = typeof value.open === 'string' && new RegExp(`^https://${value.name.replace(/\./g, '\\.')}:[1-9][0-9]{0,4}/$`).test(value.open) ? value.open : null;
  // Down, everything of the peer's is unknown: never the last rows it sent.
  const up = value.reachable;
  const sessions = rows(up ? value.sessions : null, MOST_SESSIONS, session);
  const projects = rows(up ? value.projects : null, MOST_PROJECTS, project);
  const cards = rows(up ? value.cards : null, MOST_CARDS, boardCard);
  return { id: value.id, name: value.name, label: value.name.split('.')[0], open, reachable: value.reachable, since: value.since,
    note: words(value.note, 400), sessions: sessions.rows, cut: value.cut === true || sessions.cut,
    projects: projects.rows, projectsCut: value.projectsCut === true || projects.cut, cards: cards.rows, cardsCut: value.cardsCut === true || cards.cut,
    load: up ? load(value.load) : null, node: up ? facts(value.node) : null };
}

// Every pinned peer's card in a reply, in the node's order, each id once: `peers`, or an older node's one `peer`.
function cardsOf({ peers, peer }) {
  const cards = new Map();
  for (const value of (Array.isArray(peers) ? peers : peers == null ? [peer] : []).slice(0, MOST_PEERS)) {
    const one = card(value);
    if (one && !cards.has(one.id)) cards.set(one.id, one);
  }
  return [...cards.values()];
}

// The node's reply as the page draws it. Fail closed: `{ known: false }` for a refusal, an older node, a node with
// links off, or anything that isn't an answer; else
// { known: true, pin, compare, needs, generation, trust, peers: [card], peer: the first | null }.
export function pinnedOf(reply) {
  const result = reply?.ok ? reply.result : null;
  if (!result || typeof result !== 'object' || Array.isArray(result)) return { known: false };
  const peers = cardsOf(result);
  const pin = typeof result.pin === 'string' && PIN_LINE.test(result.pin) ? result.pin : null;
  return {
    known: true,
    pin,
    compare: pin && typeof result.compare === 'string' && COMPARE.test(result.compare) ? result.compare : null,
    needs: words(result.needs, MOST_NEEDS),
    generation: seconds(result.generation),
    trust: words(result.trust, 600),
    peers,
    peer: peers[0] || null,
  };
}

// A peer's session as the Sessions list's bands take it: the same three bands as the page's own rows.
export const peerBand = (state) => (state === 'waiting' ? 'needs-you' : state === 'working' ? 'working' : 'rest');

// The one watch of the pinned peers the page's views share: asked while a view wants it (Network shown, or All nodes
// on in Sessions), every `every` ms while the tab is in sight, and when the connection comes back. `remote` holds each
// peer's card under its pinned node's id, and nothing else does.
export function peerWatch(store, { every = PEERS_EVERY, doc = globalThis.document } = {}) {
  let value = null;
  let asking = false;
  let timer = null;
  const wanted = new Set();
  const listeners = new Set();
  const set = (next) => { value = next; for (const listener of [...listeners]) listener(next); };
  function ask() {
    if (asking) return;
    if (!store.can('network.peer')) return set({ known: false });
    asking = true;
    store.read('network.peer').then((reply) => set(pinnedOf(reply)), () => set({ known: false })).finally(() => { asking = false; });
  }
  function want(who, on) {
    if (on) wanted.add(who); else wanted.delete(who);
    if (wanted.size && !timer) {
      timer = setInterval(() => { if (!doc?.hidden) ask(); }, every);
      timer?.unref?.();
      ask();
    } else if (!wanted.size && timer) {
      clearInterval(timer);
      timer = null;
    }
  }
  store.subscribe('connection', () => { if (timer && store.state.connection === 'live') ask(); });
  return {
    get: () => value,
    // Whether this node takes the kind at all (links on, a page that reads): off, no view shows anything of a peer.
    offered: () => store.can('network.peer'),
    get remote() { return Object.fromEntries((value?.known ? value.peers : []).map((one) => [one.id, one])); },
    ask,
    want,
    subscribe(listener) { listeners.add(listener); return () => listeners.delete(listener); },
  };
}
