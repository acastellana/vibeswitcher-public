// Network (2026-11-29, the web UI design's "The network"): one page that says, without a terminal, where this browser
// is, the nodes it knows (one today, said plainly), what each can do, what runs where, and what can be done from here.
// Read-only facts and the page's existing actions (js/network.js reads them); the node element in every header links
// here. Drawn again when the node, its sessions, leads, boards, cards or the connection change.

import * as kit from '../kit.js';
import { h, setText, framed } from '../dom.js';
import { icon } from '../marks.js';
import { t, lang } from '../i18n.js';
import { since, dateTime, clock, safeIso, STATES } from '../words.js';
import { safeHttpHref } from '../text.js';
import { projectsOf } from '../conversation.js';
import { actsLine } from '../acting.js';
import { nodeOf, roomWords, memoryWords, systemWords } from '../nodeid.js';
import { nodeTile } from './nodeid.js';
import { buildWords } from './node.js';
import { READER } from '../reader.js';
import { nodeNoticeCount, ownSession } from './left.js';
import { browserOf, reachOf, reachWords, runsWhere, nodeCounts, capabilities, notKnown, peersOf, PEERS_EVERY } from '../network.js';
import { peerWatch } from '../peer.js';

export const networkHref = '#/network';

const fact = (label, ...value) => h('div', { class: 'fact' }, h('dt', null, label), h('dd', null, ...value));
const unknown = (text = notKnown()) => h('span', { class: 'network-unknown' }, text);
const section = (key, title, ...children) => h('section', { class: `network-section network-${key}`, 'aria-label': title },
  kit.sectionTitle('h2', {}, title), ...children);

// The node's tile, name and "Linux · Connected": the picture's, a card's and a group's head.
function nodeWho(id, size = 'm') {
  return h('span', { class: 'network-who' }, nodeTile(id, { size }),
    h('span', { class: 'network-who-words' }, h('b', { class: 'network-who-name', title: id.name || '' }, id.label),
      size === 'm' ? h('span', { class: 'network-who-line' }, h('span', { class: `node-dot reach-${id.reach}`, 'aria-hidden': 'true' }),
        [id.systemWords, id.reachWords].filter(Boolean).join(' · ')) : null));
}

// 1. Where you are: this browser, the way, the node; the facts under it; and what a node is, once.
function whereSection(app, id, node, browser, line) {
  const reach = reachOf({ host: id.host, nodePort: node?.web?.port ?? null, browser: browser.system, nodeSystem: id.system });
  const way = reachWords(reach, { browserWords: browser.systemWords, nodeWords: id.systemWords });
  const commit = node?.server?.commit || '';
  const until = app.store.state.until;
  const acts = app.store.acts();
  return section('where', t('nwWhereTitle'),
    h('div', { class: 'network-path' },
      h('div', { class: 'network-box network-browser' }, h('span', { class: 'network-who-words' }, h('b', null, t('nwThisBrowser')),
        h('span', { class: 'network-who-line' }, browser.words || t('nwThisBrowserOnly')))),
      h('div', { class: `network-way way-${reach.way}` }, h('span', null, way.label)),
      h('div', { class: 'network-box network-node' }, nodeWho(id))),
    h('p', { class: 'network-what' }, t('nwWhatANodeIs', { node: id.label })),
    h('dl', { class: 'facts-list network-facts' },
      id.host ? fact(t('niAddress'), h('code', null, id.host)) : null,
      fact(t('nwHow'), way.how),
      fact(t('noBuild'), commit ? buildWords({ commit, since: node?.server?.startedAt || null }) : unknown()),
      fact(t('nwThisTab'), line || h('span', null, acts ? t('nwTabActs') : t('nwTabReads')),
        // `hello.auth.expiresAt` is the token's end: until when the node takes this page at all. How long it acts is
        // the acting pairing's own (12 hours at most), which the node doesn't send: said as not known.
        h('span', { class: 'network-until' }, until ? t('nwPairedUntil', { node: id.label, date: dateTime(until) }) : [t('nwPairedUntilUnknown', { node: id.label }), ' ', unknown()]),
        acts ? h('span', { class: 'network-until' }, t('nwActsHowLong'), ' ', unknown(), ' ', t('nwActsHowLongWhy')) : null)));
}

