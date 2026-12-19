// What sessions show the user (the errands design's slice 1a, "show, in memory"): a session's text, held by the node for
// 30 minutes, in a tray of its own apart from the lead's questions and the errand cards. The tray's header and each
// item's first line are the node's words; everything the session wrote is inside a quoted block labelled "the session's
// words", as text, never markup, its line breaks and controls made inert here too; beneath each item, always, that a
// session wrote it. A page that drafts dismisses an item for every page (`show.dismiss`: nobody is told); one that only
// reads hides it in its own view. Nothing here goes back to the session.
import * as kit from './kit.js';
import { h, setText } from './dom.js';

export const WORDS_LABEL = "the session's words";
// The node says these (`show.list`'s header, each item's `warning`); the page's same words for a value without them.
export const TRAY_HEADER = "Shown by sessions; VibeSwitcher didn't write it";
export const WARNING = 'A session wrote this. VibeSwitcher never asks for a password or a code here.';
// How many lines of a block a collapsed item shows.
export const COLLAPSED_LINES = 6;
const HIDDEN_KEY = 'vibeswitcher.hiddenShows';

// Every visual line break one LF (CR LF one), and every other control, format (bidi among them), separator or
// private-use character a replacement character: the node did it already; a page never trusts that it did.
const BREAK = /\r\n|[\r\n\u000B\u000C\u0085\u2028\u2029]/g;
const INERT = /[\u0000-\u0009\u000E-\u001F\u007F-\u009F\u00AD\u061C\u180E\u200B-\u200F\u202A-\u202E\u2060-\u206F\uFEFF\uE000-\uF8FF\uFFF9-\uFFFB]/gu;
export function inertBlock(text) { return String(text ?? '').replace(BREAK, '\n').split('\n').map((line) => line.replace(INERT, '\uFFFD')).join('\n'); }
export function inertLine(text, limit = 200) {
  const line = String(text ?? '').replace(BREAK, '\uFFFD').replace(INERT, '\uFFFD');
  return [...line].length > limit ? [...line].slice(0, limit).join('') + '…' : line;
}

// The most of a session's label, and of its place, in UTF-8 bytes; and of the node's line (round seven's finding 5).
export const NAME_BYTES = 120;
export const PLACE_BYTES = 160;
export const FRAME_BYTES = 400;
const utf8 = (text) => new TextEncoder().encode(text).length;
const clusters = (text) => (typeof Intl !== 'undefined' && typeof Intl.Segmenter === 'function'
  ? [...new Intl.Segmenter(undefined, { granularity: 'grapheme' }).segment(text)].map((part) => part.segment)
  : [...text]);

// A label as one inert line of at most `bytes` UTF-8 bytes, cut only between grapheme clusters, '…' marking a cut: one
// base character with hundreds of combining marks is cut, never the node's words around it.
export function boundLabel(text, bytes) {
  const whole = inertLine(text, Infinity);
  if (utf8(whole) <= bytes) return whole;
  const room = bytes - utf8('…');
  let kept = '', used = 0;
  for (const cluster of clusters(whole)) {
    const count = utf8(cluster);
    if (used + count > room) break;
    kept += cluster;
    used += count;
  }
  return kept + '…';
}

// The held shows, oldest first.
export function heldShows(shows) {
  return [...(shows?.values?.() ?? [])].filter((show) => show && show.id).sort((a, b) => String(a.shownAt).localeCompare(String(b.shownAt)));
}

const ROLE_WORDS = { user: 'a session of yours', lead: 'the lead', worker: 'a worker', verifier: 'a verifier' };

// What an item shows, from its value: the node's line (the node's own, or the page's same words from the item's
// fields), the session's words made inert.
export function showFacts(show) {
  const words = show.words || {};
  const session = boundLabel(show.session, NAME_BYTES), place = boundLabel(show.place, PLACE_BYTES);
  const role = ROLE_WORDS[show.role] ?? 'a session';
  // The node's line, never cut: the node's own within its bound, else the page's same words from its parts, each
  // bounded first.
  const given = show.frame ? inertLine(show.frame, Infinity) : '';
  return {
    id: String(show.id || ''),
    frame: given && utf8(given) <= FRAME_BYTES ? given : `Session “${session}”, ${role} in ${place}, on this node, shows you this`,
    session, role, place,
    warning: WARNING,
    title: inertLine(words.title, 200),
    blocks: (Array.isArray(words.blocks) ? words.blocks : []).slice(0, 4).map((block) => ({ text: inertBlock(block.text), caption: block.caption == null ? null : inertLine(block.caption, 200) })),
    shownAt: show.shownAt || '', endsAt: show.endsAt || '',
  };
}

const clock = (iso) => { const at = new Date(iso); return Number.isNaN(at.getTime()) ? '' : at.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }); };

