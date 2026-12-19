// Check for Updates as This node shows it (the `node` value's `update`, the server's `UpdateWatch.value`): up to date as
// of the last look, a newer build with the one line that installs it and switches to it (`vibeswitcher update`), a newer
// commit that isn't installable yet with each workflow's state, or why the node couldn't look; and the line that looks
// now (`vibeswitcher status --check-updates`), or where the page acts and the node lists `update.check`, Check now
// (views/node.js). The parts with no page in them, so the tests can read them.
import { t } from './i18n.js';


export const checkNowLine = 'vibeswitcher status --check-updates';
// The one route to a newer build: it looks now, installs, switches (sessions stay) and accepts both, with one approval;
// on a busy node (on the Mac, always) it switches by itself at the first quiet moment. Never install-then-switch.
export const updateLine = 'vibeswitcher update';

// A newer commit on v2 that isn't installable yet (`UpdateWatch.Pending`), in words: its short hash, how far ahead, and
// each workflow's state ("v2 linux success, v2 macos in_progress"). '' when there is none.
export function pendingWords(pending) {
  if (!pending || !pending.commit) return '';
  const ahead = pending.aheadBy != null ? t('upAhead', { n: pending.aheadBy }) : '';
  const states = (pending.workflows || []).map((workflow) => `${workflow.name} ${workflow.state}`).join(', ');
  return t('upPending', { commit: String(pending.commit).slice(0, 7), ahead, states });
}

// The node's pending switch (`pendingSwitch`, the server's `PendingSwitches.Shown`, 2026-12-05): approved and
// installing, installed and switching when quiet (with what it waits on), switching now, switched, or its approval
// ended. { tone, state, waitingOn } or null when there is none.
export function switchFacts(pending) {
  if (!pending || !pending.commit || !pending.state) return null;
  const commit = String(pending.commit).slice(0, 7);
  const until = pending.expires ? clockText(pending.expires) : '';
  const waitingOn = Array.isArray(pending.waitingOn) ? pending.waitingOn : [];
  switch (pending.state) {
    case 'approved': return { tone: 'working', state: t('upSwitchApproved', { commit, until }), waitingOn };
    case 'installed': return { tone: 'working', state: t('upSwitchInstalled', { commit, until }) + (waitingOn.length ? ' ' + t('upSwitchWaits', { n: waitingOn.length }) : ''), waitingOn };
    case 'switching': return { tone: 'working', state: t('upSwitching', { commit }), waitingOn: [] };
    case 'switched': return { tone: 'done', state: t('upSwitched', { commit }), waitingOn: [] };
    case 'expired': return { tone: 'needs-you', state: t('upSwitchExpired', { commit }), waitingOn: [] };
    case 'cancelled': return { tone: 'unknown', state: t('upSwitchCancelled', { commit }), waitingOn: [] };
    case 'failed': return { tone: 'needs-you', state: t('upSwitchFailed', { commit }), waitingOn: [] };
    default: return null;
  }
}

function clockText(iso) {
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return '';
  return `${String(date.getHours()).padStart(2, '0')}:${String(date.getMinutes()).padStart(2, '0')}`;
}

// { tone ('done' | 'needs-you' | 'working' | 'unknown'), state (the words), lines ([{ label, text }]: lines to copy),
// problem }, or null when the node keeps no update check (a scratch node's) and no switch is pending. `pending`: the
// node's pending switch (`switchFacts`), which says where the newer build is now: approved, installed and switching
// when quiet, switched; while one is open no install line is offered (it would ask a second approval).
export function updateFacts(update, pending = null) {
  const switching = switchFacts(pending);
  if (!update && !switching) return null;
  update = update || {};
  const lines = [];
  let tone = 'unknown', state;
  if (switching && switching.tone !== 'needs-you' && switching.tone !== 'unknown' && (switching.tone === 'working' || !update.commit)) {
    tone = switching.tone;
    state = switching.state;
  } else if (update.commit) {
    tone = 'needs-you';
    const ahead = update.aheadBy != null ? t('upAhead', { n: update.aheadBy }) : '';
    state = t('upNewer', { commit: update.commit.slice(0, 7) }) + ahead;
    lines.push({ label: t('upTheCommandThatUpdates'), text: updateLine });
  } else if (update.checkedAt) {
    tone = 'done';
    state = t('upUpToDateNoNewer');
  } else {
    state = update.problem ? t('upNotCheckedYetTheLast') : t('upNotCheckedYet');
  }
  if (switching && state !== switching.state) state += '. ' + switching.state;
  const ahead = pendingWords(update.pending);
  if (ahead) state += '. ' + ahead;
  lines.push({ label: t('upTheCommandThatChecksNow'), text: checkNowLine, checks: true });
  return { tone, state, checkedAt: update.checkedAt || null, problem: update.problem || null, lines, waitingOn: switching?.waitingOn || [] };
}

// What a look now found (`update.check`'s reply, the watch's record), in words: a newer build, up to date, or why it
// couldn't look; and a newer commit that isn't installable yet.
export function checkedWords(result = {}) {
  const pending = pendingWords(result.pending);
  const tail = pending ? ' ' + pending : '';
  if (result.commit) return t('upCheckedNewer', { commit: String(result.commit).slice(0, 7) }) + (result.aheadBy != null ? t('upAhead', { n: result.aheadBy }) : '') + tail;
  if (result.problem) return t('upCheckedProblem', { why: result.problem });
  if (result.checkedAt) return t('upCheckedCurrent') + tail;
  return t('upCheckedNothing');
}
