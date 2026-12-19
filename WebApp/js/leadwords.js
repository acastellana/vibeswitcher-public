// A lead's turn in words (F8 and F10 of 2026-11-29): what the page says of a lead that works, asks, or whose turn
// failed, from `leadTurn` (js/conversation.js). Agent words are shown as text only.
import { t } from './i18n.js';
import { dateTime } from './words.js';
import { doingWords } from './glance.js';

// A failed turn's error in plain words: the cause and what to do; the error itself goes in the title.
export function leadErrorAdvice(error, node) {
  const text = String(error || '');
  if (/\b401\b|\/login|not logged in|authentication|invalid api key|oauth/i.test(text)) return t('ltErrSignIn', { node });
  const old = text.match(/(\d+\.\d+\.\d+)[^.]*does not support this model\D*(\d+\.\d+\.\d+)/i);
  if (old) return t('ltErrTooOld', { node, have: old[1], need: old[2] });
  if (/\b(429|500|502|503|529)\b|overloaded|rate limit/i.test(text)) return t('ltErrService');
  return '';
}

export function plainLeadError(error, node) {
  const text = String(error || '');
  return leadErrorAdvice(text, node) || t('ltErrOther', { error: text.length > 160 ? text.slice(0, 159) + '…' : text });
}

// The lead's line: { words, detail, tone, live } for a turn (`leadTurn`), nil when there is nothing to say (no live
// lead, or it finished its turn). `live`: it works now (the page draws a moving dot beside it).
export function leadTurnLine(turn, node, clock = Date.now()) {
  switch (turn?.state) {
    // Working: its tool call in words ("Running a helper agent: …"), never a label that reads as a permission prompt
    // ("Allow: Agent: …", the one-glance slice). Asking keeps the prompt as it is: there it is the real question.
    case 'working': return { words: t('ltWorking'), detail: doingWords(turn.doing), tone: 'working', live: true };
    case 'asking': return { words: t('ltAsking'), detail: turn.doing || '', tone: 'asked', live: false };
    case 'failed': return { words: t('ltFailed'), detail: plainLeadError(turn.error, node), tone: 'blocked', live: false, title: turn.error || '' };
    case 'limitUnattributed': return { words: t('ltLimitUnattributed'), detail: '', tone: 'asked', live: false };
    case 'limitMenu': return { words: t('ltLimitMenu'), detail: '', tone: 'asked', live: false };
    case 'limit': {
      const words = turn.otherLogin ? t('ltOtherLogin') : Date.parse(turn.limitReset) > clock
        ? t('ltStoppedUntil', { at: dateTime(turn.limitReset) }) : t('ltStoppedLimit');
      return { words, detail: '', tone: 'asked', live: false };
    }
    default: return null;
  }
}
