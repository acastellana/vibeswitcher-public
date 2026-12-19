// The roadmap with goals (js/roadmap.js's bands; 2026-12-05): on top the project's goal line and its measures as numbers
// and the recent changes; then Now (each active goal: its row, its next line, measures and problems, opening in place to
// its open tasks by where they stand, its merged tasks folded into a count), Next (one line each), Reached (one line
// each, with the evidence and when), and On hold and Dropped folded at the bottom with their reason. The task lines,
// tracks, dates and the open-in-place motion are the project view's (`ctx`), so the roadmap reads as it did.

import * as kit from '../kit.js';
import { h } from '../dom.js';
import { icon } from '../marks.js';
import { t } from '../i18n.js';
import { when, dated } from '../forecast.js';
import { taskTone } from '../conversation.js';
import { goalBands, measureWords, recentChanges, eventWords, timeWords, GROUPS, GROUP_WORDS } from '../roadmap.js';

// ctx: { board, cards, now, axis, score, open(id), closing(id), toggle(id), unfold(id, body), taskEl(task, cls, where),
// trackEl(axis, opts), whenEl(landing, basis, context), basisWords }.
export function goalBandsView(ctx) {
  const { board, cards, now } = ctx;
  const bands = goalBands(board, { cards, now });
  const children = [];
  children.push(...topLines(board, now));
  const strip = changesStrip(board, now);
  if (strip) children.push(strip);
  if (ctx.axis) children.push(ctx.axisHead(ctx.axis));
  // Now: the active goals, and what has no goal.
  children.push(h('h2', { class: 'road-head rm-band' }, t('rmNow')));
  const active = [...bands.now, ...(bands.unsorted ? [bands.unsorted] : [])];
  if (!active.length) children.push(h('p', { class: 'road-note rm-none' }, t('rmNoneActive')));
  for (const row of active) children.push(...activeRow(ctx, row));
  if (bands.next.length) {
    children.push(h('h2', { class: 'road-head rm-band' }, t('rmNext')));
    for (const row of bands.next) children.push(lineRow(row, [row.goal.done ? `${t('roadDoneMeans')} ${row.goal.done}` : '', row.open.length ? t('rmTasksN', { n: row.open.length }) : ''], 'next'));
  }
  if (bands.reached.length) {
    children.push(h('h2', { class: 'road-head rm-band' }, t('rmReached')));
    for (const row of bands.reached) {
      const at = row.goal.stateAt || row.goal.closedAt;
      children.push(lineRow(row, [row.goal.evidence || '', at ? t('rmReachedAt', { when: when(at, now) }) : ''], 'reached'));
    }
  }
  // On hold and Dropped: folded at the bottom, each with its reason.
  const aside = [...bands.hold, ...bands.dropped];
  if (aside.length) {
    const open = ctx.open('aside');
    const words = [bands.hold.length ? t('rmHoldN', { n: bands.hold.length }) : '', bands.dropped.length ? t('rmDroppedN', { n: bands.dropped.length }) : ''].filter(Boolean).join(' · ');
    children.push(h('button', { class: 'road-band rm-aside-band', type: 'button', 'aria-expanded': String(open), onclick: () => ctx.toggle('aside') },
      h('span', null, words), h('span', { class: 'road-band-toggle' }, open ? t('roadQueueClose') : t('roadQueueOpen'), icon('chevron', 10))));
    if (open || ctx.closing('aside')) {
      children.push(ctx.unfold('aside', h('div', { class: 'road-done rm-aside' },
        aside.map((row) => lineRow(row, [row.goal.reason ? t(row.band === 'hold' ? 'rmHoldWhy' : 'rmDroppedWhy', { why: row.goal.reason }) : t('rmNoReason'),
          row.open.length ? t('rmTasksN', { n: row.open.length }) : ''], row.band)))));
    }
  }
  return children;
}

// The project's goal line and its measures as numbers; nothing when the lead set neither.
function topLines(board, now) {
  const measures = (board.measures || []).map(measureWords).filter(Boolean);
  if (!board.aim && !measures.length) return [];
  return [h('div', { class: 'rm-top' },
    board.aim ? h('p', { class: 'rm-aim' }, board.aim) : null,
    measures.length ? measuresEl(measures, 'rm-measures big') : null)];
}

function measuresEl(measures, cls) {
  return h('ul', { class: cls, 'aria-label': t('rmMeasures') }, measures.map((one) => h('li', { class: one.reached ? 'reached' : '' }, h('b', null, one.value), ' ', h('span', null, one.name))));
}

// The last few goal and milestone events, newest first.
function changesStrip(board, now) {
  const events = recentChanges(board, 4);
  if (!events.length) return null;
  return h('div', { class: 'rm-changes', role: 'list', 'aria-label': t('rmChanges') }, h('small', { class: 'rm-changes-head' }, t('rmChanges')),
    events.map((event) => {
      const said = eventWords(event, now);
      return h('span', { class: `rm-change ${event.kind}`, role: 'listitem' }, h('b', null, said.when), ' ', said.kind, ' · ', said.title, said.text ? `: ${said.text}` : '');
    }));
}

