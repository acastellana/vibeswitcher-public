// The reader's stand-in for js/views/composer.js (scripts/endpoint-web-build.sh puts it in its place): no message box.
// The callers get the same shape back, so the views are the node's own page's unchanged, but nothing here is a field
// one can type in or a form that sends: `el` is an empty element that never shows, the input and the button are never
// put in the page, `onSend` is never called and nothing is kept in storage.
import { h } from '../dom.js';

export const MAX_HEIGHT = 200;
export const softKeyboard = () => false;
export function keyAction() { return null; }
export function keepFor() {}

export function composer({ button = null } = {}) {
  // Never in the document: what a caller sets on it goes nowhere.
  const input = h('textarea', { disabled: true });
  const send = button || h('span', null);
  send.hidden = true;
  // A caller puts its own controls beside the button (`el.insertBefore(x, button)`): they land in an element that
  // never shows (style.css's `.reader-none`).
  const el = h('div', { class: 'reader-none', hidden: true, 'aria-hidden': 'true' }, send);
  const notice = h('span', { class: 'reader-none', hidden: true });
  let key = null;
  return {
    el, input, button: send, notice,
    get key() { return key; },
    get value() { return ''; },
    set value(text) {},
    setMode() {},
    setKey(next) { key = next; },
    grow() {},
    say() {},
    clear() {},
    focus() {},
    refused() {},
    get failed() { return null; },
    setEmpty() {},
  };
}