// A device of the user's, from this node's Tailscale reading (`network.peers`): its name, system and whether Tailscale
// sees it online, and Open, a link to its own page on its own origin. Nothing on it is read from that device.
function peerCard(peer) {
  const state = peer.online === true ? t('nwPeerOnline') : peer.online === false ? t('nwPeerOffline') : null;
  const href = safeHttpHref(peer.href);
  return h('article', { class: 'network-card network-peer', 'aria-label': peer.label, data: { peer: peer.name } },
    h('span', { class: 'network-who' }, h('span', { class: 'node-tile node-tile-m node-tint-none', 'aria-hidden': 'true' }, icon('node', 16)),
      h('span', { class: 'network-who-words' }, h('b', { class: 'network-who-name', title: peer.name }, peer.label),
        h('span', { class: 'network-who-line' },
          h('span', { class: `node-dot ${peer.online === true ? 'reach-live' : ''}`, 'aria-hidden': 'true' }),
          [peer.systemWords || t('nwPeerSystemUnknown'), state || t('nwPeerStateUnknown')].join(' · ')))),
    h('dl', { class: 'node-card-facts' },
      fact(t('niAddress'), h('code', { class: 'network-peer-name' }, peer.name))),
    href ? h('a', { class: 'link network-open', href, target: '_blank', rel: 'noopener noreferrer' }, t('nwPeerOpen', { node: peer.label }), ' ', icon('chevron', 12)) : null,
    h('small', { class: 'network-note' }, t('nwPeerIfNode')));
}

// The peer's load as its card says it: the 1-minute average, the 5-minute one, its cores and the memory used.
const hundredths = (value) => (value / 100).toFixed(2);
function peerLoad(load) {
  if (!load) return unknown(t('nwPinnedSessionsUnknown'));
  return [t('nwPinnedLoadWords', { one: hundredths(load.load1), five: hundredths(load.load5) }),
    load.cores ? t('nwPinnedCores', { n: load.cores }) : null, t('nwPinnedMemoryUsed', { n: load.memory })].filter(Boolean).join(' · ');
}

// The peer's leads: each project of its with a lead, by name (its folder on hover), whether the lead runs, and how many
// of its cards are open. Names and folders are the peer's words: text only, never links.
function peerLeads(peer) {
  if (!peer.projects) return unknown(t('nwPinnedSessionsUnknown'));
  const leads = peer.projects.filter((one) => one.lead !== 'none');
  if (!leads.length) return t('nwPinnedNoLeads');
  return h('ul', { class: 'network-pinned-leads' }, leads.map((one) => h('li', { class: 'network-pinned-lead' },
    h('span', { class: 'network-pinned-lead-name', title: one.folder }, one.name), ' ',
    h('span', { class: `network-pinned-lead-state lead-${one.lead}` }, [one.lead === 'running' ? t('nwPinnedLeadRunning') : t('nwPinnedLeadHeld'),
      one.cards ? t('nwPinnedOpenCards', { n: one.cards }) : null].filter(Boolean).join(' · ')))),
  peer.projectsCut ? h('li', { class: 'network-pinned-lead network-note' }, t('nwPinnedCut')) : null);
}

// A pinned peer's card (`network.peer`, the two-node design's "The pages"): a node this one is linked with, beside
// this node's, one card each. Its name is the pin's; whether it is reachable and since when are the link's; its sessions are counted
// here and listed, to read, by Sessions' All nodes; its load, system, build and leads are what its summary said. Down,
// the card greys and all of that reads "unknown". Every word of it is written as text.
function pinnedCard(peer) {
  const sinceIso = safeIso(peer.since);
  const time = sinceIso ? clock(sinceIso) : '';
  const open = safeHttpHref(peer.open);
  const waiting = peer.sessions ? peer.sessions.filter((one) => one.state === 'waiting').length : 0;
  const counted = peer.sessions
    ? [peer.sessions.length ? t('nwPinnedSessionsCount', { n: peer.sessions.length }) : t('nwNothingRunsShort'),
      waiting ? t('nwPinnedWaiting', { n: waiting }) : null, peer.cut ? t('nwPinnedCut') : null].filter(Boolean).join(' · ')
    : null;
  return h('article', { class: `network-card network-pinned${peer.reachable ? '' : ' unreachable'}`, 'aria-label': peer.label, data: { pinned: peer.id } },
    h('span', { class: 'network-this-tag' }, t('nwPinnedTag')),
    h('span', { class: 'network-who' }, h('span', { class: 'node-tile node-tile-m node-tint-none', 'aria-hidden': 'true' }, icon('node', 16)),
      h('span', { class: 'network-who-words' }, h('b', { class: 'network-who-name', title: peer.name }, peer.label),
        h('span', { class: 'network-who-line' },
          h('span', { class: `node-dot ${peer.reachable ? 'reach-live' : ''}`, 'aria-hidden': 'true' }),
          peer.reachable ? (time ? t('nwPinnedLinkedSince', { time }) : t('niLive')) : (time ? t('nwPinnedUnreachableSince', { time }) : t('niDown'))))),
    h('dl', { class: 'node-card-facts' },
      fact(t('niAddress'), h('code', { class: 'network-peer-name' }, peer.name)),
      fact(t('nwPinnedSessions'), counted || unknown(t('nwPinnedSessionsUnknown'))),
      fact(t('nwPinnedLoad'), peerLoad(peer.load)),
      peer.node ? fact(t('niSystem'), systemWords(peer.node.system) || notKnown()) : null,
      peer.node?.commit ? fact(t('noBuild'), buildWords({ commit: peer.node.commit, since: safeIso(peer.node.started) })) : null,
      fact(t('nwPinnedLeads'), peerLeads(peer))),
    peer.note ? h('small', { class: 'network-note network-pinned-note' }, peer.note) : null,
    open ? h('a', { class: 'link network-open', href: open, target: '_blank', rel: 'noopener noreferrer' }, t('nwPeerOpen', { node: peer.label }), ' ', icon('chevron', 12)) : null,
    h('a', { class: 'link network-pinned-sessions', href: '#/sessions' }, t('nwPinnedSeeSessions')),
    h('small', { class: 'network-note' }, t('nwPinnedReadOnly')));
}

