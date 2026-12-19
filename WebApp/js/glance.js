// One glance (DESIGN-one-glance.md, 2026-12-05): the closed list of what a task, a session, a lead, a machine and a
// remote job can be doing, each said as one plain line that carries what it must (working: on what, where, since;
// waiting: for what exactly, and whether it is you; on hold: by whom and why; blocked: on what and the one action that
// unblocks it; failed: why), its tone and its glyph. Today's node values are mapped onto it here, and the fields the
// design asks the node for (`hold`, `wait`, `where`, `last`, a lead's `says`, the machines and their jobs) are read
// where they are sent. No page in it: the view (views/glance.js) draws what these return.
//
// The colour rule: only what needs you is warm (`you`); what moves is blue (`moving`); what is held or waits is grey
// (`still`); what is merged is green (`done`). Never a colour without its words: every `now` has a `word` and a `line`.

import { t, listed } from './i18n.js';
import { short } from './words.js';
import { when } from './forecast.js';
import { askFor, blockedReason } from './conversation.js';

// The states, closed: anything the node says is one of these.
export const STATES = {
  working: { tone: 'moving', glyph: '▶' },
  review: { tone: 'moving', glyph: '◎' },
  waiting: { tone: 'still', glyph: '◷' },
  hold: { tone: 'still', glyph: '‖' },
  blocked: { tone: 'still', glyph: '⊘' },
  ready: { tone: 'still', glyph: '⇥' },
  merged: { tone: 'done', glyph: '✓' },
  failed: { tone: 'still', glyph: '✕' },
  idle: { tone: 'still', glyph: '○' },
  ended: { tone: 'still', glyph: '–' },
  full: { tone: 'still', glyph: '◷' },
  down: { tone: 'you', glyph: '!' },
};
// Each state's word (the tables' keys, named whole so a check finds every one).
export const WORDS = { working: 'glWordWorking', review: 'glWordReview', waiting: 'glWordWaiting', hold: 'glWordHold', blocked: 'glWordBlocked',
  ready: 'glWordReady', merged: 'glWordMerged', failed: 'glWordFailed', idle: 'glWordIdle', ended: 'glWordEnded', full: 'glWordFull', down: 'glWordDown' };
// What a wait waits on, closed too.
export const WAITS = ['slot', 'task', 'you', 'tests', 'machine', 'turn', 'limit'];
// The glyph of anything that needs you, whatever its state: one shape for "your move".
export const YOUR_GLYPH = '●';

const ago = (iso, now) => {
  const at = Date.parse(iso || '');
  return Number.isFinite(at) ? short((now - at) / 1000) : '';
};
const nameOf = (where) => (typeof where === 'string' ? where : where?.name || '');
// A machine's name for a line: "this machine" for the node's own when it has no other.
const placeWords = (where) => nameOf(where) || t('glHere');

// A `now`: { state, tone, glyph, word, line, you, since, where, on, action } with `word` the state's short word and
// `line` its sentence. `you`: whether it waits on the user (then warm, whatever the state).
function now(state, { line, you = false, since = '', where = '', word = null, ...rest }) {
  const base = STATES[state];
  return { state, tone: you ? 'you' : base.tone, glyph: you ? YOUR_GLYPH : base.glyph, word: word || (you && state === 'waiting' ? t('glForYou') : t(WORDS[state])), line, you, since, where, ...rest };
}

// A wait in words: what exactly it waits on.
export function waitLine(wait, now = Date.now()) {
  const where = placeWords(wait.machine || wait.where);
  switch (wait.on) {
    case 'slot': return wait.detail ? t('glWaitSlotWhy', { where, why: wait.detail }) : t('glWaitSlot', { where });
    case 'task': return t('glWaitTask', { tasks: listed((wait.tasks || []).map((one) => `“${one}”`)) || t('glNotSaid') });
    case 'you': return wait.question ? t('glWaitYouAsk', { question: wait.question }) : t('glWaitYou');
    case 'tests': return t('glWaitTests', { where });
    case 'machine': return t('glWaitMachine', { where });
    case 'turn': return wait.tasks?.length ? t('glWaitTurnAfter', { tasks: listed(wait.tasks.map((one) => `“${one}”`)) }) : t('glWaitTurn');
    case 'limit': return wait.until ? t('glWaitLimitAt', { at: Number.isFinite(Date.parse(wait.until)) ? when(wait.until, now) : wait.until }) : t('glWaitLimit');
    default: return t('glWaitNotSaid');
  }
}

