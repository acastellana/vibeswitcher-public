// The left column, small and always there (the redesign's "Left"): the projects, each with a ring of its tasks by
// state and one line (`2 need you`, `4 in motion`, `quiet`); New project; at the bottom Your own sessions, This node
// and Settings; and a summary under them: what needs you, its count a link to the next place that waits, and Brief me.
// Nothing here moves to another column in any state.
//
// The frame's calm (the design review of 2026-11-25, D5, D6, D21, D24): until the node's first snapshot the projects,
// the counts and the foot are skeletons in the shape the last load had (`frameShape`, kept in this browser), never
// words that aren't known yet; a page that isn't paired, or can't reach its node, shows none of the places that would
// lead nowhere; the reconnecting line and the notifications' offer sit in the column's gap (`notes`), above the places,
// so when either comes or goes nothing else moves; the foot is one block of three rows of fixed height: what needs you
// and what moves, Brief me, and whether this page acts for you with its Turn off.
//
// The node it is (2026-11-29, "The node you are on"): the column's head is the node's identity (views/nodeid.js), where
// the brand stood: its name, its system and whether it answers, a link to This node with This node's notices beside it
// (the foot's "This node" row is gone: two links to one place read as two places). The foot says what each part is
// about without a tooltip: the places; "Everything on <node>" over what needs you and what moves there, and Brief me;
// "This page" over whether this page acts for you on that node, and Turn off.

import * as kit from '../kit.js';
import { h, s, setText, setClass } from '../dom.js';
import { icon } from '../marks.js';
import { projectsOf, teamCounts, waitingPlaces, nextPlace } from '../conversation.js';
import { projectHref, sessionHref } from '../ui.js';
import { t, lang } from '../i18n.js';
import { actsLine, doButton, actsFor } from '../acting.js';
import { projectWaits, lengthWords } from '../waits.js';
import { boostMarkText, STATES, stateOf, lastPart, dateTime } from '../words.js';
import { queryWords, holdsAll } from './twocol.js';
import { typing, shownNow } from '../keys.js';
import { unseenAllDone } from './alldone.js';
import { identity as nodeIdentityOf } from '../nodeid.js';
import { nodeIdentity, onNode } from './nodeid.js';
import { READER } from '../reader.js';

// The ring's colours, in the order they go round: one meaning each, as everywhere on the page.
const RING = ['working', 'review', 'ready', 'blocked', 'queued'];

// A ring of `counts` by colour, `size` wide; an empty grey ring for a project with no tasks.
export function ring(counts, size = 28) {
  const total = RING.reduce((sum, tone) => sum + (counts[tone] || 0), 0);
  const r = size / 2 - 3;
  const length = 2 * Math.PI * r;
  const arcs = [];
  let offset = 0;
  for (const tone of RING) {
    const n = counts[tone] || 0;
    if (!n) continue;
    const arc = (length * n) / total;
    arcs.push(s('circle', { class: `ring-arc tone-${tone}`, cx: size / 2, cy: size / 2, r, 'stroke-dasharray': `${Math.max(arc - (total > 1 ? 2 : 0), 1)} ${length}`,
      'stroke-dashoffset': String(-offset), transform: `rotate(-90 ${size / 2} ${size / 2})` }));
    offset += arc;
  }
  return s('svg', { class: 'ring', width: size, height: size, viewBox: `0 0 ${size} ${size}`, 'aria-hidden': 'true' },
    s('circle', { class: 'ring-base', cx: size / 2, cy: size / 2, r }), ...arcs);
}

