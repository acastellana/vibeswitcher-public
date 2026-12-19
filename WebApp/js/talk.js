// The two sides of a message to the lead, as lines of the Lead view's conversation (2026-12-05, the user on their Mac:
// "I did send him a message and it doesn't appear here"): the user's messages as the node keeps them (`leads[].told`,
// their words since that day: a reload, another tab or leaving the view loses nothing) and the lead's answers
// (`leads[].replies`: what the lead's tool server posted under the host's seal, kept by the node; never board.json,
// which any session can write), each placed by its time among the board's lines (js/conversation.js's `leadLines`).
// No page in it; every string is the user's or the lead's writing, shown as text.
import { lineKey } from './conversation.js';

// The user's messages with their words, and the lead's answers: { key, kind: 'said' | 'reply', at, head, full, action,
// delivered, answered }. A told mark without words (a node before them) gives no line: the tab that sent it draws its
// own. A message is `answered` when an answer of the lead's came after the lead read it and before it read the next.
export function talkLines(lead) {
  const lines = [];
  const replies = (Array.isArray(lead?.replies) ? lead.replies : []).filter((reply) => typeof reply?.text === 'string' && Number.isFinite(Date.parse(reply.at)));
  // When the lead read each message, in order: an answer after one's read and before the next's answers that one.
  const reads = (Array.isArray(lead?.told) ? lead.told : []).map((told) => Date.parse(told?.delivered)).filter(Number.isFinite).sort((a, b) => a - b);
  for (const told of Array.isArray(lead?.told) ? lead.told : []) {
    if (typeof told?.text !== 'string' || !told.text.trim()) continue;
    const read = Date.parse(told.delivered);
    const next = reads.find((one) => one > read) ?? Infinity;
    const answered = Number.isFinite(read) && replies.some((reply) => Date.parse(reply.at) >= read && Date.parse(reply.at) < next);
    lines.push({ key: lineKey('told', told.action), kind: 'said', at: told.at, head: told.text, full: told.text, action: told.action,
      delivered: told.delivered ?? null, answered });
  }
  for (const reply of replies) lines.push({ key: lineKey('lreply', reply.id), kind: 'reply', at: reply.at, head: reply.text, full: reply.text });
  return lines.filter((line) => Number.isFinite(Date.parse(line.at)));
}

// `lines` with the talk among them, oldest first.
export function withTalk(lines, lead) {
  const talk = talkLines(lead);
  return talk.length ? [...lines, ...talk].sort((a, b) => Date.parse(a.at) - Date.parse(b.at)) : lines;
}

// The actions of the user's messages the node carries with their words: the tab that sent one draws the node's line,
// not its own note too.
export function toldActions(lead) {
  return new Set((Array.isArray(lead?.told) ? lead.told : []).filter((told) => typeof told?.text === 'string' && told.text.trim()).map((told) => told.action));
}
