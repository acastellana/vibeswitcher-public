// Your own message, as you sent it (2026-12-06, the user: "it's not great how it looks when the user is sending
// something"): one bubble that reads as yours, in the Lead view, a session's Chat and on a phone alike.
//
// - Your words with the same marks a reply has (js/text.js: lists, code, tables, links, quotes), and your line breaks
//   kept (`breaks`), at the reading size and the ink's full contrast.
// - A long one folds past about FOLD_LINES lines, with Show more / Show less; what you opened stays open while the
//   view lives (`opened`, by the message's key), as the view draws it again. Whether it is long is measured once it is
//   drawn (its words' height against FOLD_PAST lines, again as its width changes: a phone's line holds half a
//   desktop's); before that, and where nothing is laid out, from its words (`linesOf`).
// - Its own footer (`foot`): when it went and what became of it (sent, read, refused), and what can still be done with
//   it (Take back, while the lead hasn't read it).
// - Its pictures (`images`) under the words, inside the same bubble.

import * as kit from '../kit.js';
import { h, setText, setClass } from '../dom.js';
import { markdownNodes } from '../text.js';
import { t } from '../i18n.js';

// How many lines a folded message shows, and past how many (its estimate) it folds: a message a line or two over
// the fold isn't folded to hide them.
export const FOLD_LINES = 12;
export const FOLD_PAST = 15;
// The characters a line holds at the bubble's width on a desktop, about (a wrapped paragraph counts its lines).
const LINE = 72;

// About how many lines `text` takes in the bubble: each line its wrapped count; a blank line (a paragraph's gap) and a
// fence half a line; a table's |---| row nothing. An estimate from the words (no layout), the same on every screen and
// in the tests.
export function linesOf(text) {
  let lines = 0;
  for (const line of String(text || '').split('\n')) {
    const bare = line.trim();
    if (!bare || bare.startsWith('```') || bare.startsWith('~~~')) lines += 0.5;
    else if (/^\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)*\|?$/.test(bare)) continue;
    else lines += Math.ceil(line.length / LINE);
  }
  return lines;
}

export const folds = (text) => linesOf(text) > FOLD_PAST;

const observed = new WeakMap();
let resizeObserver = null;
let resizeCtor = null;

function watchResize(el, fn) {
  const Ctor = globalThis.ResizeObserver;
  if (typeof Ctor !== 'function') return () => {};
  if (!resizeObserver || resizeCtor !== Ctor) {
    resizeCtor = Ctor;
    resizeObserver = new Ctor((entries) => {
      for (const entry of entries || []) observed.get(entry.target)?.();
    });
  }
  const observer = resizeObserver;
  observed.set(el, fn);
  observer.observe(el);
  return () => {
    observed.delete(el);
    observer?.unobserve?.(el);
  };
}

// Returns { el, text, images, foot, dispose, set(text) }. `key()`: the message's key in `opened` (the Set of the messages
// opened in this view); `className`: more classes for the bubble's frame; `toggle(work)`: runs Show more's change (a
// chat keeps the row read in place as it grows: `view.held`).
export function sentBubble({ key = () => null, opened = new Set(), className = '', toggle = (work) => work() } = {}) {
  const text = h('div', { class: 'bubble prose' });
  const more = kit.button('plain', { size: 's', class: 'sent-more', hidden: true, 'aria-expanded': 'false' });
  const images = h('div', { class: 'row-images sent-images', hidden: true });
  const foot = h('div', { class: 'sent-foot' });
  const el = h('div', { class: 'sent-msg' + (className ? ' ' + className : '') }, text, more, images, foot);
  let drawn = null;
  let long = false;
  // Its height as drawn, against FOLD_PAST lines of its own line height: null where there is no layout (yet).
  function measured() {
    const height = text.scrollHeight;
    const line = parseFloat(globalThis.getComputedStyle?.(text)?.lineHeight);
    if (!height || !(line > 0) || !el.isConnected) return null;
    return height > line * FOLD_PAST;
  }
  function measure() {
    const now = measured();
    if (now === null || now === long) return;
    long = now;
    fold();
  }
  const dispose = watchResize(el, measure);
  function fold() {
    const open = opened.has(key());
    setClass(el, 'folded', long && !open);
    more.hidden = !long;
    more.setAttribute('aria-expanded', String(long && open));
    setText(more, open ? t('smShowLess') : t('smShowMore'));
  }
  more.addEventListener('click', () => toggle(() => {
    const at = key();
    if (!opened.delete(at)) opened.add(at);
    fold();
  }));
  return {
    el, text, images, foot, dispose,
    set(words) {
      if (words !== drawn) {
        drawn = words;
        text.replaceChildren(...markdownNodes(words || '', { links: true, breaks: true }));
        long = folds(words);
        globalThis.requestAnimationFrame?.(measure);
      }
      text.hidden = !words;
      fold();
    },
  };
}