// The project's one line: stopped by held config (its state, first: no worker, audit or merge starts), what needs the
// user (and how long the oldest has waited, once that is past the node's threshold: `waits`, js/waits.js), else what
// moves, else quiet. `late`: the line says a wait is late.
export function projectLine(project) {
  const waits = project.waits;
  if (waits?.stop) return { words: t('wtStoppedRow', { d: lengthWords(waits.stopMinutes ?? 0) }), tone: 'asked', late: !!waits.late };
  if (project.waiting) {
    const late = !!waits?.late;
    return { words: t('needYou', { n: project.waiting }) + (late ? ` · ${t('wtWaiting', { d: lengthWords(waits.longest) })}` : ''), tone: 'asked', late };
  }
  // A lead whose turn failed or waits on the usage limit is said before anything else moves (F8, 2026-11-29).
  if (project.turn?.state === 'failed') return { words: t('ltFailed'), tone: 'blocked' };
  if (project.turn?.state === 'limitUnattributed') return { words: t('ltLimitUnattributed'), tone: 'asked' };
  if (project.turn?.state === 'limitMenu') return { words: t('ltLimitMenu'), tone: 'asked' };
  if (project.turn?.state === 'limit') return { words: t(project.turn.otherLogin ? 'ltOtherLogin' : 'ltStoppedLimit'), tone: 'asked' };
  if (unseenAllDone(project.board)) return { words: t('allDone'), tone: 'ready' };
  if (project.motion) return { words: t('inMotion', { n: project.motion }), tone: '' };
  // A lead at work with no task in motion yet (planning, reading) is not quiet (F10, 2026-11-29).
  if (project.turn?.state === 'working') return { words: t('ltWorking'), tone: 'working' };
  // A lead the node's restart ended (F22): said so, not "no lead".
  if (project.lead?.endedByRestart && !project.live) return { words: t('ltRestartEnded'), tone: 'quiet' };
  return { words: project.lead && !project.live ? t('noLead') : t('quiet'), tone: 'quiet' };
}

// The left column's filter (⌥F or /, or a letter typed in the column, js/keys.js): the projects and your own sessions
// whose name or folder holds every word, grouped by what needs you: those that do first, then the rest.
// [{ kind: 'project' | 'session', id, href, name, line: { words, tone }, needs }].
export function filterItems(state, query) {
  const words = queryWords(query);
  if (!words.length) return [];
  const projects = projectsOf(state).filter((one) => holdsAll(`${one.name} ${one.root}`, words))
    .map((one) => ({ kind: 'project', id: one.project, href: projectHref(one.project), name: one.name, line: projectLine(one), needs: one.waiting > 0, project: one }));
  const sessions = [...state.sessions.values()].filter(ownSession).map((one) => ({ one, word: stateOf(one), name: one.title || lastPart(one.cwd) || t('owASession') }))
    .filter(({ one, word, name }) => holdsAll(`${name} ${one.cwd || ''} ${STATES[word].label}`, words))
    .map(({ one, word, name }) => ({ kind: 'session', id: one.id, href: sessionHref(one.id), name, line: { words: STATES[word].label, tone: word === 'needs-you' ? 'asked' : '' }, needs: word === 'needs-you' }));
  const all = [...projects, ...sessions];
  return [...all.filter((item) => item.needs), ...all.filter((item) => !item.needs)];
}

// What the left column lists, in its order, for the keys (⌥1–9, next and previous): the filter's rows while it
// holds words, else the projects.
// The shape the last loaded page had, for the next load's skeletons: how many projects, whether the foot had Brief me
// and the acting row, and where `#/` went. Kept in this browser (localStorage, which may refuse: then the defaults:
// a node's own, acting off as `web_acts` is by default, so a first load's foot doesn't lose a row when the truth comes).
const SHAPE = 'vs.frame';
const SHAPE_DEFAULT = { projects: 1, brief: true, acts: false, home: 'project' };
export function frameShape(storage = globalThis.localStorage) {
  try {
    const kept = JSON.parse(storage?.getItem(SHAPE) || 'null');
    if (kept && typeof kept === 'object') return { ...SHAPE_DEFAULT, ...kept, projects: Math.max(0, Math.min(6, Number(kept.projects) || 0)) };
  } catch { /* none kept, or not readable */ }
  return { ...SHAPE_DEFAULT };
}
export function keepShape(shape, storage = globalThis.localStorage) {
  try { storage?.setItem(SHAPE, JSON.stringify(shape)); } catch { /* a private window: the defaults next time */ }
}