// One item's element. `dismiss(id)`: a drafting page's (resolves with the reply); `hide(id)`: a reading page's own view.
export function showItem(show, { dismiss = null, hide = null } = {}) {
  const facts = showFacts(show);
  const said = h('div', { class: 'show-said', role: 'status' });
  const quote = h('blockquote', { class: 'show-words', 'aria-label': WORDS_LABEL });
  quote.append(h('div', { class: 'show-words-label' }, WORDS_LABEL));
  quote.append(h('p', { class: 'show-title' }, facts.title));
  let long = false;
  for (const block of facts.blocks) {
    const figure = h('figure', { class: 'show-block' });
    if (block.caption) figure.append(h('figcaption', {}, block.caption));
    const lines = block.text.split('\n');
    if (lines.length > COLLAPSED_LINES) long = true;
    figure.append(h('pre', { class: 'show-text', data: { lines: String(lines.length) } }, block.text));
    quote.append(figure);
  }
  const el = h('section', { class: 'show-item', 'aria-label': facts.frame, data: { show: facts.id, collapsed: long ? 'true' : 'false' } },
    h('div', { class: 'show-frame-line' }, facts.frame), quote,
    h('p', { class: 'show-warning' }, facts.warning));
  const controls = h('div', { class: 'show-controls' });
  const when = clock(facts.shownAt);
  if (when) controls.append(h('span', { class: 'show-when' }, `Shown at ${when}, for 30 minutes`));
  if (long) {
    const more = kit.button('quiet', { size: 's', class: 'show-more', 'aria-expanded': 'false' }, 'Show all');
    more.addEventListener('click', () => {
      const open = el.dataset.collapsed === 'true';
      el.dataset.collapsed = open ? 'false' : 'true';
      more.setAttribute('aria-expanded', open ? 'true' : 'false');
      setText(more, open ? 'Show less' : 'Show all');
    });
    controls.append(more);
  }
  if (dismiss) {
    const button = kit.button('quiet', { size: 's', class: 'show-dismiss' }, 'Dismiss');
    button.addEventListener('click', () => Promise.resolve(dismiss(facts.id)).then((reply) => { if (reply && reply.ok === false) setText(said, reply.error?.message || 'Not dismissed.'); }));
    controls.append(button);
  } else if (hide) {
    const button = kit.button('quiet', { size: 's', class: 'show-hide' }, 'Hide here');
    button.addEventListener('click', () => hide(facts.id));
    controls.append(button);
  }
  el.append(controls, said);
  return el;
}

function hiddenIds() {
  try { return new Set(JSON.parse(globalThis.sessionStorage?.getItem(HIDDEN_KEY) || '[]')); } catch { return new Set(); }
}
function keepHidden(ids) {
  try { globalThis.sessionStorage?.setItem(HIDDEN_KEY, JSON.stringify([...ids])); } catch { /* this view only, then */ }
}

// The shows' tray: its header (the node's words), one item each, drawn again when the collection changes; nothing while
// there is none. Hidden ones (a reading page's own) are left out of this page alone.
export function showTray(app) {
  const el = h('div', { class: 'show-tray', 'aria-label': 'Shown by sessions' });
  const title = kit.sectionTitle('h2', { class: 'show-tray-title' }, 'Shown to you');
  const header = h('p', { class: 'show-tray-header' }, TRAY_HEADER);
  const hidden = hiddenIds();
  const drawn = new Map();
  function update() {
    const store = app.store;
    // Nothing without the right to read shows, or while the page doesn't follow them (a refused subscription): no word
    // seen before is left drawn.
    const reads = typeof store.can !== 'function' || store.can('show.list') === true;
    const followed = typeof store.follows !== 'function' || store.follows('shows') === true;
    // Nor while the page is signed out (its access refused or taken back): nothing it saw before stays drawn.
    const signedIn = !['unpaired', 'revoked'].includes(store.state.connection);
    const shows = reads && followed && signedIn ? heldShows(store.state.shows).filter((show) => !hidden.has(show.id)) : [];
    el.hidden = shows.length === 0;
    const drafts = typeof store.can === 'function' && store.can('show.dismiss') === true;
    const kept = new Map();
    for (const show of shows) {
      const sig = JSON.stringify([show, drafts]);
      const old = drawn.get(show.id);
      kept.set(show.id, old && old.sig === sig ? old : { sig, el: showItem(show, drafts
        ? { dismiss: (id) => store.request('show.dismiss', { show: id }) }
        : { hide: (id) => { hidden.add(id); keepHidden(hidden); update(); } }) });
    }
    drawn.clear();
    for (const [id, entry] of kept) drawn.set(id, entry);
    const wanted = shows.length ? [title, header, ...[...kept.values()].map((entry) => entry.el)] : [];
    if (wanted.length !== el.children.length || wanted.some((node, index) => el.children[index] !== node)) el.replaceChildren(...wanted);
  }
  update();
  return { el, update };
}
