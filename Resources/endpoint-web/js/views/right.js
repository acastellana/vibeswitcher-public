// The right column on a project's lead conversation (the redesign's "Right", about 320 px, tabs):
// - Team: the lead's latest statement and its time; the tasks in motion and the blocked ones, each with its five steps
//   in its colour; the queued count. A task opens in place, under itself (`task=` in the address): its latest note, its
//   audit, why it is blocked and on whom it waits, since when, and a link to its worker's chat.
// - Stats: the project's scorecard (the board's).
// - Files: the lead's files and the project's place.
// Read-only; every line is the sessions' writing, drawn as text.

import * as kit from '../kit.js';
import { h, setText } from '../dom.js';
import { clock, moment, since, tilde, lastPart, taskLine } from '../words.js';
import { t, listed, lang, nodeWords } from '../i18n.js';
import { standing, waitsOn, cut, shortHashes, leadLines, blockedReason, leadTurn } from '../conversation.js';
import { leadTurnLine } from '../leadwords.js';
import { routeHref, sessionHref, projectHref } from '../ui.js';
import { settingsHref } from './settings.js';
import { READER } from '../reader.js';
import { stepBar, boardMoreLine } from './project.js';
import { filesLine } from './records.js';
import { estimateWords, landingWords, basisWords } from '../forecast.js';
import { taskNow, holdLine } from '../glance.js';

// The session to open for a task: its verifier while it's in review, else its worker.
const sessionOf = (task) => (task.status === 'review' && task.verifier) || task.worker || null;

