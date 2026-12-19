// The roadmap as goals the lead owns (2026-12-05: "how could we improve the roadmap to make it more dynamic?"), no page
// in it: the goals in bands (Now: the active ones; Next: the planned ones; Reached, with the evidence and when; On hold
// and Dropped, with their reason), each active goal's open tasks by where they stand (moving, waiting on you, waiting on
// something named, on hold) with the merged ones folded into a count, its problems (a wait with a date far off, a goal
// that holds too many tasks, one whose tasks are all done or whose measure is at its target: the lead is asked whether
// it is reached), the measures as numbers, the recent changes, and time said as what is true. Every clock is `now`,
// given; nothing here invents a date: a wait with no date says none.
//
// The node's goal states (BoardValue.goals, LeadGoal.State): `open` (active), `done` (reached), `planned` (next),
// `hold`, `dropped`; a board from a node before them has only `open` and `done`, read as active and reached.

import { t, lang } from './i18n.js';
import { when, OVERRUN_CAUSES } from './forecast.js';
import { taskNow, sectionOf } from './glance.js';

export const BANDS = ['now', 'next', 'reached', 'hold', 'dropped'];
const STATE_BAND = { open: 'now', active: 'now', done: 'reached', reached: 'reached', planned: 'next', next: 'next', hold: 'hold', dropped: 'dropped' };
// A goal's band; a state this page doesn't know reads as active (shown, never lost).
export const bandOf = (goal) => STATE_BAND[goal?.state] || 'now';

const FINISHED = new Set(['done', 'folded', 'abandoned', 'reverted']);
const MERGED = new Set(['done', 'folded']);
// About a dozen open tasks: past it, a goal is a bin, not a milestone (the lead's instructions say split it).
export const MOST_TASKS = 12;
// A wait whose date is this far off is a problem on its goal, not an ordinary row.
export const FAR_WAIT_MS = 12 * 3600e3;

const ms = (iso) => { const at = Date.parse(iso || ''); return Number.isFinite(at) ? at : null; };

// Where an open task stands, in the goal's groups: moving, waiting on you, waiting on something named, on hold.
export const GROUPS = ['moving', 'you', 'waiting', 'hold'];
export const GROUP_WORDS = { moving: 'rmGroupMoving', you: 'rmGroupYou', waiting: 'rmGroupWaiting', hold: 'rmGroupHold' };
function groupOf(now) {
  const section = sectionOf(now);
  return section === 'aside' ? 'hold' : section === 'done' ? 'moving' : section;
}

// A measure as numbers: "credited results 1 of 3", "points 640", with its unit; null for none.
export function measureWords(measure) {
  if (!measure || !measure.name) return null;
  const number = (value) => (Number.isFinite(value) ? new Intl.NumberFormat(lang(), { maximumFractionDigits: 2 }).format(value) : '?');
  const unit = measure.unit ? ` ${measure.unit}` : '';
  const value = Number.isFinite(measure.target) ? t('rmMeasureOf', { value: number(measure.value), target: number(measure.target) }) + unit : number(measure.value) + unit;
  return { name: measure.name, value, reached: Number.isFinite(measure.target) && measure.value >= measure.target };
}

// A wait with a date far off (a model's limit resetting days ahead): its date and what it waits on; null for none.
function farWait(task, now) {
  const until = ms(task.wait?.until);
  if (until === null || until - now < FAR_WAIT_MS) return null;
  return { task, until, on: task.wait.model || task.wait.on };
}

// A goal's problems, for the lead to act on and the user to see: a wait with a date far off (with what the lead can do),
// more than about a dozen open tasks (split it), and the node's own check that it may be reached (its tasks all done, a
// measure at its target): the lead has been asked.
// A goal's tasks past their worst case, counted by cause: "3 tasks over their estimates: 2 waiting on a merge or audit
// slot, 1 stuck". Null when none is over.
export function overCauses(open) {
  // Only while past it: a cause recorded before a new estimate put the task back inside its worst case isn't counted.
  const over = open.filter((task) => task.forecast?.basis === 'overdue');
  if (!over.length) return null;
  const counts = new Map();
  for (const task of over) {
    const cause = OVERRUN_CAUSES.includes(task.overrun?.cause) ? task.overrun.cause : '';
    counts.set(cause, (counts.get(cause) || 0) + 1);
  }
  const order = [...OVERRUN_CAUSES, ''];
  const causes = [...counts].sort((a, b) => b[1] - a[1] || order.indexOf(a[0]) - order.indexOf(b[0]))
    .map(([cause, n]) => `${n} ${cause ? t(`rmCause_${cause}`) : t('rmCauseUnsaid')}`).join(', ');
  return over.length === 1 ? t('rmOverOne', { causes }) : t('rmOverMany', { n: over.length, causes });
}