// A hold in words: by whom and why, in the holder's words; a hold with no reason says so, never a blank.
export function holdLine(hold) {
  const who = hold?.by === 'you' ? t('glByYou') : t('glByLead');
  return hold?.why ? t('glHoldWhy', { who, why: hold.why }) : t('glHoldNoWhy', { who });
}

// A tool call's label as words ("Agent: Read the site's research problems"): what it is doing, never a prompt's look.
// A lead's own line (`says`) is used before it when the node sends one.
const TOOLS = { Agent: 'glToolAgent', Task: 'glToolAgent', Bash: 'glToolBash', Read: 'glToolRead', Grep: 'glToolRead', Glob: 'glToolRead',
  Edit: 'glToolEdit', Write: 'glToolEdit', MultiEdit: 'glToolEdit', WebFetch: 'glToolWeb', WebSearch: 'glToolWeb' };
export function doingWords(doing) {
  const text = String(doing || '').replace(/^\s*Allow:\s*/i, '').trim();
  if (!text) return '';
  const match = text.match(/^([A-Za-z]+):\s*(.*)$/s);
  if (!match || !TOOLS[match[1]]) return text;
  return t(TOOLS[match[1]], { what: match[2].trim() });
}

// A board task now: the node's value (BoardValue.task), with the design's fields where it sends them. `context`: the
// open cards (a question about the task is a wait on you) and the other tasks' titles by slug.
export function taskNow(task, { cards = [], titles = {}, now: at = Date.now(), project = null } = {}) {
  const since = ago(task.since, at);
  const where = task.where || null;
  // The ask it waits on: one about it, or the to-do a task blocked on the user waits for (conversation.js's `askFor`).
  const card = askFor(task, cards, project);
  if (task.status === 'done' || task.status === 'folded') {
    const when = task.merged?.at ? ago(task.merged.at, at) : since;
    return now('merged', { line: task.status === 'folded' ? t('glFolded', { ago: when }) : t('glMergedAgo', { ago: when }), since: when });
  }
  if (task.status === 'abandoned') return now('ended', { word: t('glDropped'), line: task.blocker ? t('glDroppedWhy', { why: task.blocker }) : t('glDroppedNoWhy'), since });
  // A gate job that ended badly (lost, over its budget, failed): the job's words, on its machine.
  if (task.job && ['lost', 'over_budget', 'failed'].includes(task.job.state)) return { ...jobNow(task.job, at), action: task.job.state === 'lost' ? 'restart' : null };
  if (task.status === 'reverted') return now('failed', { line: t('glReverted'), next: t('glNextLead'), since });
  // A question about it open: it waits on you, whatever its status says.
  if (card || task.wait?.on === 'you') {
    const question = task.wait?.question || card?.question?.text?.split('\n')[0] || '';
    return now('waiting', { you: true, on: 'you', line: card?.question?.todo ? t('glWaitYouDo', { what: question }) : waitLine({ on: 'you', question }), since: ago(task.wait?.since || card?.at || task.since, at), where, card: card?.id || task.wait?.card || null, action: 'answer' });
  }
  if (task.hold) return now('hold', { by: task.hold.by || 'lead', why: task.hold.why || null, line: holdLine(task.hold), since: ago(task.hold.since || task.since, at), action: 'resume' });
  if (task.wait) return now('waiting', { on: task.wait.on, line: waitLine(task.wait, at), since: ago(task.wait.since || task.since, at), where: task.wait.machine || where });
  if (task.status === 'review') {
    if (/ready to merge|merging/i.test(task.state || '')) return now('ready', { line: t('glReadyLead'), since, where, action: 'accept' });
    return now('review', { line: t('glReviewOn'), since, where: task.review?.where || where });
  }
  // Running but needing attention (the node's Stalled, Waits on lead): the node's own word and line.
  if (task.status === 'running' && task.group === 'attention') return now('blocked', { word: task.state || t('glWordBlocked'), line: task.line || t('glNotSaid'), since, where, action: 'ask' });
  if (task.status === 'running') {
    if (/ready to merge|merging/i.test(task.state || '')) return now('ready', { line: t('glReadyLead'), since, where, action: 'accept' });
    return now('working', { line: task.summary || task.line || t('glWorkingNotSaid'), since, where, last: task.last || null });
  }
  if (task.status === 'planned') {
    const after = (task.after || []).map((slug) => titles[slug]).filter(Boolean);
    return now('waiting', { on: 'turn', line: waitLine({ on: 'turn', tasks: after }), since });
  }
  // Kept: the lead's own set-aside today, its reason (`keptBecause`) sent as the task's line.
  if (task.status === 'kept') return now('hold', { by: 'lead', why: task.line || null, line: task.line ? holdLine({ by: 'lead', why: task.line }) : t('glKept'), since, action: 'resume' });
  if (task.status === 'failed') return now('failed', { line: t('glFailedWhy', { why: task.line || t('glNotSaid') }), next: t('glNextLead'), since });
  if (task.status === 'blocked') {
    const after = (task.after || []).map((slug) => titles[slug]).filter(Boolean);
    if (after.length) return now('waiting', { on: 'task', line: waitLine({ on: 'task', tasks: after }), since });
    // Today's blocked with no reason: said as such, so the gap shows (the design's part d: the node sends why).
    const on = blockedReason(task).split('\n')[0];
    return now('blocked', { line: on ? t('glBlockedOn', { on }) : t('glBlockedNoWhy'), action: on ? null : 'ask', since });
  }
  return now('idle', { line: t('glNotSaid'), since });
}

