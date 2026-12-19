// The one next step as This node's banner shows it (the node value's `next`, the server's `NextStep.now`): the same
// line `vibeswitcher doctor --next` and the first line of `vibeswitcher status` say, its command to copy whole and its
// reason in one sentence. The reason is the node's own words in English, and the page's (by the step's kind and values)
// in another language. The parts with no page in them, so the tests can read them.
import { t, lang } from './i18n.js';

const KINDS = ['prerequisite', 'clone', 'install', 'start', 'unlock', 'hop', 'runbook', 'held', 'question', 'offerWaits', 'offer', 'nothing'];

// { tone ('done' | 'needs-you'), head (the words before it), reason (one sentence), command (the line to run, or null) },
// or null when the node sends no next step (a node before it).
export function nextFacts(next) {
  if (!next || !KINDS.includes(next.kind)) return null;
  const values = next.values || {};
  const short = (commit) => String(commit || '').slice(0, 12);
  const filled = { ...values, short: short(values.commit), hopShort: short(values.hop) };
  const key = next.kind === 'held' ? (values.builds === '1' ? 'nsHeldBuilds' : 'nsHeld') : 'ns' + next.kind[0].toUpperCase() + next.kind.slice(1);
  const reason = lang() === 'en' ? next.reason : t(key, filled);
  const nothing = next.kind === 'nothing' || !next.command;
  return { tone: nothing ? 'done' : 'needs-you', head: nothing ? t('nsNothing') : t('nsNext'), reason, command: nothing ? null : next.command };
}