// A goal (or the unsorted tasks) in Now: its row, its next line, measures and problems under it, and opened, its open
// tasks by where they stand and its merged ones folded into a count.
function activeRow(ctx, row) {
  const id = row.goal ? row.goal.id : 'unsorted';
  const open = ctx.open(id);
  const counts = [['moving', 'working', 'rmCountMoving'], ['you', 'asking', 'rmCountYou'], ['waiting', 'neutral', 'rmCountWaiting'], ['hold', 'neutral', 'rmCountHold']]
    .filter(([group]) => row.groups[group].length).map(([group, tone, key]) => kit.badge(tone, t(key, { n: row.groups[group].length })));
  if (row.merged) counts.push(kit.badge('done', t('rmMergedN', { n: row.merged })));
  const marks = ctx.axis
    ? ctx.trackEl(ctx.axis, {
      start: Math.min(...row.open.map((task) => Date.parse(task.startedAt || '') || Infinity)), landing: row.goal?.forecast, tone: 'goal',
      marks: row.open.filter((task) => dated(task.forecast)).map((task) => ({ at: Date.parse(task.forecast.likely), tone: taskTone(task) })),
      blocked: row.groups.waiting.length > 0,
    })
    : h('span', { class: 'goal-marks', 'aria-hidden': 'true' }, row.open.map((task) => h('i', { class: `goal-mark tone-${taskTone(task)}`, title: task.title })));
  const title = row.goal ? row.goal.title : t('roadUnsorted');
  const head = h('div', { class: 'goal-row' + (row.goal ? '' : ' unsorted'), role: 'group', 'aria-label': title },
    h('button', { class: 'goal-title', type: 'button', title, 'aria-expanded': String(open), onclick: () => ctx.toggle(id) },
      h('span', { class: 'goal-name' }, h('b', null, title), h('span', { class: 'goal-toggle' }, icon('chevron', 10))),
      h('span', { class: 'goal-counts' }, counts.length ? counts : h('small', null, t('roadNoTasks')))),
    marks, ctx.axis ? ctx.whenEl(row.goal?.forecast, ctx.basisWords(row.goal?.forecast, { score: ctx.score, goal: true }), { board: ctx.board }) : h('span', { class: 'road-when' }));
  const facts = [];
  if (row.goal?.next) facts.push(h('p', { class: 'road-note rm-next' }, h('b', null, t('rmNextLine')), ' ', row.goal.next));
  const measures = (row.goal?.measures || []).map(measureWords).filter(Boolean);
  if (measures.length) facts.push(measuresEl(measures, 'rm-measures'));
  const spent = timeWords(row.goal?.time);
  if (spent) facts.push(h('p', { class: 'road-note rm-time' }, spent));
  for (const problem of row.problems) {
    facts.push(h('p', { class: `road-note rm-problem ${problem.kind}`, role: problem.kind === 'reach' ? null : 'note' }, icon(problem.kind === 'reach' ? 'check' : 'warning', 12),
      h('span', null, problem.text, problem.action ? h('small', null, ' ', problem.action) : null)));
  }
  const out = [head];
  if (facts.length) out.push(h('div', { class: 'rm-facts' }, facts));
  if (!open && !ctx.closing(id)) return out;
  const parts = [];
  if (row.goal?.done) parts.push(h('p', { class: 'road-note goal-means' }, `${t('roadDoneMeans')} ${row.goal.done}`));
  for (const group of GROUPS) {
    const items = row.groups[group];
    if (!items.length) continue;
    parts.push(h('h3', { class: `rm-group ${group}` + (group === 'you' ? ' tone-text-asked' : '') }, t(GROUP_WORDS[group])));
    parts.push(...items.map((item, index) => ctx.taskEl(item.task, 'goal-task' + (index === items.length - 1 ? ' last' : ''), item.now)));
  }
  if (!row.open.length) parts.push(h('p', { class: 'road-note goal-empty' }, row.merged ? t('rmAllMerged') : t('roadNoTasks')));
  if (row.merged) parts.push(h('p', { class: 'road-note rm-merged' }, h('a', { class: 'link', href: ctx.mergedHref(row) }, t('rmMergedLink', { n: row.merged }))));
  out.push(ctx.unfold(id, h('div', { class: 'goal-tasks' }, parts)));
  return out;
}

// A goal as one line (Next, Reached, On hold, Dropped): its title and what to say of it.
function lineRow(row, notes, kind) {
  const mark = { reached: 'check', next: 'chevron' }[kind];
  return h('div', { class: `rm-line ${kind}` }, mark ? h('span', { class: 'rm-mark', 'aria-hidden': 'true' }, icon(mark, 12)) : h('span', { class: 'rm-mark', 'aria-hidden': 'true' }),
    h('span', { class: 'rm-line-title' }, h('b', null, row.goal.title), notes.filter(Boolean).length ? h('small', null, notes.filter(Boolean).join(' · ')) : null));
}