// A session (a worker, a verifier, your own) now, from its status and its last line.
export function sessionNow(session, at = Date.now()) {
  const since = ago(session.since, at);
  const where = session.where || null;
  if (session.ended) return now('ended', { line: t('glEndedAgo', { ago: since }), since });
  if (session.paused) return now('hold', { by: 'you', line: holdLine({ by: 'you', why: null }), since });
  const status = session.status;
  if (status === 'needs-you') return now('waiting', { you: true, on: 'you', line: waitLine({ on: 'you', question: session.prompt?.question?.split('\n')[0] || '' }), since, where, action: 'answer' });
  if (status === 'working' || status === 'background') {
    return now('working', { line: doingWords(session.detail || session.activity) || session.title || t('glWorkingNotSaid'), since, where });
  }
  if (status === 'done' || status === 'idle') return now('idle', { line: t('glIdleTurn'), since });
  return now('idle', { line: t('glNotKnown'), since });
}

// A project's lead now: its own line (`says`) first, else its turn's in words; a hold on its whole team before all.
// `asks`: how many of its questions wait on you, carried whatever it is doing (a working lead can still wait on you).
export function leadNow(lead, at = Date.now()) {
  const turn = lead?.turn || {};
  const since = ago(turn.since, at);
  const where = lead?.where || null;
  const asks = lead?.questions?.open || 0;
  if (lead?.hold) return now('hold', { by: lead.hold.by, line: t('glTeamHold', { hold: holdLine(lead.hold) }), since: ago(lead.hold.since, at), asks, action: 'resume' });
  if (turn.state === 'apiError') return now('failed', { you: true, line: t('glFailedWhy', { why: turn.error || t('glNotSaid') }), next: t('glNextYou'), since, asks, action: 'restart' });
  if (turn.state === 'usageLimit') return now('waiting', { on: 'limit', line: waitLine({ on: 'limit', until: turn.until || null }), since, asks });
  if (turn.state === 'working') return now('working', { line: lead.says || doingWords(turn.doing) || t('glWorkingNotSaid'), since, where, asks });
  if (turn.state === 'needsInput' || asks) return now('waiting', { you: true, on: 'you', line: t('glLeadAsks', { n: asks || 1 }), since, where, asks, action: 'answer' });
  return now('idle', { line: lead?.says || t('glLeadIdle'), since, asks });
}