// This node's own half of pinning: what it still needs (with the line to run), a trust file it can't use, and its pin
// line with the fingerprint to compare, for the other node's `vibeswitcher nodes pin --add`. Nothing here is a button:
// pinning is typed in a terminal, with the administrator's password, on the node that pins.
function linkFrame(pinned, id) {
  if (!pinned?.known || !(pinned.needs || pinned.trust || pinned.pin)) return null;
  // What it needs: its words and, when it has more than one line, its last line apart: the line to run, to be
  // selected whole (the Mac's line for Tailscale's root-owned copy).
  const cut = pinned.needs ? pinned.needs.lastIndexOf('\n') : -1;
  const why = pinned.needs ? (cut < 0 ? pinned.needs : pinned.needs.slice(0, cut)) : null;
  const line = cut < 0 ? '' : pinned.needs.slice(cut + 1).trim();
  return h('div', { class: 'network-later network-linking' }, h('b', null, t('nwLinkTitle')),
    why ? h('span', { class: 'network-link-needs' }, why) : null,
    line ? h('code', { class: 'network-pin-line network-link-run' }, line) : null,
    pinned.trust ? h('span', { class: 'network-link-needs' }, t('nwLinkTrustFailing', { why: pinned.trust })) : null,
    pinned.pin ? h('span', null, t('nwLinkPinHow', { node: id.label })) : null,
    pinned.pin ? h('code', { class: 'network-pin-line' }, pinned.pin) : null,
    pinned.pin && pinned.compare ? h('span', { class: 'network-pin-compare' }, pinned.compare) : null,
    pinned.pin && !pinned.peer ? h('span', null, t('nwLinkNonePinned')) : null);
}

// The frame beside the cards: asking, not known (no list: fail closed), none, or how the others open.
function peersFrame(peers) {
  const box = (title, ...lines) => h('div', { class: 'network-later', role: title ? null : 'status' }, h('b', null, title), ...lines.map((line) => h('span', null, line)));
  if (!peers) return box(t('nwPeersAsking'));
  if (!peers.known) return h('div', { class: 'network-later network-peers-unknown' }, h('b', null, t('nwPeersTitle'), ' ', unknown()), h('span', null, t('nwPeersNotKnownWhy')),
    h('span', null, t('nwOnlyOneWhy')));
  if (!peers.peers.length) return box(t('nwPeersNone'), t('nwOnlyOneWhy'));
  return box(t('nwPeersHow'), t('nwPeersNothingRead'));
}

