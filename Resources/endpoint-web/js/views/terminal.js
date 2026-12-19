// The reader's stand-in for js/views/terminal.js (scripts/endpoint-web-build.sh puts it in its place): no terminal.
// The node sends a reader no terminal frame and lists it no terminal kind; this page holds no terminal code either
// (xterm.js and js/terminal.js are left out of the build with it).
import { h } from '../dom.js';

export function terminalView() {
  return { el: h('div', { class: 'reader-none', hidden: true, 'aria-hidden': 'true' }), show() {}, hide() {}, focus() {} };
}