// Where a goal's time went (the node's `time`, whole minutes from its tasks' clocks): "Where the time went: 6 h 10 min
// working · 40 min waiting on you · 1 h on review or merge · 25 min on machines", each part only when it counted a
// minute; null when none did.
export function timeWords(time) {
  if (!time || typeof time !== 'object') return null;
  const span = (minutes) => minutes < 60 ? `${minutes} min` : minutes % 60 ? `${Math.floor(minutes / 60)} h ${minutes % 60} min` : `${minutes / 60} h`;
  const parts = [['working', 'rmTimeWorking'], ['you', 'rmTimeYou'], ['review', 'rmTimeReview'], ['machines', 'rmTimeMachines']]
    .filter(([key]) => Number.isInteger(time[key]) && time[key] > 0)
    .map(([key, words]) => t(words, { span: span(time[key]) }));
  return parts.length ? t('rmTime', { parts: parts.join(' · ') }) : null;
}

export function goalProblems(goal, open, now = Date.now()) {
  const problems = [];
  for (const task of open) {
    const wait = farWait(task, now);
    if (wait && Number.isFinite(wait.until) && Math.abs(wait.until) <= 8.64e15) {
      problems.push({ kind: 'wait', task, text: t('rmProblemWait', { title: task.title, on: wait.on === 'limit' ? t('rmUsageLimit') : t('rmModelLimit', { model: wait.on }), when: when(new Date(wait.until).toISOString(), now) }), action: t('rmProblemWaitAction') });
    }
  }
  const over = overCauses(open);
  if (over) problems.push({ kind: 'over', text: over, action: '' });
  if (open.length > MOST_TASKS) problems.push({ kind: 'split', text: t('rmProblemSplit', { n: open.length }), action: t('rmProblemSplitAction') });
  if (goal?.check === 'tasksDone') problems.push({ kind: 'reach', text: t('rmCheckTasksDone'), action: t('rmCheckAction') });
  if (goal?.check === 'atTarget') problems.push({ kind: 'reach', text: t('rmCheckAtTarget'), action: t('rmCheckAction') });
  return problems;
}

// The board's goals in their bands, each with its open tasks by group, its merged count and its problems. Unsorted open
// tasks (no goal, or one the board doesn't carry) form a row of their own in Now. `cards`: the open cards (a question
// about a task is a wait on you).
export function goalBands(board, { cards = [], now = Date.now() } = {}) {
  const goals = board?.goals || [];
  const tasks = board?.tasks || [];
  const titles = Object.fromEntries(tasks.map((one) => [one.slug, one.title]));
  const row = (goal, mine) => {
    const open = mine.filter((task) => !FINISHED.has(task.status));
    const groups = Object.fromEntries(GROUPS.map((group) => [group, []]));
    for (const task of open) {
      const state = taskNow(task, { cards, titles, now });
      groups[groupOf(state)].push({ task, now: state });
    }
    return { goal, band: goal ? bandOf(goal) : 'now', open, groups, merged: mine.filter((task) => MERGED.has(task.status)).length, problems: goalProblems(goal, open, now) };
  };
  const bands = Object.fromEntries(BANDS.map((band) => [band, []]));
  // A reached or dropped goal holds no open task: one left under it is unsorted, as the node counts it, until the lead
  // gives it a live goal (a goal reached with 29 tasks still open mustn't hide them).
  const closed = (goal) => ['reached', 'dropped'].includes(bandOf(goal));
  const known = new Set(goals.filter((goal) => !closed(goal)).map((goal) => goal.id));
  for (const goal of goals) {
    const mine = tasks.filter((task) => task.goal === goal.id && (!closed(goal) || FINISHED.has(task.status)));
    const shown = row(goal, mine);
    bands[shown.band].push(shown);
  }
  // Reached: the newest first.
  bands.reached.sort((a, b) => (ms(b.goal.stateAt || b.goal.closedAt) ?? 0) - (ms(a.goal.stateAt || a.goal.closedAt) ?? 0));
  const unsorted = tasks.filter((task) => !FINISHED.has(task.status) && (!task.goal || !known.has(task.goal)));
  return { ...bands, unsorted: unsorted.length ? row(null, unsorted) : null };
}

// The recent changes: the goals' history, newest first, at most `limit`: { at, kind, text, goal }.
export const EVENT_WORDS = { added: 'rmEvAdded', revised: 'rmEvRevised', reached: 'rmEvReached', active: 'rmEvActive', planned: 'rmEvPlanned', hold: 'rmEvHold',
  dropped: 'rmEvDropped', split: 'rmEvSplit', measured: 'rmEvMeasured' };
export function recentChanges(board, limit = 5) {
  const events = [];
  for (const goal of board?.goals || []) {
    for (const event of goal.history || []) if (ms(event.at) !== null) events.push({ ...event, goal });
  }
  return events.sort((a, b) => ms(b.at) - ms(a.at)).slice(0, limit);
}

// An event in words: "20:24 reached · One credited result: PR merged, 640 points".
export function eventWords(event, now = Date.now()) {
  const kind = EVENT_WORDS[event.kind] ? t(EVENT_WORDS[event.kind]) : event.kind;
  return { when: when(event.at, now), kind, title: event.goal?.title || '', text: event.text || '' };
}