// 2. Nodes: this node's card (said as this node), a card each of the user's other devices Tailscale names, and the
// frame that says how those open (or that they aren't known).
function nodesSection(app, id, node, group, counts, peers, pinned = null) {
  const room = roomWords(id.room, id.systemWords);
  // The room's reading as the identity has it: only while the page is live (a stale one isn't shown as now).
  const memory = memoryWords(id.room);
  const memoryFact = room?.facts.find(([label]) => label === t('roomMemory') || label === t('roomPressure'));
  const parts = [
    counts.leads ? t('nwLeads', { n: counts.leads }) : null, counts.workers ? t('nwWorkers', { n: counts.workers }) : null,
    counts.verifiers ? t('nwVerifiers', { n: counts.verifiers }) : null, counts.own ? t('nwOwn', { n: counts.own }) : null,
    t('nwProjectsCount', { n: counts.projects }),
  ].filter(Boolean);
  const card = h('article', { class: 'network-card network-this', 'aria-label': id.label },
    h('span', { class: 'network-this-tag' }, t('nwThisNodeTag')),
    nodeWho(id),
    h('dl', { class: 'node-card-facts' },
      fact(t('roomLoadTitle'), room ? room.facts[0][1] : unknown()),
      fact(t('roomMemory'), memory || (memoryFact ? memoryFact[1] : unknown())),
      fact(t('nwRunning'), counts.leads + counts.workers + counts.verifiers + counts.own ? parts.join(' · ') : t('nwNothingRunsShort')),
      fact(t('nwNeedsYouLabel'), counts.waiting
        ? (READER && !counts.first ? t('nwNeedsYou', { n: counts.waiting })
          : h('a', { class: 'link network-asked', href: counts.first || '#/node' }, t('nwNeedsYou', { n: counts.waiting })))
        : t('nwNothingNeedsYou'))),
    READER ? null : h('a', { class: 'link', href: '#/node' }, t('nwThisNodeLink')));
  // Each pinned peer has its own card: it isn't shown a second time among the devices.
  const linked = pinned?.known ? pinned.peers : [];
  const others = (peers?.known ? peers.peers : []).filter((one) => !linked.some((peer) => peer.name === one.name));
  return section('nodes', t('nwNodesTitle', { n: 1 + linked.length + others.length }),
    h('div', { class: 'network-cards' }, card, linked.map(pinnedCard), others.map(peerCard), linkFrame(pinned, id), peersFrame(peers)));
}

// 3. What the node can do, a fact a row, "not known" where the node doesn't say.
function canSection(app, id, node) {
  const projects = projectsOf(app.store.state).map((one) => one.name);
  const rows = capabilities(node, { plugins: app.store.state.plugins, projects, name: id.label });
  return section('can', t('nwCanTitle', { node: id.label }), h('dl', { class: 'facts-list network-facts' },
    rows.map((row) => h('div', { class: 'fact', data: { can: row.key } }, h('dt', null, row.label),
      h('dd', null, h('span', null, row.value.flatMap((part, index) => [index ? ' · ' : null, part.unknown ? unknown(part.text) : part.text]).filter(Boolean)),
        row.note ? h('small', { class: 'network-note' }, row.note) : null)))));
}

// A session as a row: its role, its title (and a lead's turn line, when the node sends it), its agent, its state and
// since when; the whole row a link to it.
function sessionRow(row) {
  const state = STATES[row.state] || STATES.unknown;
  return h('a', { class: 'network-row', href: row.href, data: { role: row.role || 'own' } },
    h('span', { class: 'network-role' }, row.roleWords),
    h('span', { class: 'network-title' }, h('span', { class: 'network-title-text' }, row.title),
      row.role === 'lead' ? h('small', { class: 'network-turn', hidden: !row.turn }, row.turn || '') : null),
    h('span', { class: 'network-agent' }, row.agent),
    h('span', { class: `network-state tone-${row.state}` }, h('span', { class: 'dot', 'aria-hidden': 'true' }), state.label,
      row.since ? [' · ', h('time', { data: { since: row.since }, title: dateTime(row.since) }, since(row.since))] : null));
}

// 4. What runs where: by node, then project, then a team's sessions with no known project, then your own.
function runsSection(id, groups) {
  const body = groups.map((group) => {
    const empty = !group.projects.length && !group.unplaced.length && !group.own.length;
    return h('div', { class: 'network-group' },
      h('h3', { class: 'network-group-head' }, nodeWho(id, 's')),
      empty ? kit.empty({ tag: 'p', class: 'network-empty' }, t('nwNothingRuns', { node: id.label })) : null,
      group.projects.map((one) => [
        h('h4', { class: 'network-project' }, h('a', { class: 'link', href: one.href }, one.name || t('nwProjectUnnamed'))),
        h('div', { class: 'network-rows' }, one.rows.map(sessionRow))]),
      group.unplaced.length ? [h('h4', { class: 'network-project' }, t('nwProjectUnknown')), h('div', { class: 'network-rows' }, group.unplaced.map(sessionRow))] : null,
      group.own.length ? [h('h4', { class: 'network-project' }, h('a', { class: 'link', href: '#/sessions' }, t('ownSessions'))),
        h('div', { class: 'network-rows' }, group.own.map(sessionRow))] : null);
  });
  return section('runs', t('nwRunsTitle'), body);
}

