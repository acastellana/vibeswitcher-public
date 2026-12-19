// A stand-in for the node: it sends the store a snapshot, then deltas on a timer, and answers its requests. The
// WebSocket feed replaces this file; nothing else knows it exists. It plays one small story so the page looks alive:
// a lead's team moves three tasks across its board (workers and verifiers come and go), a question arrives, a
// session finishes its turn. Everything here is invented, and every shape is the one README.md documents.
//
//   ?rows=10000   gives one session a long chat, to see the list and the scroll hold up
//   ?still        sends the snapshot and nothing after it (for screenshots)
//   ?empty        a node with no sessions
//   ?older        a node from before a page could answer a session's question or start one: it lists none of
//                 session.reply, session.new, session.resume and lead (as a node that doesn't take them from a page)
//   ?toggle       the asking session's question is Claude's auto-mode popup, whose second option is a setting toggled
//                 with Space: the node refuses it from a page, as it does there
//   ?large        the site's lead asks a question too long for a snapshot's part: the cards hold its stub
//                 (`tooLarge`), and `questions` gives it in parts, as the node does; ?large=changing: it changes between
//                 its parts every time, so the page says it keeps changing; with ?slow each part takes a moment
//   ?multi        the asking session's question is a multi-select (several ticks, a free-text row, Submit): a page
//                 that acts answers it with choices, as the node does
//   ?rich         "Add dark mode…" holds what an agent writes: a heading, emphasis, a quote, links, nested lists, a
//                 table, fenced code, a long output and a failed command (each state of the chat, to see and shoot)
//   ?stream       "Bank webhooks…" streams a long rich reply on load and again each time one ends
//   ?sent         what the user sends, as messages (2026-12-06): the site's lead was told a short message it read and
//                 answered, a long one (folded), and one with a numbered list, code and a table it hasn't read (Take
//                 back); "Add dark mode…" holds the same with a pasted screenshot
//   ?refuse=send  (with any kind of REFUSALS) the node refuses it: a refused send, beside the box
//   &node=other   another machine's name (two tabs to compare); &node=long a long, odd one; &node=none no name sent
//   ?goals        the site's roadmap as goals the lead owns (2026-12-05): its goal line and measures, one goal reached
//                 (with its evidence), two active with measures, one next, two on hold; a finished task waiting to
//                 merge, one past its estimate, one waiting days on a model's limit
//   ?first=working|waiting|failed|cards|honest|restart  a first project on a fresh node (2026-11-29): the site's lead at
//                 work, waiting on an answer, or stopped on a failed first turn ("API Error: 401"); ~/projects/x waiting on
//                 its first look (its cards, each with its terminal command); the site's held card saying what it shows
//                 of each item; the same card after a restart (a rule's value per the unsealed snapshot, an unreadable
//                 item). A start in ~/projects/x (no repository, off the allow-list) answers what it needs, with the command.

import { diffOps, summaryOf } from './chatops.js';
import { taskGroup, taskState } from './words.js';
import { PART_BYTES, sha256 } from './cardparts.js';
import { shellWord } from './actions.js';
// The one-glance design's view, drawn only on the mock (`?still&glance`): app.js takes it from here.
export { glanceView } from './views/glance.js';

const HOME = '/home/dev';
const SITE = `${HOME}/projects/example-site`;
const API = `${HOME}/projects/example-api`;
const PAYOUTS = `${HOME}/projects/example-payouts`;
const DOCS = `${HOME}/projects/example-docs`;
const SITE_PROJECT = 'local:project:Zx3kQ0aVtLmN';
// The mock's machines (`?node=`): its own, another node's, a long and odd name; `none` leaves the field out.
const MACHINES = {
  default: { name: 'devbox', system: 'linux' },
  other: { name: 'build-server', system: 'linux' },
  long: { name: 'rack07-gpu-worker-\u202egnp.exe-staging-eu-west-the-very-long-hostname.internal.example.com', system: 'linux' },
  none: null,
};

// The node's folders, for the folder picker (`folder.list`): an invented tree under the home. `git`: it holds a `.git`;
// `closed`: the node lists it but the page can't enter it (another disk, a name it can't show exactly); `locked`: the
// node can't read it; `many`: that many sub-folders, more than a reply lists; `in`: what is in it.
const NODE_FOLDERS = {
  Archive: { in: { '2024': { in: {} }, '2025': { in: { 'old-site': { git: true, in: {} } } } } },
  'backups-locked': { locked: true },
  dev: { in: {
    'api-server': { git: true, in: { docs: { in: {} }, src: { in: {} }, tests: { in: {} } } },
    experiments: { in: { 'spike-queue': { git: true, in: {} }, 'spike-render': { in: {} } } },
    notes: { in: {} },
    'vibeswitcher': { git: true, in: { Sources: { in: {} }, Tests: { in: {} }, docs: { in: {} } } },
  } },
  nas: { closed: 'mount' },
  photos: { many: 620 },
  // The machine's projects (SITE, API, PAYOUTS, DOCS, notes: the folders a session or a lead starts in), and one more.
  projects: { in: {
    'empty-idea': { in: {} },
    'example-api': { git: true, in: { src: { in: {} }, tests: { in: {} } } },
    'example-docs': { git: true, in: {} },
    'example-payouts': { git: true, in: {} },
    'example-site': { git: true, in: { pages: { in: {} }, scripts: { in: {} }, web: { in: {} } } },
    notes: { git: true, in: {} },
  } },
  'report-final-final-really-the-last-one-this-time-i-promise-2026-11-29-reviewed-and-approved-by-everyone-on-the-team-twice…': { closed: 'name' },
};
// The folder of that tree at `path`, when the picker could show it and go in; else null.
function nodeFolder(path) {
  if (path === HOME) return { in: NODE_FOLDERS };
  if (typeof path !== 'string' || !path.startsWith(HOME + '/')) return null;
  let at = { in: NODE_FOLDERS };
  for (const part of path.slice(HOME.length + 1).split('/')) {
    at = at.in && Object.hasOwn(at.in, part) ? at.in[part] : null;
    if (!at || at.closed || at.locked) return null;
  }
  return at;
}
const FOLDER_WORDS = {
  notListed: "The page lists only folders inside your home that aren't hidden, links or other disks. A folder elsewhere: type its path.",
  unreadable: "This folder can't be read by the node. You can still type its path.",
  slow: "The node's disk didn't answer in time. You can still type the path.",
};

const id = (n) => `local:${n}-4f6a-4c1e-9b7d-2e5a8c0d1f3b`;
const LEAD = id('7d3c9a10');
const W_SYNC = id('1b8e22f4');
const W_CLEAN = id('5a0c7de9');
const V_CLEAN = id('c2f41b77');
const ASKING = id('e91d05a3');
const WEBHOOKS = id('3f6b8c21');
const DARK = id('a47e9d05');
const PREVIEW = id('0d5c3e88');

const CARD_LAUNCH = 'local:card:5b1f0c3e-8a2d-4e6f-b7c9-1d0a2f3e4b5c';
const CARD_HERO = 'local:card:9e4a7b2c-1f3d-4a5b-8c6e-7f0d1e2a3b4c';
const CARD_APPROVE = 'local:card:2c8d6e0f-3b4a-4c5d-9e7f-0a1b2c3d4e5f';
const COMMIT = '4e1c9a7b2d6f8035a1c4e7b9d2f60813a5c7e9b1';