// A machine now: whether it answers, whether new work waits on it and why (its room's holds in words), what it runs.
export function machineNow(machine, at = Date.now()) {
  if (machine.reach === 'down') return now('down', { you: true, line: t('glDownSince', { ago: ago(machine.downSince, at) }), action: 'check' });
  const room = machine.room || {};
  const reasons = (room.holds || []).map((hold) => ({
    load: () => t('glFullLoad', { load: room.load, limit: room.loadLimit }),
    sessions: () => t('glFullSessions', { n: room.sessions, limit: room.sessionLimit }),
    memory: () => t('glFullMemory'),
    slots: () => t('glFullSlots', { n: room.slots, limit: room.slotLimit }),
  }[hold]?.() || t('glNotSaid')));
  const running = machine.running ?? 0;
  if (reasons.length) return now('full', { line: t('glFull', { why: reasons.join('; ') }), reasons, waiting: machine.waiting || 0 });
  if (running) return now('working', { word: t('glRunning'), line: t('glRunningN', { n: running }) });
  return now('idle', { line: t('glMachineIdle') });
}

// A job on another machine through the gate (queued, running, done, over_budget, stopped, failed, lost).
export function jobNow(job, at = Date.now()) {
  const where = job.machine || '';
  const since = ago(job.since, at);
  switch (job.state) {
    case 'queued': return now('waiting', { on: 'slot', line: waitLine({ on: 'slot', machine: where }), since, where });
    case 'running': return now('working', { line: job.budget ? t('glJobRunningBudget', { where, ran: since, budget: job.budget }) : t('glJobRunning', { where, ran: since }), since, where, last: job.last || null });
    case 'done': return now('ended', { word: t('glFinished'), line: t('glJobDone', { where, ago: since }), since, where });
    case 'over_budget': return now('failed', { line: t('glJobOverBudget', { budget: job.budget || t('glNotSaid') }), next: t('glNextLead'), since, where });
    case 'stopped': return now('ended', { word: t('glStopped'), line: t('glJobStopped', { who: job.by === 'you' ? t('glByYou') : t('glByLead') }), since, where });
    case 'failed': return now('failed', { line: t('glFailedWhy', { why: job.why || t('glNotSaid') }), next: t('glNextLead'), since, where });
    case 'lost': return now('failed', { you: true, word: t('glLost'), line: t('glJobLost', { where }), next: t('glNextYou'), since, where, action: 'restart' });
    default: return now('idle', { line: t('glNotKnown'), since, where });
  }
}

// The sections a project's glance lists, in the order you read them: what needs you, what moves, what waits, what is
// set aside, what is done.
export const SECTIONS = ['you', 'moving', 'waiting', 'aside', 'done'];
export const SECTION_WORDS = { you: 'glSecYou', moving: 'glSecMoving', waiting: 'glSecWaiting', aside: 'glSecAside', done: 'glSecDone' };
export const STAGE_WORDS = ['glStage1', 'glStage2', 'glStage3', 'glStage4', 'glStage5'];
export function sectionOf(item) {
  if (item.you) return 'you';
  if (item.state === 'working' || item.state === 'review') return 'moving';
  if (item.state === 'waiting' || item.state === 'ready' || item.state === 'blocked' || item.state === 'failed') return 'waiting';
  if (item.state === 'hold') return 'aside';
  return 'done';
}

// The five stages a task passes (queued, working, review, merging, merged): which it is at, 1 to 5, for the flow line.
export function stageOf(task, item) {
  if (item.state === 'merged') return 5;
  if (item.state === 'ready' || item.on === 'tests') return 4;
  if (item.state === 'review') return 3;
  if (task.status === 'planned' || item.on === 'turn' || (task.startedAt == null && item.state !== 'working')) return 1;
  return 2;
}

// A project's sentence: is it working, how much moves on how many machines, what needs you, what is set aside.
export function projectSentence(items, machines) {
  const moving = items.filter((one) => sectionOf(one.now) === 'moving').length;
  const you = items.filter((one) => one.now.you).length;
  const aside = items.filter((one) => one.now.state === 'hold').length;
  const head = moving ? `${t('glTasksMoving', { n: moving })} ${t('glOnMachines', { n: machines || 1 })}.` : t('glSentenceStill');
  return [head, you ? t('glSentenceYou', { n: you }) : t('glSentenceNotYou'), aside ? t('glSentenceAside', { n: aside }) : null].filter(Boolean).join(' ');
}
