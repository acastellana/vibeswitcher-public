// What passes between the user and a project's lead, and the project's shape, read from the node's board and cards
// with no page in it (the redesign, docs/superpowers/specs/2026-11-23-v2-web-ui-design.md): the conversation's lines
// and the dial's counts, the head line a long text shows, a task's five steps and its colour, the team's counts, the
// projects the left column lists and which one opens first. Every string is the sessions' writing, used as text.

// Hashes shortened to eight characters (a commit's 40, a digest's 64).
export function shortHashes(text) {
  return String(text ?? '').replace(/\b([0-9a-f]{8})[0-9a-f]{12,}\b/g, '$1');
}

// Cut at a word, with an ellipsis, to `limit` characters at most.
export function cut(text, limit = 110) {
  const flat = String(text ?? '').replace(/\s+/g, ' ').trim();
  if (flat.length <= limit) return flat;
  const head = flat.slice(0, limit - 1);
  const word = head.replace(/[\s,;:(]+\S*$/, '');
  return (word.length > limit / 2 ? word : head) + '…';
}

// A long text's first sentence (to a full stop, a question mark or the line's end).
export function firstSentence(text) {
  const line = String(text ?? '').trim().split('\n')[0].trim();
  const match = line.match(/^(.+?[?.!])(\s|$)/);
  return match ? match[1] : line;
}

// A question's line: the first sentence that asks (in its first few lines), else its first sentence. "Asked again
// (…):" and markdown's ** and ` are dropped from the line (the sheet shows the whole text as written).
export function questionHead(text) {
  const plain = String(text ?? '').replace(/^\s*Asked again \([^)]*\):\s*/i, '').replace(/\*\*|`/g, '');
  const flat = plain.trim().split('\n').slice(0, 4).join(' ');
  // Sentences end at a mark followed by a space and a capital (or a digit, ¿, ¡), never at a dot inside a word or before
  // a lowercase one: `.tools/`, `e.g. v2.1`
  // (F13, 2026-11-29: the title read "Tools/,…" and the context "under .").
  const asks = flat.split(/(?<=[.?!])\s+(?=[\p{Lu}\d¿¡"'(])/u).map((one) => one.trim()).find((one) => one.endsWith('?') && one.length > 20);
  const head = asks || firstSentence(plain);
  return head.charAt(0).toUpperCase() + head.slice(1);
}

// A question's words past its line, plain (markdown's marks dropped), for the card's few lines of context.
export function contextOf(text, head) {
  const plain = String(text ?? '').replace(/^\s*Asked again \([^)]*\):\s*/i, '').replace(/\*\*|__|`/g, '').replace(/^\s*(?:[-*+]|\d+\.)\s+/gm, '').replace(/^#+\s*/gm, '');
  const flat = plain.replace(/\s+/g, ' ').trim();
  const bare = head.replace(/\s+/g, ' ').trim();
  const at = flat.toLowerCase().indexOf(bare.toLowerCase());
  return shortHashes(at >= 0 ? (flat.slice(0, at) + ' ' + flat.slice(at + bare.length)).replace(/\s+/g, ' ').trim().replace(/^[:;,.\s]+/, '') : flat);
}

// A short, stable key for a line (its kind and the node's id), for the address's `sheet=`.
export function lineKey(kind, id) {
  let hash = 5381;
  for (const char of String(id)) hash = ((hash * 33) ^ char.codePointAt(0)) >>> 0;
  return `${kind[0]}${hash.toString(36)}`;
}

// The conversation's lines, oldest first: the questions the lead asked and their answers (`answered`), its results
// (`results`) and its decisions, which are its status updates (`decisions`). Each:
// { key, kind: 'ask' | 'result' | 'update', at, head, full, answer, state, why }.
export function leadLines(board) {
  if (!board) return [];
  const lines = [];
  for (const question of board.answered || []) {
    lines.push({ key: lineKey('ask', question.id), kind: 'ask', at: question.at, head: questionHead(question.text), full: question.text || '',
      answer: question.state === 'autoDecided' ? question.proposal : question.answer, state: question.state, why: question.why || null,
      // Whether the lead has read the answer (`delivered`: a date, null not yet; absent where the node doesn't say),
      // and what replacing it names (its card and version).
      id: question.id, delivered: 'delivered' in question ? question.delivered : undefined, card: question.card || null, version: question.version ?? null,
      // Whether the node would take `answer.replace` for it now (followed, not taken, a question's, not replaced).
      replaceable: question.replaceable === true });
  }
  for (const result of board.results || []) {
    lines.push({ key: lineKey('result', result.id), kind: 'result', at: result.at, head: firstSentence(result.title), full: result.body || result.title || '', title: result.title });
  }
  for (const decision of board.decisions || []) {
    lines.push({ key: lineKey('update', decision.id), kind: 'update', at: decision.at, head: decision.summary || firstSentence(decision.text), full: decision.text || '', why: decision.why || null });
  }
  // A goal reached (2026-12-05): a milestone the user is told of, an item of its own, with its evidence.
  for (const goal of board.goals || []) {
    for (const event of goal.history || []) {
      if (event.kind === 'reached') lines.push({ key: lineKey('goal', `${goal.id}:${event.at}`), kind: 'goal', at: event.at, head: goal.title, full: event.text || goal.evidence || '', goal: goal.id });
    }
  }
  return lines.filter((line) => Number.isFinite(Date.parse(line.at))).sort((a, b) => Date.parse(a.at) - Date.parse(b.at));
}

// The lines with the pushes settled from this page among them by time (the waiting block's receipts, `{ id, at, … }`),
// each `{ key, kind: 'push', at, head, outcome }`, `words(receipt)` its line.
export function withPushLines(lines, receipts, words) {
  if (!receipts?.length) return lines;
  return [...lines, ...receipts.map((one) => ({ key: lineKey('push', one.id), kind: 'push', at: one.at, head: words(one), outcome: one.outcome }))]
    .sort((a, b) => Date.parse(a.at) - Date.parse(b.at));
}

// The dial's levels: only what waits on the user, decisions and results (the default: the lead's own lines and the
// user's messages among them, 2026-12-05: a new project's default view was empty while the lead had spoken), everything.
export function shownLines(lines, level) {
  if (level === 'asks') return [];
  return level === 'all' ? lines : lines.filter((line) => line.state !== 'withdrawn' || withdrawnForUser(line, lines));
}
// A question the lead withdrew because of what the user said belongs to the conversation (2026-12-05: those lines were
// the user's first sign the lead had heard them): its reason names the user's words, or the lead withdrew it within
// `SETTLED_WITHIN` of reading a message of theirs (a withdrawn question's `at` is when it was withdrawn). One it
// withdrew otherwise (overtaken) is left to Everything.
const BY_USER = /\b(your|the user['’]s)\s+(message|messages|note|reply|answer|words)\b|\byou\s+(said|told|wrote|asked|answered)\b/i;
const SETTLED_WITHIN = 30 * 60 * 1000;
export function withdrawnForUser(line, lines) {
  if (BY_USER.test(line.why || '')) return true;
  const withdrawn = Date.parse(line.at);
  return lines.some((one) => {
    const read = one.kind === 'said' ? Date.parse(one.delivered) : NaN;
    return Number.isFinite(read) && read <= withdrawn && withdrawn - read <= SETTLED_WITHIN;
  });
}
export function dialCounts(lines, waiting) {
  return { asks: waiting, decisions: shownLines(lines, 'decisions').length, all: lines.length };
}

// The cards of `project` that wait on the user, oldest first: questions, approvals, held config, a base move, and a
// plugin's request filed by one of the project's sessions.
// With them, the open card of the home folder's that one of them leaves its held things to (`config.sharedHome`, the
// node's: accepted once there, for every project), which is another project's: its accept is what this project waits on.
export function waitingCards(cards, project) {
  const all = [...cards];
  const kinds = ['question', 'approval', 'config', 'base', 'plugin'];
  const own = all.filter((card) => card.project === project && card.open && kinds.includes(card.kind));
  const homes = new Set(own.map((card) => card.kind === 'config' && card.config?.sharedHome?.card).filter(Boolean));
  const home = all.filter((card) => homes.has(card.id) && card.project !== project && card.open && card.kind === 'config');
  return [...own, ...home].sort((a, b) => Date.parse(a.at) - Date.parse(b.at));
}

// The lead's open questions this page holds no card for (the one-glance slice, 2026-12-05): the node counts its open
// question and approval cards on the lead (`questions.open`); a page that hasn't their cards (not yet sent, or not this
// page's to read) said "Nothing needs you" while the lead waited on the user's answers.
export function unseenAsks(state, project) {
  const held = waitingCards(state.cards.values(), project).filter((card) => card.kind === 'question' || card.kind === 'approval').length;
  return Math.max(0, (Number(state.leads.get(project)?.questions?.open) || 0) - held);
}

// What waits on the user in a project: its open cards, the lead's questions it has no card for, and the lead's push.
export function waitingCount(state, project) {
  return waitingCards(state.cards.values(), project).length + unseenAsks(state, project) + (state.leads.get(project)?.push ? 1 : 0);
}

// A task's place on the five steps (queued, working, audit, ready to merge, merged) and its colour, one meaning each:
// working, review, ready, blocked, held (put aside by the lead: grey, never blocked), queued, merged.
// "Ready to merge" is the node's word for a task whose audit passed, in review or running.
const readyToMerge = (task) => ['running', 'review'].includes(task.status) && /ready to merge|merging/i.test(task.state || '');
export function taskStep(task) {
  if (task.status === 'done' || task.status === 'folded') return 5;
  if (readyToMerge(task)) return 4;
  if (task.status === 'review') return 3;
  if (['running', 'blocked', 'failed'].includes(task.status)) return 2;
  return 1;
}
export function taskTone(task) {
  if (task.hold) return 'held';
  if (task.status === 'blocked' || task.status === 'failed' || task.group === 'attention') return 'blocked';
  if (task.status === 'done' || task.status === 'folded') return 'merged';
  if (readyToMerge(task)) return 'ready';
  if (task.status === 'review') return 'review';
  if (task.status === 'running') return 'working';
  return 'queued';
}

// The board's tasks by where they stand: in motion (the node's `running` group), blocked (`attention`), queued
// (`waiting`, in the lead's order), set aside (the lead's `hold`: neither blocked nor queued) and merged today.
export function standing(board, now = Date.now()) {
  const tasks = board?.tasks || [];
  const group = (task) => task.group || (['blocked', 'failed'].includes(task.status) ? 'attention' : ['running', 'review'].includes(task.status) ? 'running'
    : ['planned', 'kept'].includes(task.status) ? 'waiting' : 'done');
  const today = (task) => new Date(Date.parse(task.merged?.at || task.since || '') || 0).toDateString() === new Date(now).toDateString();
  const held = (task) => !!task.hold && task.status === 'blocked';
  return {
    motion: tasks.filter((task) => group(task) === 'running'),
    blocked: tasks.filter((task) => group(task) === 'attention' && !held(task)),
    aside: tasks.filter(held).sort((a, b) => (a.position ?? 1e9) - (b.position ?? 1e9)),
    queued: tasks.filter((task) => group(task) === 'waiting' && !held(task)).sort((a, b) => (a.position ?? 1e9) - (b.position ?? 1e9)),
    merged: tasks.filter((task) => group(task) === 'done' && (task.status === 'done' || task.status === 'folded') && today(task)),
  };
}

// The team strip's and the ring's counts, by colour.
export function teamCounts(board, now = Date.now()) {
  const team = standing(board, now);
  const counts = { working: 0, review: 0, ready: 0, blocked: team.blocked.length, held: team.aside.length, queued: team.queued.length, merged: team.merged.length };
  for (const task of team.motion) counts[taskTone(task)] = (counts[taskTone(task)] || 0) + 1;
  return counts;
}

// A worker's stated blocker wins. Some older tasks kept it only in the title.
export function blockedReason(task) {
  return task.blocker?.trim() || task.title?.match(/\bwaits on:\s*(.+)/i)?.[1].trim() || '';
}

// The ask a task of `project` waits on, of `cards` (any project's: only `project`'s are looked at): one the lead asked or
// handed about that task (`question.task`), else, for a task blocked on the user in its worker's own words ("blocked:
// waiting on the user's output", the only thing the node sends of it: two workers so blocked waited on one to-do on
// 2026-12-05, and a question names one task), the project's oldest open to-do. Null if none, and for that guess when
// the project isn't known (another project's to-do is never the one).
const ON_THE_USER = /\b(?:on|for) (?:the )?user(?:'s)?\b|\bon you\b/i;
export function askFor(task, cards, project = null) {
  const open = [...cards].filter((card) => card.open && (!project || card.project === project));
  const own = open.find((card) => card.question?.task && card.question.task === task.slug);
  if (own) return own;
  if (!project || task.status !== 'blocked' || task.hold || !ON_THE_USER.test(blockedReason(task))) return null;
  return open.filter((card) => card.kind === 'question' && !!card.question?.todo).sort((a, b) => Date.parse(a.at) - Date.parse(b.at))[0] || null;
}

// Whom a blocked task waits on, when the board says: the user (an open card about it, or the to-do a task blocked on
// the user waits for: `askFor`), other tasks (`after`), or the lead (its blocker's words, or its hold).
// { who: 'you' | 'tasks' | 'lead' | null, titles, card, hold }.
export function waitsOn(task, board, cards = []) {
  if (task.hold && task.status === 'blocked') return { who: 'lead', hold: task.hold };
  const card = askFor(task, cards, board?.project || null);
  if (card) return { who: 'you', card };
  const after = (task.after || []).map((slug) => board?.tasks?.find((other) => other.slug === slug)).filter((other) => other && other.status !== 'done');
  if (after.length) return { who: 'tasks', titles: after.map((other) => other.title) };
  if (blockedReason(task)) return { who: 'lead' };
  return { who: null };
}

// What a project's lead is doing now, from the node's `turn` on its lead (the engine's last look at its hooks and
// transcript), else its session's status: { state: 'working' | 'asking' | 'failed' | 'limit' | 'idle' | null, doing,
// error, since }. Null state with no live lead session. F8 and F10 of 2026-11-29: a lead whose first turn failed read
// as quiet and done, and a working lead as "Nothing in motion".
export function leadTurn(lead, sessions) {
  const session = lead?.session ? sessions?.get?.(lead.session) : null;
  if (!session) return { state: null, doing: null, error: null, since: null };
  const turn = lead.turn;
  const named = { working: 'working', needsInput: 'asking', apiError: 'failed', usageLimit: 'limit', idle: 'idle' }[turn?.state];
  if (session.prompt?.usageLimit && !(named === 'limit' && turn.currentLoginLimit === true && !turn.otherLogin)) {
    return { state: 'limitMenu', since: session.prompt.at || null, limitReset: turn?.limitReset, otherLogin: turn?.otherLogin === true };
  }
  if (named === 'limit' && !turn.currentLoginLimit && !turn.otherLogin) return { state: 'limitUnattributed', since: turn.since || null };
  if (named === 'limit') return { state: named, since: turn.since || null, limitReset: turn.limitReset, otherLogin: turn.otherLogin === true };
  if (named) return { state: named, doing: turn.doing || null, error: turn.error || null, since: turn.since || null };
  // A node before `turn`, or one that couldn't tell yet: the session's own status.
  const status = session.status;
  const state = status === 'working' ? 'working' : status === 'needs-input' || status === 'needsInput' ? 'asking' : status ? 'idle' : null;
  return { state, doing: state === 'working' ? session.detail || null : null, error: null, since: session.activitySince || null };
}

// The projects the left column lists: each lead's (the node's order), then each board with no lead. { project, root,
// name, lead, board, waiting, motion, live }.
export function projectsOf(state) {
  const ids = [...new Set([...state.leads.keys(), ...state.boards.keys()])];
  return ids.map((project) => {
    const lead = state.leads.get(project) || null;
    const board = state.boards.get(project) || null;
    const root = lead?.root || board?.root || '';
    const team = standing(board);
    return {
      project, root, name: root.split('/').filter(Boolean).pop() || project, lead, board,
      waiting: waitingCount(state, project), motion: team.motion.length,
      live: !!lead?.session && state.sessions.has(lead.session), turn: leadTurn(lead, state.sessions),
    };
  });
}

// The project `#/` opens: the one with the most waiting on the user, else the most recently active, else none.
export function firstProject(projects) {
  if (!projects.length) return null;
  const active = (one) => Math.max(0, ...[...(one.board?.tasks || [])].map((task) => Date.parse(task.since || '') || 0), Date.parse(one.lead?.lastStartAt || '') || 0);
  return [...projects].sort((a, b) => (b.waiting - a.waiting) || (b.live - a.live) || (active(b) - active(a)))[0].project;
}

// Everything that waits on the user, place by place in the left column's order: each project with something waiting,
// each of the user's own sessions that needs them, and the node's cards no listed project holds (a held config of the
// home folder: This node). { kind: 'project' | 'session' | 'node', id, count }. `own`: whether a session is the user's own.
export function waitingPlaces(state, own) {
  const projects = projectsOf(state);
  const listed = new Set(projects.map((one) => one.project));
  const places = projects.filter((one) => one.waiting).map((one) => ({ kind: 'project', id: one.project, count: one.waiting }));
  const sessionPlace = (id, count) => {
    const found = places.find((place) => place.kind === 'session' && place.id === id);
    if (found) found.count += count; else places.push({ kind: 'session', id, count });
  };
  for (const session of state.sessions.values()) if (own(session) && session.status === 'needs-you') sessionPlace(session.id, 1);
  let elsewhere = 0;
  // The home folder's card a listed project's card leaves its held things to: counted with that project (`waitingCards`).
  const homes = new Set([...state.cards.values()].filter((card) => card.open && listed.has(card.project)).map((card) => card.config?.sharedHome?.card).filter(Boolean));
  for (const card of state.cards.values()) {
    if (!card.open || listed.has(card.project) || homes.has(card.id)) continue;
    // A plugin's request waits under its asker's chat; one whose asker isn't listed, on This node.
    const asker = card.kind === 'plugin' ? [...state.sessions.keys()].find((id) => id.toLowerCase() === String(card.plugin?.session || '').toLowerCase()) : null;
    if (asker) sessionPlace(asker, state.sessions.get(asker).status === 'needs-you' ? 0 : 1); else elsewhere += 1;
  }
  if (elsewhere) places.push({ kind: 'node', id: null, count: elsewhere });
  return places;
}

// The place to go next from `route`: the first after the one shown, round again; the first when none is shown.
export function nextPlace(places, route) {
  if (!places.length) return null;
  const here = places.findIndex((place) => (place.kind === 'project' && route.name === 'project' && route.id === place.id)
    || (place.kind === 'session' && route.name === 'session' && route.id === place.id) || (place.kind === 'node' && route.name === 'node'));
  return places[(here + 1) % places.length];
}

// The roadmap with goals (the redesign's "The roadmap view"): one row per open goal in the lead's order, then the
// tasks with no goal (or one the board doesn't list) as Unsorted, then the done goals. Each row's tasks in motion first,
// then blocked, queued, on hold and merged today. { goal (null: Unsorted), tasks, counts: { motion, blocked, queued, aside, merged } }.
export function goalRows(board, now = Date.now()) {
  const goals = board?.goals || [];
  const team = standing(board, now);
  const order = [...team.motion, ...team.blocked, ...team.queued, ...team.aside, ...team.merged];
  const where = (task) => (team.motion.includes(task) ? 'motion' : team.blocked.includes(task) ? 'blocked' : team.queued.includes(task) ? 'queued' : team.aside.includes(task) ? 'aside' : 'merged');
  const known = new Set(goals.map((goal) => goal.id));
  const row = (goal, tasks) => {
    const counts = { motion: 0, blocked: 0, queued: 0, aside: 0, merged: 0 };
    for (const task of tasks) counts[where(task)] += 1;
    return { goal, tasks, counts };
  };
  const open = goals.filter((goal) => goal.state !== 'done').map((goal) => row(goal, order.filter((task) => task.goal === goal.id)));
  const unsorted = order.filter((task) => !task.goal || !known.has(task.goal));
  const done = goals.filter((goal) => goal.state === 'done').map((goal) => row(goal, order.filter((task) => task.goal === goal.id)));
  return { open, unsorted: unsorted.length ? row(null, unsorted) : null, done };
}