export function rightColumn(app) {
  const { store, ui } = app;
  const name = h('span', { class: 'colhead-name' });
  const tabs = ['team', 'stats', 'files'].map((tab) => kit.segment({ tag: 'a', role: 'tab', data: { tab } }, t({ team: 'tabTeam', stats: 'tabStats', files: 'tabFiles' }[tab])));
  const body = h('div', { class: 'colbody right-body' });
  const el = h('aside', { class: 'right', 'aria-label': t('team') },
    h('div', { class: 'colhead' }, name), h('div', { class: 'right-tabs' }, kit.segmented({ tag: 'nav', class: 'tabs', role: 'tablist' }, ...tabs)), body);
  let drawn = '';
  // The task shown open last (its project and slug), and one folding away: a task opens and closes in place over the
  // short motion (D22), once, when the address changes it; drawn again for any other reason, it is just there.
  let shownTask = null;
  let closing = null;

  function age(at) {
    const duration = since(at, (app.now || Date.now)());
    return duration ? t('noAgo', { d: duration }) : '';
  }

  function taskDetails(task, board, route) {
    const parts = [];
    const fact = (label, ...value) => h('div', { class: 'tdet-fact' }, h('small', null, label), h('span', null, ...value));
    const note = task.checkpoint || task.checkpoints?.[task.checkpoints.length - 1];
    if (note?.text) parts.push(fact(t('latestNote', { time: clock(note.at) }), cut(shortHashes(note.text), 400)));
    else if (taskLine(task)) parts.push(fact(t('now'), cut(shortHashes(nodeWords(taskLine(task))), 400)));
    if (task.audit) parts.push(fact(t('audit'), t('auditWords', { r: task.audit.rounds ?? 0, verdict: task.audit.verdict || '…', f: task.audit.findings ?? 0, o: task.audit.open ?? 0 })));
    if (task.status === 'blocked' && blockedReason(task) && !task.hold) parts.push(fact(t('blockedBecause'), cut(shortHashes(blockedReason(task)), 400)));
    // A blocked or held task: on what or why, and the one thing that unblocks it, whose that is (the one-glance slice).
    if (task.group === 'attention' || task.status === 'blocked') {
      const who = waitsOn(task, board, store.state.cards.values());
      if (who.hold) parts.push(fact(t('glWordHold'), holdLine(who.hold)), fact(t('unblocksIt'), t('glUnblockHeld')));
      else if (who.who === 'you') parts.push(fact(t('waitsOnYou'), h('a', { class: 'link', href: routeHref(route, { show: 'asks', task: null }) }, cut(who.card.question.text, 120))));
      else if (who.who === 'tasks') parts.push(fact(t('waitsOnTasks', { list: '' }).trim(), listed(who.titles)), fact(t('unblocksIt'), t('glUnblockTasks')));
      else if (task.status === 'blocked') parts.push(fact(t('unblocksIt'), t(who.who === 'lead' ? 'glUnblockLead' : 'glUnblockAsk')));
      else if (who.who === 'lead') parts.push(fact(t('waitsOnLead'), t('glNextLead')));
    }
    // Its estimate, by whom, and its forecast (where the date comes from on hover and focus).
    if (task.estimate) parts.push(fact(t('fcEstimateTitle'), estimateWords(task.estimate)));
    const lands = landingWords(task.forecast, Date.now(), { task, board });
    if (lands.date && task.forecast?.basis !== 'done') {
      const basis = basisWords(task.forecast, { estimate: task.estimate, score: board?.score });
      parts.push(fact(t('fcLandsTitle'), h('span', { class: 'tdet-lands' + (lands.late ? ' late' : ''), title: basis || null }, [lands.date, lands.range, lands.note].filter(Boolean).join(' · ')),
        basis ? h('small', { class: 'tdet-basis' }, basis) : null));
    }
    const goal = task.goal ? board?.goals?.find((one) => one.id === task.goal) : null;
    if (goal) parts.push(fact(t('goal'), h('a', { class: 'link', href: projectHref(route.id, { view: 'roadmap', open: [goal.id] }) }, goal.title)));
    parts.push(fact(t('since'), task.startedAt ? `${moment(task.startedAt)} · ${t('attempt', { n: task.attempts || 1 })}` : t('notStarted')));
    const target = sessionOf(task);
    parts.push(target && store.state.sessions.has(target)
      ? h('a', { class: 'link tdet-chat', href: sessionHref(target) }, t(target === task.verifier && task.status === 'review' ? 'openVerifierChat' : 'openChat'))
      : h('p', { class: 'tdet-none' }, t('noChat')));
    return h('div', { class: 'tdet' }, parts);
  }

  // A task's row: its name, its state's word and the line that says why (the one-glance vocabulary, js/glance.js): never
  // a word or a colour alone. `grouped`: its group's line above says the why (the held tasks' one reason).
  function taskRow(task, board, route, { grouped = false } = {}) {
    const open = route.task === task.slug;
    const titles = Object.fromEntries((board?.tasks || []).map((one) => [one.slug, one.title]));
    const now = taskNow(task, { cards: store.state.cards.values(), titles, project: board?.project || null });
    const line = grouped ? '' : now.line;
    const row = h('a', { class: 'task-row2' + (open ? ' open' : ''), href: routeHref(route, { task: open ? null : task.slug, sheet: null }), 'aria-expanded': String(open) },
      stepBar(task), h('span', { class: 'task-words' }, h('span', { class: 'task-name' }, task.title),
        h('span', { class: `task-state tone-text-${now.you ? 'asked' : task.hold ? 'quiet' : task.status === 'blocked' || task.group === 'attention' ? 'blocked' : ''}`, data: { state: now.state } }, [now.word, age(task.since)].filter(Boolean).join(' · ')),
        line && line !== now.word ? h('span', { class: 'task-why' }, cut(shortHashes(nodeWords(line)), 160)) : null));
    if (open) return [row, kit.unfold({ motion: shownTask && shownTask.id === route.id && shownTask.slug === task.slug ? null : 'opening' }, taskDetails(task, board, route))];
    if (closing && closing.id === route.id && closing.slug === task.slug) {
      return [row, kit.unfold({ motion: 'closing', onclosed: () => { closing = null; drawn = ''; render(); } }, taskDetails(task, board, route))];
    }
    return [row];
  }

  function team(route, board, lead) {
    const said = leadLines(board).filter((line) => line.kind === 'update' || line.kind === 'result').at(-1);
    const parts = [];
    if (lead?.endedByRestart) {
      parts.push(h('p', { class: 'col-note' }, t('quietRestart', { time: age(lead.endedByRestart) })));
    }
    if (said) parts.push(h('a', { class: 'now', href: routeHref(route, { sheet: said.key, task: null }), title: moment(said.at) },
      h('small', null, t('leadSaid', { time: age(said.at) })), h('span', { class: 'now-text' }, cut(shortHashes(said.title || said.head), 130))));
    // The restart ended this team. Its last board cannot describe work in motion now.
    if (lead?.endedByRestart) return parts;
    const team = standing(board);
    parts.push(kit.sectionTitle('h3', { class: 'col-title' }, t('inMotionTitle', { n: team.motion.length })));
    // The lead itself, when it works, asks or stopped (F8, F10): above its tasks, and in place of "Nothing is moving".
    const turn = leadTurn(lead, store.state.sessions);
    const now = leadTurnLine(turn, store.state.node?.machine?.name || '');
    if (now) parts.push(h('p', { class: `lead-now tone-${now.tone}` + (now.live ? ' live' : ''), title: now.title || '' }, h('i', { class: 'lead-now-dot', 'aria-hidden': 'true' }), h('b', { class: 'lead-now-words' }, [now.words, age(turn.since)].filter(Boolean).join(' · ')), now.detail ? h('span', { class: 'lead-now-detail' }, ` · ${now.detail}`) : null));
    parts.push(...(team.motion.length ? team.motion.flatMap((task) => taskRow(task, board, route)) : now ? [] : [h('p', { class: 'col-note' }, t('nothingMoving'))]));
    if (team.blocked.length) parts.push(kit.sectionTitle('h3', { class: 'col-title' }, t('blockedTitle', { n: team.blocked.length })), ...team.blocked.flatMap((task) => taskRow(task, board, route)));
    // Set aside by the lead: grey, apart from what is blocked, its reason once when they share one.
    if (team.aside.length) {
      const whys = new Set(team.aside.map((task) => task.hold.why || ''));
      parts.push(kit.sectionTitle('h3', { class: 'col-title' }, t('heldTitle', { n: team.aside.length })));
      if (whys.size === 1) parts.push(h('p', { class: 'col-note held-why' }, holdLine(team.aside[0].hold)));
      parts.push(...team.aside.flatMap((task) => taskRow(task, board, route, { grouped: whys.size === 1 })));
    }
    const foot = [team.queued.length ? t('queuedLine', { n: team.queued.length }) : null, team.merged.length ? t('mergedLine', { n: team.merged.length }) : null].filter(Boolean);
    if (foot.length) parts.push(h('p', { class: 'col-foot' }, foot.join(' · ')));
    parts.push(boardMoreLine(board, store.state.node?.home));
    if (!lead?.session || !store.state.sessions.has(lead.session)) parts.push(h('p', { class: 'col-note' }, t('noLeadRunning')));
    return parts;
  }

  // The estimating score: its line as the node says it, and its three numbers.
  function scoreParts(score) {
    if (!score) return [];
    const tile = (value, label) => kit.tile({ value, label });
    return [kit.sectionTitle('h3', { class: 'col-title' }, t('scoreTitle')),
      h('div', { class: 'tiles' },
        tile(score.ratioPct === null || score.ratioPct === undefined ? '—' : `×${(score.ratioPct / 100).toFixed(1)}`, t('scoreRatio')),
        tile(score.insideWorstPct === null || score.insideWorstPct === undefined ? '—' : `${score.insideWorstPct}%`, t('scoreInside')),
        tile(`×${((score.correctionPct ?? 100) / 100).toFixed(1)}`, t('scoreCorrection') + (score.clamped ? ' ' + t('scoreClamped') : ''))),
      h('p', { class: 'col-note' }, score.line)];
  }

  function stats(board) {
    const card = board?.scorecard;
    if (!card || !card.merged) return [...scoreParts(board?.score), h('p', { class: 'col-note' }, t('scoreNone'))];
    return [...scoreParts(board?.score), board?.score ? kit.sectionTitle('h3', { class: 'col-title' }, t('scorecard')) : null,
      h('div', { class: 'tiles' }, kit.tile({ value: String(card.merged), label: t('merged', { n: card.merged }).replace(String(card.merged), '').trim() }),
        (card.tiles || []).map((tile) => kit.tile({ value: tile.value, label: tile.label, note: tile.note, help: tile.help }))),
      card.footnote ? h('p', { class: 'col-note' }, card.footnote) : null,
      card.receipts ? h('p', { class: 'col-note' }, card.receipts) : null,
    ];
  }

  function files(board, lead) {
    const home = store.state.node?.home;
    const root = lead?.root || board?.root || '';
    const rows = (board?.files || []).map((file) => h('div', { class: 'file-row' + (file.present ? '' : ' missing') },
      h('span', null, file.name), h('small', null, file.present ? file.path : t('notWritten'))));
    const kv = (label, ...value) => [h('span', null, label), h('span', null, ...value)];
    const live = lead?.session && store.state.sessions.has(lead.session);
    return [
      kit.sectionTitle('h3', { class: 'col-title' }, t('files')), ...rows,
      board ? h('p', { class: 'col-note' }, filesLine(board, home)) : null,
      kit.sectionTitle('h3', { class: 'col-title' }, t('place')),
      h('div', { class: 'kv' }, kv(t('folder'), tilde(root, home)), board?.baseBranch ? kv(t('baseBranch'), board.baseBranch) : null,
        kv(t('leadSession'), live ? h('a', { class: 'link', href: sessionHref(lead.session) }, t('leadChat')) : t('noLeadRunning')),
        READER ? null : kv(t('settings'), h('a', { class: 'link', href: settingsHref(lead?.project || board?.project) }, lastPart(root)))),
    ];
  }

  function render() {
    const route = ui.state.route;
    if (route.name !== 'project' || route.view !== 'lead') return;
    const lead = store.state.leads.get(route.id) || null;
    const board = store.state.boards.get(route.id) || null;
    const key = JSON.stringify([route, board, lead, store.state.node?.home, [...store.state.cards.values()].filter((card) => card.project === route.id), store.state.sessions.get(lead?.session),
      Math.floor((app.now || Date.now)() / 60_000), lang()]);
    if (key === drawn) return;
    drawn = key;
    setText(name, lastPart(lead?.root || board?.root || ''));
    for (const tab of tabs) {
      tab.setAttribute('href', routeHref(route, { tab: tab.dataset.tab, task: null, sheet: null }));
      tab.setAttribute('aria-selected', String(tab.dataset.tab === route.tab));
    }
    // A task closed since the last draw (by its row, Esc or the address) folds away; one opened unfolds.
    const before = shownTask;
    if (before && (before.id !== route.id || before.slug !== route.task)) closing = before.id === route.id && route.tab === 'team' ? before : null;
    body.replaceChildren(...(route.tab === 'stats' ? stats(board) : route.tab === 'files' ? files(board, lead) : team(route, board, lead)).filter(Boolean));
    shownTask = route.task && route.tab === 'team' ? { id: route.id, slug: route.task } : null;
  }

  for (const topic of ['boards', 'leads', 'cards', 'sessions', 'node', 'clock']) store.subscribe(topic, () => { if (ui.state.route.name === 'project') render(); });
  return { el, render };
}
