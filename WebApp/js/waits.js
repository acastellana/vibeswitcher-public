// Nothing that waits on the user sits unseen (2026-12-05). On the user's v2 node a lead's "one line for your Terminal"
// was drawn as a decision line ("Needs you 0") and sat 50 minutes, and held config stopped a whole project with only a
// card at the bottom of a feed to say so. What waits on the user here is read from the node's cards alone:
//
// - A to-do (`ask_user_to_do`): a question card whose question carries `todo` (its command, inert text). It counts in
//   Needs you as every card does, and is drawn first, as something to do, not a choice.
// - How long each thing has waited, and whether it is late: past the node's `waitAlertMinutes` (Settings, default 10).
// - A project stopped by held config: its state, said where the project is named (the left column's row, the header,
//   the briefing's first sentence), not only as a card.
//
// Pure functions of the store's state and a clock (`now`, ms): the views and the notifier pass their own.

import { t } from './i18n.js';
import { waitingCards, askFor } from './conversation.js';
import { heldSummary } from './heldconfig.js';

// The minutes after which a wait is late when the node doesn't say (its setting's default).
export const LATE_MINUTES = 10;

// The node's threshold (`node.waits.alertMinutes`, the `wait_alert_minutes` setting), else the default.
export function lateMinutes(state) {
  const minutes = Number(state?.node?.waits?.alertMinutes);
  return Number.isFinite(minutes) && minutes > 0 ? minutes : LATE_MINUTES;
}

// Whether `card` is a lead's to-do for the user.
export const isToDo = (card) => card?.kind === 'question' && !!card.question?.todo;

// Whole minutes since `at` (an ISO date), never negative; null when `at` isn't a date.
export function minutesSince(at, now) {
  const then = Date.parse(at || '');
  return Number.isFinite(then) ? Math.max(0, Math.floor((now - then) / 60_000)) : null;
}

// A wait's length in words: "under a minute", "12 min", "1 h 5 min", "3 h", "2 days".
export function lengthWords(minutes) {
  if (minutes == null) return '';
  if (minutes < 1) return t('wtUnderAMinute');
  if (minutes < 60) return t('wtMinutes', { n: minutes });
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return minutes % 60 ? t('wtHoursMinutes', { h: hours, m: minutes % 60 }) : t('wtHours', { n: hours });
  return t('wtDays', { n: Math.floor(hours / 24) });
}

// "waiting 12 min" for a card that opened at `at`.
export function waitingWords(at, now) {
  const minutes = minutesSince(at, now);
  return minutes == null ? '' : t('wtWaiting', { d: lengthWords(minutes) });
}

// The order a project's waiting cards are drawn in: to-dos first (something to do, the lead's goal waiting on it), then
// the rest as they came. A stable sort of `cards`.
export function toDosFirst(cards) {
  return [...cards].sort((a, b) => isToDo(b) - isToDo(a));
}

// What stops `project` now: its held config that holds work (`blocking`: a card with nothing held, rails to record or a
// first look owed, holds nothing up and stops nothing), its own or the home folder's it leaves its held things to, the
// oldest first. { card, since, here } or null; `here`: whether this page may accept it (`acts`: the page acts for
// `config.accept`; the node's own judgement, `pageMayAccept`, else heldconfig's), so the words say where Accept is.
export function stoppedBy(state, project, acts = false) {
  const held = waitingCards(state.cards.values(), project).filter((card) => card.kind === 'config' && card.blocking !== false);
  if (!held.length) return null;
  const card = held[0];
  const summary = heldSummary(card.config || {});
  const shared = card.config?.sharedHome;
  const leftOnly = !!shared && !(card.config?.items || []).length && !summary.changed.length && !summary.first;
  const home = leftOnly && state.cards.get(shared.card);
  const target = home?.open ? home : card;
  return { card: target, since: card.at, folder: leftOnly ? shared.folder : card.root,
    settle: leftOnly ? home?.open && home.settle : card.settle,
    here: !!acts && (!leftOnly || home?.open) && !heldSummary(target.config || {}).terminal };
}

// The project's state in words when held config stops it: "Stopped: waiting for you to accept a change, 6 min", and
// where its Accept is ("Accept is at the top of this project" or "accept it in a terminal").
export function stoppedWords(stop, now, { where = true } = {}) {
  if (!stop) return '';
  const minutes = minutesSince(stop.since, now);
  const head = t('wtStopped', { d: lengthWords(minutes ?? 0) });
  return where ? `${head}. ${t(stop.here ? 'wtAcceptHere' : 'wtAcceptTerminal')}` : head;
}

// A project's waits as the left column, the header and the title bar need them: how many, the oldest's age in minutes,
// whether any is late, and what stops it. `count`: the project's Needs you count (conversation.js's waitingCount).
export function projectWaits(state, project, now, count = 0, acts = false) {
  const cards = waitingCards(state.cards.values(), project);
  const oldest = cards.map((card) => minutesSince(card.at, now)).filter((minutes) => minutes != null);
  const longest = oldest.length ? Math.max(...oldest) : null;
  const late = longest != null && longest >= lateMinutes(state);
  return { count, longest, late, stop: stoppedBy(state, project, acts), todos: cards.filter(isToDo).length };
}

// The ask a task waits on (conversation.js's `askFor`): here too, with the rest of what waits on the user.
export { askFor };

// The tab's title words for what is late: "late 14 min" (the longest past the threshold), or '' when nothing is.
export function lateTitle(state, now) {
  const minutes = [...state.cards.values()].filter((card) => card.open).map((card) => minutesSince(card.at, now)).filter((m) => m != null);
  const longest = minutes.length ? Math.max(...minutes) : null;
  return longest != null && longest >= lateMinutes(state) ? t('wtTitleLate', { d: lengthWords(longest) }) : '';
}