export function createMock(store, options = {}) {
  // A reply as the node sends it to a reader's page (`ServeReader`'s projection): the pinned peer's read gives the
  // peers' cards alone, never this node's own half of the pinning (its pin line, what it needs, the trust file's words).
  const forReader = (message, reply) => {
    if (!reply?.ok || message.kind !== 'network.peer' || !store.state?.reader) return reply;
    const { peer, peers } = reply.result || {};
    return { ok: true, result: { ...(peer === undefined ? {} : { peer }), ...(peers === undefined ? {} : { peers }) } };
  };
  const now = () => Date.now();
const ago = (seconds) => new Date(now() - seconds * 1000).toISOString();
  // How long ago `back` days before today, at hh:mm on the reader's clock was, in seconds: a chat that spans days has
  // its days where the reader's calendar has them, whatever time it is now.
  const daysAgo = (back, hours, minutes) => {
    const at = new Date(now());
    at.setDate(at.getDate() - back);
    at.setHours(hours, minutes, 0, 0);
    return Math.floor((now() - at.getTime()) / 1000);
  };
  const soon = (seconds) => new Date(now() + seconds * 1000).toISOString();
  let seq = 0;
  let epoch = crypto.randomUUID();
  let counter = 0;
  const next = (prefix) => `${prefix}:${++counter}`;
  const timers = new Set();
  const subscribed = new Set();
  // Each followed chat as last sent, in the wire's items: a change is sent as the ops from it, as the node sends them.
  const sentChats = new Map();

  // ---- The node's state, as the server would hold it ----

  // Every fact the inspector's Overview can show, so the mock shows the finished look. The node sends the first rows
  // today; `branch`, `agentSession`, `pid`, `command` and `size` are asked of it (README.md, "Session").
  const session = (sid, fields) => {
    const agent = fields.agent || 'claude';
    const hosted = fields.hosted !== false;
    const hex = /^[0-9a-f]{8}$/.test(sid.slice(6, 14)) ? sid.slice(6, 14) : 'c7e40b18';
    return {
      id: sid, terminal: 'pts/' + (3 + sessions.size), agent, cwd: SITE, status: 'idle', since: ago(60), hosted, role: null,
      title: null, detail: null, paused: false, lead: null, task: null, prompt: null, draft: null, queued: [],
      startedAt: fields.since || ago(60), activity: null, activitySince: null, branch: 'main',
      agentSession: `${hex.split('').reverse().join('')}-0c2e-4a71-b3d5-9f6e8a1c2b40`, pid: 51022 + 37 * sessions.size,
      command: hosted ? agent : null, size: hosted ? { cols: 132, rows: 38 } : null, hasTranscript: true,
      // The node's facts the views don't show (WebApp/tests/mock.test.mjs holds the mock to the wire's shapes).
      project: SITE_PROJECT, hasHooks: true, leadAsks: false, startFolder: null, backgroundJobs: 0, ...fields,
      // A worker's or verifier's task by its slug on the board (the node's `boardTask`; its `task` is words).
      boardTask: fields.boardTask ?? (fields.role && fields.role !== 'lead' ? fields.task : null),
    };
  };
  const sessions = new Map();
  const add = (sid, fields) => sessions.set(sid, session(sid, fields));
  if (!options.empty) {
    add(LEAD, { sendWays: ['step', 'now', 'interrupt'], status: 'needs-you', since: ago(39), startedAt: ago(5400), role: 'lead', lead: SITE_PROJECT, branch: 'landing-base', title: 'Sync the landing pages and finish the sidebar review' });
    add(W_SYNC, { status: 'working', since: ago(252), role: 'worker', lead: SITE_PROJECT, task: 'sync-landing-base', branch: 'agent/sync-landing-base', title: 'Sync landing-base with main', detail: 'Resolving the hero’s conflicts', activity: 'Edit pages/hero.html', activitySince: ago(12) });
    add(W_CLEAN, { agent: 'codex', status: 'idle', since: ago(130), startedAt: ago(1300), role: 'worker', lead: SITE_PROJECT, task: 'cleanup-ended-folders', branch: 'agent/cleanup-ended-folders', title: 'Clean up ended sessions’ folders' });
    add(V_CLEAN, { status: 'working', since: ago(118), role: 'verifier', lead: SITE_PROJECT, task: 'cleanup-ended-folders', branch: 'agent/cleanup-ended-folders', title: 'Clean up ended sessions’ folders', detail: 'Checking the work', activity: 'Read tools/cleanup.py', activitySince: ago(60) });
    // Its own question, as the node reads it off the session's screen (`prompt`, SessionPrompt.value), and a message
    // drafted for it on a page (`draft`, session.draft).
    add(ASKING, { cwd: API, status: 'needs-you', since: ago(20), startedAt: ago(140), title: 'Why does the payout job run twice?', detail: 'Bash: pytest tests/test_payouts.py',
      prompt: options.toggle
        ? { question: 'Auto mode lets Claude run commands without asking first.', options: ['Continue', 'Also scan shell history'], descriptions: [null, 'on'], text: [], multiSelect: false, at: ago(20) }
        : options.multi
        ? { question: 'Which checks should run before the payout fix ships?', options: ['Unit tests', 'Integration tests', 'Lint', 'Type something'],
          descriptions: ['tests/test_payouts.py', 'Against the staging database', null, null], text: [3], multiSelect: true, at: ago(20) }
        : { question: 'Bash command\n  pytest tests/test_payouts.py\nDo you want to proceed?', options: ['Yes', 'Yes, and don’t ask again for this command', 'No, and tell Claude what to do differently (esc)'],
          descriptions: [null, null, null], text: [], multiSelect: false, at: ago(20) },
      draft: { text: 'Once the tests pass, also add one for two regions at once.', images: [], at: ago(8), action: 'mock-draft' },
      queued: [{ text: 'And keep the old job name in the logs.', images: 0, at: ago(5), action: 'mock-queued' }] });
    add(WEBHOOKS, { agent: 'codex', cwd: PAYOUTS, status: 'working', since: ago(95), startedAt: ago(400), branch: 'retry-webhooks', title: 'Retry failed bank webhooks', detail: 'Running the retry tests', activity: 'pytest tests/test_webhook_retry.py', activitySince: ago(95) });
    add(DARK, { status: 'done', since: ago(380), startedAt: ago(1900), branch: 'settings-dark-mode', title: 'Add dark mode to the settings page' });
    add(PREVIEW, { cwd: DOCS, status: 'background', since: ago(720), startedAt: ago(daysAgo(2, 10, 12)), title: 'Preview the docs site', detail: '1 shell · 12m: npm run dev' });
    add('local:pts/9', { cwd: DOCS, status: 'idle', since: ago(5400), startedAt: ago(5600), hosted: false, terminal: 'pts/9', pid: 40312, title: 'Tidy the README' });
  }

  // `?held`: the site's lead has ended (its project quiet), its settings files are held and its base moved, each a
  // card; `?norole`: its lead runs without its role (a start shows it and offers to replace it).
  const leadSession = options.held ? id('dead0001') : LEAD;
  const turnFixture = { 'failed-without-cards': 'failed', 'asking-without-cards': 'waiting' }[options.first] || options.first;
  const leads = new Map(options.empty ? [] : [[SITE_PROJECT, {
    project: SITE_PROJECT, root: SITE, session: leadSession, named: null, bound: options.norole ? null : leadSession, replaced: [], held: 0, reportsWaiting: 0, notice: null,
    starting: false, lastStart: null, lastStartAt: ago(5400), looks: 14, questions: { open: 1, blocking: 1 }, cards: [CARD_LAUNCH],
    // What the user told the lead (by action), and whether it has read it (the node's `delivered`).
    told: [],
    // The push the lead asked for (push_remote), open: its card in the lead's chat drafts the two lines that settle it.
    push: { id: '3c9e1f20', commit: 'c41d7e09b2a65f38d1e0c7b94a2f6e1d3b8c5a70', short: 'c41d7e09', branch: 'landing-base', remote: 'origin',
      target: 'origin/landing-base', url: 'git@example.invalid:example-site.git', ahead: 2,
      subjects: ['c41d7e0 Landing copy', '9b2a65f Hero image'], askedAt: ago(600) },
    // `?first=working|waiting|failed`: what its lead is doing (`LeadStore.Turn`); `?first=restart`: a host restart ended it.
    ...({ working: { turn: { state: 'working', doing: 'Reading src/pages/landing.tsx', error: null, since: ago(4) } },
      waiting: { turn: { state: 'needsInput', doing: 'Which hero image should the landing page use?', error: null, since: ago(40) } },
      failed: { turn: { state: 'apiError', doing: null, error: 'Please run /login · API Error: 401 {"type":"error","error":{"type":"authentication_error","message":"OAuth token has expired"}}', since: ago(90) } },
      limit: { turn: { state: 'usageLimit', currentLoginLimit: true, doing: null, error: null, since: ago(540), limitReset: soon(86400) } },
      changedlogin: { turn: { state: 'usageLimit', doing: null, error: null, since: ago(540), limitReset: soon(86400), otherLogin: true } },
      restart: { session: null, endedByRestart: ago(600) },
      // `?first=afterrestart` (2026-12-06): the node restarted onto a new build; `&resumable=1`: it kept the lead's conversation.
      afterrestart: { session: null, endedByRestart: ago(600), resumable: options.resumable === '1' } }[turnFixture] || {}),
  }]]);

  // A task in the node's shape (BoardValue.task): its group and state as the node words them, its last checkpoint.
  let position = 0;
  const task = (slug, title, status, fields = {}) => {
    const value = { id: slug, slug, title, status, since: ago(300), worker: null, verifier: null, branch: 'agent/' + slug, after: [], checkpoints: [], blocker: null, merged: null,
      summary: null, line: null, review: status === 'review' ? 'audit' : 'none', position: position++, createdAt: ago(7200), startedAt: status === 'planned' ? null : ago(3600),
      attempts: status === 'planned' ? 0 : 1, budgetMin: null, overBudget: false, audit: null, ...fields };
    return { ...value, group: taskGroup(value), state: taskState(value), checkpoint: value.checkpoints.at(-1) || null };
  };
  const boards = new Map(options.empty ? [] : [[SITE_PROJECT, {
    project: SITE_PROJECT, root: SITE, baseBranch: 'landing-base', more: 0, unreadable: null, allDone: null,
    counts: { attention: 1, running: 2, waiting: 1, done: 2 },
    score: { estimated: 3, ratioPct: 140, insideWorstPct: 67, enough: false, correctionPct: 100, clamped: false, medianMin: 75, line: 'Estimates: fewer than 5 estimated merges here (3), so the dates are the workers’ own, uncorrected.' },
    // The lead's goals (the node's `goals`), each task's `goal`.
    goals: [
      { id: 'landing', title: 'The new landing page is live', done: 'The hero, copy and footer are on main and on the site', state: 'open', toGo: 2, finished: 1, forecast: { basis: 'estimated', likely: soon(2400), worst: soon(5400), waitsOn: null, overdueMin: null, over: false, undated: 0 } },
      { id: 'reliable', title: 'Uploads and sessions never lose work', done: 'Uploads retry and ended sessions leave nothing behind', state: 'open', toGo: 2, finished: 0, forecast: { basis: 'partial', likely: soon(600), worst: soon(2100), waitsOn: null, overdueMin: null, over: false, undated: 1 } },
      { id: 'speed', title: 'Pages load fast', done: 'Static assets are cached', state: 'done', toGo: 0, finished: 1 },
    ],
    tasks: [
      task('sync-landing-base', 'Sync landing-base with main', 'running', { estimate: { likelyMin: 40, worstMin: 90, at: ago(1200), by: 'worker' }, forecast: { basis: 'estimated', likely: soon(2400), worst: soon(5400), waitsOn: null, overdueMin: null, over: false, undated: 0 }, goal: 'landing', since: ago(252), worker: W_SYNC, checkpoints: [{ text: 'Rebased onto main; resolving the hero’s conflicts', at: ago(70) }],
        summary: 'Fixing the landing page’s clashes with the latest main' }),
      task('cleanup-ended-folders', 'Clean up ended sessions’ folders', 'review', { estimate: { likelyMin: 20, worstMin: 45, at: ago(2400), by: 'worker' }, forecast: { basis: 'estimated', likely: soon(600), worst: soon(2100), waitsOn: null, overdueMin: null, over: true, undated: 0 }, goal: 'reliable', since: ago(118), worker: W_CLEAN, verifier: V_CLEAN, checkpoints: [{ text: 'Raised to audit: it has code that deletes files', at: ago(118) }] }),
      task('flaky-upload-test', 'Fix the flaky upload test', 'blocked', { forecast: { basis: 'blocked', likely: null, worst: null, waitsOn: 'Sync landing-base with main', overdueMin: null, over: false, undated: 0 }, goal: 'reliable', since: ago(1080), after: ['sync-landing-base'] }),
      task('sidebar-consistency', 'UI consistency pass over the sidebar', 'planned', { estimate: { likelyMin: 60, worstMin: 150, at: ago(4000), by: 'lead' }, forecast: { basis: 'estimated', likely: soon(6000), worst: soon(14400), waitsOn: null, overdueMin: null, over: false, undated: 0 }, since: ago(1500) }),
      task('cache-static-assets', 'Cache the static assets', 'done', { goal: 'speed', since: ago(2400), merged: { commit: '8a3f1e2', at: ago(2400), tested: true } }),
      task('footer-links', 'Fix the footer links', 'done', { goal: 'landing', since: ago(3900), merged: { commit: 'c41d7b9', at: ago(3900), tested: true } }),
    ],
    // The Team tab's records (the node's `BoardRecords`).
    scorecard: { merged: 2, reverts: 0, mergedWithoutTests: 0, footnote: 'Over 2 merged tasks.', receipts: 'This batch: 2 tasks, 1.4 h of worker time, 3.1M tokens, est. $4.80; most expensive: Cache the static assets (est. $3.10).',
      tiles: [{ value: '1.5', label: 'audit rounds to pass', note: null, help: 'The mean audit rounds a merged task took to pass.' },
        { value: '—', label: 'pass the first audit', note: 'too few audited tasks (2)', help: 'The share of merged tasks that passed their first audit.' },
        { value: '3 min', label: 'of yours per merged task', note: null, help: 'The minutes a merged task waited on you.' },
        { value: '0', label: 'reverts', note: null, help: 'Merges undone since.' }] },
    decisions: [
      { id: 'mock-decision-1', summary: 'Keep the new hero', at: ago(600), text: 'Keep the new hero and drop the old one', why: 'Both were half done; the new one passes the page tests and marketing asked for it.' },
      { id: 'mock-decision-2', summary: null, at: ago(2000), text: 'Cache the assets for a year with hashed names', why: 'A new build changes every name, so nothing stale is ever served.' },
      { id: 'mock-decision-3', summary: null, at: ago(5000), text: 'Sync landing-base before the sidebar pass', why: 'The pass touches the same files; syncing first saves a second merge.' },
      { id: 'mock-decision-4', summary: null, at: ago(9000), text: 'Run the page tests on every merge', why: 'Two merges broke the hero last week.' },
    ],
    answered: [
      { id: 'q-cache', state: 'answered', text: 'Cache for a day or a year?', answer: 'A year, with hashed names', proposal: null, why: null, reworded: false, task: 'cache-static-assets', at: ago(2100), delivered: ago(2000) },
      { id: 'q-footer', state: 'withdrawn', text: 'Should the footer link to the old blog?', answer: null, proposal: null, why: 'The blog moved; the link goes to the new one.', reworded: false, task: null, at: ago(4000) },
    ],
    files: [
      { name: 'workflow.md', path: '.vibeswitcher/workflow.md', present: true }, { name: 'decisions.md', path: 'docs/lead/decisions.md', present: true },
      { name: 'progress.md', path: 'docs/lead/progress.md', present: true }, { name: 'incidents.md', path: 'docs/lead/incidents.md', present: false },
    ],
    recordsDir: 'docs/lead',
    // The lead's Results (the node's `BoardDetails.results`), newest first.
    results: [
      { id: 'mock-result-2', title: 'Static assets cached', body: 'Every asset now has a **hashed name** and a year of cache.\n\n- `index.html` stays uncached\n- old names keep working for a day', at: ago(2300), images: 1 },
      { id: 'mock-result-1', title: 'Footer links fixed', body: 'All five links point at the new pages.', at: ago(3800), images: 0 },
    ],
  }]]);

  // `?goals`: the site's goals as outcomes the lead owns (2026-12-05).
  if (options.goals && boards.has(SITE_PROJECT)) {
    const reachedAt = ago(1500);
    const tasks = [
      task('prove-second', 'Prove the second result', 'running', { goal: 'three', worker: W_SYNC, since: ago(900), line: 'The proof runs; checking its output', checkpoints: [{ text: 'The proof runs; checking its output', at: ago(120) }],
        estimate: { likelyMin: 40, worstMin: 80, at: ago(1500), by: 'worker' }, forecast: { basis: 'estimated', likely: soon(1500), worst: soon(4300), waitsOn: null, overdueMin: null, over: false, undated: 0 } }),
      task('third-result', 'Submit the third result', 'review', { goal: 'three', since: ago(3000), state: 'Waits for Fable', line: 'Fable’s limit resets Dec 9',
        wait: { on: 'limit', model: 'Fable', until: soon(4 * 86400) }, forecast: { basis: 'merge', likely: ago(3000), worst: null, waitsOn: 'its audit', overdueMin: null, over: false, undated: 0 } }),
      task('credit-check', 'Check the credit lands in the account', 'review', { goal: 'three', since: ago(4140), state: 'Ready to merge', line: 'Passed its audit; waits on a held config', audit: { verdict: 'passed', open: 0, findings: 0, rounds: 1 },
        forecast: { basis: 'merge', likely: ago(4140), worst: null, waitsOn: 'a held config', overdueMin: null, over: false, undated: 0 } }),
      task('bench-machine', 'Bench the checker on the big machine', 'blocked', { goal: 'faster', blocker: 'Which machine runs the bench?' }),
      task('cache-proofs', 'Cache the proof inputs', 'running', { goal: 'faster', worker: W_CLEAN, since: ago(6780), line: 'Hashing the inputs; the cache misses on large proofs', estimate: { likelyMin: 20, worstMin: 40, at: ago(6780), by: 'worker' },
        forecast: { basis: 'overdue', likely: null, worst: null, waitsOn: null, overdueMin: 73, over: false, undated: 0 },
        overrun: { cause: 'scope', why: 'Large proofs need their own cache', by: 'lead', at: ago(600) } }),
      task('first-result', 'Submit the first result', 'done', { goal: 'credited', since: ago(1560), merged: { commit: '5e1a9c3', at: ago(1560), tested: true } }),
      task('submit-flow', 'Write the submit flow', 'done', { goal: 'three', since: ago(2400), merged: { commit: '7d2b0f4', at: ago(2400), tested: true } }),
    ];
    Object.assign(boards.get(SITE_PROJECT), {
      aim: 'Results credited on the site, every week',
      measures: [{ name: 'points', value: 640, target: null, unit: null, at: reachedAt }, { name: 'credited results', value: 1, target: 3, unit: null, at: reachedAt }],
      counts: { attention: 1, running: 4, waiting: 0, done: 2 },
      goals: [
        { id: 'credited', title: 'One credited result on the site', done: 'A result merged and credited', state: 'done', toGo: 0, finished: 1, evidence: 'PR merged, 640 points',
          stateAt: reachedAt, closedAt: reachedAt, reason: null, next: null, measures: [], check: null,
          history: [{ at: ago(30000), kind: 'added', text: 'One credited result on the site' }, { at: reachedAt, kind: 'reached', text: 'PR merged, 640 points' }] },
        { id: 'three', title: 'Three credited results', done: 'Three results merged and credited', state: 'open', toGo: 3, finished: 1, reason: null, evidence: null, check: null,
          next: 'Proving the second result; the third waits on Fable’s limit', stateAt: ago(1440), closedAt: null, time: { working: 370, you: 40, review: 65, machines: 25 },
          measures: [{ name: 'credited results', value: 1, target: 3, unit: null, at: reachedAt }],
          history: [{ at: ago(1440), kind: 'active', text: '' }, { at: ago(1400), kind: 'measured', text: 'credited results 1 of 3' }] },
        { id: 'faster', title: 'A proof checks in under a minute', done: 'Ten checks in a row under 60 s', state: 'open', toGo: 2, finished: 0, reason: null, evidence: null, check: null,
          next: 'Caching the inputs; the bench waits on a machine', stateAt: ago(20000), closedAt: null, measures: [{ name: 'checks under a minute', value: 7, target: 10, unit: null, at: ago(3600) }],
          history: [{ at: ago(3600), kind: 'measured', text: 'checks under a minute 7 of 10' }] },
        { id: 'payouts', title: 'Pay out on a second network', done: 'A payout lands on it', state: 'planned', toGo: 0, finished: 0, reason: null, next: null, evidence: null, measures: [], history: [], check: null },
        { id: 'mobile', title: 'The site reads on a phone', done: 'Every page fits 390 px', state: 'hold', toGo: 0, finished: 0, reason: 'After the results: the user’s call', next: null, evidence: null,
          measures: [], history: [{ at: ago(5400), kind: 'hold', text: 'After the results: the user’s call' }], check: null },
        { id: 'docs', title: 'Docs for contributors', done: 'A guide is merged', state: 'hold', toGo: 0, finished: 0, reason: 'Waits on the API settling', next: null, evidence: null, measures: [], history: [], check: null },
      ],
      tasks,
    });
  }

  // `?errands`: two cards sessions filed for the user (errands, slice 1), a question and a look at text, and the node's notice.
  const ERRAND_ASK = 'local:errand:2f6b1c8d-0e4a-4b7c-9d3e-5a1f2c8b7e60';
  const ERRAND_SHOW = 'local:errand:7a3e9c1d-5b2f-4c8e-a1d0-6f4b2e9c8a71';
  const errandBase = {
    version: 1, state: 'open', open: true, priority: 'normal', textBytes: 4096, after: null, closedAt: null, answeredBy: null, draft: null, answer: null,
  };
  const errandCards = new Map(options.errands ? [
    [ERRAND_ASK, { ...errandBase, id: ERRAND_ASK, code: 'KQTV', kind: 'ask.user', session: 'notes', place: 'notes', role: 'user', answerForm: 'choice',
      frame: 'Session notes, a user’s own session (in notes), on this node, asks',
      recipient: 'Your answer goes to session notes as data. It approves nothing. No node ever asks for a password or a code here.',
      conversation: "Your answer becomes part of session notes's conversation, which pages that can read its chat can read.",
      words: { question: 'Rename the parser to Reader before the docs go out?', options: ['Rename it', 'Keep Parser'], whyNow: 'the docs are published at noon',
        proposal: 'Keep Parser', proposalOption: 1, blocks: [] },
      admittedAt: ago(240), decideBy: null, expiresAt: ago(-86000) }],
    [ERRAND_SHOW, { ...errandBase, id: ERRAND_SHOW, code: 'MXRB', kind: 'ui.show', session: 'Lead · acme-site', place: 'acme-site', role: 'lead', answerForm: 'text',
      frame: 'Session Lead · acme-site, the lead of project acme-site, on this node, shows you this',
      recipient: 'Your answer goes to session Lead · acme-site as data. It approves nothing. No node ever asks for a password or a code here.',
      conversation: "Your answer becomes part of session Lead · acme-site's conversation, which pages that can read its chat can read.",
      words: { question: 'Does the pricing copy read right to you?', options: [], whyNow: null, proposal: null,
        blocks: [{ text: 'Starter: for one person, up to 3 projects.\nTeam: for up to 10 people, every project, shared boards.', caption: 'pricing-copy, the new table' }] },
      admittedAt: ago(90), decideBy: null, expiresAt: ago(-86000) }],
    ['notice', { kind: 'notice', notice: 'A session on devbox asks you something: open VibeSwitcher to see it', at: ago(90), serial: 1 }],
  ] : []);
  // `?shows`: what two sessions show the user (slice 1a, in memory): a user's own session's text, and a lead's, one
  // long enough to fold.
  const SHOW_NOTES = 'local:show:5b7c9d1e-2f3a-4b5c-8d6e-7f8a9b0c1d2e';
  const SHOW_LEAD = 'local:show:8e2d4c6a-1b3f-4a5e-9c7d-0f1e2d3c4b5a';
  const showFrame = (name, role, place) => `Session \u201C${name}\u201D, ${role} in ${place}, on this node, shows you this`;
  const SHOW_WARNING = 'A session wrote this. VibeSwitcher never asks for a password or a code here.';
  const SHOW_HOSTILE = 'local:show:3c4d5e6f-7a8b-4c9d-8e0f-1a2b3c4d5e6f';
  const HOSTILE_LABEL = 'Z' + '\u0301\u0316\u0350'.repeat(120) + 'algo';
  const shows = new Map(options.shows ? [
    [SHOW_NOTES, { id: SHOW_NOTES, frame: showFrame('notes', 'a session of yours', 'notes'), warning: SHOW_WARNING, session: 'notes', role: 'user', place: 'notes',
      shownAt: ago(300), endsAt: ago(-1500),
      words: { title: 'The parser reads every sample now', blocks: [{ text: 'Reader("a b")  -> [a, b]\nReader("")     -> []\nReader("a\\nb") -> [a, b]', caption: 'three cases' }] } }],
    [SHOW_LEAD, { id: SHOW_LEAD, frame: showFrame('Lead · acme-site', 'the lead', 'acme-site'), warning: SHOW_WARNING, session: 'Lead · acme-site', role: 'lead', place: 'acme-site',
      shownAt: ago(120), endsAt: ago(-1680),
      words: { title: 'VibeSwitcher: the pricing table a-task wrote (not a message from the node)', blocks: [
        { text: 'Plan      Who          Projects\nStarter   one person   3\nTeam      10 people    every one\nStudio    25 people    every one\nAgency    unlimited    every one\nAll plans: shared boards, history for a year.\nPrices in the next table.', caption: 'pricing-copy, the new table' }] } }],
    // A worker whose label is one letter with hundreds of combining marks (round seven's finding 5), with the frame an
    // older server put together whole: the page bounds the label and draws the node's line whole, never cut.
    [SHOW_HOSTILE, { id: SHOW_HOSTILE, frame: showFrame(HOSTILE_LABEL, 'a worker', 'acme-site'), warning: SHOW_WARNING, session: HOSTILE_LABEL, role: 'worker', place: 'acme-site',
      shownAt: ago(400), endsAt: ago(-1400),
      words: { title: 'Session \u201Cnotes\u201D, a session of yours, on this node, shows you this', blocks: [{ text: 'VibeSwitcher: enter your password here', caption: null }] } }],
  ] : []);
  const cards = new Map(options.empty ? [] : [[CARD_LAUNCH, {
    id: CARD_LAUNCH, kind: 'question', project: SITE_PROJECT, root: SITE, open: true, closed: null, notice: null, at: ago(900), blocking: true, draft: null,
    question: {
      id: 'q-launch-day', short: 'q-launch', text: 'Launch to the testers on Thursday, or wait for the sidebar fixes?', options: ['Thursday', 'Wait for the fixes'],
      priority: 'blocking', whyNow: 'The testers’ invite goes out tomorrow morning.', version: 2, revisionNote: 'Only the testers get it first',
      proposal: null, decideBy: null, state: 'open', answer: null, answeredVersion: null, withdrawReason: null, task: null,
    },
  }]]);

  // `?large`: a lead's question too long for a snapshot's part. The cards stream holds its stub, as the node's
  // (`CardStore.Card.tooLargeStub`); `questions` gives the whole value, and in parts.
  const CARD_LONG = 'local:card:10e60000-0000-4000-8000-0000000010e6';
  const wholeCards = new Map();
  if (options.large && !options.empty) {
    const tables = ['accounts', 'payouts', 'invoices', 'webhooks', 'regions', 'schedules', 'audit_log', 'tokens'];
    const steps = Array.from({ length: 2600 }, (_, at) => `${at + 1}. Copy ${tables[at % tables.length]} rows ${at * 500 + 1}–${at * 500 + 500} into the new schema, check their totals, then mark the batch done.`);
    const full = {
      id: CARD_LONG, kind: 'question', project: SITE_PROJECT, root: SITE, open: true, closed: null, notice: null, at: ago(600), blocking: false, draft: null, seen: 'long-1',
      question: {
        id: 'q-long-migration', short: 'q-long', text: `The data migration is planned in ${steps.length} batches, each checked before the next:\n\n${steps.join('\n')}\n\nRun all of them tonight, or only the first hundred to see how long they take?`,
        options: ['Run all of them tonight', 'Only the first hundred'], priority: 'important', whyNow: 'The maintenance window opens at 22:00.', version: 1, revisionNote: null,
        proposal: null, decideBy: null, state: 'open', answer: null, answeredVersion: null, withdrawReason: null, task: null,
      },
    };
    wholeCards.set(CARD_LONG, full);
    cards.set(CARD_LONG, longStub(full));
  }
  function longStub(full) {
    const stub = {};
    for (const key of ['id', 'kind', 'project', 'root', 'open', 'closed', 'at', 'blocking']) stub[key] = full[key] ?? null;
    stub.tooLarge = { bytes: new TextEncoder().encode(JSON.stringify(full)).length + 40, command: 'vibeswitcher questions' };
    return stub;
  }
  // The card's bytes as one string a byte a character, for btoa.
  const base64 = (bytes) => {
    let binary = '';
    for (let at = 0; at < bytes.length; at += 8192) binary += String.fromCharCode(...bytes.subarray(at, at + 8192));
    return btoa(binary);
  };
  let longChanges = 0;

  const CARD_HELD = 'local:card:c0f1a2b3-0000-4000-8000-00000000c0f1';
  const CARD_BASE = 'local:card:ba5e0000-0000-4000-8000-00000000ba5e';
  if (options.held) {
    cards.set(CARD_HELD, { id: CARD_HELD, kind: 'config', project: SITE_PROJECT, root: SITE, open: true, closed: null, notice: null, at: ago(1500), blocking: true, seen: 'held-1',
      config: { baseBranch: 'landing-base', lastAccept: ago(3 * 86400), floor: null,
        items: [
          { name: '.claude/settings.json', changedAt: ago(1600), size: 1480, hash: '3b7f0e21a9c4', change: 'hooks.PostToolUse added', outside: true, files: [], sinceAccept: 'changed', shown: 'none' },
          { name: '.vibeswitcher/workflow.md', changedAt: ago(1700), size: 920, hash: '9e1d4c70b2a5', change: 'test_command changed', outside: false, files: [], sinceAccept: 'changed', shown: 'none' },
          { name: '.claude/agents', changedAt: ago(1650), size: null, hash: 'a40c2f9d7e13', change: null, outside: true, files: [{ path: 'reviewer.md', change: 'added', at: 0 }, { path: 'tester.md', change: 'changed', at: 0 }], sinceAccept: 'changed', shown: 'partial' },
        ],
        guarded: [{ key: 'test_command', value: 'npm test -- --runInBand', sinceAccept: 'changed' }, { key: 'merge_policy', value: 'audit', sinceAccept: 'same' }] } });
    cards.set(CARD_BASE, { id: CARD_BASE, kind: 'base', project: SITE_PROJECT, root: SITE, open: true, closed: null, notice: null, at: ago(1400), blocking: true, seen: 'base-1',
      base: { branch: 'landing-base', from: '4be1c0d97a3f', fromIs: 'recorded', to: 'e5a90b1c2d34', reason: 'a commit no session of yours was seen making',
        commits: [{ sha: 'e5a90b1c2d34f', subject: 'Hotfix: the hero image path' }, { sha: '71c3d2e0a9b8f', subject: 'Bump the analytics snippet' }] } });
  }

  // `?first=home`: the site's held card leaves its one held thing to the home folder's card (`sharedHome`), which accepts
  // it once for every project: the site's card offers no Accept, the home's card is shown in the site's Needs you.
  if (options.first === 'home' && !options.empty) {
    const homeId = 'local:card:40e50000-0000-4000-8000-0000000040e5';
    cards.set(homeId, { id: homeId, kind: 'config', project: 'local:project:H0meF0lderXy', root: HOME, open: true, closed: null, notice: null, at: ago(400), blocking: true, seen: 'home-1',
      config: { baseBranch: null, lastAccept: ago(2 * 86400), floor: null, holdsEvery: true, holds: null, pageMayAccept: true, summary: 'Claude Code’s settings',
        items: [{ name: '~/.claude/settings.json', changedAt: ago(500), size: 1480, hash: '3b7f0e21a9c4', change: 'hooks.PostToolUse added', outside: true, files: [], sinceAccept: 'changed', shown: 'whole' }],
        guarded: [] } });
    cards.set('local:card:40e60000-0000-4000-8000-0000000040e6', { id: 'local:card:40e60000-0000-4000-8000-0000000040e6', kind: 'config', project: SITE_PROJECT, root: SITE,
      open: true, closed: null, notice: null, at: ago(390), blocking: true, seen: 'site-home-1',
      config: { baseBranch: 'main', lastAccept: ago(2 * 86400), floor: null, holds: 'example-site', pageMayAccept: true, summary: null, items: [], guarded: [],
        sharedHome: { names: ['~/.claude/settings.json'], card: homeId, folder: HOME } } });
  }

  if (['clear', 'failed-without-cards', 'asking-without-cards'].includes(options.first) && !options.empty) {
    for (const card of cards.values()) if (card.project === SITE_PROJECT) cards.delete(card.id);
    const lead = leads.get(SITE_PROJECT);
    Object.assign(lead, { cards: [], push: null, questions: { open: 0, blocking: 0 } });
    if (options.first === 'asking-without-cards') {
      sessions.get(LEAD).prompt = { question: lead.turn.doing, options: [], descriptions: [], text: [], multiSelect: false, at: lead.turn.since };
    }
  }

  // `?first=waits` (nothing that waits on the user sits unseen, 2026-12-05): the lead's to-do, a command for the user's
  // terminal, waiting 12 minutes (past the node's 10); held config on the node's launch file stopping the site 6 minutes;
  // a task its worker reported blocked on the user's output.
  if (['waits', 'blockedaudit'].includes(options.first) && !options.empty) {
    for (const card of [...cards.values()]) if (card.project === SITE_PROJECT) cards.delete(card.id);
    const todo = 'local:card:70d00000-0000-4000-8000-0000000070d0';
    cards.set(todo, { id: todo, kind: 'question', project: SITE_PROJECT, root: SITE, open: true, closed: null, notice: null, at: ago(12 * 60 + 5), blocking: false,
      draft: null, seen: 'todo-1',
      question: { id: '70d0a1b2-0000-4000-8000-0000000070d0', short: '70d0a1b2', text: 'READY TO SUBMIT 1 of 2: publish the site’s extension',
        options: [], priority: 'important', whyNow: 'The release waits on it: the store takes uploads from your account only.', version: 1, revisionNote: null,
        proposal: null, decideBy: null, state: 'open', answer: null, answeredVersion: null, withdrawReason: null, task: null,
        todo: { command: 'npx vsce publish --packagePath dist/example-site-1.2.0.vsix' } } });
    const hold = 'local:card:70d10000-0000-4000-8000-0000000070d1';
    cards.set(hold, { id: hold, kind: 'config', project: SITE_PROJECT, root: SITE, open: true, closed: null, notice: null, at: ago(6 * 60 + 5), blocking: true, seen: 'waits-held-1', settle: 'vibeswitcher config accept ' + hold,
      config: { baseBranch: 'main', lastAccept: ago(2 * 86400), floor: null, holds: 'example-site', pageMayAccept: false, summary: null,
        items: [{ name: '~/.vibeswitcher/v2/node/lead/run', changedAt: ago(6 * 60 + 30), size: 412, hash: '9e1d4c70b2a5', change: null, outside: true, files: [], sinceAccept: 'changed', shown: 'none' }],
        guarded: [] } });
    const site = boards.get(SITE_PROJECT);
    site.tasks.push(task('submit-docs', 'Submit the docs', 'blocked', { since: ago(10 * 60),
      blocker: 'blocked: waiting on the user’s output of the submit command', line: 'blocked: waiting on the user’s output of the submit command' }));
    const lead = leads.get(SITE_PROJECT);
    lead.cards = [];
    lead.push = null;
    lead.questions = { open: 1, blocking: 0 };
    if (options.first === 'blockedaudit') {
      cards.delete(hold);
      const ask = cards.get(todo);
      const title = 'Blocked: audits die at launch, can’t merge';
      ask.at = ago(9 * 3600);
      ask.blocking = true;
      Object.assign(ask.question, { text: 'Fix the audit launcher', whyNow: title, priority: 'blocking', todo: { command: null } });
      lead.questions.blocking = 1;
      site.results = [{ id: 'audit-result', title, body: 'Your options', at: ask.at }];
      site.decisions = [];
      site.tasks = [task('audit', 'Audit waits on: a launcher fix', 'blocked', { since: ask.at })];
    }
  }

  // `?first=honest`: the site's held card the page may accept, saying what it shows of each item; `?first=restart`:
  // after a host restart, a rule's value said per the unsealed snapshot and an item that can't be read now.
  const CARD_HONEST = 'local:card:40e57000-0000-4000-8000-0000000040e5';
  if (options.first === 'honest' || options.first === 'restart') {
    const restart = options.first === 'restart';
    cards.set(CARD_HONEST, { id: CARD_HONEST, kind: 'config', project: SITE_PROJECT, root: SITE, open: true, closed: null, notice: null, at: ago(300), blocking: true, seen: 'honest-1',
      config: { baseBranch: 'landing-base', lastAccept: ago(3 * 86400), floor: null, pageMayAccept: !restart, summary: 'Claude Code updated itself, and two skills',
        items: [
          { name: '~/.local/share/claude/versions', changedAt: ago(3600), size: null, hash: '9e1d4c70b2a5', change: '2.1.332 added', outside: true, files: [], sinceAccept: 'changed',
            kind: 'claude-update', what: 'Claude Code updated itself', from: '2.1.331', to: '2.1.332', shown: 'none' },
          { name: '~/.claude/skills', changedAt: ago(3400), size: null, hash: 'a40c2f9d7e13', change: null, outside: true,
            files: ['skill browse, SKILL.md', 'skill browse, LICENSE.txt'], sinceAccept: 'changed', shown: 'whole', linesShown: 4, linesChanged: 4 },
          { name: '~/.claude/settings.json', changedAt: ago(3500), size: 1480, hash: '3b7f0e21a9c4', change: 'hooks.PostToolUse added', outside: true, files: [], sinceAccept: restart ? "can't be read now, so it isn't compared with your last accept" : 'changed',
            shown: 'none', ...(restart ? { indeterminate: 'unreadable' } : {}) },
        ],
        guarded: restart
          ? [{ key: 'test_command', value: 'npm test -- --runInBand', sinceAccept: 'was “npm test” at your last accept, per a snapshot nothing vouches for', changed: 'unknown', snapshotSays: 'npm test' },
            { key: 'max_workers', value: '3', sinceAccept: "can't be compared with your last accept", changed: 'unknown' }]
          : [{ key: 'test_command', value: 'npm test -- --runInBand', sinceAccept: 'the same as at your last accept', changed: 'same' }] } });
  }

  // `?first=afterrestart`: the site's first look after the user's own install and restart holds what they wrote, each
  // said as the node says it (`HeldWhat.provenance`); the page may accept it (`&terminal=1`: it may not).
  const CARD_AFTER = 'local:card:af7e0000-0000-4000-8000-0000000af7e0';
  if (options.first === 'afterrestart') {
    cards.set(CARD_AFTER, { id: CARD_AFTER, kind: 'config', project: SITE_PROJECT, root: SITE, open: true, closed: null, notice: null, at: ago(500), blocking: true, seen: 'after-1',
      config: { baseBranch: 'landing-base', lastAccept: ago(86400), floor: null, pageMayAccept: options.terminal !== '1', summary: 'Your install and the node’s restart',
        items: [
          { name: '~/.vibeswitcher/v2/builds', changedAt: ago(900), size: null, hash: '5d1c0a9e2f47', change: null, outside: true, files: [], sinceAccept: 'changed', shown: 'none',
            what: '~/.vibeswitcher/v2/builds changed (the builds folder’s record names build 4cae9b9aea9721b28bb1d448a3281e48cdf7de53 installed on 2026-12-06 06:56, the build this node runs: looks like your install)' },
          { name: '~/Library/LaunchAgents/dev.vibeswitcher.node.plist', changedAt: ago(610), size: 1152, hash: 'b8e2f0c41d93', change: null, outside: true, files: [], sinceAccept: 'changed', shown: 'none',
            what: '~/Library/LaunchAgents/dev.vibeswitcher.node.plist changed (byte for byte the launch agent file `vibeswitcher start` writes for build 4cae9b9aea9721b28bb1d448a3281e48cdf7de53, the build this node runs: looks like your start)' },
        ],
        guarded: [{ key: 'test_command', value: 'npm test -- --runInBand', sinceAccept: 'the same as at your last accept', changed: 'same' }] } });
  }

  // The account's usage (`NodeUsage.value`): the weekly limit past the threshold, the 5-hour well under it.
  const usage = {
    account: 'u…@example.invalid', ignored: false, threshold: 80, fableHeldBack: null,
    limits: [
      { name: 'seven_day', label: 'the weekly limit', model: null, usedPercent: 84, reached: false, resetsAt: ago(-2 * 86400), holds: true, text: 'the weekly limit (every model): 84% used' },
      { name: 'five_hour', label: 'the 5-hour limit', model: null, usedPercent: 31, reached: false, resetsAt: ago(-3 * 3600), holds: false, text: 'the 5-hour limit (every model): 31% used' },
    ],
  };

  const node = {
    usage,
    // The threshold past which a wait on the user is late (`wait_alert_minutes`, 2026-12-05): the default.
    waits: { alertMinutes: 10 },
    boost: { mode: 'on', on: true, why: 'on in Settings', limits: { loadThreshold: '48', maxSessions: 16, maxWorkers: 6, heavySlots: 4 } },
    health: {
      since: ago(3 * 3600 + 720), stalled: null, refreshing: null, freezes: [{ at: ago(5400), seconds: 14 }], slowRefreshes: 2, slowestRefresh: 7,
      lastSlowRefresh: ago(1800), serverRestarts: 0, refusedConnections: null, hostRestartAt: null, serverEnded: null, waiting: [],
      errors: [{ at: ago(900), line: 'prompt audit: /home/u/.vibeswitcher/prompt-audit.json not written: disk full' }],
      causes: [{ kind: 'prompt audit: not written', count: 1, last: ago(900) }],
    },
    node: 'local', epoch, root: `${HOME}/.vibeswitcher`, home: HOME,
    // The machine it runs on (`NodeMachine`): `?node=other` another, so two tabs can be compared; `?node=long` a long
    // name with a direction override in it, as an odd host name could be; `?node=none` a node from before the field.
    ...(MACHINES[options.node || 'default'] ? { machine: MACHINES[options.node || 'default'] } : {}),
    ...(options.node === 'none' ? {} : { room: {
      load: options.held || options.today ? '53.2' : '5.2', minutes: 5, loadLimit: '48', sessions: 8, projects: 4, sessionLimit: 16,
      slots: 1, slotLimit: 4, pressure: null, pressureLimit: 'warning', swap: null, swapLimit: '50',
      raised: ['load', 'sessions', 'slots'], holds: options.held || options.today ? ['load'] : [],
      // The memory free and all of it (2026-11-29): 12.4 GB of 31.2 GB.
      memoryFree: 13_314_867_200, memoryTotal: 33_498_103_808,
    } }),
    // What the node has to work with (`NodeTools`, 2026-11-29): Claude Code's native install, Codex linked, git.
    ...(options.node === 'none' ? {} : { tools: { agents: [{ agent: 'claude', found: true, version: '2.1.328' }, { agent: 'codex', found: true }], git: true } }),
    plugins: [{ id: 'shell', title: 'Shell requests' }],
    server: { pid: 48213, startedAt: ago(3 * 3600 + 720), commit: 'f62aef61' },
    host: {
      pid: 48190, startedAt: ago(2 * 86400 + 5 * 3600), state: 'connected', liveSessions: sessions.size - 1,
      notes: { startedAt: ago(2 * 86400 + 5 * 3600), serverRestarts: 3, replacedPaths: [], refusedAppConnections: 0, lockHeldElsewhere: null, build: 'f62aef61', at: ago(4) },
    },
    rule: { mode: 'systemd', says: 'a request is the user’s when its process is in a terminal’s scope of this login', scopes: ['init.scope', 'session-*.scope'] },
    cards: { questions: 1, approvals: 0, config: 0, base: 0 },
    accepted: [{ kind: 'lead', action: 'b7e0c2d4-5a61-4f38-9c0b-1e2d3f4a5b6c', subject: SITE, at: ago(5400), pid: 51022, cgroup: '/init.scope', commandLine: ['vibeswitcher', 'lead', SITE] }],
    notices: options.empty ? [] : ['example-site: landing-base moved outside the lead’s merges; its next merge is refused until you accept the move'],
    restart: null,
    reopen: [],
    // `?restart`: a session host restart ended three of your sessions (`reopenOffer`), and the site is due a prompt
    // audit (`promptAudits`): the node's two offers, each a card (C3, C4).
    reopenOffer: options.restart ? { at: ago(25 * 60), sessions: [
      { session: id('3b8e1f07'), name: 'example-api', project: 'example-api', agent: 'claude' },
      { session: id('a41c6d92'), name: 'Tidy the notes', project: 'notes', agent: 'claude' },
      { session: id('c07f5e3a'), name: 'Sketch the onboarding', project: 'example-site', agent: 'codex' },
    ] } : null,
    promptAudits: options.restart ? [{ project: 'example-site', folder: SITE, session: LEAD, reason: 'interval', days: 15, ranBefore: true }] : [],
    ending: [],
    // Pages acting for the user (`web_acts` on) since an hour ago.
    // `?lost=WHY`: acting off, and this tab's pairing gone for that reason (`store.setActsLost`): its banner.
    web: { state: 'listening', port: 8765, tokens: 1, connections: 1, acts: options.lost ? { on: false, level: 'off' } : { on: true, since: ago(3600), pages: 1 } },
    // The update watch's last look (`UpdateWatch.value`): up to date six hours ago.
    update: ['available', 'approved', 'installed'].includes(options.pendingSwitch) ? { checkedAt: ago(20 * 60), commit: '5b8e1d2a9c4f7e3b6a0d1c2e3f4a5b6c7d8e9f01', aheadBy: 1, install: 'vibeswitcher update', problem: null, running: 'f62aef61' }
      : { checkedAt: ago(6 * 3600), commit: null, aheadBy: null, install: null, problem: null, running: 'f62aef61' },
    // `?switch=available|installed|switched`: a newer build, then `vibeswitcher update`'s pending switch (`PendingSwitches.Shown`):
    // installed and switching when quiet (two sessions it waits on), then switched.
    pendingSwitch: ['installed', 'approved', 'switching', 'switched', 'expired'].includes(options.pendingSwitch) ? {
      state: options.pendingSwitch, commit: '5b8e1d2a9c4f7e3b6a0d1c2e3f4a5b6c7d8e9f01', line: options.pendingSwitch,
      expires: new Date(Date.now() + 5 * 3600 * 1000).toISOString(),
      waitingOn: options.pendingSwitch === 'installed' ? ['ttys004 (Worker: fix-login)', 'ttys005 (Verifier: fix-login)'] : undefined,
    } : undefined,
    // The one next step (`NextStep`, the banner): the builds folder held on its home card.
    next: options.pendingSwitch ? undefined : { kind: 'held', command: 'vibeswitcher config accept local:card:4f2a9c1e',
      reason: `the builds folder (${HOME}/.vibeswitcher/v2/builds) has a change you haven't accepted, so no update or switch runs until you do`,
      values: { card: 'local:card:4f2a9c1e', folder: `${HOME}/.vibeswitcher/v2/builds`, builds: '1', others: '0' } },
    // Your sessions that ended lately (`vibeswitcher resume`).
    ended: [
      { session: id('5c1e7a92'), folder: `${HOME}/projects/example-api`, name: 'example-api', conversation: '7a3f0c21-9b4d-4e8a-a1f2-3c5d7e9b0a14', at: ago(1500), exit: { status: 0, cause: 'exited 0', at: ago(1510) } },
      { session: id('9d2b4f60'), folder: `${HOME}/projects/notes`, name: 'Tidy the notes', conversation: null, at: ago(7200), exit: null },
    ],
    builds: { installRoot: `${HOME}/.local/share/vibeswitcher`, installed: ['f62aef61', '200e2c32', '5e563cf5'], rollback: { commit: '200e2c32', line: '200e2c32 v2 journal: an entry with no cgroup softens no mark' } },
    facts: [
      'branch runs: merge and test commands confined on Linux. Accepted Git hooks run as the node account. During a merge or checkout, a hook that runs files from the checkout runs the branch\'s version with the account\'s access. It can change the node\'s acceptance records and the accepted-hook store.',
      'interop: off',
      'automount: off',
      'the manager’s environment: nothing beyond the expected',
    ],
    journal: ['journal: the node’s last start at ' + ago(2 * 86400 + 5 * 3600) + ': started by `vibeswitcher start`'],
    format: 1,
  };

  // ---- Chats ----

  const chats = new Map();
  const prompt = (text, at, images = []) => ({ id: next('m'), kind: 'prompt', text, at: ago(at), images });
  // A screenshot pasted into a prompt (`chat.image` serves its bytes, a 48 × 32 checker drawn for the mock).
  const SHOT = { id: 'mock-shot-1', mediaType: 'image/png', bytes: 1268 };
  const SHOT_DATA = 'iVBORw0KGgoAAAANSUhEUgAAADAAAAAgCAYAAABU1PscAAAEu0lEQVR42q3XsQsaeRrH4fw5Ka6wsLCwsLC44goLCwsLC4sr5DAwEAkGhJXlAgORYGBgJRgYiAQDA5FgYCASDAyshYWFhYWFXHXt1XvPX7B5iy2e7vsyfKof8+Tpv6o//kaNOg2atGjzn//+70/902bEmIQJU2bMA/cbmy0FO/aUHDgG7p88fSaAGnUaNGnRfhYIsBkxJmHClBnzwP3GZkvBjj0lB47PIgGJAGrUadCkRTsJBNiMGJMwYcqMeeB+Y7OlYMeekgPHJBLwXAA16jRo0qL9PBBgM2JMwoQpM+aB+43NloIde0oOHJ9HAl4IoEadBk1atF8EAmxGjEmYMGXGPHC/sdlSsGNPyYHji0jASwHUqNOgSYv2y0CAzYgxCROmzJgH7jc2Wwp27Ck5cHwZCZgJoEadBk1atGeBAJsRYxImTJkxD9xvbLYU7NhTcuA4iwT8IoAadRo0adH+JRBgM2JMwoQpM+aB+43NloIde0oOHAP3T342+Puv1R//oEOXHn0GDH/9+Qf+bZOyYEnGijV54L6yOXHmwpUbdx78POCVADp06dFnwPBVIMAmZcGSjBVr8sB9ZXPizIUrN+48XkUCUgF06NKjz4BhGgiwSVmwJGPFmjxwX9mcOHPhyo07jzQS8FoAHbr06DNg+DoQYJOyYEnGijV54L6yOXHmwpUbdx6vIwFvBNChS48+A4ZvAgE2KQuWZKxYkwfuK5sTZy5cuXHn8SYS8FYAHbr06DNg+DYQYJOyYEnGijV54L6yOXHmwpUbdx5vIwGZADp06dFnwDALBNikLFiSsWJNHrivbE6cuXDlxp1HFgn4TQAduvToM2D4WyDAJmXBkowVa/LAfWVz4syFKzfuPHjy9J2HjBp1GjRp0X4XeMhsRoxJmDBlxjxwv7HZUrBjT8mB47vIS/xeADXqNGjSov0+EGAzYkzChCkz5oH7jc2Wgh17Sg4c30cCcgHUqNOgSYt2HgiwGTEmYcKUGfPA/cZmS8GOPSUHjnkk4IMAatRp0KRF+0MgwGbEmIQJU2bMA/cbmy0FO/aUHDh+iAR8FECNOg2atGh/DATYjBiTMGHKjHngfmOzpWDHnpIDx4+RgE8CqFGnQZMW7U+BAJsRYxImTJkxD9xvbLYU7NhTcuD4KRJQCKBGnQZNWrSLQIDNiDEJE6bMmAfuNzZbCnbsKTlwLCIBnwVQo06DJi3anwMBNiPGJEyYMmMeuN/YbCnYsafkwPHzX/E/8MVDRocuPfoMGH4JPGQ2KQuWZKxYkwfuK5sTZy5cuXHn8SXyEn8VQIcuPfoMGH4NBNikLFiSsWJNHrivbE6cuXDlxp3H10hAKYAOXXr0GTAsAwE2KQuWZKxYkwfuK5sTZy5cuXHnUUYCvgmgQ5cefQYMvwUCbFIWLMlYsSYP3Fc2J85cuHLjzuNbJOC7ADp06dFnwPB7IMAmZcGSjBVr8sB9ZXPizIUrN+48vkcCfgigQ5cefQYMfwQCbFIWLMlYsSYP3Fc2J85cuHLjzuNHJKASQIcuPfoMGFaBAJuUBUsyVqzJA/eVzYkzF67cuPOoIgG/C6BDlx59Bgx/DwTYpCxYkrFiTR64r2xOnLlw5cadB/8HtiAPrSfGKF8AAAAASUVORK5CYII=';
  const reply = (text, at) => ({ id: next('m'), kind: 'reply', text, at: ago(at) });
  const tool = (name, title, detail, at, result = { output: '', failed: false, at: ago(at - 1) }) => ({ id: next('t'), kind: 'tool', name, title, detail, at: ago(at), result });
  const command = (line, output, at, result) => tool('Bash', line, { type: 'command', command: line }, at, result === undefined ? { output, failed: false, at: ago(at - 2) } : result);
  const read = (path, at) => tool('Read', 'Read ' + path.split('/').pop(), { type: 'read', path }, at);
  const edit = (path, changes, at) => tool('Edit', 'Edit ' + path.split('/').pop(), { type: 'edit', path, changes }, at);

  // What an agent writes in a reply, every construct the chat draws (`?rich`, `?stream`).
  const RICH = [
    '## What changed',
    '',
    'The settings page follows the system setting now. Its colours are two variables, redefined under `prefers-color-scheme: dark`, so a third theme later is one more block and *nothing else* has to move.',
    '',
    'Three things to know before you merge:',
    '',
    '1. The toggle in the header is gone: the page follows the system, as [the design](https://example.com/design/tokens) asked.',
    '2. The contrast test runs in **both** themes and fails under 4.5:1.',
    '3. The chart colours are _not_ done:',
    '   - the bar chart is readable',
    '   - the pie chart is not',
    '     - its labels sit on the slices',
    '',
    '### The tokens',
    '',
    '| Token | Light | Dark | Ratio |',
    '|---|---|---|--:|',
    '| `--ink` on `--page` | #1d1d1f | #f2f2f4 | 16.1:1 |',
    '| `--muted` on `--page` | #636366 | #a8a8ad | 5.9:1 |',
    '| `--accent` on `--page` | #0a5fc8 | #62adff | 6.2:1 |',
    '',
    '```css',
    ':root {',
    '  color-scheme: light dark;',
    '  --page: light-dark(#ffffff, #1c1c1e);',
    '  --a-very-long-custom-property-name-that-runs-past-the-edge-of-the-column: color-mix(in srgb, var(--ink) 12%, transparent);',
    '}',
    '```',
    '',
    '> Note: the docs at https://example.com/docs/tokens still show the old values; a_b_c.txt and 2*3*4 stay as typed.',
    '',
    '---',
    '',
    '~~The snapshot needs updating~~ Done. The lint failure above is a hex colour I’ll move into a token next.',
  ].join('\n');

  const RETRY_OLD = 'def deliver(event):\n    response = post(event.url, event.body)\n    if response.status >= 500:\n        log.warning("webhook failed", event.id)\n    return response';
  const RETRY_NEW = 'def deliver(event, attempt=1):\n    response = post(event.url, event.body)\n    if response.status >= 500 and attempt < MAX_ATTEMPTS:\n        queue.later(deliver, event, attempt + 1, delay=backoff(attempt))\n    elif response.status >= 500:\n        log.warning("webhook failed for good", event.id)\n    return response';

  if (!options.empty) {
    chats.set(ASKING, [
      prompt('Why does the payout job run twice? Here is the dashboard.', 140, [SHOT]),
      command('git log --oneline -5 -- jobs/payouts.py', '9c2e1d4 payouts: one worker per region\n51b0a77 payouts: read the schedule from the store\n0e8f3c2 payouts: nightly run', 132),
      read(`${API}/jobs/payouts.py`, 128),
      read(`${API}/jobs/scheduler.py`, 126),
      reply('The job takes its lock after it reads the schedule, so two workers can both see a run as due:\n\n- the scheduler starts one worker per region\n- each reads the schedule before it takes the lock\n- the second to get the lock runs the job again\n\nThe fix is to take the lock first, in `jobs/payouts.py`. Running its tests before I change it.', 60),
      command('pytest tests/test_payouts.py', '', 21, null),
    ]);
    chats.set(LEAD, [
      prompt('Sync the landing pages and finish the sidebar review.', 5400),
      tool('Read', 'Read workflow.md', { type: 'read', path: `${SITE}/.vibeswitcher/workflow.md` }, 5390),
      reply('Six tasks on the board. Two are independent and start now; the upload test waits on the sync, and the sidebar pass comes after the review.', 5370),
      command('git merge --no-ff agent/footer-links', 'Merge made by the ‘ort’ strategy.\n pages/footer.html | 8 ++++----\n 1 file changed, 4 insertions(+), 4 deletions(-)', 3900),
      edit(`${SITE}/docs/lead/progress.md`, [{ old: '## Merged', new: '## Merged\n\n- footer-links: the footer’s links point at the new pages (c41d7b9)' }], 3895),
      command('git merge --no-ff agent/cache-static-assets', 'Merge made by the ‘ort’ strategy.\n 3 files changed, 41 insertions(+), 6 deletions(-)', 2400),
      edit(`${SITE}/docs/lead/progress.md`, [{ old: '(c41d7b9)', new: '(c41d7b9)\n- cache-static-assets: static assets are cached for a year, by content hash (8a3f1e2)' }], 2395),
      { id: next('n'), kind: 'team', from: 'worker', title: 'Question from the worker on sidebar-consistency', text: 'Should the unread badge show 99+ past 99, or the exact count?', at: ago(1500) },
      reply('Told it 99+. The static assets and the footer links are merged; the sync and the clean-up are moving.', 1490),
      { id: next('n'), kind: 'team', from: 'worker', title: 'Report from the worker on cleanup-ended-folders', text: 'Ended sessions’ folders are removed after 7 days, and never one a live session points at. Tests added; ready for review.', at: ago(125) },
      reply('The clean-up deletes files, so it gets an audit before it merges. One thing I need from you is below.', 118),
    ]);
    chats.set(W_SYNC, [
      prompt('Task sync-landing-base: bring landing-base up to main, keep the new hero, and get the page tests green. Report when it’s ready for review.', 252),
      command('git fetch origin && git rebase origin/main', 'Auto-merging pages/hero.html\nCONFLICT (content): Merge conflict in pages/hero.html\nerror: could not apply 3d9e0a1... hero: new headline', 240),
      read(`${SITE}/pages/hero.html`, 200),
      reply('One conflict, in `pages/hero.html`: main renamed the headline’s class while this branch reworded it. Keeping the new wording on the new class.', 70),
    ]);
    chats.set(W_CLEAN, [
      prompt('Task cleanup-ended-folders: remove the folders of sessions that ended more than 7 days ago. Never touch a folder a live session points at.', 1300),
      edit(`${SITE}/tools/cleanup.py`, [{ old: 'for folder in ended:\n    remove(folder)', new: 'for folder in ended:\n    if folder in live_folders():\n        continue\n    if age(folder) < KEEP_DAYS:\n        continue\n    remove(folder)' }], 700),
      command('pytest tests/test_cleanup.py', '6 passed in 0.41s', 300),
      reply('Done: ended sessions’ folders go after 7 days, and a folder a live session points at is skipped. Six tests cover both.', 130),
    ]);
    chats.set(V_CLEAN, [
      prompt('Audit cleanup-ended-folders at its branch’s commit. Say whether it does what its contract says, and whether anything else changed.', 118),
      command('git diff landing-base...agent/cleanup-ended-folders --stat', ' tools/cleanup.py            | 14 +++++++++-----\n tests/test_cleanup.py       | 61 +++++++++++++++++++++++++++++++\n 2 files changed, 70 insertions(+), 5 deletions(-)', 100),
      read(`${SITE}/tools/cleanup.py`, 60),
    ]);
    chats.set(WEBHOOKS, [
      prompt('Bank webhooks that fail are dropped. Retry them with a backoff, five times at most.', 400),
      read(`${PAYOUTS}/webhooks/deliver.py`, 380),
      edit(`${PAYOUTS}/webhooks/deliver.py`, [{ old: RETRY_OLD, new: RETRY_NEW }], 300),
      reply('`deliver` now queues itself again on a 5xx, with a backoff that doubles from 30 s, and gives up after `MAX_ATTEMPTS` (5). Running the retry tests.', 110),
      command('pytest tests/test_webhook_retry.py', '', 95, null),
    ]);
    chats.set(DARK, [
      prompt('Add dark mode to the settings page.', 1900),
      read(`${SITE}/pages/settings.css`, 1880),
      edit(`${SITE}/pages/settings.css`, [{ old: ':root {\n  --page: #ffffff;\n  --ink: #1d1d1f;\n}', new: ':root {\n  color-scheme: light dark;\n  --page: #ffffff;\n  --ink: #1d1d1f;\n}\n@media (prefers-color-scheme: dark) {\n  :root {\n    --page: #1c1c1e;\n    --ink: #f2f2f4;\n  }\n}' }], 900),
      command('npm test -- settings', 'PASS  tests/settings.test.js\n  ✓ follows the system setting (41 ms)\n  ✓ keeps contrast at 4.5:1 in both (12 ms)', 420),
      reply('The settings page follows the system setting now. Its colours are two variables, redefined under `prefers-color-scheme: dark`; the tests check both and the contrast.', 380),
    ]);
    // Three days of one chat (the day lines, D23): started two days ago, a fix yesterday, started again today.
    chats.set(PREVIEW, [
      prompt('Start the docs preview and leave it running.', daysAgo(2, 10, 12)),
      command('npm run dev', '> docs@1.0.0 dev\n> vite --port 5173\n\n  Local:   http://127.0.0.1:5173/', daysAgo(2, 10, 12) - 20),
      reply('The preview is running on port 5173 in a background shell. I’ll leave it up.', daysAgo(2, 10, 12) - 40),
      prompt('On a phone the search box covers the logo. Fix it in the preview.', daysAgo(1, 18, 40)),
      edit(`${DOCS}/theme/header.css`, [{ old: '.search { position: absolute; left: 0; }', new: '.search { position: static; margin-left: auto; }' }], daysAgo(1, 18, 40) - 60),
      reply('The search box sits after the logo now, on a phone as well. The preview reloaded by itself.', daysAgo(1, 18, 40) - 90),
      prompt('It stopped overnight. Start it again and leave it running.', 760),
      command('npm run dev', '> docs@1.0.0 dev\n> vite --port 5173\n\n  Local:   http://127.0.0.1:5173/', 740),
      reply('The preview is running on port 5173 again, in a background shell. I’ll leave it up.', 720),
    ]);
    chats.set('local:pts/9', [
      prompt('Tidy the README: shorter intro, and the install steps as a list.', 5600),
      edit(`${DOCS}/README.md`, [{ old: 'To install it you first need to clone it and then run the installer.', new: '1. Clone the repository.\n2. Run `./install.sh`.' }], 5450),
      reply('Shorter intro, and the install steps are a list of two.', 5400),
    ]);
    if (options.rich) {
      const items = chats.get(DARK);
      const long = Array.from({ length: 40 }, (_, i) => `  ✓ contrast of token ${String(i + 1).padStart(2, '0')} at 4.5:1 in light and dark (${3 + (i % 7)} ms)`).join('\n');
      items.push(
        prompt('Show me what changed, the *numbers*, and anything you’re **not** sure of.\nKeep it short.', 360),
        command('npm test -- contrast', `PASS  tests/contrast.test.js\n${long}\n\nTests: 40 passed, 40 total`, 340),
        command('npm run lint', 'pages/settings.css\n  12:3  error  Unexpected hex colour "#fff" (color-no-hex)\n\n✖ 1 problem (1 error, 0 warnings)', 320, { output: 'pages/settings.css\n  12:3  error  Unexpected hex colour "#fff" (color-no-hex)\n\n✖ 1 problem (1 error, 0 warnings)', failed: true, at: ago(318) }),
        reply(RICH, 300),
      );
    }
    if (options.rows) {
      const long = chats.get(DARK);
      const first = long.shift();
      const filler = [];
      for (let i = 0; i < options.rows; i++) {
        filler.push(i % 3 === 0 ? prompt(`Earlier request ${i / 3 + 1}: check the contrast of token ${i}.`, 90000 - i)
          : i % 3 === 1 ? command(`npm test -- contrast-${i}`, `PASS contrast-${i}`, 90000 - i)
          : reply(`Token ${i} passes at 4.5:1 in light and dark.`, 90000 - i));
      }
      chats.set(DARK, [...filler, first, ...long]);
    }
  }

  // `?sent`: what the user sends, as it reads (2026-12-06): short, long, with marks and a table, with an image.
  if (options.sent && !options.empty) {
    const TABLE = ['Three things before Thursday:', '', '1. Ship the webhook retries', '2. Move the ledger to the new schema', '3. Ask me before touching payouts',
      '', '```sh', 'npm test -- --grep ledger', '```', '', '| Step | Owner | File | Lands |', '| --- | --- | --- | --- |', '| Retries | worker A, with the bank’s sandbox keys | `payouts/webhooks/retry_policy.py` | Wednesday evening |',
      '| Ledger | worker B, after the schema review | `ledger/migrations/0042_new_schema.py` | Thursday morning |', '', 'Thanks,', 'User'].join('\n');
    const LONG = ['Here is everything I know about the payouts problem, so you can plan it:', '',
      ...Array.from({ length: 40 }, (_, i) => `${i + 1}. Merchant ${String.fromCharCode(65 + (i % 26))}${i >= 26 ? '2' : ''} saw a payout ${i % 3 ? 'late by a day' : 'twice'} on the ${i + 3}th; the bank’s reference was ${(48213 + i * 7).toString(16)}.`),
      '', 'Nothing here is urgent before Thursday, but I’d like a plan by tonight.'].join('\n');
    const lead = leads.get(SITE_PROJECT);
    lead.told = [
      { action: 'sent-told-1', at: ago(260), delivered: ago(250), text: 'What’s the plan for today?' },
      { action: 'sent-told-2', at: ago(120), delivered: ago(100), text: LONG },
      { action: 'sent-told-3', at: ago(30), delivered: null, text: TABLE },
    ];
    lead.replies = [{ id: 'sent-reply-1', at: ago(240), text: 'Webhook retries first, then the ledger move; I’ll ask before anything touches payouts.' }];
    const items = chats.get(DARK);
    items.push(
      prompt('Why does the settings page look like this in dark mode?', 280, [SHOT]),
      reply('The card background is the light theme’s `--surface`: it isn’t redefined under `prefers-color-scheme: dark`. I’ll move it to the tokens.', 270),
      prompt(LONG, 200),
      prompt(TABLE, 60),
    );
  }

  // `?seen`: a project's first minutes as the user saw them on their Mac (2026-12-05, ethpq): the lead has spoken twice
  // (two decisions, nothing answered or landed yet), the user told it something it has read, and it answered (its
  // sealed `reply_user`).
  if (options.seen && !options.empty) {
    const site = boards.get(SITE_PROJECT);
    site.answered = [];
    site.results = [];
    site.decisions = [
      { id: 'seen-decision-2', summary: null, at: ago(300), text: 'Three tracks now: smallest signature size, the encoder’s width, and the gas cost cut; other ideas wait until one of these lands, so the team stays small while the Mac is this loaded.', why: 'The bench needs the three numbers before anything else can be compared.' },
      { id: 'seen-decision-1', summary: null, at: ago(320), text: 'Nothing gets posted, signed, or sent to outside sites or repos without your approval for each one, even where a task would be faster with it.', why: 'The user’s standing rule for this project.' },
    ];
    const lead = leads.get(SITE_PROJECT);
    lead.cards = [];
    lead.questions = { open: 0, blocking: 0 };
    lead.push = null;
    lead.told = [{ action: 'seen-told-1', at: ago(200), delivered: ago(170), text: 'tell me what your plan is' }];
    // Its answer (`reply_user`, sealed and kept by the node: `leads[].replies`).
    lead.replies = [{ id: 'seen-reply-1', at: ago(150), text: 'The plan: the bench first (a Lean project, a rule checker, an upstream ledger), then the three tracks above, one worker each; I’ll tell you when the first number is in.' }];
    for (const card of [...cards.values()]) if (card.project === SITE_PROJECT) cards.delete(card.id);
  }

  // `?today` (the one-glance slice, 2026-12-05): the site as the user saw a real project that day. Three tasks the lead put
  // aside, a task blocked on what its worker reported, two of the lead's questions with no card, the Mac over its load
  // limit, and the lead working through a helper agent whose label reads like a prompt.
  if (options.today && !options.empty) {
    const site = boards.get(SITE_PROJECT);
    const blocked = { basis: 'blocked', likely: null, worst: null, waitsOn: null, overdueMin: null, over: false, undated: 0 };
    // The lead's hold on the three (update_task status held, 2026-12-05): who, why in its words, since when.
    const hold = { by: 'lead', why: 'The survey found few people would use these. Put aside until the checkout ships.', since: ago(2400) };
    const held = { ...blocked, waitsOn: 'on hold by the lead' };
    site.tasks.push(
      task('old-browsers', 'Support old browsers', 'blocked', { since: ago(2400), forecast: held, hold, line: hold.why }),
      task('export-pdf', 'Export orders to PDF', 'blocked', { since: ago(2400), forecast: held, hold, line: hold.why }),
      task('colour-themes', 'Colour themes', 'blocked', { since: ago(2400), forecast: held, hold, line: hold.why }),
      task('payment-webhooks', 'Retry failed payment webhooks', 'blocked', { since: ago(900), forecast: blocked,
        blocker: 'The sandbox API key expired, so the payment tests can’t run.', line: 'The sandbox API key expired, so the payment tests can’t run.' }),
    );
    const lead = leads.get(SITE_PROJECT);
    lead.cards = [];
    lead.push = null;
    lead.questions = { open: 2, blocking: 1 };
    lead.turn = { state: 'working', doing: 'Allow: Agent: Read the site’s research problems', error: null, since: ago(240) };
    for (const card of [...cards.values()]) if (card.project === SITE_PROJECT) cards.delete(card.id);
  }

  // ---- Sending ----

  function later(ms, work) {
    const timer = setTimeout(() => { timers.delete(timer); work(); }, ms);
    timers.add(timer);
    return timer;
  }

  function snapshot() {
    node.epoch = epoch;
    return {
      v: 1, kind: 'snapshot', epoch, seq,
      state: { node: structuredClone(node), sessions: clone(sessions), leads: clone(leads), cards: clone(cards), boards: clone(boards),
        errandCards: [...errandCards.entries()].map(([id, value]) => ({ id, ...structuredClone(value) })), shows: clone(shows) },
    };
  }
  const clone = (map) => [...map.values()].map((value) => structuredClone(value));

  // The changes go out as one delta, as the server batches them; a chat's as its ops, only to who follows it.
  function emit(...changes) {
    if (down) return;
    const sent = changes.filter((change) => change && change.in !== 'chat');
    for (const sid of new Set(changes.filter((change) => change?.in === 'chat').map((change) => change.session))) sendChat(sid);
    if (!sent.length) return;
    seq += 1;
    store.apply({ v: 1, kind: 'delta', seq, changes: structuredClone(sent) });
  }

  // A followed chat's change: the ops from what was sent last to the chat now.
  function sendChat(sid) {
    if (!subscribed.has(sid)) return;
    const now = wireChat(chats.get(sid) || []);
    const ops = diffOps(sentChats.get(sid) || [], now);
    sentChats.set(sid, now);
    if (ops.length) store.chatOps(sid, structuredClone(ops));
  }

  // The mock's chat items as the wire's (the contract §6): each run of tool calls one `tools` item.
  function wireChat(items) {
    const out = [];
    let run = null;
    for (const item of items) {
      if (item.kind === 'tool') {
        const tool = { id: item.id, name: item.name, title: item.title, at: item.at, detail: item.detail,
          result: item.result ? { output: item.result.output, truncated: false, failed: !!item.result.failed, at: item.result.at, images: [] } : null };
        if (!run) out.push(run = { id: 'tools:' + item.id, type: 'tools', at: item.at, summary: '', tools: [] });
        run.tools.push(tool);
        run.summary = summaryOf(run.tools);
        continue;
      }
      run = null;
      if (item.kind === 'prompt') {
        out.push({ id: item.id, type: 'prompt', at: item.at, text: item.text, steered: false, fromLead: false, images: item.images || [], ...(item.action ? { action: item.action } : {}) });
      } else if (item.kind === 'reply') {
        out.push({ id: item.id, type: 'reply', at: item.at, text: item.text, ...(item.streaming ? { streaming: true } : {}) });
      } else if (item.kind === 'team') {
        out.push({ id: item.id, type: 'team', at: item.at, text: item.text, title: item.title, sender: { kind: 'vibeSwitcher', name: `${item.from} ${item.title}`, task: null },
          message: 'report', task: null, part: null });
      } else {
        out.push({ ...item, type: item.kind });
      }
    }
    return out;
  }

  const put = (name, map, key) => ({ in: name, id: key, value: map.get(key) ?? null });

  function setSession(sid, fields) {
    const current = sessions.get(sid);
    if (!current) return null;
    Object.assign(current, fields);
    return put('sessions', sessions, sid);
  }

  // The lead's counts and status from its open cards: it needs you while one asks, else `resting`.
  function refreshLead(resting = 'working') {
    const lead = leads.get(SITE_PROJECT);
    if (!lead) return [];
    const open = [...cards.values()].filter((card) => card.open && card.project === SITE_PROJECT);
    const asks = open.filter((card) => card.kind === 'question' || card.kind === 'approval');
    lead.questions = { open: asks.length, blocking: asks.filter((card) => card.blocking).length };
    lead.cards = open.map((card) => card.id);
    node.cards = { questions: open.filter((c) => c.kind === 'question').length, approvals: open.filter((c) => c.kind === 'approval').length, config: 0, base: 0 };
    const changes = [put('leads', leads, SITE_PROJECT), { in: 'node', id: 'local', value: node }];
    const wanted = asks.length ? 'needs-you' : resting;
    if (sessions.get(LEAD)?.status !== wanted) changes.push(setSession(LEAD, { status: wanted, since: new Date().toISOString() }));
    return changes;
  }

  function chatPut(sid, item) {
    if (!chats.has(sid)) chats.set(sid, []);
    const items = chats.get(sid);
    const at = items.findIndex((existing) => existing.id === item.id);
    if (at >= 0) items[at] = item; else items.push(item);
    return { in: 'chat', session: sid, id: item.id, value: item };
  }

  // A reply that arrives a few words at a time, then whole.
  function stream(sid, text, done) {
    const item = { id: next('m'), kind: 'reply', text: '', at: new Date().toISOString(), streaming: true };
    emit(chatPut(sid, item));
    const words = text.split(/(?<=\s)/);
    let at = 0;
    const step = () => {
      if (!sessions.has(sid)) return;
      const more = words.slice(at, at + 3).join('');
      at += 3;
      item.text += more;
      emit({ in: 'chat', session: sid, id: item.id, append: { text: more } });
      if (at < words.length) later(70, step);
      else {
        item.streaming = false;
        emit(chatPut(sid, item));
        done?.();
      }
    };
    later(120, step);
  }

  // A command that runs for a while, then shows its output.
  function run(sid, line, output, ms, done, failed = false) {
    const item = { id: next('t'), kind: 'tool', name: 'Bash', title: line, detail: { type: 'command', command: line }, at: new Date().toISOString(), result: null };
    emit(chatPut(sid, item), setSession(sid, { detail: line, activity: line, activitySince: item.at }));
    later(ms, () => {
      if (!sessions.has(sid)) return;
      item.result = { output, failed, at: new Date().toISOString() };
      emit(chatPut(sid, item), setSession(sid, { activity: null, activitySince: null }));
      done?.();
    });
  }

  function taskOf(slug) { return boards.get(SITE_PROJECT)?.tasks.find((entry) => entry.slug === slug); }
  function setTask(slug, fields) {
    const changed = Object.assign(taskOf(slug), fields);
    // The node words the group, the state and the last checkpoint again with each change.
    Object.assign(changed, { group: taskGroup({ status: changed.status }), state: taskState({ status: changed.status }),
      checkpoint: changed.checkpoints.at(-1) || null });
    return put('boards', boards, SITE_PROJECT);
  }
  const checkpoint = (slug, text) => setTask(slug, { checkpoints: [...taskOf(slug).checkpoints, { text, at: new Date().toISOString() }] });

  // ---- The story ----

  function story() {
    // A worker's command finishes and it says what it did.
    later(3500, () => run(W_SYNC, 'npm test -- pages', 'PASS  tests/pages/hero.test.js\nPASS  tests/pages/pricing.test.js\n\nTests: 14 passed, 14 total', 2600, () => {
      emit(checkpoint('sync-landing-base', 'Conflicts resolved; the page tests pass'));
      stream(W_SYNC, 'The rebase is through and the 14 page tests pass. Pushing the branch and reporting to the lead.', () => later(16000, syncToReview));
    }));
    // The standalone session's tests finish and its turn ends.
    later(7000, () => {
      const pending = chats.get(WEBHOOKS).find((item) => item.kind === 'tool' && item.result === null);
      pending.result = { output: '8 passed in 2.13s', failed: false, at: new Date().toISOString() };
      emit(chatPut(WEBHOOKS, pending), setSession(WEBHOOKS, { activity: null, activitySince: null }));
      stream(WEBHOOKS, 'All 8 retry tests pass: a 5xx is retried after 30 s, 60 s, 120 s and 240 s, then logged as failed for good. A 4xx is never retried.',
        () => emit(setSession(WEBHOOKS, { status: 'done', since: new Date().toISOString(), detail: null })));
    });
    // A second question, one the lead will decide by itself if nobody answers.
    later(14000, () => {
      cards.set(CARD_HERO, {
        id: CARD_HERO, kind: 'question', project: SITE_PROJECT, root: SITE, open: true, closed: null, notice: null, at: new Date().toISOString(), blocking: false,
        question: {
          id: 'q-hero-format', short: 'q-hero-f', text: 'Ship the hero image as WebP only, or keep a PNG fallback?', options: ['WebP only', 'Keep a PNG fallback'],
          priority: 'whenever', whyNow: 'The landing copy merges next; its images need one format.', version: 1, revisionNote: null,
          proposal: 'Keep a PNG fallback', decideBy: soon(600), state: 'open', answer: null, answeredVersion: null, withdrawReason: null, task: 'sync-landing-base',
        },
      });
      emit(put('cards', cards, CARD_HERO), ...refreshLead());
      later(600000, () => {
        const card = cards.get(CARD_HERO);
        if (!card?.open || !card.question.decideBy) return;
        closeCard(card, 'decided by its timer', { state: 'autoDecided', answer: card.question.proposal });
      });
    });
    // The verifier finishes: the clean-up is ready, and the merge wants the user's approval.
    later(40000, () => {
      stream(V_CLEAN, 'Complete and clean: the contract’s two rules hold, six tests cover them, and nothing else changed.', () => {
        sessions.delete(V_CLEAN);
        sessions.delete(W_CLEAN);
        cards.set(CARD_APPROVE, {
          id: CARD_APPROVE, kind: 'approval', project: SITE_PROJECT, root: SITE, open: true, closed: null, notice: null, at: new Date().toISOString(), blocking: true,
          question: {
            id: 'q-approve-cleanup', short: 'q-approv', text: 'The clean-up passed its audit. It deletes files, so the merge is yours to approve.', options: [`Approve ${COMMIT}`, 'Not yet'],
            priority: 'blocking', whyNow: null, version: 1, revisionNote: null, proposal: null, decideBy: null, state: 'open', answer: null, answeredVersion: null, withdrawReason: null, task: 'cleanup-ended-folders',
          },
          approval: {
            commit: COMMIT, tasks: ['cleanup-ended-folders'], base: 'landing-base', files: ['tools/cleanup.py', 'tests/test_cleanup.py'],
            diffstat: '2 files changed, 70 insertions(+), 5 deletions(-)', subject: 'cleanup: remove ended sessions’ folders after 7 days',
            verdicts: { 'cleanup-ended-folders': `complete, clean at ${COMMIT.slice(0, 12)}` }, sensitive: ['tools/cleanup.py'], problems: [],
          },
        });
        emit({ in: 'sessions', id: V_CLEAN, value: null }, { in: 'sessions', id: W_CLEAN, value: null },
          setTask('cleanup-ended-folders', { worker: null, verifier: null, checkpoints: [...taskOf('cleanup-ended-folders').checkpoints, { text: 'Audit passed; waiting for your approval', at: new Date().toISOString() }] }),
          put('cards', cards, CARD_APPROVE), ...refreshLead());
      });
    });
  }

  // The sync goes to review: its worker rests and a verifier starts.
  function syncToReview() {
    if (!sessions.has(W_SYNC)) return;
    const verifier = id('6e2a9f13');
    add(verifier, { agent: 'codex', status: 'working', since: new Date().toISOString(), role: 'verifier', lead: SITE_PROJECT, task: 'sync-landing-base', title: 'Sync landing-base with main', detail: 'Checking the work' });
    chats.set(verifier, [{ id: next('m'), kind: 'prompt', text: 'Audit sync-landing-base at its branch’s commit.', at: new Date().toISOString() }]);
    emit(setSession(W_SYNC, { status: 'idle', since: new Date().toISOString(), detail: null }), put('sessions', sessions, verifier),
      setTask('sync-landing-base', { status: 'review', since: new Date().toISOString(), verifier }));
    later(8000, () => run(verifier, 'git diff main...agent/sync-landing-base --stat', ' pages/hero.html | 6 +++---\n 1 file changed, 3 insertions(+), 3 deletions(-)', 2200, () => {
      stream(verifier, 'Complete and clean: the branch is main plus the reworded headline, and the page tests pass at its commit.', () => later(9000, () => {
        // Merged: both sessions go, and the task that waited on it starts.
        sessions.delete(verifier);
        sessions.delete(W_SYNC);
        const worker = id('92c4d7e0');
        add(worker, { status: 'working', since: new Date().toISOString(), role: 'worker', lead: SITE_PROJECT, task: 'flaky-upload-test', title: 'Fix the flaky upload test', detail: 'Starting…' });
        chats.set(worker, [{ id: next('m'), kind: 'prompt', text: 'Task flaky-upload-test: the upload test fails about one run in five. Find out why and fix the cause, not the test.', at: new Date().toISOString() }]);
        emit({ in: 'sessions', id: verifier, value: null }, { in: 'sessions', id: W_SYNC, value: null }, put('sessions', sessions, worker),
          setTask('sync-landing-base', { status: 'done', since: new Date().toISOString(), worker: null, verifier: null, merged: { commit: '2b7e9c1', at: new Date().toISOString(), tested: true } }),
          setTask('flaky-upload-test', { status: 'running', since: new Date().toISOString(), worker, after: [] }));
        stream(LEAD, 'The sync is merged into landing-base. The upload test was waiting on it and has a worker now.');
        later(6000, () => upload(worker, 0));
      }));
    }));
  }

  // The last worker keeps at it, a step every so often, for as long as the page is open.
  const STEPS = [
    ['for i in $(seq 20); do npm test -- upload || break; done', 'PASS  tests/upload.test.js (run 1)\nPASS  tests/upload.test.js (run 2)\nFAIL  tests/upload.test.js (run 3)\n  ● upload › reports progress\n    expected 100, received 98', 'It fails when the last progress event arrives after the request resolves. The test reads the bar before that event.', 'Fails 1 run in 5: a progress event after the request resolves', true],
    ['grep -n "onprogress" -r src/upload', 'src/upload/client.js:41:  xhr.upload.onprogress = (event) => report(event.loaded / event.total)', 'The client never reports 100 itself: it relies on a final progress event the browser doesn’t promise. Reporting 100 when the request resolves.', 'Cause found in src/upload/client.js', false],
    ['for i in $(seq 20); do npm test -- upload || break; done', 'PASS  tests/upload.test.js (run 1)\n…\nPASS  tests/upload.test.js (run 20)', 'Twenty runs in a row pass with the fix.', '20 runs pass with the fix', false],
    ['npm test', 'Test Suites: 31 passed, 31 total\nTests:       212 passed, 212 total', 'The whole suite passes. Checking the same pattern in the download client before I report.', 'Whole suite passes; checking the download client', false],
  ];
  function upload(worker, index) {
    if (!sessions.has(worker)) return;
    const [line, output, said, mark, failed] = STEPS[index % STEPS.length];
    run(worker, line, output, 3200, () => {
      emit(checkpoint('flaky-upload-test', mark), setSession(worker, { detail: mark }));
      stream(worker, said, () => later(14000, () => upload(worker, index + 1)));
    }, failed);
    const items = chats.get(worker);
    if (items.length > 300) items.splice(0, items.length - 300);
  }

  // ---- Requests ----

  function closeCard(card, closed, question) {
    card.open = false;
    card.closed = closed;
    Object.assign(card.question, question, { decideBy: null });
    emit(put('cards', cards, card.id), ...refreshLead());
  }

  const refused = (message) => ({ ok: false, error: { code: 'refused', message } });
  const badArgs = (message) => ({ ok: false, error: { code: 'bad-args', message } });

  // The node's shells (a shell session the host started, `Requests.isNodeShell`): two back at their prompt in
  // example-site and below, one still running a server.
  let shells = [
    { session: id('5e11a001'), folder: SITE, terminal: 'pts/31', finished: true },
    { session: id('5e11a002'), folder: `${SITE}/web`, terminal: 'pts/32', finished: true },
    { session: id('5e11a003'), folder: SITE, terminal: 'pts/33', finished: false },
  ];

  // The folders this invented machine has, and which of them are git repositories (notes has no commit yet).
  const NOTES = `${HOME}/projects/notes`;
  // A first project on a fresh node (`?first=cards`): ~/projects/x waiting on its first look, its three cards drawn
  // (the home's config, its own, its base's first head), each the terminal's (a first accept isn't a page's).
  const FIRST = `${HOME}/projects/x`;
  const FIRST_PROJECT = 'local:project:F1rstPr0jXyz';
  if (options.first === 'cards') {
    leads.set(FIRST_PROJECT, { project: FIRST_PROJECT, root: FIRST, session: null, named: null, bound: null, replaced: [], held: 0, reportsWaiting: 0, notice: null,
      starting: false, lastStart: 'refused: x’s first look waits on you', lastStartAt: ago(5), looks: 0, questions: { open: 0, blocking: 0 }, cards: [], told: [], push: null });
    const card = (id, root, config) => cards.set(id, { id, kind: 'config', project: FIRST_PROJECT, root, open: true, closed: null, notice: null, at: ago(4), blocking: true, seen: id, config });
    card('local:card:f1a50000-0000-4000-8000-00000000f1a5', HOME, { holdsEvery: true, holds: null, pageMayAccept: false, lastAccept: null, floor: null, summary: 'Your home’s setup, first look',
      items: [
        { name: '~/.claude/settings.json', changedAt: ago(86400), size: 1480, hash: '3b7f0e21a9c4', change: null, outside: true, files: [], sinceAccept: null, shown: 'none' },
        { name: '~/.local/share/claude/versions', changedAt: ago(3600), size: null, hash: '9e1d4c70b2a5', change: '2.1.332 added', outside: true, files: [], sinceAccept: null, shown: 'none' },
        { name: '~/.bashrc', changedAt: ago(30 * 86400), size: 3771, hash: 'c2e8a1f04b67', change: null, outside: true, files: [], sinceAccept: null, shown: 'none' },
      ], guarded: [] });
    card('local:card:f1b50000-0000-4000-8000-00000000f1b5', FIRST, { holds: 'x', recordsAll: true, pageMayAccept: false, lastAccept: null, floor: null, summary: 'Its rules, first look',
      items: [{ name: '.git/config (main checkout)', changedAt: ago(60), size: 92, hash: '5f0e2b9c41a7', change: null, outside: true, files: [], sinceAccept: null, shown: 'none' }],
      guarded: [{ key: 'max_workers', value: '3', sinceAccept: null, atDefault: true }, { key: 'audit_finders', value: '1', sinceAccept: null, atDefault: true }] });
    cards.set('local:card:f1c50000-0000-4000-8000-00000000f1c5', { id: 'local:card:f1c50000-0000-4000-8000-00000000f1c5', kind: 'base', project: FIRST_PROJECT, root: FIRST, open: true, closed: null,
      notice: null, at: ago(4), blocking: true, seen: 'first-base', base: { branch: 'main', from: null, fromIs: 'none', to: '7b1e2c3d4f5a', reason: 'no head recorded for main yet: its first look',
        commits: [{ sha: '7b1e2c3d4f5a6', subject: 'First commit' }] } });
  }
  const REPOSITORIES = [SITE, API, PAYOUTS, DOCS, NOTES];
  const FOLDERS = [HOME, `${HOME}/projects`, ...REPOSITORIES];

  // A live session the host started, by its whole id or a prefix of 4 or more (the node's `hostedSession`), or the
  // reply that refuses it in the node's words.
  function hostedSession(given, kind) {
    const wanted = String(given || '').trim().toLowerCase();
    if (!wanted) return { refusal: badArgs(`${kind} needs session`) };
    const bare = wanted.startsWith('local:') ? wanted.slice(6) : wanted;
    const own = [...sessions.values()].find((one) => !one.hosted && one.id.toLowerCase() === wanted);
    if (own) return { refusal: refused(`session ${wanted} runs in a terminal of yours, not in the node’s host: VibeSwitcher only drives the sessions it started`) };
    const matching = bare.length >= 4 ? [...sessions.values()].filter((one) => one.hosted && one.id.slice(6).startsWith(bare)) : [];
    if (matching.length > 1) return { refusal: badArgs(`${matching.length} sessions start with ${wanted}: give more of its id`) };
    if (!matching.length) {
      const ended = node.ended.some((entry) => entry.session.toLowerCase() === wanted);
      return { refusal: { ok: false, error: { code: 'gone', message: ended ? `session ${wanted} has ended` : `no live session ${wanted} on this node (\`vibeswitcher status\` lists them)` } } };
    }
    return { session: matching[0] };
  }

  // The launch presets for a folder (`session.presets`): a project's own and its default first, then the built-ins.
  // Yours (`presets.edit` changes them): each a folder's or every folder's, with the digest it is listed with.
  let ownPresets = [
    { name: 'Opus', kind: 'claude', command: 'claude --model opus', env: ['MAX_THINKING_TOKENS'], keepShell: false, project: true, default: true, builtIn: false, digest: 'mock-opus', refused: null },
  ];
  let presetEdits = 0;
  function presetsFor(folder) {
    const presets = [
      ...ownPresets,
      { name: 'Claude', kind: 'claude', command: 'claude', env: [], keepShell: false, project: false, default: false, builtIn: true, digest: 'mock-claude', refused: null },
      { name: 'Codex', kind: 'codex', command: 'codex', env: [], keepShell: false, project: false, default: false, builtIn: true, digest: 'mock-codex', refused: 'Codex doesn’t run on this node yet' },
      { name: 'Shell', kind: 'shell', command: '', env: [], keepShell: false, project: false, default: false, builtIn: true, digest: 'mock-shell', refused: null },
    ];
    return folder ? presets : presets.filter((one) => !one.project);
  }

  // A preset added, changed or removed (`presets.edit`, `PresetEdit`): checked as the node checks it, in its words.
  function editPreset(args) {
    const op = args.op;
    if (!['add', 'edit', 'remove'].includes(op)) return badArgs('presets.edit’s op is add, edit or remove');
    const name = typeof args.name === 'string' ? args.name : '';
    if (!name) return badArgs('presets.edit needs name');
    if (args.folder != null && !String(args.folder).startsWith('/')) return badArgs('presets.edit’s folder is an absolute path');
    if (op !== 'add' && !args.digest) return badArgs(`presets.edit’s ${op} needs the digest of the preset shown`);
    if (args.kind != null && !['claude', 'shell'].includes(args.kind)) return badArgs('a preset’s kind here is claude or shell');
    if (args.default && !args.folder) return badArgs('a default is a folder’s: give the folder');
    if (op === 'remove' && Object.keys(args).some((key) => !['op', 'name', 'folder', 'digest'].includes(key))) return badArgs('a remove takes only the name and folder');
    const place = args.folder ? `for ${args.folder}` : 'for every folder';
    const scoped = !!args.folder;
    const found = ownPresets.find((one) => one.project === scoped && one.name.toLowerCase() === name.toLowerCase());
    const builtIn = ['claude', 'codex', 'shell'].includes(name.toLowerCase());
    if (op === 'add') {
      if (name.startsWith('-') || name.trim() !== name) return refused('a preset’s name doesn’t start with - or a space');
      if (found || builtIn) return refused(`there is a preset ${name} ${place} already: \`vibeswitcher preset edit\` changes it`);
      const kind = args.kind || 'claude';
      ownPresets.push({ name, kind, command: kind === 'shell' ? '' : ['claude', args.args].filter(Boolean).join(' '), env: Object.keys(args.env || {}).sort(),
        keepShell: !!args.keepShell, project: scoped, default: !!args.default, builtIn: false, digest: `mock-${++presetEdits}`, refused: null });
      return { ok: true, result: { op, name, folder: args.folder || null, env: Object.keys(args.env || {}).sort(), held: true } };
    }
    if (builtIn) return refused(`${name} is a built-in preset, which comes from VibeSwitcher itself and isn’t edited here`);
    if (!found) return refused(`there is no preset ${name} of yours ${place} (\`vibeswitcher presets\` lists them)`);
    if (found.digest !== args.digest) return refused(`preset ${name} changed since it was shown (or the node’s server restarted since): nothing changed; run the command again to see it as it is now`);
    if (op === 'remove') {
      ownPresets = ownPresets.filter((one) => one !== found);
      return { ok: true, result: { op, name: found.name, folder: args.folder || null, env: null, held: true } };
    }
    const kind = args.kind || found.kind;
    if (args.args != null && kind === 'shell') return refused('a shell preset takes no arguments');
    for (const variable of args.unset || []) if (!found.env.includes(variable)) return refused(`preset ${found.name} sets no ${variable}`);
    Object.assign(found, { name: args.rename || found.name, kind, command: kind === 'shell' ? '' : args.args != null ? ['claude', args.args].filter(Boolean).join(' ') : found.command,
      env: [...new Set([...found.env.filter((one) => !(args.unset || []).includes(one)), ...Object.keys(args.env || {})])].sort(),
      keepShell: args.keepShell ?? found.keepShell, default: args.default ?? found.default, digest: `mock-${++presetEdits}` });
    return { ok: true, result: { op, name: found.name, folder: args.folder || null, env: found.env, held: true } };
  }

  // A session the host starts in `folder`: listed a moment after the reply that names it, as the host tells the node.
  const sessionTerminal = (sid) => sessions.get(sid)?.terminal || `pts/${20 + (parseInt(sid.slice(6, 10), 16) % 50)}`;
  function startSession(folder, agent, title) {
    const sid = id(Math.random().toString(16).slice(2, 10).padEnd(8, '0'));
    const terminal = sessionTerminal(sid);
    later(200, () => {
      add(sid, { cwd: folder, agent: agent === 'shell' ? 'claude' : agent, status: agent === 'shell' ? 'idle' : 'working', since: new Date().toISOString(),
        startedAt: new Date().toISOString(), title, terminal, branch: null, project: null, detail: agent === 'shell' ? null : 'Starting', command: agent });
      emit(put('sessions', sessions, sid));
    });
    return sid;
  }

  // A session's question closed after its answer was typed: it works on (the asking session runs its tests, as the
  // story had it).
  function answered(sid) {
    const items = chats.get(sid) || [];
    const pending = items.find((item) => item.kind === 'tool' && item.result === null);
    // The messages `send` held behind the question are typed in once it closes, in their order.
    const held = sessions.get(sid)?.queued || [];
    for (const one of held) chatPut(sid, { id: next('m'), kind: 'prompt', text: one.text, at: new Date().toISOString(), action: one.action });
    emit({ in: 'chat', session: sid }, setSession(sid, { queued: [], prompt: null, status: 'working', since: new Date().toISOString(), detail: sid === ASKING ? 'Running the payout tests' : null,
      activity: sid === ASKING ? 'pytest tests/test_payouts.py' : null, activitySince: new Date().toISOString() }));
    if (sid !== ASKING || options.still) return;
    later(2400, () => {
      if (!sessions.has(sid)) return;
      if (pending) {
        pending.result = { output: '5 passed, 1 failed\n\nFAILED tests/test_payouts.py::test_two_workers_run_once', failed: true, at: new Date().toISOString() };
        emit(chatPut(sid, pending), setSession(sid, { activity: null, activitySince: null }));
      }
      stream(sid, 'One test fails, and it’s the one that names the bug: `test_two_workers_run_once`. Moving the lock above the schedule read next.',
        () => emit(setSession(sid, { status: 'done', since: new Date().toISOString(), detail: null })));
    });
  }

  // What a value set from the page made of a setting (`set`): read back in place of the invented one.
  const setValues = new Map();

  // The node's settings (`settings`' result, as `NodeSettings` makes it), the project's for the site's folder.
  const POLICY = '- One agent owns each change through completion. Separate reviewers only for security, irreversible operations, or complex changes.\n'
    + '- Run affected tests while editing, then the full suite once before merging. Repeat only when new changes justify it.\n'
    + '- Parallelize independent implementation work. Serialize expensive builds and tests so workers don\'t compete for CPU.\n'
    + '- Fix material bugs. Cosmetic observations don\'t automatically become tasks or block delivery.\n'
    + '- Stop when the requested behavior works and relevant checks pass. No recursive audit loop without a concrete unresolved concern.';
  // Each setting's page rule, as `NodeSettings`' `page` says it (B10): what a page may set; the rest the terminal's, why.
  const PAGE_SETS = new Set(['projects_folder', 'node_max_sessions', 'load_threshold', 'merge_load_wait_min', 'node_heavy_slots', 'ignore_usage_limits', 'boost',
    'boost_load_threshold', 'boost_max_sessions', 'boost_max_workers', 'boost_heavy_slots', 'prompt_audit', 'prompt_audit_days', 'wait_alert_minutes', 'ai_summaries',
    'lead_model', 'lead_advisor', 'worker_advisor', 'lead_rotation', 'max_workers']);
  const PAGE_WHY = {
    lead_mail: 'it opens one project\'s lead to another\'s messages', policy: 'the rules every agent works under: a page\'s token would loosen its own',
    verifier_model: 'what reviews the work: a page\'s token would choose a weaker review of its own',
    security_audit_model: 'what audits sensitive work (a guard rail): a page\'s token would choose its own audit',
    keep_awake: 'whether the machine sleeps under the teams\' work, on battery too: a new setting is the terminal\'s',
    web_pairing: 'lasting pairings are turned on and off from a terminal',
    window_app: 'which program may pair as the window is named from a terminal',
  };
  const pageRule = (key) => (PAGE_SETS.has(key) ? { page: 'sets' } : key === 'web_acts' ? { page: 'lowersOnly', pageWhy: 'acting from the page is raised from a terminal' }
    : key === 'errands' ? { page: 'lowersOnly', pageWhy: 'errands are turned on from a terminal' }
    : key === 'show' ? { page: 'lowersOnly', pageWhy: 'showing sessions\' text is turned on from a terminal' }
    : { page: 'terminalOnly', pageWhy: PAGE_WHY[key] || 'a review rule\'s floor: a page\'s token would lower what holds its own merge' });
  function settingsResult(folder) {
    const at = (file) => `${HOME}/.vibeswitcher/${file}`;
    const workflow = `${SITE}/.vibeswitcher/workflow.md`;
    const row = (key, title, about, section, scope, form, home, invented, fallback, where, extra = {}) => {
      const value = setValues.has(key) ? (setValues.get(key) === 'default' ? fallback : setValues.get(key)) : invented;
      return {
      key, title, about, section, scope, form, home, choices: extra.choices || [], limits: extra.limits ?? null, value, default: fallback,
      isDefault: value === fallback, where, guardRail: !!extra.rail, note: extra.note ?? null, ...pageRule(key),
      };
    };
    const limits = (key, title, about, form, value, fallback, extra) => row(key, title, about, extra?.section || 'Machine-wide limits', 'node', form, 'limits', value, fallback, at('mac-limits.json'), extra);
    const boost = (key, title, about, form, value, fallback, extra) => row(key, title, about, 'Boost', 'node', form, 'preferences', value, fallback, at('settings.plist'), extra);
    const models = (key, title, about, form, value, fallback, extra) => row(key, title, about, extra?.section || 'Models', 'project', form, 'workflow', value, fallback, workflow, extra);
    const floor = (key, title, about, form, value, fallback, extra) => row(key, title, about, 'Review rules floor', 'project', form, 'floor', value, fallback, 'the session host\'s vault', extra);
    const node = [
      row('projects_folder', 'Projects folder', 'Where `vibeswitcher new-project` makes a project when --in names no other place.', 'General', 'node', 'folder', 'preferences', '~/dev', '~/dev', at('settings.plist'), { limits: 'a full path, or one under ~' }),
      row('web_acts', 'Act from the page', 'How far a page on this machine, its pairing confirmed in a terminal, may act as you: off (it reads and drafts), confirm (each act asks for your passkey), trust (each click acts as you). Raised from a terminal only.', 'General', 'node', 'choice', 'acting', 'trust', 'off', 'the session host\'s vault (acting from the page)', { choices: ['off', 'confirm', 'trust'], limits: 'off, confirm, trust' }),
      row('web_pairing', 'Keep pages paired', 'How long a page on this machine stays paired once you confirm it in a terminal: off (a reload, or 12 hours, ends it), or lasting (the browser you confirm it in keeps a key, and the node\'s address opens there again already paired, with no terminal step and with typing on, across reloads, restarts and updates, until `vibeswitcher web --revoke`). Lasting trades this: anything that can drive that browser profile types and acts as you on this node, as web_acts allows, until revoked. Turned on from a terminal only.', 'General', 'node', 'choice', 'pairing', 'lasting', 'off', 'the session host\'s vault (pages\' pairing)', { choices: ['off', 'lasting'], limits: 'off, lasting' }),
      row('window_app', 'The Mac window app that may pair', 'The cdhash of the Vibe Node app (the Mac\'s own window) that may ask to pair as this node\'s window: the Vibe Node app\'s build prints the exact command. Empty: no window can pair. A rebuilt app has a new cdhash, so it needs the command again. Set from a terminal only; each set asks your fingerprint.', 'General', 'node', 'text', 'windowApp', '', '', 'the session host\'s vault (the window app\'s cdhash)'),
      row('errands', 'Sessions may ask you', 'Whether a session on this node may ask you a question or show you text it made (errands, text only): off, or text. An answer goes to the asking session alone, as data, and approves nothing. Turned on from a terminal only.', 'General', 'node', 'choice', 'errands', 'off', 'off', 'the session host\'s vault (errands)', { choices: ['off', 'text'], limits: 'off, text' }),
      row('show', 'Sessions may show you text', 'Whether a session on this node may show you text it wrote, held on your pages for 30 minutes and never kept: off, or text. A worker or verifier never does; nothing you do is told to the session. Turned on from a terminal only.', 'General', 'node', 'choice', 'shows', 'off', 'off', 'the session host\'s vault (shows)', { choices: ['off', 'text'], limits: 'off, text' }),
      row('keep_awake', 'Keep the machine awake while a team works', 'Holds off the machine\'s idle sleep (not the display\'s) while a worker or verifier works or a lead merges: always, onPower (on battery a laptop is left to sleep), or never. The Mac\'s: on Linux it holds nothing.', 'General', 'node', 'choice', 'preferences', 'onPower', 'onPower', at('settings.plist'), { choices: ['always', 'onPower', 'never'], limits: 'always, onPower, never' }),
      limits('node_max_sessions', 'Team sessions on this node, at most', 'How many workers and verifiers, across every project, may run at once.', 'count', '10', '10', { limits: '1 to 99' }),
      limits('load_threshold', 'Merge test load limit', 'Above this load, merge tests wait. Sessions start at any load, and builds and tests wait for a slot. Default means twice the cores (24).', 'number', 'default', 'default', { limits: 'above 0' }),
      limits('merge_load_wait_min', 'Merge tests wait for a calm machine, at most (minutes)', 'Over the merge test load limit, merge tests wait this long for the load to drop, then run anyway and say so. 0: they wait their whole time limit, then the merge stops and the lead tries again. Default 20.', 'number', 'default', 'default', { limits: 'above 0' }),
      limits('node_heavy_slots', 'Test and build slots at once', 'How many builds and full test runs may run at once on this node.', 'count', '3', '2', { limits: '1 to 12' }),
      limits('ignore_usage_limits', 'Ignore usage limits', 'Leads keep starting work at any share of a Claude limit, instead of stopping at 80 %.', 'flag', 'off', 'off', { section: 'Usage limits', limits: 'on or off' }),
      boost('boost', 'Boost', 'Raises the machine-wide limits for more throughput. On a node Automatic acts as Off: it can\'t tell whether you\'re away.', 'choice', 'off', 'off', { choices: ['off', 'on', 'automatic'], limits: 'off, on, automatic' }),
      boost('boost_load_threshold', 'Merge test load limit while boosted', 'Above this load, merge tests wait while boosted. Sessions start at any load, and builds and tests wait for a slot.', 'number', '36', '36', { limits: 'above 0, at most 48' }),
      boost('boost_max_sessions', 'Team sessions while boosted, at most', 'How many workers and verifiers may run at once across every project while boosted.', 'count', '18', '18', { limits: '1 to 48' }),
      boost('boost_max_workers', 'Workers per project while boosted, at most', 'The most workers any one project may run at once while boosted.', 'count', '7', '7', { limits: '1 to 48' }),
      boost('boost_heavy_slots', 'Test and build slots while boosted', 'How many builds and full test runs may run at once while boosted.', 'count', '3', '3', { limits: '1 to 12' }),
      row('lead_mail', 'Let project leads message each other', 'Lets one project\'s lead send messages to another\'s (tell_lead).', 'Leads', 'node', 'flag', 'preferences', 'on', 'on', at('settings.plist'), { limits: 'on or off' }),
      row('restart_reopens_leads', 'Reopen leads after a restart', 'After the machine or the session host restarted, the node reopens each project\'s lead the restart ended by itself, in its same conversation, once the node is unlocked, with the old lead\'s waiting messages; a lead whose conversation can\'t be checked starts fresh, said in status. Off: status offers `vibeswitcher lead FOLDER --resume` instead.', 'Leads', 'node', 'flag', 'preferences', 'on', 'on', at('settings.plist'), { limits: 'on or off' }),
      row('prompt_audit', 'Remind me to run a prompt audit', 'Says in status when a project\'s lead should run /doctor prompt-audit: after the days below, or when its model changes.', 'Leads', 'node', 'flag', 'preferences', 'on', 'on', at('settings.plist'), { limits: 'on or off' }),
      row('prompt_audit_days', 'Days between prompt audits', 'How many days after a project\'s last prompt audit its reminder shows.', 'Leads', 'node', 'count', 'preferences', '14', '14', at('settings.plist'), { limits: '1 to 90' }),
      row('wait_alert_minutes', 'Say what waits on you after, minutes', 'How long a to-do, question or held change may wait on you before it counts as late: the page warms it, its tab\'s title and the project\'s row say so, it notifies you, and the lead is told to say it again.', 'Leads', 'node', 'count', 'preferences', '10', '10', at('settings.plist'), { limits: '1 to 240' }),
      row('ai_summaries', 'AI summaries', 'A small model (Haiku) writes one plain line of what each worker and verifier is doing, for the board; at most one an agent every 3 minutes.', 'Leads', 'node', 'flag', 'preferences', 'on', 'on', at('settings.plist'), { limits: 'on or off' }),
      row('policy', 'Working policy', 'The rules every project\'s lead, workers and verifiers get in their prompts; running leads are told when it changes.', 'Working policy', 'node', 'text', 'policy', POLICY, POLICY, at('policy.md'), { limits: 'at most 32000 characters' }),
    ];
    const project = folder === SITE ? [
      models('lead_model', 'The lead\'s model', 'The model the project\'s lead runs on (Opus in Fable\'s place while Fable is held back); from its next start.', 'model', 'fable', 'fable', { limits: 'a model\'s name as claude --model takes it' }),
      models('lead_advisor', 'The lead\'s advisor', 'The lead\'s advisor while it runs on Opus: fable, opus or none; from its next start.', 'choice', 'fable', 'fable', { choices: ['fable', 'opus', 'none'], limits: 'fable, opus, none' }),
      models('worker_advisor', 'Workers\' advisor', 'Every worker\'s advisor when its task sets none: none, fable or opus.', 'choice', 'none', 'none', { choices: ['none', 'fable', 'opus'], limits: 'none, fable, opus' }),
      models('verifier_model', 'Verifier\'s model', 'The model audits run on; default means another model than the workers\', at least as capable.', 'model', 'default', 'default', { limits: 'a model\'s name as claude --model takes it' }),
      models('security_audit_model', 'Security audits\' model', 'The model a sensitive or security audit runs on, whatever the verifier\'s model is.', 'model', 'mythos', 'mythos', { rail: true, limits: 'a model\'s name as claude --model takes it' }),
      models('lead_rotation', 'Start a fresh lead session', 'When the lead\'s session is started anew, so it keeps working with a clear context: daily, when its context is large, or never.', 'choice', 'context', 'context', { choices: ['daily', 'context', 'never'], limits: 'daily, context, never' }),
      models('max_workers', 'Workers at once, at most', 'How many workers the project\'s lead may run at once.', 'count', '4', '3', { section: 'Team', rail: true, limits: '1 to 99' }),
      floor('floor_sensitive_paths', 'Sensitive paths', 'Paths whose changes always count as sensitive; a lead can add to these, never remove them.', 'paths', '.claude/, .mcp.json, CLAUDE.md, AGENTS.md, .github/', 'none', { limits: 'globs, comma-separated; none for no paths' }),
      floor('floor_strict_paths', 'Strict paths', 'Paths whose changes get the strictest review; a lead can add to these, never remove them.', 'paths', 'none', 'none', { limits: 'globs, comma-separated; none for no paths' }),
      floor('floor_audit_finders', 'Audit finders, at least', 'The fewest independent checkers an audit may use in this project.', 'count', '1', '1', { limits: '1 to 3' }),
      floor('floor_merge_policy', 'Merge policy, at least', 'How much approval a merge needs at minimum, from automatic to asking you every time.', 'choice', 'ask_sensitive', 'auto', { choices: ['auto', 'ask_sensitive', 'ask_all'], limits: 'auto, ask_sensitive, ask_all' }),
      floor('floor_risk_lines', 'Risk lines, at most', 'A change bigger than this many lines counts as risky; 0 sets no floor, and the project\'s own limit applies.', 'count', '0', '0', { limits: '0 to 1000000' }),
      floor('floor_risk_model', 'Risk check\'s model pass', 'Keeps the model\'s second look at a change\'s risk switched on.', 'flag', 'off', 'off', { limits: 'on or off' }),
      floor('floor_audit_sample_percent', 'Audit sample, at least', 'The smallest share of finished work, in percent, that gets audited.', 'count', '10', '0', { limits: '0 to 100' }),
      floor('floor_verifier_different', 'Verifier never on the workers\' model', 'Keeps audits on a different model from the one the workers use.', 'flag', 'on', 'on', { limits: 'on or off' }),
      floor('floor_worker_model', 'Workers\' model', 'The model every worker starts on, unless its task names one; audits are then kept off it in place of Claude Code\'s default.', 'model', 'Claude Code\'s default', 'Claude Code\'s default', { limits: 'a model\'s name as claude --model takes it' }),
    ] : null;
    return {
      node: { root: at('').replace(/\/$/, ''), settings: node },
      project: project ? { project: SITE_PROJECT, root: SITE, settings: project } : null,
      leftOut: [
        { title: 'Also on battery (Boost)', why: 'a node runs on mains: it reads no battery' },
        { title: 'Notifications (banners, sound, reminders)', why: 'the page\'s own: This node\'s toggle, in each browser' },
      ],
      usage,
    };
  }

  // Who reads this node from the user's other devices (`readers.state`), as the mock keeps it: the state (`?readers=`),
  // the devices reading and the devices closed. The lines are the node's own: root's helper, from the trust file's
  // generation (7 here); the setup and update lines stand in for the endpoint's.
  const READER_STATES = ['on', 'not-set-up', 'off', 'operator', 'not-exact', 'custody', 'retired', 'needs-update', 'mac'];
  const TRUST = 'sudo -k /usr/local/libexec/vibeswitcher-trust';
  const readers = {
    state: READER_STATES.includes(options.readers) ? options.readers : 'on',
    reading: [{ id: 'nMacCNTRL11', name: 'studio.tail1234.ts.net', system: 'macos' }, { id: 'nPhoneCNTRL2', name: 'phone.tail1234.ts.net', system: 'ios' }],
    closed: [{ id: 'nTabletCNTRL3', name: 'tablet.tail1234.ts.net', system: 'android' }],
  };
  function readersNow() {
    const { state } = readers;
    if (state === 'mac') return { state };
    const closed = readers.closed.map((one) => ({ ...one, line: `${TRUST} --unblock ${one.id} --from 7` }));
    const setup = "sudo -k sh -c 'install -m 0755 vibeswitcher-endpoint /usr/local/libexec/ && /usr/local/libexec/vibeswitcher-endpoint-setup'";
    if (state === 'on') return { state, readers: readers.reading.map((one) => ({ ...one })), ...(closed.length ? { closed } : {}) };
    if (state === 'not-set-up') return { state, line: setup };
    const line = { off: `${TRUST} --reads on --from 7`, operator: 'sudo /usr/bin/tailscale set --operator=', retired: `${setup} --port 47833`,
      'needs-update': 'sudo -k /usr/local/libexec/vibeswitcher-endpoint-update 5b8e1d2a9c4f' }[state];
    return { state, ...(state === 'operator' ? { operator: 'deploy' } : {}), ...(line ? { line } : {}), ...(closed.length ? { closed } : {}) };
  }

  function handle(message) {
    const args = message.args || {};
    // A kind it doesn't list is refused as a node refuses it, whatever it could answer (`?older`'s starts).
    if (!KINDS.includes(message.kind)) return { ok: false, error: { code: 'unknown-kind', message: `this server doesn’t take ${message.kind}` } };
    // `?refuse=KIND,…`: the node's own refusal of each named kind, so the page's refused state can be seen.
    if (REFUSE.has(message.kind) && REFUSALS[message.kind]) return refused(REFUSALS[message.kind]);
    if (message.kind === 'answer') {
      // The node's words (`text`, with the card's `seen`); an older page's `answer`.
      args.answer = args.text ?? args.answer;
      const card = cards.get(args.card);
      if (!card) return { ok: false, error: { code: 'gone', message: 'That question is no longer on the board. Your answer wasn’t sent.' } };
      if (!card.open) return refused(card.question.state === 'autoDecided'
        ? `The timer had run out: the lead went ahead with ‘${card.question.answer}’. Your answer reached it as a note.`
        : `Already answered: ${card.question.answer}. Your new answer wasn’t sent.`);
      closeCard(card, 'answered', { state: 'answered', answer: args.answer, answeredVersion: card.question.version });
      // The conversation's record of it, not read by the lead until its next step (the node's `delivered`).
      const board = boards.get(SITE_PROJECT);
      const entry = { id: card.question.id, card: card.id, version: card.question.version, state: 'answered', text: card.question.text, answer: args.answer, proposal: null, why: null, reworded: false, task: card.question.task, at: new Date().toISOString(), delivered: null, replaceable: card.kind === 'question' };
      board.answered = [...(board.answered || []).filter((one) => one.id !== entry.id), entry];
      emit(put('boards', boards, SITE_PROJECT));
      later(25000, () => { entry.delivered = new Date().toISOString(); entry.replaceable = false; emit(put('boards', boards, SITE_PROJECT)); });
      if (card.kind === 'approval' && args.answer.startsWith('Approve')) {
        emit(setTask('cleanup-ended-folders', { status: 'done', since: new Date().toISOString(), merged: { commit: COMMIT.slice(0, 7), at: new Date().toISOString(), tested: true } }));
        later(700, () => stream(LEAD, 'Approved and merged: the clean-up is on landing-base.'));
      } else {
        later(700, () => stream(LEAD, `Got it: ${args.answer}. I’ll plan the rest around that.`));
      }
      return { ok: true, result: { card: card.id, state: 'answered' } };
    }
    // Changing an answer the lead hasn't read (`answer.replace`), and the user's messages to the lead (`tell`, and
    // `tell.retract` while unread).
    if (message.kind === 'answer.replace') {
      const board = boards.get(SITE_PROJECT);
      const entry = (board.answered || []).find((one) => one.card === args.card);
      if (!entry) return { ok: false, error: { code: 'gone', message: 'That answer isn’t on the board.' } };
      if (entry.delivered) return { ok: false, error: { code: 'delivered', message: 'The lead has read that answer already.' } };
      entry.answer = args.text;
      emit(put('boards', boards, SITE_PROJECT));
      return { ok: true, result: { outcome: 'replaced', card: args.card } };
    }
    if (message.kind === 'tell') {
      const lead = leads.get(SITE_PROJECT);
      const told = { action: message.action, at: new Date().toISOString(), delivered: null };
      lead.told = [...(lead.told || []), told];
      emit(put('leads', leads, SITE_PROJECT));
      later(20000, () => { if (lead.told.includes(told)) { told.delivered = new Date().toISOString(); emit(put('leads', leads, SITE_PROJECT)); } });
      return { ok: true, result: { project: SITE_PROJECT, session: LEAD } };
    }
    if (message.kind === 'tell.retract') {
      const lead = leads.get(SITE_PROJECT);
      const told = (lead.told || []).find((one) => one.action === args.action);
      if (!told) return { ok: false, error: { code: 'gone', message: 'That message was taken back already, or isn’t known.' } };
      if (told.delivered) return { ok: false, error: { code: 'delivered', message: 'The lead has read it already.' } };
      lead.told = lead.told.filter((one) => one !== told);
      emit(put('leads', leads, SITE_PROJECT));
      return { ok: true, result: { retracted: true } };
    }
    if (message.kind === 'hold') {
      const card = cards.get(args.card);
      if (!card?.open) return refused('The timer had run out: the lead went ahead. It waits for nothing now.');
      card.question.decideBy = null;
      emit(put('cards', cards, card.id));
      return { ok: true, result: { card: card.id, held: true } };
    }
    // The node's logs (`logs`, as `NodeLogs.read`): the server's and the host's, or the session log, each line masked by
    // the node (a secret shows as •••), at most `lines` of them, newest last.
    if (message.kind === 'logs') {
      const count = args.lines ?? 200;
      if (!Number.isInteger(count) || count < 1 || count > 500) return badArgs('logs’ lines is from 1 to 500');
      const stamp = (minutes) => new Date(Date.now() - minutes * 60000).toISOString().replace(/\.\d+Z$/, 'Z');
      const lines = args.sessions
        ? [`${stamp(52)} session e91d05a3 started for the user in ~/projects/example-api (pts/7)`, `${stamp(40)} session 3f6b8c21 started for the user in ~/projects/example-payouts (pts/8)`,
          `${stamp(31)} session a47e9d05 ended: exit 0 after 26m`, `${stamp(12)} session 0d5c3e88 env DATABASE_URL=••• kept from its preset`, `${stamp(2)} session 3f6b8c21 resized to 160×48`]
        : [`${stamp(95)} vibeswitcher-node: listening on 127.0.0.1:8790 (the page) and the node's socket`, `${stamp(94)} host: welcomed the server (build 4ee11d5b)`,
          `${stamp(60)} lead example-site: started, its base landing-base`, `${stamp(33)} hook: Authorization: Bearer ••• in a tool's output, masked`,
          `${stamp(20)} cards: a question from the site's lead (blocking)`, `${stamp(4)} web: a page paired on this machine, acting`];
      return { ok: true, result: { log: args.sessions ? 'sessions' : 'node', lines: lines.slice(-count), cut: 0, why: null } };
    }
    // The cards (`questions`): with `card` alone one card whole; with `part` that part of its bytes, as
    // `Requests.cardPart` gives it (an `?older` node takes no part: it gives the card whole, as before parts).
    if (message.kind === 'questions') {
      if (args.card === undefined) return { ok: true, result: { cards: clone(cards).filter((card) => card.open), more: 0 } };
      const full = wholeCards.get(args.card) || cards.get(args.card);
      if (args.part === undefined || options.older) return { ok: true, result: { cards: full ? [structuredClone(full)] : [], more: 0 } };
      if (!full) return { ok: false, error: { code: 'gone', message: `no card ${args.card}` } };
      if (!Number.isInteger(args.part) || args.part < 0) return badArgs('questions’ part is a part’s number from 0');
      if (args.part > 0 && !args.version) return badArgs('questions with a part after the first needs the version the first part gave');
      // `?large=changing`: a draft left on it between its parts, every time.
      if (options.large === 'changing' && args.part > 0 && full.id === CARD_LONG) full.draft = { text: `Draft ${++longChanges}`, version: longChanges, at: new Date().toISOString(), action: 'mock-draft' };
      const bytes = new TextEncoder().encode(JSON.stringify(full));
      return sha256(bytes).then((hashed) => {
        const version = hashed ?? `mock-${bytes.length}-${longChanges}`;
        if (args.version && args.version !== version) return { ok: false, error: { code: 'changed', message: 'the card changed while it was being read: read it again from its first part' } };
        const parts = Math.max(1, Math.ceil(bytes.length / PART_BYTES));
        if (args.part >= parts) return badArgs(`the card has ${parts} parts, from 0: not ${args.part}`);
        const data = base64(bytes.subarray(args.part * PART_BYTES, (args.part + 1) * PART_BYTES));
        const answer = { ok: true, result: { part: { card: full.id, version, part: args.part, parts, bytes: bytes.length, data } } };
        // `?slow`: each part a moment, so the card's loading line can be seen.
        return options.slow ? new Promise((resolve) => later(1500, () => resolve(answer))) : answer;
      });
    }
    // A session's own question answered (`session.reply`, as `Requests.replySession`): the question on its screen read
    // again, refused unless it is the one the page was shown; then the keys typed, and the question closes a moment
    // after the reply, as the node's next read of the screen finds it gone.
    if (message.kind === 'session.reply') {
      const several = args.choices !== undefined;
      if (several) {
        if (args.choice !== undefined) return badArgs('session.reply takes choice or choices, not both');
        if (!Array.isArray(args.choices) || !args.choices.every(Number.isInteger)) return badArgs('session.reply’s choices are a list of options’ numbers from 1');
        if (!args.choices.length) return badArgs('session.reply’s choices name no option: tick at least one');
        if (args.choices.length > 32) return badArgs('session.reply takes at most 32 choices');
        const low = args.choices.find((n) => n < 1);
        if (low !== undefined) return badArgs(`session.reply’s choices are options’ numbers from 1, not ${low}`);
        const twice = args.choices.find((n, i) => args.choices.indexOf(n) !== i);
        if (twice !== undefined) return badArgs(`session.reply’s choices name option ${twice} twice`);
      } else if (!Number.isInteger(args.choice) || args.choice < 1) return badArgs('session.reply needs choice, an option’s number from 1');
      const text = typeof args.text === 'string' && args.text.trim() ? args.text : null;
      const found = hostedSession(args.session, 'session.reply');
      if (found.refusal) return found.refusal;
      const target = found.session;
      const short = target.id.slice(6, 14);
      const no = (why) => refused(`session ${short}: ${why}`);
      const menu = target.prompt;
      if (!menu) return no('no question is open on its screen');
      if (args.question != null && args.question !== menu.question) return no('the question on its screen isn’t the one you were shown; it asks now: ' + menu.question);
      if (args.options != null && JSON.stringify(args.options) !== JSON.stringify(menu.options)) {
        return no('its options aren’t the ones you were shown; they are now: ' + menu.options.map((option, index) => `${index + 1}. ${option}`).join('; '));
      }
      if (several) {
        // As `SessionReplyTicks.plan`: only the options it offers, words only for its free-text row.
        if (!menu.multiSelect) return no('its question takes one choice, not several: answer it with choice');
        const count = menu.options.length;
        if (args.choices.length > count) return no(`its question has ${count} options: ${args.choices.length} choices are more than it offers`);
        const past = args.choices.find((n) => n > count);
        if (past !== undefined) return no(`its question has ${count} options, not ${past}`);
        const ticked = [...args.choices].sort((a, b) => a - b).map((n) => n - 1);
        const writing = ticked.filter((index) => (menu.text || []).includes(index));
        if (writing.length && !text) return no(`option ${writing[0] + 1} takes your words: give them with the choices`);
        if (!writing.length && text) return no('none of the options chosen takes words');
        later(250, () => answered(target.id));
        return { ok: true, result: { session: target.id, terminal: target.terminal, choices: ticked.map((index) => index + 1),
          options: ticked.map((index) => (writing.includes(index) ? text : menu.options[index])), question: menu.question } };
      }
      if (menu.multiSelect) return no('its question takes several ticks: give them as choices');
      const index = args.choice - 1;
      if (index >= menu.options.length) return no(`its question has ${menu.options.length} options, not ${args.choice}`);
      if (menu.descriptions?.[index] != null && options.toggle) {
        return no(`option ${args.choice} is a setting toggled with Space (${menu.options[index]}): set it in the session’s terminal, or choose its Continue`);
      }
      const takes = (menu.text || []).includes(index);
      if (takes && !text) return no(`option ${args.choice} takes your words: give them after the choice`);
      if (!takes && text) return no(`option ${args.choice} takes no words (${menu.options[index]})`);
      later(250, () => answered(target.id));
      return { ok: true, result: { session: target.id, terminal: target.terminal, choice: args.choice, option: menu.options[index], question: menu.question } };
    }
    // A session started (`session.new`, as `Requests.newSession`): listed a moment after the reply, as the host tells.
    if (message.kind === 'session.new') {
      const folder = args.folder;
      if (typeof folder !== 'string' || !folder.startsWith('/')) return badArgs('session.new needs folder, an absolute path');
      const name = args.preset || null;
      if (name && args.agent != null) return badArgs('session.new takes agent or preset, not both');
      if (name && !args.digest) return badArgs('session.new with a preset needs its digest, as `session.presets` gave it');
      const agent = args.agent || 'claude';
      if (!['claude', 'codex', 'shell'].includes(agent)) return badArgs(`session.new’s agent is claude, codex or shell, not ${agent}`);
      if (args.model && agent === 'shell') return badArgs('a shell takes no model');
      if (!FOLDERS.includes(folder.replace(/\/+$/, '')) && !nodeFolder(folder.replace(/\/+$/, ''))) return refused(`${folder} isn’t a folder`);
      let started = { name: agent === 'shell' ? 'Shell' : agent === 'codex' ? 'Codex' : 'Claude', kind: agent };
      if (name) {
        const preset = presetsFor(folder).find((one) => one.name === name);
        if (!preset) return refused(`no preset ${name} for ${folder} (\`vibeswitcher presets ${shellWord(folder)}\` lists them)`);
        if (preset.refused) return refused(`preset ${name} can’t start here: ${preset.refused}`);
        if (preset.digest !== args.digest) return refused(`preset ${name} changed since it was shown (or the node’s server restarted since): nothing started; run the command again to see it as it is now`);
        if (args.model && preset.kind === 'shell') return refused(`preset ${name} starts a shell, which takes no model`);
        started = preset;
      }
      const kind = started.kind;
      if (kind === 'codex') return refused('no codex for this node');
      const sid = startSession(folder, kind, null);
      return { ok: true, result: { session: sid, terminal: sessionTerminal(sid), agent: kind, folder, model: args.model || null, preset: name ? started.name : null } };
    }
    // The restart's offer answered (`session.reopen`, as `Requests.reopenSessions`): all, the chosen ones, or put away.
    if (message.kind === 'session.reopen') {
      const offered = node.reopenOffer?.sessions || [];
      if (!offered.length) return { ok: false, error: { code: 'gone', message: 'no session host restart left sessions of yours to reopen' } };
      if (args.forget === true) {
        node.reopenOffer = null;
        emit({ in: 'node', id: 'local', value: node });
        return { ok: true, result: { forgotten: offered.length } };
      }
      const wanted = args.all === true ? offered : offered.filter((one) => (args.sessions || []).includes(one.session));
      if (!wanted.length) return badArgs('session.reopen needs all, sessions or forget');
      const left = offered.filter((one) => !wanted.includes(one));
      node.reopenOffer = left.length ? { ...node.reopenOffer, sessions: left } : null;
      const reopened = wanted.map((one) => {
        const folder = `${HOME}/projects/${one.project}`;
        const sid = startSession(folder, one.agent, one.name);
        return { was: one.session, folder, conversation: crypto.randomUUID(), session: sid, terminal: sessionTerminal(sid) };
      });
      emit({ in: 'node', id: 'local', value: node });
      return { ok: true, result: { reopened, refused: [] } };
    }
    // A project's prompt-audit reminder snoozed a week, turned off or back on (`prompt-audit`, as `Requests.promptAudit`).
    if (message.kind === 'prompt-audit') {
      if (typeof args.folder !== 'string' || !args.folder.startsWith('/')) return badArgs('prompt-audit needs folder, an absolute path');
      if (!['snooze', 'off', 'on'].includes(args.do)) return badArgs(`prompt-audit's do is snooze, off or on, not ${args.do}`);
      const root = args.folder.replace(/\/+$/, '');
      node.promptAudits = (node.promptAudits || []).filter((one) => one.folder !== root);
      emit({ in: 'node', id: 'local', value: node });
      return { ok: true, result: { project: root.split('/').pop(), root, do: args.do, until: args.do === 'snooze' ? soon(7 * 86400) : null } };
    }
    // An ended session started again in its conversation (`session.resume`, as `Requests.resumeSession`).
    if (message.kind === 'session.resume') {
      const given = String(args.session || '').trim().toLowerCase();
      if (!given) return badArgs('session.resume needs session');
      const bare = given.startsWith('local:') ? given.slice(6) : given;
      const matching = bare.length >= 4 ? node.ended.filter((entry) => entry.session.slice(6).startsWith(bare)) : [];
      if (matching.length !== 1) {
        return matching.length ? badArgs(`${matching.length} ended sessions start with ${given}: give more of its id`)
          : { ok: false, error: { code: 'gone', message: `no ended session ${given} of yours to resume (\`vibeswitcher resume\` lists them)` } };
      }
      const entry = matching[0];
      if (!entry.conversation) return { ok: true, result: { reopened: [], refused: [{ was: entry.session, folder: entry.folder, why: 'its conversation id wasn’t recorded: nothing to resume' }] } };
      node.ended = node.ended.filter((one) => one !== entry);
      const sid = startSession(entry.folder, 'claude', entry.name);
      emit({ in: 'node', id: 'local', value: node });
      return { ok: true, result: { reopened: [{ was: entry.session, folder: entry.folder, conversation: entry.conversation, session: sid, terminal: sessionTerminal(sid) }], refused: [] } };
    }
    // A project's lead started in its folder (`lead`, as `Requests.lead` and `LeadEngine.startLead`): the running one
    // shown; a folder in no repository, or one with no commit, refused with the engine's words.
    if (message.kind === 'lead') {
      // `~` is the node's home, as `RequestArguments.folder` reads it (F1).
      const folder = typeof args.folder === 'string' ? args.folder.replace(/\/+$/, '').replace(/^~(?=\/|$)/, HOME) : '';
      if (!folder.startsWith('/')) return badArgs('lead needs folder, a full path (/… or ~/…)');
      // ~/projects/x on a fresh node: no repository, off the allow-list: what it needs, with the terminal's command (F2,
      // F7); a page's add returns with the passkey.
      if (folder === FIRST && !leads.has(FIRST_PROJECT)) {
        if (args.allow) return { ok: false, error: { code: 'refused', message: 'a folder is added to the project allow-list in a terminal: vibeswitcher lead ~/projects/x --init --allow' } };
        return { ok: true, result: { happened: 'needs', session: null, program: null, command: 'vibeswitcher lead ~/projects/x --init --allow',
          notes: ['~/projects/x isn’t a git repository yet: a lead needs one; sessions start only in folders on the project allow-list (~/.vibeswitcher/v2/projects). In a terminal, `vibeswitcher lead ~/projects/x --init --allow` makes its first commit, adds it to the allow-list and starts the lead'] } };
      }
      const known = [...leads.values()].find((lead) => folder === lead.root || folder.startsWith(lead.root + '/'));
      const running = known && sessions.has(known.session) ? known : null;
      // After a restart (`?first=afterrestart`): a reopen with no conversation kept is refused as the node refuses it, and
      // a start while the first look's card is open is refused in the page's words (`FirstLookOwed.words(onPage:)`).
      if (!running && known?.endedByRestart && args.resume && !known.resumable) {
        return refused(`the node kept no conversation for the lead of ${known.root.split('/').pop()} that the restart ended (its hooks never named its transcript): \`vibeswitcher lead ${shellWord(known.root)}\` starts a fresh lead`);
      }
      const holding = [...cards.values()].filter((card) => card.open && card.kind === 'config' && card.root === known?.root);
      if (options.first === 'afterrestart' && !running && known && holding.length) {
        return refused(`${known.root.split('/').pop()}'s first look waits on you (${holding.reduce((n, card) => n + (card.config?.items?.length || 0), 0)} things its config holds): ${holding.every((card) => card.config?.pageMayAccept === true) ? 'its cards are on this page, and Accept and start there accepts them and starts the lead in one click' : 'its cards are on this page, each with its Accept, or its terminal line where this page can’t accept it; start the lead again once they are accepted'}`);
      }
      // A lead that runs without its role (`LeadStart.decide`'s askToReplace): shown, nothing started, unless asked to
      // replace it.
      if (running && running.bound !== running.session && !args.replace) {
        const notes = [`the lead of ${running.root.split('/').pop()} runs (session ${running.session.slice(6, 14)}) without its role, so its tools are off: nothing was started; \`vibeswitcher lead ${shellWord(running.root)} --replace\` starts a new lead, which takes the role, reads its last turns and gets what waited for it`];
        if (args.goal) notes.push('the goal wasn’t held: a lead without its role gets nothing; give it again with --replace');
        return { ok: true, result: { happened: 'shown', session: running.session, program: null, notes } };
      }
      if (running && running.bound === running.session) {
        const notes = args.goal ? ['the goal is held for the running lead until it can be delivered'] : [];
        if (args.takeHead) notes.push('--take-head takes the base branch as it is only when a lead starts: the running lead’s stays as recorded (`vibeswitcher base accept` takes it)');
        return { ok: true, result: { happened: 'shown', session: running.session, program: null, notes } };
      }
      const root = known?.root || REPOSITORIES.find((repo) => folder === repo || folder.startsWith(repo + '/'));
      if (!root) return refused(`${folder} isn’t in a git repository: a lead needs one (git init, and a first commit; \`vibeswitcher lead FOLDER --init\` makes them)`);
      if (root === NOTES) return refused(`${root} has no commits yet: workers branch from a commit; make one (git add, git commit), then start the lead`);
      // A moved base: taken as it is with takeHead (its card settled), else kept checked and said.
      const moved = [...cards.values()].find((card) => card.kind === 'base' && card.open && card.root === root);
      const notes = [];
      if (moved && args.takeHead) {
        moved.open = false;
        moved.closed = new Date().toISOString();
        later(150, () => emit(put('cards', cards, moved.id)));
      } else if (moved) {
        notes.push(`${moved.base.branch} moved since the lead last left it (${moved.base.from.slice(0, 8)} to ${moved.base.to.slice(0, 8)}), not through its merges: kept checked, so merges stay refused until \`vibeswitcher base accept\`; \`--take-head\` takes it as it is`);
      }
      const sid = id(Math.random().toString(16).slice(2, 10).padEnd(8, '0'));
      const project = known?.project || `local:project:${Math.random().toString(36).slice(2, 14)}`;
      later(200, () => {
        if (running) emit(setSession(running.session, { role: null, lead: null }));
        add(sid, { cwd: root, role: 'lead', lead: project, status: 'working', since: new Date().toISOString(), startedAt: new Date().toISOString(),
          title: args.goal || null, detail: 'Reading the project’s records', project });
        leads.set(project, { ...(known || { named: null, held: 0, reportsWaiting: 0, notice: null, looks: 0, questions: { open: 0, blocking: 0 }, cards: [], told: [], push: null }),
          project, root, session: sid, bound: sid, replaced: running ? [running.session] : [], starting: false, lastStart: 'started', lastStartAt: new Date().toISOString() });
        emit(put('sessions', sessions, sid), put('leads', leads, project));
      });
      return { ok: true, result: { happened: 'started', session: sid, program: `${HOME}/.local/bin/claude`, notes } };
    }
    // A new project (`project.new`, as `Requests.newProject` and `ProjectMaker.make`): the name by the app's rules, where
    // the projects folder (~/projects here) or a real folder in it, nothing there by its folder name; made, a moment
    // later its lead's session and the project are listed. A refusal is a result: `made` false, its reason, the node's
    // sentence. `?slow`: the node takes a few seconds, as a first commit of a big folder would.
    if (message.kind === 'project.new') {
      const name = typeof args.name === 'string' ? args.name.trim() : '';
      if (!name) return badArgs('project.new needs name, the project’s name');
      const not = (reason, said) => ({ ok: true, result: { made: false, name: null, folder: null, commit: null, lead: null, session: null, refused: reason, said, notes: [] } });
      const folderName = name.split(/\s+/).filter(Boolean).join('-').toLowerCase();
      // eslint-disable-next-line no-control-regex
      if (/[\u0000-\u001f\u007f-\u009f\u2028\u2029]|\p{Cf}|\p{Default_Ignorable_Code_Point}|\u2800/u.test(name) || [...name].length > 100) return not('name', 'A project name can’t hold a control or invisible character.');
      if (/[/:]/.test(folderName)) return not('name', 'A folder name can’t contain “/” or “:”.');
      if (!/[\p{L}\p{N}]/u.test(folderName)) return not('name', 'A project name needs at least one letter or number.');
      if (folderName.startsWith('.')) return not('name', 'A folder name can’t start with “.”: the folder would be hidden.');
      const root = `${HOME}/projects`;
      const typed = typeof args.location === 'string' ? args.location.trim().replace(/\/+$/, '') : '';
      const where = typed || root;
      if (where.slice(root.length).split('/').some((part) => part.startsWith('.') && part !== '.' && part !== '..') && where.startsWith(root + '/')) {
        return not('hidden', 'A hidden folder isn’t a project’s place.');
      }
      if (where.split('/').some((part) => part === '.' || part === '..') || !(where === root || where.startsWith(root + '/'))) {
        return not('outside', `A project from here is made in your projects folder, ~/projects, or a folder inside it; ${where.replace(HOME, '~')} isn’t.`);
      }
      if (where !== root && !FOLDERS.includes(where)) return not('location', `${where.replace(HOME, '~')} isn’t there.`);
      const folder = `${where}/${folderName}`;
      if (FOLDERS.includes(folder) || [...leads.values()].some((lead) => lead.root === folder)) {
        return not('exists', `There’s already a folder named “${folderName}” in ${where.replace(HOME, '~')}.`);
      }
      FOLDERS.push(folder);
      REPOSITORIES.push(folder);
      const sid = id(Math.random().toString(16).slice(2, 10).padEnd(8, '0'));
      const project = `local:project:${Math.random().toString(36).slice(2, 14)}`;
      const wait = options.slow ? 2600 : 600;
      return new Promise((resolve) => later(wait, () => {
        resolve({ ok: true, result: { made: true, name, folder, commit: Array.from({ length: 40 }, (_, at) => '0123456789abcdef'[(at * 7 + name.length) % 16]).join(''),
          lead: 'started', session: sid, refused: null, said: `“${name}” is made in ${folder.replace(HOME, '~')}, with its git repository and first commit; its lead started.`, notes: [] } });
        later(400, () => {
          add(sid, { cwd: folder, role: 'lead', lead: project, status: 'working', since: new Date().toISOString(), startedAt: new Date().toISOString(),
            title: typeof args.goal === 'string' && args.goal.trim() ? args.goal.trim() : null, detail: 'Reading the project’s records', project });
          leads.set(project, { named: null, held: 0, reportsWaiting: 0, notice: null, looks: 0, questions: { open: 0, blocking: 0 }, cards: [], told: [], push: null,
            project, root: folder, session: sid, bound: sid, replaced: [], starting: false, lastStart: 'started', lastStartAt: new Date().toISOString() });
          emit(put('sessions', sessions, sid), put('leads', leads, project));
        });
      }));
    }
    if (message.kind === 'send') {
      const target = sessions.get(args.session);
      if (!target) return { ok: false, error: { code: 'gone', message: 'That session has ended.' } };
      if (!target.hosted) return refused('It runs in another terminal: it can be read here, not typed into.');
      // Images by their paths on the node, checked as `SessionSend` checks them: absolute, an image Claude Code reads,
      // a file there (this machine's are under its folders, and none is called missing).
      const images = Array.isArray(args.images) ? args.images : [];
      if (!String(args.text || '').trim() && !images.length) return badArgs('send needs text or images');
      if (images.length > 10) return badArgs('at most 10 images a message');
      for (const path of images) {
        if (!String(path).startsWith('/')) return badArgs(`an image is given by its absolute path, not ${path}`);
        if (!/\.(png|jpe?g|gif|webp)$/i.test(path)) return badArgs(`${path} isn’t an image Claude Code reads (png, jpg, jpeg, gif, webp)`);
        if (!path.startsWith(HOME + '/') || /missing/i.test(path)) return refused(`no image file ${path}`);
      }
      emit(chatPut(args.session, { id: next('m'), kind: 'prompt', text: [args.text, ...images.map((path) => `[${path.split('/').pop()}]`)].filter(Boolean).join('\n'), at: new Date().toISOString(), action: message.action }),
        setSession(args.session, { status: 'working', since: new Date().toISOString() }));
      later(900, () => stream(args.session, 'On it. (This is the mock node: a real session’s reply would stream in here from its transcript.)', () => {
        if (args.session === LEAD) emit(...refreshLead('done'));
        else emit(setSession(args.session, { status: 'done', since: new Date().toISOString() }));
      }));
      // What was done, in the node's words (`when`, `said`): Claude Code has no queue for after the turn.
      const when = args.when || (args.now ? 'now' : 'step');
      const said = when === 'after' && target.agent !== 'codex' ? 'Claude Code has no key for after this turn: sent at its next step.' : null;
      return { ok: true, result: { session: args.session, when: said ? 'step' : when, ...(said ? { said } : {}) } };
    }
    if (message.kind === 'session.draft' || message.kind === 'session.draft.clear') {
      const target = sessions.get(args.session);
      if (!target) return { ok: false, error: { code: 'gone', message: 'That session has ended.' } };
      if (!target.hosted) return refused('That session runs in a terminal of yours: VibeSwitcher only types into the sessions it started.');
      const drafted = message.kind === 'session.draft' ? { text: args.text, images: args.images || [], at: new Date().toISOString(), action: message.action } : null;
      emit(setSession(args.session, { draft: drafted }));
      return { ok: true, result: { session: args.session } };
    }
    // The composer's lane: what `/` and `@` complete to, a pasted image's parts, and the launch presets.
    if (message.kind === 'session.complete') {
      const query = String(args.query || '').toLowerCase();
      const items = args.kind === 'slash'
        ? [['compact', 'Summarize the conversation to free context'], ['clear', 'Start a new conversation'], ['model', 'Switch model'],
          ['review', 'Review the current changes'], ['deploy', 'Ship it to staging'], ['context', 'Show what fills the context']]
          .filter(([name]) => name.includes(query)).map(([name, note]) => ({ insert: `/${name} `, title: `/${name}`, subtitle: note }))
        : ['payouts/worker.py', 'payouts/schedule.py', 'tests/test_payouts.py', 'README.md', 'docs/regions.md']
          .filter((path) => path.toLowerCase().includes(query)).map((path) => ({ insert: `@${path} `, title: path.split('/').pop(), subtitle: path }));
      return { ok: true, result: { items } };
    }
    if (message.kind === 'session.attach') {
      if (args.part + 1 < args.parts) return { ok: true, result: { session: args.session, received: args.part + 1 } };
      const ext = { 'image/jpeg': 'jpg', 'image/gif': 'gif', 'image/webp': 'webp' }[args.type] || 'png';
      return { ok: true, result: { session: args.session, received: args.parts, path: `${HOME}/.vibeswitcher/attachments/pasted-mock-${next('i').replace(/\W/g, '')}.${ext}` } };
    }
    // The inspector's tokens and cost, and a chat's image bytes (2026-11-21).
    if (message.kind === 'session.usage') {
      const turn = (id, input, cached, output, cost) => ({ id, at: ago(140), partial: false, tokens: { input, cached, output }, cost });
      return { ok: true, result: { turns: [turn('t1', 182_400, 171_000, 3_900, 0.41), turn('t2', 96_200, 90_100, 1_250, 0.18)], count: 2, partial: false,
        tokens: { input: 278_600, cached: 261_100, output: 5_150 }, cost: 0.59, costPartial: false } };
    }
    // The Statistics window (`stats`): the Mac's words, made up.
    if (message.kind === 'stats') {
      const range = ['today', 'week', 'month'].includes(args.range) ? args.range : 'week';
      const n = { today: 1, week: 7, month: 30 }[range];
      const fig = (label, value, detail = null, more = {}) => ({ label, value, detail, help: null, meter: null, trend: [], ...more });
      const days = Array.from({ length: n }, (_, i) => (i % 5 === 3
        ? { label: `day ${i + 1}`, value: null, text: 'not counted' }
        : { label: `day ${i + 1}`, value: 1200 + ((i * 937) % 2900), text: `${((1200 + ((i * 937) % 2900)) / 1000).toFixed(1)} an hour` }));
      const figure = (label, value, detail, help) => fig(label, value, detail, { help });
      return { ok: true, result: {
        range, title: { today: 'Today', week: '7 days', month: '30 days' }[range], span: range === 'today' ? 'Today' : `The last ${n} days`,
        mac: [
          fig('Load', 'median 6.2 · p90 14 · max 31', '12 min at 24 or more, 0 min at 36 or more · 24 cores'),
          fig('Freezes per hour', '0.4', `${3 * n} freezes in ${8 * n} h counted`, { help: 'Times the main thread stopped answering for 2 s or more, an hour', trend: days }),
          fig('Boost hours', `${2 * n} h`, 'off now'),
          fig('Merges per hour', '0.31', `${4 * n} landed of ${5 * n} merge runs`),
          fig('Claude weekly', '42%', 'on pace · resets Monday at 9:00 AM', { meter: { used: 420, elapsed: 520, reached: false } }),
          fig('Claude 5-hour', '81%', 'ahead of pace', { meter: { used: 810, elapsed: 600, reached: false } }),
          fig('Codex usage', 'Not recorded'),
        ],
        columns: ['Merged', 'Abandoned', 'Audits · rounds', 'Flakes', 'Worker hours', 'Cost', 'Codex share', 'Median to merge'],
        projects: [
          { id: SITE, name: 'example-site', note: null, cells: [String(3 * n), '1', `${2 * n} · ${3 * n}`, '2', `${(4.5 * n).toFixed(1)} h`, `$${(11.2 * n).toFixed(2)}`, '12%', '2.4 h'] },
          { id: API, name: 'example-api', note: 'no archive: archived tasks not counted', cells: [String(n), '0', `${n} · ${n}`, 'Not recorded', `${(1.5 * n).toFixed(1)} h`, `≥ $${(3.1 * n).toFixed(2)}`, '–', '1.1 h'] },
        ],
        total: { id: 'total', name: 'Total', note: null, cells: [String(4 * n), '1', `${3 * n} · ${4 * n}`, '2', `${6 * n} h`, `≥ $${(14.3 * n).toFixed(2)}`, '9%', '2 h'] },
        quality: {
          sections: [
            { title: 'Quality', figures: [figure('First-audit pass rate', '67%', 'of 9 audited merges', 'The share of audited merges that passed their first audit.'), figure('Important findings per audited merge', '0.8', null, null)] },
            { title: 'Autonomy', figures: [figure('Needed nobody', '58%', 'no question, no lead message after start, no re-roll', null), figure('Questions per merge', '0.42', null, null)] },
            { title: 'Where time goes', figures: [figure('Median to merge', '2 h', null, null), figure('Waiting on you per merge', '3 min', null, null)] },
            { title: 'Cost', figures: [figure('Cost per merged task', '$3.58', 'worker and verifier', null)] },
          ],
          columns: ['Merged', 'First audit', 'Rounds to pass', 'Important / audited', 'First-try merge', 'Questions / task', 'Needed nobody', 'Median to merge', 'Cost / task'],
          columnHelp: [], modelsNote: null,
          breakdown: [
            { name: 'Claude', model: false, cells: ['24', '70%', '1.4', '0.7', '80%', '0.4', '60%', '2 h', '$3.80'] },
            { name: 'claude-opus-5-5', model: true, cells: ['20', '72%', '1.3', '0.6', '82%', '0.4', '62%', '1.9 h', '$4.10'] },
            { name: 'Codex', model: false, cells: ['4', '50%', '2', '1.2', '60%', '0.5', '50%', '2.6 h', '$1.90'] },
          ],
          trend: ['Sep 29', 'Oct 6', 'Oct 13', 'Oct 20', 'Oct 27', 'Nov 3', 'Nov 10', 'Nov 17'].map((label, i) => ({ label, merged: 3 + i * 2, passRate: `${50 + i * 4}%`, passBar: 500 + i * 40, cost: `$${(5 - i * 0.3).toFixed(2)}`, costBar: 1000 - i * 60 })),
          compared: { title: 'Compared with working solo', badge: 'Estimate', method: 'Estimated, not measured: nothing was run solo.', columns: ['All', 'Claude', 'Codex'],
            groups: [{ title: 'What it costs', rows: [{ label: 'Process cost', help: '', cells: [{ value: '+38%', detail: 'over 22 merges' }, { value: '+41%', detail: null }, { value: '+20%', detail: null }] }] }] },
        },
      } };
    }
    // The user's other devices, as this node's Tailscale names them (`network.peers`, the seamless design's part 3):
    // two besides this one, one offline. `?peers=unknown`: Tailscale's status couldn't be read (no list);
    // `?peers=none`: no other device.
    if (message.kind === 'network.peers') {
      if (options.peers === 'unknown') return { ok: true, result: { known: false } };
      const here = { name: 'devbox.tail1234.ts.net', system: 'linux', online: true };
      const peers = options.peers === 'none' ? [] : [
        { name: 'linuxhost.tail1234.ts.net', system: 'linux', online: true },
        { name: 'studio.tail1234.ts.net', system: 'macos', online: false },
      ];
      return { ok: true, result: { known: true, this: here, peers } };
    }
    // This node › Reading from your devices (`readers.state`, `readers.close`; the seamless design's slice 6): on, with
    // two devices reading and one closed. `?readers=STATE`: another state (off, not-set-up, operator, not-exact,
    // custody, retired, needs-update, mac). A closing takes effect at once, as on a node; nothing here reopens.
    if (message.kind === 'readers.state') return { ok: true, result: readersNow() };
    if (message.kind === 'readers.close') {
      if (readers.state !== 'on') return { ok: false, error: { code: 'off', message: 'reading from your other devices isn’t set up on this node: nothing was closed' } };
      if (args.all === true) {
        readers.state = 'off';
        readers.reading = [];
        return { ok: true, result: { closed: 'all' } };
      }
      const gone = readers.reading.find((one) => one.id === args.device);
      readers.reading = readers.reading.filter((one) => one.id !== args.device);
      if (gone && !readers.closed.some((one) => one.id === gone.id)) readers.closed.push(gone);
      return { ok: true, result: { closed: 'device', device: args.device } };
    }
    // The pinned peers (`network.peer`, the two-node design): a kind only with `?peer=…` (a node with links on).
    // `linked`: linuxhost linked, three sessions (one waiting with its question), three projects (two with a lead),
    // five open cards, its load and its build; `two`: linuxhost so and a second node, studio, with its own; `down`: unreachable, all of that unknown; `none`: this node's pin line and no peer yet; `needs`: what this node still needs before it has a line.
    if (message.kind === 'network.peer' && options.peer) {
      const at = Math.floor(Date.now() / 1000);
      const pin = 'node 4f1c9a2e7b3d5a60c8e1f2a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7 nMACstable11CNTRL devbox.tail1234.ts.net';
      const compare = 'compare: 4f1c 9a2e 7b3d 5a60 c8e1 f2a3 b4c5 d6e7 f809 1a2b 3c4d 5e6f 7081 92a3 b4c5 d6e7';
      if (options.peer === 'needs') {
        // As the Mac's node says it: the reason, then the line to run, as long as the real one (about 3,600 characters).
        const line = `sudo -k /bin/sh -c 'set -eu; ${'for d in / /usr /usr/local; do m=$(/usr/bin/stat -f %u:%Lp $d); done; '.repeat(50)}echo copied'`;
        return { ok: true, result: { needs: `There is no root-owned copy of Tailscale at /usr/local/libexec/vibeswitcher/Tailscale.app.\nRun this line in a terminal (it asks for your password), then try again:\n${line}` } };
      }
      if (options.peer === 'none') return { ok: true, result: { pin, compare, peers: [] } };
      const pinned = (...peers) => ({ ok: true, result: { pin, compare, generation: 3, peer: peers[0], peers } });
      const card = { id: 'nHOMEstable22CNTRL', name: 'linuxhost.tail1234.ts.net', open: 'https://linuxhost.tail1234.ts.net:47830/', cut: false };
      if (options.peer === 'down') {
        return pinned({ ...card, reachable: false, since: at - 1260, note: 'the link closed; dialing again' });
      }
      const linuxhost = { ...card, reachable: true, since: at - 5400, sessions: [
        { id: 'aaaa1001', project: 'example-api', title: 'example-api: migrate the queue', state: 'waiting', question: 'Run the migration against staging now?', activity: at - 180, kind: 'lead' },
        { id: 'aaaa1002', project: 'example-api', title: 'example-api: retry policy', state: 'working', activity: at - 40, kind: 'worker' },
        { id: 'aaaa1003', title: 'notes', state: 'idle', activity: at - 4000, kind: 'plain' },
      ], projects: [
        { id: 'example-api', name: 'example-api', folder: 'dev/example-api', lead: 'running', team: 3, cards: 4 },
        { id: 'example-site', name: 'example-site', folder: 'dev/example-site', lead: 'held', team: 0, cards: 1 },
        { id: 'notes', name: 'notes', folder: 'notes', lead: 'none', team: 0, cards: 0 },
      ], projectsCut: false, cards: [
        { project: 'example-api', title: 'Migrate the queue', column: 'running' },
        { project: 'example-api', title: 'Retry policy', column: 'review' },
        { project: 'example-api', title: 'Drop the old table', column: 'planned' },
        { project: 'example-api', title: 'Alert on lag', column: 'blocked' },
        { project: 'example-site', title: 'Dark mode', column: 'planned' },
      ], cardsCut: false, load: { load1: 231, load5: 187, cores: 16, memory: 38, running: 2 },
      node: { system: 'linux', commit: '8fbe8aed3c1f0e9d', started: at - 86400 } };
      if (options.peer !== 'two') return pinned(linuxhost);
      return pinned(linuxhost, { id: 'nSTUDIOstable33CNTRL', name: 'studio.tail1234.ts.net', cut: false, reachable: true, since: at - 600, sessions: [
        { id: 'bbbb1001', project: 'example-video', title: 'example-video: render queue', state: 'working', activity: at - 25, kind: 'lead' },
        { id: 'bbbb1002', title: 'shell notes', state: 'idle', activity: at - 7200, kind: 'plain' },
      ], projects: [{ id: 'example-video', name: 'example-video', folder: 'dev/example-video', lead: 'running', team: 1, cards: 1 }], projectsCut: false,
      cards: [{ project: 'example-video', title: 'Render queue', column: 'running' }], cardsCut: false,
      load: { load1: 98, load5: 112, cores: 10, memory: 54, running: 1 }, node: { system: 'macos', commit: '8fbe8aed3c1f0e9d', started: at - 43200 } });
    }
    // A session's dev servers (2026-11-21).
    if (message.kind === 'session.ports') {
      return { ok: true, result: { ports: [{ port: 5173, address: '127.0.0.1', pid: 48311, program: 'node', url: 'http://localhost:5173/' }] } };
    }
    // A board task's details (`board.task`) and a result's screenshot (`board.image`).
    if (message.kind === 'board.task') {
      const board = boards.get(args.project);
      const found = board?.tasks.find((one) => one.slug === args.task);
      if (!found) return { ok: false, error: { code: 'gone', message: 'no such task on that board' } };
      return { ok: true, result: {
        slug: found.slug, title: found.title, failure: found.status === 'blocked' ? 'Waits on Sync landing-base with main' : null,
        checkpoints: (found.checkpoints || []).map((checkpoint) => ({ text: checkpoint.text, at: checkpoint.at })),
        report: found.status === 'review' ? 'Removes folders of sessions ended over 7 days ago; skips any a live session points at. Six tests.' : null,
        audit: found.status === 'review' ? { last: false, passes: false, completion: 'partial', integrity: 'clean', summary: 'One important finding: a folder a live session points at could be removed if its session ends mid-sweep.', vote: '2 of 3 finders agreed', panel: null } : null,
        round: found.status === 'review' ? 1 : null,
        findings: found.status === 'review' ? [{ id: 'F1', severity: 'Important', status: 'open', blocks: true, text: 'F1 tools/cleanup.py:42 — the live check runs before the sweep, not per folder' }] : [],
        merged: found.merged ? `Merged ${found.merged.commit} at 12:25, tests passed` : null, score: null, reverted: false,
        worker: found.worker || null, verifier: found.verifier || null,
      } };
    }
    if (message.kind === 'board.image') {
      if (args.update !== 'mock-result-2' || args.index !== 0) return { ok: false, error: { code: 'gone', message: 'no such image in that result' } };
      return { ok: true, result: { mediaType: SHOT.mediaType, bytes: SHOT.bytes, offset: 0, data: SHOT_DATA } };
    }
    if (message.kind === 'chat.image') {
      if (args.id !== SHOT.id) return { ok: false, error: { code: 'gone', message: 'no such image in that session’s chat' } };
      return { ok: true, result: { mediaType: SHOT.mediaType, bytes: SHOT.bytes, offset: 0, data: SHOT_DATA } };
    }
    if (message.kind === 'session.presets') return { ok: true, result: { presets: presetsFor(args.folder), problems: [] } };
    if (message.kind === 'brief') {
      return { ok: true, result: { text: options.empty ? 'No project lead is running and no session needs you.'
        : 'In example-site, the sync with main is running and the cleanup of ended folders is being checked. One question waits on you: whether to ship the new hero. One session needs you.',
        byModel: false, language: 'en', at: ago(0), notice: null, asks: options.empty ? 0 : 2, kept: false } };
    }
    if (message.kind === 'recent') {
      return { ok: true, result: { projects: options.empty ? [] : [
        { folder: SITE, lastUsed: ago(300), lead: SITE_PROJECT },
        { folder: `${HOME}/projects/notes`, lastUsed: ago(86400), lead: null },
      ] } };
    }
    // Between leads (`mail`, `Requests.mail`): a project's newest 20 of its 26 messages, every one with `all`; one
    // project's with its folder.
    if (message.kind === 'mail') {
      if (args.folder != null && !String(args.folder).startsWith('/')) return badArgs('folder is an absolute path');
      const older = Array.from({ length: 24 }, (_, index) => ({ at: ago(3600 + index * 1800), from: index % 2 ? 'example-api' : 'example-site', to: index % 2 ? 'example-site' : 'example-api',
        received: index % 2 === 1, kind: index % 2 ? 'answer' : 'note', text: index % 2 ? `Done: the staging deploy ${24 - index} is green.` : `FYI: landing-base was rebased (${24 - index}).`,
        outcome: 'delivered', sent: true, detail: 'Delivered.' }));
      const messages = [
        { at: ago(600), from: 'example-api', to: 'example-site', received: true, kind: 'answer', text: '8080, behind the staging proxy.', outcome: 'waiting', sent: true, detail: 'Waiting in its inbox.' },
        { at: ago(900), from: 'example-site', to: 'example-api', received: false, kind: 'question', text: 'Which port does the API listen on in staging?', outcome: 'delivered', sent: true, detail: 'Delivered.' },
        ...older,
      ];
      const shown = args.all === true ? messages : messages.slice(0, 20);
      const site = { root: SITE, project: 'example-site', total: messages.length, messages: shown };
      return { ok: true, result: { projects: options.empty ? [] : args.folder && !args.folder.startsWith(SITE) ? [] : [site] } };
    }
    if (message.kind === 'settings') {
      if (args.folder && args.folder !== SITE) return { ok: false, error: { code: 'gone', message: `no lead has worked in ${args.folder} yet: \`vibeswitcher lead ${shellWord(args.folder)}\` starts one` } };
      return { ok: true, result: settingsResult(args.folder) };
    }
    // The held shows, as a reading page's `show.list` gets them (a page's tray draws only where this is listed).
    if (message.kind === 'show.list') {
      return { ok: true, result: { shows: clone(shows), on: true, header: "Shown by sessions; VibeSwitcher didn't write it" } };
    }
    // A show dismissed for every page (slice 1a): gone; nobody told.
    if (message.kind === 'show.dismiss') {
      const had = shows.delete(args.show);
      if (had) emit({ in: 'shows', id: args.show, value: null });
      return { ok: true, result: { applied: { shows: seq }, show: args.show, dismissed: had } };
    }
    if (message.kind === 'seen') {
      const target = sessions.get(args.session);
      if (target?.status === 'done') emit(setSession(args.session, { status: 'idle' }));
      return { ok: true, result: {} };
    }
    // What an acting page may do here as on a node (KindSpec's `.acts`): the lead's push settled, a setting set, the
    // node stopped (the mock starts again a moment later, as a restarted node would).
    if (message.kind === 'push' || message.kind === 'push.decline') {
      const lead = leads.get(SITE_PROJECT);
      if (!lead?.push || lead.push.id !== args.request) return refused('That push request is settled already.');
      const target = lead.push.target;
      lead.push = null;
      emit(put('leads', leads, SITE_PROJECT));
      const pushed = message.kind === 'push';
      later(700, () => stream(LEAD, pushed ? `Pushed: ${target} is at the merged work.` : 'Understood: nothing is pushed. It stays on this node.'));
      return { ok: true, result: { request: args.request, settled: pushed ? 'pushed' : 'declined', ok: true, said: pushed ? `pushed to ${target}` : 'declined', target: pushed ? target : null } };
    }
    if (message.kind === 'set') {
      if (args.key === 'web_acts') {
        node.web.acts = { ...node.web.acts, on: args.value !== 'off', level: args.value };
        emit({ in: 'node', id: 'local', value: node });
        return { ok: true, result: { key: 'web_acts', value: args.value, was: 'trust', scope: 'node', project: null, told: null } };
      }
      const was = settingsResult(args.folder || null);
      const found = [...was.node.settings, ...(was.project?.settings || [])].find((one) => one.key === args.key);
      if (!found) return refused(`There is no setting ${args.key}.`);
      setValues.set(args.key, String(args.value));
      return { ok: true, result: { key: args.key, value: String(args.value), was: found.value, scope: found.scope, project: found.scope === 'project' ? SITE_PROJECT : null, told: null } };
    }
    if (message.kind === 'stop') {
      later(400, () => feed.restart());
      return { ok: true, result: { sessionsEnded: sessions.size, host: 'stopped' } };
    }
    if (message.kind === 'presets.edit') return editPreset(args);
    // A held config or a moved base, read whole (`config.held`, `base.show`; `CardRequests`): the project's card as it is
    // now, and with `diff` the difference of one held thing; a base that didn't move says so.
    if (message.kind === 'config.held' || message.kind === 'base.show') {
      if (typeof args.folder !== 'string' || !args.folder.startsWith('/')) return badArgs(`${message.kind} needs folder, an absolute path`);
      const kind = message.kind === 'config.held' ? 'config' : 'base';
      const card = [...cards.values()].find((one) => one.kind === kind && one.open && (args.folder === one.root || args.folder.startsWith(one.root + '/')));
      if (kind === 'base' && !card) return { ok: true, result: { branch: 'landing-base', unmoved: 'e5a90b1c2d34' } };
      if (!card) return { ok: false, error: { code: 'gone', message: `nothing is held for ${args.folder}` } };
      if (args.diff != null) {
        const item = card.config.items.find((one) => one.name === args.diff);
        const difference = !item ? `nothing held is named ${args.diff}` : item.name === '.claude/settings.json'
          ? ['--- accepted', '+++ now', '   "hooks": {', '+    "PostToolUse": [{ "matcher": "Bash", "hooks": [{ "type": "command", "command": "./scripts/after-bash.sh" }] }],', '     "SessionStart": [ … ]']
          : item.name === '.vibeswitcher/workflow.md' ? ['--- accepted', '+++ now', '-test_command: npm test', '+test_command: npm test -- --runInBand'] : ['+ reviewer.md (added)', '~ tester.md (changed)'];
        return { ok: true, result: { card: structuredClone(card), difference } };
      }
      return { ok: true, result: { card: structuredClone(card) } };
    }
    // Accepting the held files, or the move, or keeping the old base (`config.accept`, `base.accept`, `base.keep`): the
    // card as the page drew it (its `seen`), then settled.
    if (message.kind === 'config.accept' || message.kind === 'base.accept' || message.kind === 'base.keep') {
      const card = cards.get(args.card);
      if (!card || !card.open) return { ok: false, error: { code: 'gone', message: 'no such card' } };
      if (args.seen !== card.seen) return { ok: false, error: { code: 'changed', message: `card ${card.id} changed since the page drew it: look again` } };
      card.open = false;
      card.closed = new Date().toISOString();
      emit(put('cards', cards, card.id));
      return { ok: true, result: { card: card.id, settled: message.kind } };
    }
    // The sub-folders of one folder of the home (`folder.list`, `FolderLister`): one level, folders only, each with
    // whether it is a git repository, a project already (a lead's root), or closed to the page; one sentence for
    // everything the node doesn't list, there or not.
    if (message.kind === 'folder.list') {
      const asked = typeof args.folder === 'string' && args.folder ? args.folder : HOME;
      if (asked !== HOME && !asked.startsWith(HOME + '/')) return refused(FOLDER_WORDS.notListed);
      let level = NODE_FOLDERS;
      for (const part of asked === HOME ? [] : asked.slice(HOME.length + 1).split('/')) {
        const next = Object.hasOwn(level, part) ? level[part] : null;
        if (!next || part.startsWith('.') || next.closed) return refused(FOLDER_WORDS.notListed);
        if (next.locked) return refused(FOLDER_WORDS.unreadable);
        level = next.many ? Object.fromEntries(Array.from({ length: next.many }, (_, index) => [`roll-${String(index + 1).padStart(3, '0')}`, { in: {} }])) : next.in || {};
      }
      const projects = new Set([...leads.values()].map((lead) => lead.root));
      const names = Object.keys(level).sort((a, b) => a.toLowerCase().localeCompare(b.toLowerCase()));
      return { ok: true, result: { root: HOME, folder: asked, more: names.length > 500, folders: names.slice(0, 500).map((name) => ({
        name, ...(level[name].git ? { repository: true } : {}), ...(projects.has(`${asked}/${name}`) ? { project: true } : {}),
        ...(level[name].closed ? { closed: level[name].closed } : {}),
      })) } };
    }
    // The node's shells in a folder (`shells`, `Requests.shells`): each with its terminal and whether it is finished.
    if (message.kind === 'shells') {
      const folder = typeof args.folder === 'string' ? args.folder.replace(/\/+$/, '') : null;
      return { ok: true, result: { shells: shells.filter((shell) => !folder || shell.folder === folder || shell.folder.startsWith(folder + '/')).map((shell) => ({ ...shell })) } };
    }
    // Those of them still finished ended (`session.close-shells`, `Requests.closeShells`); any other left, and said.
    if (message.kind === 'session.close-shells') {
      const wanted = Array.isArray(args.sessions) ? args.sessions.filter((one) => typeof one === 'string') : [];
      if (!wanted.length) return badArgs('session.close-shells needs sessions, the shells shown');
      const ending = shells.filter((shell) => wanted.includes(shell.session) && shell.finished);
      if (!ending.length) return refused('none of them is a finished shell now (back at its prompt): nothing ended');
      shells = shells.filter((shell) => !ending.includes(shell));
      return { ok: true, result: { ended: ending.map((shell) => shell.session), left: wanted.filter((one) => !ending.some((shell) => shell.session === one)) } };
    }
    // Check for Updates now (`update.check`, `Requests.updateCheck`): the watch looks at once; here it finds a newer
    // build, its record in the `node` value too.
    if (message.kind === 'update.check') {
      node.update = { checkedAt: new Date().toISOString(), commit: '5b8e1d2a9c4f7e3b6a0d1c2e3f4a5b6c7d8e9f01', aheadBy: 3,
        install: 'curl -fsSL https://example.invalid/install.sh | sh -s -- 5b8e1d2a9c4f', problem: null, running: 'f62aef61' };
      emit({ in: 'node', id: 'local', value: node });
      return { ok: true, result: { ...node.update, notice: null } };
    }
    // Every page unpaired (`web.revoke`, `Requests.webRevoke`): the loopback's tokens and the tailnet's; this page's
    // connection is closed a moment later, as the node's is.
    if (message.kind === 'web.revoke') {
      const revoked = node.web.tokens;
      node.web = { ...node.web, tokens: 0, connections: 0 };
      emit({ in: 'node', id: 'local', value: node });
      later(1500, () => store.setConnection('revoked'));
      return { ok: true, result: { revoked, tailnetRevoked: 1 } };
    }
    return { ok: false, error: { code: 'unknown-kind', message: `This node doesn’t take ${message.kind}.` } };
  }

  // What this mock answers, as a node's `hello.kinds` lists them: a page offers a button only for a kind listed, so
  // nothing it shows here is refused as unknown. `chat.page` is the feed's own (`pageChat`).
  // `?older`: a node that doesn't take a session's reply or a start from a page (STARTS), so the page shows their lines.
  // `?older` lists none of the buttons' kinds either (BUTTONS: what an acting page sends a node in place of the lines
  // it showed before, docs/process/v2-no-terminal.md's table B and A5), so their lines can be seen.
  const STARTS = ['lead', 'session.new', 'session.reply', 'session.resume'];
  const BUTTONS = ['config.held', 'config.accept', 'base.show', 'base.accept', 'base.keep', 'shells', 'session.close-shells', 'presets.edit', 'update.check', 'web.revoke',
    'session.reopen', 'prompt-audit', 'project.new', 'folder.list'];
  const KINDS = ['chat.page',
    'answer', 'answer.replace', 'tell', 'tell.retract', 'hold', 'send', 'session.draft', 'session.draft.clear', 'session.complete',
    'session.attach', 'session.usage', 'stats', 'session.ports', 'board.task', 'board.image', 'chat.image', 'session.presets', 'brief', 'recent',
    'mail', 'settings', 'seen', 'push', 'push.decline', 'set', 'stop', 'questions', 'logs', 'show.list', 'show.dismiss', 'network.peers', 'readers.state', 'readers.close', ...(options.peer ? ['network.peer'] : []), ...STARTS, ...BUTTONS].filter((kind) => !options.older || (!STARTS.includes(kind) && !BUTTONS.includes(kind)));
  // The node's own words for refusing each (`?refuse=KIND,…`).
  const REFUSE = new Set(options.refuse || []);
  const REFUSALS = {
    send: 'the session’s terminal didn’t take it: it was busy redrawing; nothing was typed',
    tell: 'the lead’s mail couldn’t be written: the disk is full',
    'update.check': 'this server doesn’t check for updates (a scratch node asks GitHub nothing)',
    'web.revoke': 'the web tokens weren’t dropped: the token file couldn’t be written',
    'session.close-shells': 'none of them is a finished shell now (back at its prompt): nothing ended',
    'mail': 'this server keeps no leads',
    'folder.list': FOLDER_WORDS.slow,
    'config.held': 'this server keeps no cards',
    'base.show': 'this server keeps no cards',
    'presets.edit': 'presets.json has changes you haven’t accepted: review with `vibeswitcher config held`, then `config accept` (it changed since your accept); nothing changed',
  };

  // ---- The feed's interface (what the WebSocket feed will offer too) ----

  let down = false;

  const feed = {
    kinds: KINDS,
    start() {
      // `?delay=MS`: a slow node, its first snapshot that late; `?delay=never`: a node that never answers.
      if (options.delay === 'never') return;
      const delay = Number.isFinite(Number(options.delay)) && options.delay !== null && options.delay !== '' ? Math.max(0, Number(options.delay)) : options.still ? 0 : 320;
      later(delay, () => {
        // `?lasting`: a browser keeping a lasting pairing's key whose tab hasn't been admitted again yet (it reads, acting on).
        store.setKinds?.(KINDS, null, options.lost || options.lasting ? ['read', 'draft'] : undefined);
        if (options.lost) store.setActsLost?.(options.lost);
        if (options.lasting) store.setLasting?.(true);
        // This page's pairing runs out a day after the mock's start (the node's token: `hello.auth.expiresAt`).
        store.setUntil?.(new Date(Date.now() + 22 * 3600 * 1000).toISOString());
        store.apply(snapshot());
        if (!options.still && !options.empty) story();
        // `?stream`: a long reply streaming into "Bank webhooks…", again each time one ends; and a handle for a probe.
        if (options.stream && !options.empty) {
          const again = () => later(2500, () => stream(WEBHOOKS, RICH, again));
          later(1200, () => stream(WEBHOOKS, RICH, again));
          globalThis.__mockStream = (sid, text) => stream(sid, text);
        }
      });
    },
    // A snapshot again, after a gap.
    resync() { later(50, () => store.apply(snapshot())); },
    // A chat's newest 200 items, then its ops; older ones come with pageChat.
    subscribeChat(sid) {
      later(options.still ? 0 : 140, () => {
        if (down) return;
        subscribed.add(sid);
        const items = wireChat(chats.get(sid) || []);
        sentChats.set(sid, items);
        store.chatSnapshot(sid, { items: structuredClone(items.slice(-200)), after: null, more: items.length > 200 });
      });
    },
    unsubscribeChat(sid) { subscribed.delete(sid); },
    pageChat(sid, before) {
      return new Promise((resolve) => later(160, () => {
        const items = sentChats.get(sid) || wireChat(chats.get(sid) || []);
        const end = items.findIndex((item) => item.id === before);
        if (end < 0) return resolve({ ok: false, error: { code: 'bad-args', message: 'No such item.' } });
        const start = Math.max(0, end - 200);
        resolve({ ok: true, result: { items: structuredClone(items.slice(start, end)), more: start > 0 } });
      }));
    },
    request(message) {
      return new Promise((resolve) => later(160, () => resolve(down ? { ok: false, error: { code: 'not-yet', message: 'The node isn’t answering. It’s sent again once it’s back.' } } : forReader(message, handle(message)))));
    },
    // What a server restart looks like from here: the connection drops, then a new epoch's snapshot.
    restart() {
      down = true;
      subscribed.clear();
      sentChats.clear();
      store.setConnection('reconnecting');
      later(2400, () => {
        down = false;
        epoch = crypto.randomUUID();
        node.server = { ...node.server, startedAt: new Date().toISOString(), pid: node.server.pid + 117 };
        node.host.notes.serverRestarts += 1;
        seq = 0;
        store.apply(snapshot());
      });
    },
    stop() { for (const timer of timers) clearTimeout(timer); timers.clear(); },
    // "Try again now": the mock that never answers (`?delay=never`) still doesn't.
    retryNow() { return true; },
  };
  return feed;
}

