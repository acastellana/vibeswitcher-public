// The node's identity, drawn (js/nodeid.js reads it): one element at three sizes, so the page never leaves a doubt
// which machine a tab shows or where an action will happen (the web UI design's "The node you are on", 2026-11-29).
// - `nodeIdentity({ kind: 'head' })`: the left column's head, where the brand stood: the tile, the name, its system and
//   whether it answers, This node's notices beside it; a link to This node.
// - `nodeIdentity({ kind: 'strip' })`: the same at the top of every screen where the left column is a drawer (900 px
//   and under), so a phone sees it without opening the drawer.
// - `nodeTag(id)`: the tile and the name inline, in a sentence ("New project on [d] devbox").
// The fleet view grows from these: the head becomes the switcher listing each node as this element, each item there
// tagged with `nodeTag`.

import { h, setText, setClass } from '../dom.js';
import { icon } from '../marks.js';
import { t, tParts } from '../i18n.js';
import { subLine, roomWords } from '../nodeid.js';

// The tile: the name's letter in its tint (drawn by the stylesheet from `data-initial`, so the words around it stay
// the name alone), or the node mark when there is no name. `size`: 'm' (the frame's), 's' (a tag's).
export function nodeTile(id, { size = 'm' } = {}) {
  const tint = id.initial ? `node-tint-${id.tint}` : 'node-tint-none';
  return id.initial ? h('span', { class: `node-tile node-tile-${size} ${tint}`, 'aria-hidden': 'true', data: { initial: id.initial } })
    : h('span', { class: `node-tile node-tile-${size} ${tint}`, 'aria-hidden': 'true' }, icon('node', size === 's' ? 12 : 16));
}

// The whole identity in one line, for a tooltip: "devbox · Linux · at 192.168.1.20:8765 · Connected".
export function identityWords(id) {
  return [id.name || t('thisNode'), id.systemWords, id.host ? t('niAt', { host: id.host }) : null, id.reachWords,
    id.from === 'remembered' ? t('niRememberedHere') : null].filter(Boolean).join(' · ');
}

// The frame's element: { el, update(id, { notices, asked, current }) }. `notices`: This node's notices and offers,
// said beside the name ("1 notice"); `asked`: something there needs you (the asking colour); `current`: This node shown.
export function nodeIdentity({ kind = 'head' } = {}) {
  const tile = h('span', { class: 'node-id-tile' });
  const name = h('span', { class: 'node-id-name' });
  const dot = h('span', { class: 'node-dot', 'aria-hidden': 'true' });
  const sub = h('span', { class: 'node-id-sub' });
  const reading = h('span', { class: 'node-room', hidden: true });
  const hold = h('span', { class: 'node-room-hold', hidden: true });
  const notices = h('span', { class: 'node-id-notices', hidden: true });
  // The name with This node's notices beside it on the first line; under both, its system and whether it answers.
  const el = h('a', { class: `node-id node-id-${kind}`, href: '#/network' }, tile,
    h('span', { class: 'node-id-words' }, h('span', { class: 'node-id-top' }, name, notices), h('span', { class: 'node-id-line' }, dot, sub), reading, hold),
    // It opens Network (2026-11-29): said by the chevron at rest, not only by a pointer's hover.
    h('span', { class: 'node-id-go', 'aria-hidden': 'true' }, icon('chevron', 12)));
  let tileKey = '';
  return {
    el,
    update(id, { notices: count = 0, asked = false, current = false } = {}) {
      const key = `${id.initial}|${id.tint}`;
      if (key !== tileKey) { tileKey = key; tile.replaceChildren(nodeTile(id)); }
      // Without a name, the address names it (as in the tab's title), whether it answers under it.
      setText(name, id.label);
      setText(sub, subLine(id));
      const room = roomWords(id.room, id.systemWords);
      reading.hidden = !room;
      setText(reading, (kind === 'head' ? room?.short : room?.summary) || '');
      hold.hidden = !room?.holds.length;
      setText(hold, (kind === 'head' ? room?.shortHold : room?.holds[0]) || '');
      setClass(hold, 'waits', !!room?.holdWaits);
      dot.className = `node-dot reach-${id.reach}`;
      setText(notices, count ? t('placeNotices', { n: count }) : '');
      notices.hidden = !count;
      setClass(el, 'asked', asked);
      setClass(el, 'remembered', id.from === 'remembered');
      el.title = [identityWords(id), room?.summary, ...(room?.holds || []), t('niOpens')].filter(Boolean).join('. ');
      el.setAttribute('aria-label', [t('niLabel', { name: id.label, line: subLine(id) }), room?.summary, ...(room?.holds || []), count ? t('placeNotices', { n: count }) : null].filter(Boolean).join(', '));
      if (current) el.setAttribute('aria-current', 'page'); else el.removeAttribute('aria-current');
    },
  };
}

// The tile and the name inline (its short form: a heading or a line keeps its own words in sight), the whole on hover:
// what a sentence names the node by.
export function nodeTag(id) {
  return h('span', { class: 'node-tag', title: identityWords(id) }, nodeTile(id, { size: 's' }), h('span', { class: 'node-tag-name' }, id.short || id.label));
}

// A sentence with the node's tag in it: `key`'s words with `{node}` the tag ("New project on [d] devbox").
export function onNode(key, id, values = {}) {
  return tParts(key, { ...values, node: nodeTag(id) });
}
