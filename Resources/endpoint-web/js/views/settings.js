// The reader's stand-in for js/views/settings.js (scripts/endpoint-web-build.sh puts it in its place): no settings.
// A reader is sent none (`settings` is off its allowlist) and changes none; a link that would open them opens home.
import { h } from '../dom.js';

export function settingsHref() { return '#/'; }

export function settingsView() {
  return { el: h('div', { class: 'reader-none', hidden: true, 'aria-hidden': 'true' }), focusSearch() {}, columns: null };
}
