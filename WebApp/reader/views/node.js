// The reader's stand-in for js/views/node.js (scripts/endpoint-web-build.sh puts it in its place): no This node
// screen (its notices, logs, updates, pairing and settings are the node's own page's). Network's card of the node
// still names its build, so that one drawing is kept, as the node's own page draws it.
import { h } from '../dom.js';
import { dateTime } from '../words.js';
import { t } from '../i18n.js';

export const nodeHref = () => '#/network';
export const shortHash = (commit) => String(commit || '').slice(0, 7);
const hash = (commit) => h('code', { class: 'node-hash', title: commit }, shortHash(commit));

export function buildWords({ commit, name = null, since: from = null }) {
  const parts = [];
  if (name) parts.push(h('span', { class: 'node-build-name' }, name));
  if (from) parts.push(h('span', { class: 'node-build-date', title: dateTime(from) }, t('noBuildSince', { date: dateTime(from, { date: 'medium' }) })));
  return h('span', { class: 'node-build' }, parts.flatMap((part, index) => (index ? [' · ', part] : [part])), parts.length ? ' ' : null, hash(commit));
}

export function nodeView() {
  return { el: h('div', { class: 'reader-none', hidden: true, 'aria-hidden': 'true' }), focusSearch() {}, columns: null };
}