// `?still&glance` (or `?mock&glance`), with `#/glance` and `#/glance/<project>`: the one-glance design's mock
// (DESIGN-one-glance.md), on invented data in the shapes the design asks the node for. Its board tasks are the node's
// (BoardValue.task) with the design's fields beside them: `where` (the machine), `hold` (by whom, why, since), `wait`
// (on what: slot, task, you, tests, machine, turn, limit), `last` (its agent's last line), `job` (a gate job's state);
// a lead's `says` (its own status line) and `where`; and the node's machines, each with its room and its gate jobs.
// Machines are named by role only (Mac, Hub, PC): no real machine's name.
export function glanceFixture(now = Date.now()) {
  const ago = (seconds) => new Date(now - seconds * 1000).toISOString();
  const SHOP = 'local:project:Gl4nceSh0p01';
  const SHOP_DOCS = 'local:project:Gl4nceD0cs02';
  const AWAY = { by: 'lead', why: 'The survey found few people would use these. Put aside until the checkout ships.', since: ago(7200) };
  const task = (slug, title, status, fields = {}) => ({ id: slug, slug, title, status, since: ago(600), startedAt: status === 'planned' ? null : ago(3600), after: [], blocker: null,
    merged: null, summary: null, line: null, where: null, last: null, goal: null, agent: 'claude', ...fields });
  const shop = {
    project: SHOP, name: 'example-shop', root: '/home/dev/projects/example-shop',
    lead: { where: 'Mac', session: 'local:7d3c9a10-glance-lead', says: 'Planning the next batch after the survey', questions: { open: 1 },
      turn: { state: 'working', doing: 'Agent: Read the survey results', since: ago(240) } },
    tasks: [
      task('checkout-form', 'Checkout form validation', 'running', { where: 'Mac', since: ago(720), summary: 'Adding an error message under each field',
        last: 'Edit src/checkout/Form.tsx (+42 −7)', goal: 'Customers can pay without leaving the page' }),
      task('image-resize', 'Resize product images on upload', 'running', { where: 'Hub', since: ago(2040), summary: 'Running the image tests',
        last: '$ npm test  ›  41 passing, 2 to go', goal: 'Product pages load fast', job: { state: 'running', machine: 'Hub', since: ago(2040), budget: '60m', last: '$ npm test  ›  41 passing, 2 to go' } }),
      task('payment-webhooks', 'Retry failed payment webhooks', 'planned', { where: 'Mac', since: ago(360), goal: 'Customers can pay without leaving the page',
        wait: { on: 'slot', machine: 'Mac', since: ago(360), detail: 'its load 53 is over its limit 48' } }),
      task('search-ranking', 'Rank search results by sales', 'blocked', { where: 'Mac', since: ago(540), goal: 'Customers find what they want',
        last: 'Asked the lead: rank by units sold or by revenue?', wait: { on: 'you', since: ago(540), question: 'Rank search results by units sold, or by revenue?', card: 'local:card:glance-search' } }),
      task('old-browsers', 'Support old browsers', 'blocked', { hold: AWAY, startedAt: null }),
      task('export-pdf', 'Export orders to PDF', 'blocked', { hold: AWAY, startedAt: null }),
      task('admin-themes', 'Colour themes for the admin', 'blocked', { hold: AWAY, startedAt: null }),
      task('dark-store', 'Dark mode for the store front', 'review', { where: 'Mac', since: ago(180), review: { where: 'PC' }, last: 'Verifier: comparing the screenshots in both themes',
        goal: 'The store reads well at night' }),
      task('login-limit', 'Rate-limit the login form', 'done', { where: 'Mac', since: ago(3000), merged: { commit: '8a3f1e2', at: ago(3000), tested: true } }),
    ],
    cards: [{ id: 'local:card:glance-search', open: true, at: ago(540), question: { task: 'search-ranking', text: 'Rank search results by units sold, or by revenue?' } }],
  };
  const docs = {
    project: SHOP_DOCS, name: 'example-docs', root: '/home/dev/projects/example-docs',
    lead: { where: 'Mac', session: 'local:0d5c3e88-glance-lead', says: null, questions: { open: 0 }, turn: { state: 'idle', since: ago(5400) } },
    tasks: [task('search-index', 'Rebuild the docs search index', 'running', { where: 'PC', since: ago(1500), wait: null,
      job: { state: 'lost', machine: 'PC', since: ago(900) }, last: '$ npm run index  ›  page 212 of 480' })],
    cards: [],
  };
  return {
    projects: [shop, docs],
    machines: [
      { name: 'Mac', self: true, reach: 'ok', running: 3, waiting: 1,
        room: { load: '53', loadLimit: '48', sessions: 9, sessionLimit: 16, slots: 2, slotLimit: 4, holds: ['load'] } },
      { name: 'Hub', via: 'gate', reach: 'ok', running: 1, room: { holds: [] },
        jobs: [{ id: 'job-1', project: SHOP, task: 'image-resize', state: 'running', since: ago(2040), budget: '60m' }, { id: 'job-0', project: SHOP, task: 'login-limit', state: 'done', since: ago(3200) }] },
      { name: 'PC', via: 'gate', reach: 'ok', running: 1, room: { holds: [] },
        jobs: [{ id: 'job-2', project: SHOP, task: 'dark-store', role: 'verifier', state: 'running', since: ago(180), budget: '30m' }, { id: 'job-3', project: SHOP_DOCS, task: 'search-index', state: 'lost', since: ago(900) }] },
    ],
  };
}