// What the frame knows: 'off' (not paired, or unpaired by the node), 'loading' (no snapshot yet), 'down' (no snapshot,
// and the node hasn't answered for a while: app.js's `unreachable`), else 'known'.
export function framePhase(state, unreachable = false) {
  if (state.connection === 'unpaired' || state.connection === 'revoked') return 'off';
  if (state.connection === 'connecting') return unreachable ? 'down' : 'loading';
  return 'known';
}

// The node's notices and offers, as This node counts them (the identity's "1 notice"): its notices, a restart's
// reopen offer, each prompt audit due (their cards on This node).
export function nodeNoticeCount(node) {
  return (node?.notices?.length || 0) + (node?.reopenOffer?.sessions?.length ? 1 : 0) + (Array.isArray(node?.promptAudits) ? node.promptAudits.length : 0);
}

export function leftOrder(state, query = '') {
  if (queryWords(query).length) return filterItems(state, query);
  return projectsOf(state).map((one) => ({ kind: 'project', id: one.project, href: projectHref(one.project) }));
}


export function leftColumn(app, { brief }) {
  const { store, ui } = app;
  const list = h('div', { class: 'projects', role: 'list' });
  // Until the first snapshot: a skeleton row a project, as many as the last load had.
  const skeleton = h('div', { class: 'projects-skeleton', 'aria-hidden': 'true', hidden: true });
  // The reconnecting line and the notifications' offer (app.js puts them here), in the column's gap.
  const notes = h('div', { class: 'left-notes' });
  const empty = kit.empty({ tag: 'p', class: 'left-empty', hidden: true });
  // The filter's field and rows, over the projects (they stand in for them while it holds words).
  const filter = kit.field({ kind: 'search', class: 'left-filter', type: 'search', placeholder: t('lfPlaceholder'), 'aria-label': t('lfLabel'), autocomplete: 'off', spellcheck: 'false', hidden: true });
  const results = h('div', { class: 'left-results', hidden: true });
  const filterEmpty = kit.empty({ tag: 'p', class: 'left-empty', hidden: true });
  const place = (route, iconName, key) => h('a', { class: 'place', href: route, data: { place: key } }, icon(iconName, 16), h('span', null, t(key)));
  const newProject = place('#/new', 'plus', 'newProject');
  const own = place('#/sessions', 'chat', 'ownSessions');
  // Under its name, as a project's line: how many sessions are yours, or, when some need you, how many in words ("1
  // needs you", in the asking colour); a bar while it isn't known.
  const ownWaiting = h('span', { class: 'place-waiting' });
  const ownCount = h('span', { class: 'place-count' });
  const ownBone = h('span', { class: 'bone short place-bone', hidden: true });
  own.classList.add('two-line');
  own.append(ownWaiting, ownCount, ownBone);
  // The node itself, at the column's head: its identity, a link to This node, its notices beside it ("1 notice"). Boost
  // while it's on (a bolt that opens Settings) sits at the end of Settings' row, so the head's room is the name's.
  const identity = nodeIdentity({ kind: 'head' });
  const boost = kit.iconButton({ tag: 'a', class: 'boost-mark', href: '#/settings', hidden: true }, icon('bolt', 14));
  // Network (2026-11-29): the nodes, what each can do and what runs where; the node element at the head opens it too.
  const network = place('#/network', 'node', 'nwTitle');
  const places = [newProject, own, place('#/settings', 'settings', 'settings'), network];
  // The summary: what needs you, as a link to the next place that waits (another project, a session of yours, This
  // node); what moves; and Brief me.
  // Three rows, each its own height whatever it says: the words (what needs you; what moves), Brief me, the acting row.
  const summaryCount = h('a', { class: 'summary-count' });
  const summaryRest = h('span', { class: 'summary-rest' });
  const countBone = h('span', { class: 'bone summary-bone', hidden: true });
  const restBone = h('span', { class: 'bone short summary-bone', hidden: true });
  const briefButton = h('button', { class: 'summary-brief', type: 'button', onclick: () => brief() }, icon('note', 14), t('briefMe'));
  const briefBone = h('span', { class: 'bone brief-bone', hidden: true });
  const actsSlot = h('div', { class: 'acts-slot' });
  const actsBone = h('span', { class: 'bone short acts-bone', hidden: true });
  // What each part of the foot is about, in a few quiet words over it: the node's whole ("Everything on devbox"), this
  // page's permission ("This page").
  const summaryTitle = h('span', { class: 'foot-title summary-title' });
  const summary = h('div', { class: 'left-summary' }, summaryTitle, h('span', { class: 'summary-words' }, h('span', { class: 'summary-line' }, summaryCount, countBone),
    h('span', { class: 'summary-line' }, summaryRest, restBone)), briefButton, briefBone, actsSlot, actsBone);
  const colTitle = kit.sectionTitle('h2', { class: 'col-title' }, t('projects'));
  let actsDrawn = '';
  let actsShown = false;
  const el = h('nav', { class: 'left', 'aria-label': t('projects') },
    h('div', { class: 'colhead node-head' }, identity.el,
      // A phone has no ⌘K: the palette from the drawer's head.
      kit.iconButton({ class: 'phone-only palette-open', 'aria-label': t('paGoToASessionOr'), title: t('paGoToASessionOr'),
        onclick: () => { app.drawer?.(null); app.ui.setPalette(true); } }, icon('search', 16))),
    // A reader's page (js/reader.js) has no New project and no Settings: neither place is in its column.
    h('div', { class: 'colbody' }, colTitle, filter, results, filterEmpty, skeleton, list, empty, READER ? null : newProject, h('span', { class: 'left-gap' }), notes, places[3], places[1],
      READER ? null : h('div', { class: 'place-row' }, places[2], boost)),
    summary);
  const rows = new Map();

  // The filter: hidden until asked for (its key, or a letter typed in the column); ↑ ↓ move in its rows, ↩ opens one,
  // Esc clears it.
  let query = '';
  let active = 0;
  const closeFilter = () => {
    query = '';
    filter.value = '';
    filter.hidden = true;
    render();
  };
  filter.addEventListener('input', () => { query = filter.value; active = 0; render(); });
  filter.addEventListener('keydown', (event) => {
    const items = filterItems(store.state, query);
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      event.preventDefault();
      if (items.length) active = (active + (event.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length;
      render();
    } else if (event.key === 'Enter') {
      event.preventDefault();
      const chosen = items[active];
      if (chosen) { ui.go(chosen.href); closeFilter(); }
    } else if (event.key === 'Escape') {
      event.preventDefault();
      event.stopPropagation?.();
      closeFilter();
      list.querySelector?.('a')?.focus?.();
    }
  });
  // A letter typed while the keyboard is in the column (on a project, a place) starts the filter with it; / stays the
  // page's (the screen's own list search, else this filter, app.js).
  el.addEventListener('keydown', (event) => {
    if (typing(event.target) || event.ctrlKey || event.metaKey || event.altKey || event.key?.length !== 1 || !/\S/.test(event.key) || event.key === '/') return;
    event.preventDefault();
    focusFilter(event.key);
  });
  function focusFilter(initial = null) {
    filter.hidden = false;
    if (initial != null) { filter.value = initial; query = initial; active = 0; }
    render();
    filter.focus?.();
    if (initial == null) filter.select?.();
  }

  function drawResults(route) {
    const items = filterItems(store.state, query);
    if (active >= items.length) active = 0;
    const groups = [['needs', t('lfNeedsYou'), items.filter((item) => item.needs)], ['rest', t('lfTheRest'), items.filter((item) => !item.needs)]];
    let index = 0;
    results.replaceChildren(...groups.filter(([, , shown]) => shown.length).flatMap(([key, title, shown]) => [
      h('h3', { class: `left-group ${key}` }, title),
      ...shown.map((item) => {
        const at = index++;
        const link = h('a', { class: 'project left-result' + (at === active ? ' active' : '') + (item.line.tone === 'asked' ? ' asked' : ''), href: item.href,
          'aria-current': shownNow(item, route) ? 'page' : null, onclick: () => closeFilter() },
        item.kind === 'project' ? h('span', { class: 'project-ring' }, ring(teamCounts(item.project.board))) : h('span', { class: 'project-ring' }, icon('chat', 16)),
        h('span', { class: 'project-text' }, h('span', { class: 'project-name' }, item.name),
          h('span', { class: 'project-line' + (item.line.tone ? ` tone-text-${item.line.tone}` : '') }, item.line.words)));
        if (!shownNow(item, route)) link.removeAttribute('aria-current');
        return link;
      })]));
    filterEmpty.hidden = items.length > 0;
    setText(filterEmpty, items.length ? '' : t('lfNoMatch', { query: query.trim() }));
  }

  function row(id) {
    const ringSlot = h('span', { class: 'project-ring' });
    const name = h('span', { class: 'project-name' });
    const line = h('span', { class: 'project-line' });
    const link = h('a', { class: 'project', role: 'listitem' }, ringSlot, h('span', { class: 'project-text' }, name, line));
    let drawnRing = '';
    return {
      el: link,
      update(project, selected) {
        link.setAttribute('href', projectHref(id));
        if (selected) link.setAttribute('aria-current', 'page'); else link.removeAttribute('aria-current');
        setText(name, project.name);
        link.title = project.root;
        const said = projectLine(project);
        setText(line, said.words);
        line.className = 'project-line' + (said.tone ? ` tone-text-${said.tone}` : '') + (said.late ? ' late-wait' : '');
        const counts = teamCounts(project.board);
        const key = JSON.stringify(counts);
        if (key !== drawnRing) { drawnRing = key; ringSlot.replaceChildren(ring(counts)); }
        setClass(link, 'dim', !project.live && !project.waiting);
      },
    };
  }

  // The skeleton's rows: a ring and two bars each, `n` of them.
  let skeletonRows = -1;
  function drawSkeleton(n) {
    if (n === skeletonRows) return;
    skeletonRows = n;
    skeleton.replaceChildren(...Array.from({ length: n }, () => h('span', { class: 'project skeleton-row' }, h('span', { class: 'skeleton-ring' }),
      h('span', { class: 'project-text' }, h('span', { class: 'bone' }), h('span', { class: 'bone short' })))));
  }

  // Whether this page acts for the user: one quiet row, its mark and its words, with Turn off; since when in its title.
  // Under "This page": the permission is this page's, on this node; Turn off's title says what it does (acting off for
  // every page on the node). Words only: the row's behaviour and its request are as they were.
  function actsRow(state, id) {
    const acts = state.node?.web?.acts;
    // A reader's page never acts and is never paired: nothing to say or to turn off.
    if (!acts || READER || state.reader) return null;
    const level = acts.level ?? (acts.on ? 'trust' : 'off');
    if (level === 'off') return null;
    const titled = (row) => (row ? [h('span', { class: 'foot-title acts-title' }, t('lsThisPage')), row] : null);
    // Acting is on but not in this tab (the banner over the centre says why), or only from another address.
    if (!store.acts()) return titled(actsLine(app, { compact: true }));
    const since = acts.since ? dateTime(acts.since, { date: null }) : '';
    const turn = store.can?.('set') ? doButton(app, { label: t('acTurnOff'), kind: 'set', plain: true, size: 's', className: 'acts-off', args: () => ({ key: 'web_acts', value: 'off' }) }) : null;
    if (turn) turn.button.title = t('lsTurnOffTitle', { node: id.label });
    // The node by name in plain words (it is named over the summary just above, with its tile).
    const words = t('frActsOn', { node: id.short });
    return titled(h('div', { class: 'acts-row', title: level === 'confirm' ? t('acConfirmShort', { since }) : t('frActsSince', { since }) },
      icon('send', 12), h('span', { class: 'acts-words', title: id.label }, words), turn?.el || null));
  }

  let kept = '';
  function render() {
    const state = store.state;
    const projects = projectsOf(state);
    const route = ui.state.route;
    const phase = framePhase(state, app.unreachable?.());
    const shape = phase === 'loading' ? frameShape() : null;
    setClass(el, 'loading', phase === 'loading');
    // Not paired, or the node out of reach: no place that would lead nowhere, no count, no foot.
    const away = phase === 'off' || phase === 'down';
    for (const placeLink of places) placeLink.hidden = away;
    colTitle.hidden = away && projects.length === 0;
    summary.hidden = away;
    skeleton.hidden = phase !== 'loading';
    if (phase === 'loading') drawSkeleton(shape.projects);
    // While the filter holds words, its rows stand in for the projects.
    const filtering = queryWords(query).length > 0;
    list.hidden = filtering;
    results.hidden = !filtering;
    if (filtering) drawResults(route); else filterEmpty.hidden = true;
    const current = route.name === 'project' ? route.id : null;
    const next = new Map();
    let cursor = list.firstChild;
    const now = (app.now || Date.now)();
    for (const project of projects) {
      const r = rows.get(project.project) || row(project.project);
      next.set(project.project, r);
      // How long its waits have waited, and whether held config stops it (js/waits.js), on the page's clock.
      const waits = projectWaits(state, project.project, now, project.waiting, actsFor(app, 'config.accept'));
      project.waits = { ...waits, stopMinutes: waits.stop ? Math.max(0, Math.floor((now - Date.parse(waits.stop.since)) / 60_000)) : null };
      r.update(project, project.project === current);
      if (r.el === cursor) cursor = cursor.nextSibling; else list.insertBefore(r.el, cursor);
    }
    for (const [id, r] of rows) if (!next.has(id)) r.el.remove();
    rows.clear();
    for (const [id, r] of next) rows.set(id, r);
    list.hidden = list.hidden || phase === 'loading';
    empty.hidden = filtering || projects.length > 0 || phase !== 'known';
    setText(empty, t('noProjectsSub'));
    for (const placeLink of places) {
      if (!placeLink.dataset.place) continue;
      const on = { newProject: 'new', ownSessions: 'sessions', thisNode: 'node', settings: 'settings', nwTitle: 'network' }[placeLink.dataset.place] === route.name;
      if (on) placeLink.setAttribute('aria-current', 'page'); else placeLink.removeAttribute('aria-current');
    }
    const mine = [...state.sessions.values()].filter(ownSession);
    const waits = waitingPlaces(state, ownSession);
    const needs = waits.reduce((sum, place) => sum + place.count, 0);
    // What moves: the tasks in motion, and a lead at work with none (F10).
    const moving = projects.reduce((sum, project) => sum + (project.motion || (project.turn?.state === 'working' ? 1 : 0)), 0);
    const upNext = nextPlace(waits, route);
    // Nothing is said before it is known: bars where the words will be.
    const known = phase === 'known';
    summaryCount.hidden = !known;
    summaryRest.hidden = !known;
    countBone.hidden = known;
    restBone.hidden = known;
    setText(summaryCount, !known ? '' : needs ? t('needYouInAll', { n: needs }) : t('nothingNeedsYou'));
    if (upNext) {
      summaryCount.setAttribute('href', upNext.kind === 'project' ? projectHref(upNext.id) : upNext.kind === 'session' ? sessionHref(upNext.id) : '#/node');
      summaryCount.title = t('nextWaiting');
    } else { summaryCount.removeAttribute('href'); summaryCount.title = ''; }
    setClass(summaryCount, 'asked', needs > 0);
    setText(summaryRest, !known ? '' : moving ? t('inMotion', { n: moving }) : t('frNothingMoving'));
    // A page the node doesn't know (not paired, or its access taken back) knows nothing to count or brief.
    briefButton.hidden = !known || !store.can?.('brief');
    briefBone.hidden = !(phase === 'loading' && shape.brief);
    // Whether this page acts for the user, with the switch that turns it off.
    const id = app.identity ? app.identity() : nodeIdentityOf(state, { unreachable: app.unreachable?.() });
    const actsKey = JSON.stringify([known, state.node?.web?.acts, store.acts(), state.phrase, lang(), id.label]);
    if (actsKey !== actsDrawn) { actsDrawn = actsKey; const row = known ? actsRow(state, id) : null; actsShown = !!row; actsSlot.replaceChildren(...(row || [])); }
    actsBone.hidden = !(phase === 'loading' && shape.acts);
    // The places that hold what waits carry the asking colour, so the user sees where it is.
    const ownWaits = waits.filter((place) => place.kind === 'session').reduce((sum, place) => sum + place.count, 0);
    setClass(own, 'asked', ownWaits > 0);
    // Two numbers side by side read as nothing: what needs you, in words, else how many are yours.
    setText(ownWaiting, ownWaits ? t('ownWaiting', { n: ownWaits }) : '');
    ownWaiting.hidden = !known || !ownWaits;
    // The node's own sessions counted apart from the ones in a terminal it didn't start (a `claude` run in ssh: F12,
    // 2026-11-29, it read "1 session of yours" though nothing here started it).
    const started = mine.filter((one) => one.hosted !== false).length;
    const elsewhere = mine.length - started;
    setText(ownCount, !known || ownWaits ? '' : [started ? t('owCount', { n: started }) : t('frOwnNone'), elsewhere ? t('owElsewhere', { n: elsewhere }) : null].filter(Boolean).join(' · '));
    ownCount.hidden = !known || !!ownWaits;
    ownBone.hidden = phase !== 'loading';
    own.title = mine.length ? [started ? t('owCount', { n: started }) : null, elsewhere ? t('owElsewhereTitle', { n: elsewhere }) : null].filter(Boolean).join('; ') : '';
    // The node's identity at the head, with This node's notices and offers beside it, in the asking colour when
    // something there needs you; and over the summary, which node "in all" is.
    identity.update(id, { notices: known ? nodeNoticeCount(state.node) : 0, asked: waits.some((place) => place.kind === 'node'), current: route.name === 'network' });
    summaryTitle.replaceChildren(...(known ? onNode('lsEverythingOn', id) : []));
    summaryTitle.hidden = !known;
    const mark = boostMarkText(state.node?.boost);
    boost.hidden = !mark;
    if (mark) { boost.title = mark.help; boost.setAttribute('aria-label', mark.label); }
    // The shape this load has, for the next one's skeletons.
    if (known && state.connection === 'live') {
      const now = { projects: Math.min(6, projects.length), brief: !briefButton.hidden, acts: actsShown,
        home: projects.length ? 'project' : state.sessions.size ? 'sessions' : 'empty' };
      const key = JSON.stringify(now);
      if (key !== kept) { kept = key; keepShape(now); }
    }
  }

  return { el, render, notes, focusFilter: () => focusFilter(), order: () => leftOrder(store.state, query) };
}

// A session of the user's own: outside every project's team (no role), or a lead session that leads nothing now
// (one its project replaced, still running until the engine ends it).
export const ownSession = (session) => !session.role || (session.role === 'lead' && !session.lead);