// 5. From here: the page's own actions, as buttons (each opens the screen that does it, where the page may).
function hereSection(id, node) {
  const notices = nodeNoticeCount(node);
  return section('here', t('nwHereTitle'), h('div', { class: 'network-actions' },
    kit.button('primary', { tag: 'a', href: '#/new' }, icon('plus', 14), t('niNewProjectOn', { node: id.short })),
    kit.button('plain', { tag: 'a', href: '#/sessions/new' }, icon('chat', 14), t('nwNewSessionOn', { node: id.short })),
    kit.button('plain', { tag: 'a', href: '#/node/notices' }, t('nwNotices', { node: id.short }), notices ? ` · ${notices}` : null),
    kit.button('plain', { tag: 'a', href: '#/node/web', title: t('nwPairTitle') }, t('nwPair'))));
}

export function networkView(app) {
  const { store } = app;
  const lede = h('span', { class: 'head-state network-lede' });
  const body = h('div', { class: 'node-column network-column' });
  const el = h('section', { class: 'node network', 'aria-label': t('nwTitle') },
    h('header', { class: 'head' },
      kit.iconButton({ tag: 'a', class: 'back', href: '#/', 'aria-label': t('projects') }, icon('back', 16)),
      h('div', { class: 'head-text' }, h('div', { class: 'head-line' }, h('h1', { class: 'head-title' }, t('nwTitle')), lede))),
    h('div', { class: 'pane node-pane' }, body));
  const browser = browserOf();
  // The acting row (its Turn off and what that said), made again only when what it shows changes: a redraw for a
  // session's news keeps the same element, so its button's receipt or refusal stays in sight.
  let acting = { key: null, el: null };
  const actingNow = () => {
    const key = JSON.stringify([store.state.node?.web?.acts || null, store.acts(), store.can('set'), store.state.phrase, store.state.pageWords, lang()]);
    if (key !== acting.key) acting = { key, el: actsLine(app, { compact: true }) };
    return acting.el;
  };
  // What the page shows, as one key: drawn again only when it changes (a session's activity or detail, which the page
  // doesn't show, changes nothing here), so focus, a click under way and a selection survive the node's deltas.
  let drawn = '';
  // The user's other devices (`network.peers`): null until the node's first answer; asked when Network is shown, then
  // every PEERS_EVERY while it stays shown and the tab is in sight, and when the connection comes back.
  let peers = null;
  let asking = false;
  let timer = null;
  const askPeers = () => {
    if (asking) return;
    if (!store.can('network.peers')) { peers = { known: false }; schedule(); return; }
    asking = true;
    store.read('network.peers').then((reply) => { peers = peersOf(reply, { here: globalThis.location?.hostname || '' }); },
      () => { peers = { known: false }; }).finally(() => { asking = false; schedule(); });
  };
  const stopAsking = () => { clearInterval(timer); timer = null; };
  // The pinned peers (`network.peer`): asked while Network is shown, and only of a node that offers it (links on).
  const watch = app.peer || (app.peer = peerWatch(store));
  function render() {
    watch.want('network', !el.hidden && watch.offered());
    if (el.hidden) return stopAsking();
    if (!timer) {
      timer = setInterval(() => { if (el.hidden) return stopAsking(); if (!document.hidden) askPeers(); }, PEERS_EVERY);
      timer?.unref?.();
      // Its answer draws the page again (`schedule`), which may run at once: the timer is set first.
      askPeers();
    }
    const id = nodeOf(app);
    const node = store.state.node;
    const [group] = runsWhere(store.state, ['local']);
    const counts = nodeCounts(store.state, group, ownSession);
    const line = actingNow();
    const pinned = watch.offered() ? watch.get() : null;
    const shown = JSON.stringify([id, lang(), peers, pinned, store.state.until, store.acts(), store.state.plugins, acting.key, group, counts,
      node && [node.server, node.web?.port, node.tools, node.plugins, node.usage?.account, nodeNoticeCount(node)], projectsOf(store.state).map((one) => one.name)]);
    if (shown === drawn) return;
    drawn = shown;
    setText(lede, t('nwLede', { node: id.label }));
    body.replaceChildren(
      whereSection(app, id, node, browser, line),
      nodesSection(app, id, node, group, counts, peers, pinned),
      canSection(app, id, node),
      runsSection(id, [group]),
      // A reader's page (js/reader.js) starts nothing and has no This node screen: no actions from here.
      READER ? null : hereSection(id, node));
  }
  // The node's news batched to a frame, as This node's (`framed`).
  const schedule = framed(render);
  for (const topic of ['node', 'sessions', 'leads', 'boards', 'cards', 'connection']) store.subscribe(topic, schedule);
  watch.subscribe(schedule);
  store.subscribe('connection', () => { if (!el.hidden && timer && store.state.connection === 'live') askPeers(); });
  return { el, render };
}
