// This node › Reading from your devices (the seamless design's slice 6), on the node's own page: whether the user's
// other devices read this node and why not when they don't, the devices reading and the devices closed. Where the page
// acts, Stop reading from this device and Turn off send `readers.close` and take effect at once. Read again and
// Unblock only show the one line to run, with Copy: reopening is root's, so the page has no request for it. A page the
// node doesn't send `readers.state` (a reader over Tailscale, an older node) has no panel.

import * as kit from '../kit.js';
import { h } from '../dom.js';
import { t } from '../i18n.js';
import { actsFor, doButton } from '../acting.js';
import { copyLine } from './cards.js';
import { readersOf, readersWords, READERS_EVERY } from '../readers.js';

// A line to run, with what introduces it and Copy.
const lineBlock = (className, says, line, label) => h('div', { class: `readers-line ${className}` },
  h('p', { class: 'node-says' }, says), copyLine(line, label));

// A button that shows a line where `into` is, once: it sends nothing.
function showLine(label, into, block) {
  const button = kit.button('plain', { size: 's', 'aria-expanded': 'false', onclick: () => {
    button.hidden = true;
    button.setAttribute('aria-expanded', 'true');
    into.replaceChildren(block());
  } }, label);
  return button;
}

// The panel: { el, shown() (whether this page may read the state), refresh(force) (read it when never read, when the
// last answer is older than READERS_EVERY, or now with `force`), words() (the list's one word and tone) }.
// `changed`: called when an answer came, so the list beside it says the state.
export function readersPanel(app, { changed = () => {}, now = () => Date.now() } = {}) {
  const { store } = app;
  const el = h('section', { class: 'node-group readers' });
  let model = null;
  let asked = null;
  let asking = false;
  let stale = false;
  const shown = () => store.can('readers.state');

  function draw() {
    const title = kit.sectionTitle('h2', {}, t('rdTitle'));
    if (!model) {
      el.replaceChildren(title, h('p', { class: 'node-says readers-says' }, t('rdReading')));
      return;
    }
    const words = readersWords(model);
    const closes = actsFor(app, 'readers.close');
    const reads = model.state === 'on';
    const again = () => refresh(true);
    const state = h('div', { class: 'readers-state', data: { state: model.state } },
      h('p', { class: 'node-says readers-head' }, h('span', { class: words.tone === 'done' ? 'dot tone-done' : 'dot', 'aria-hidden': 'true' }), ' ',
        h('span', { class: 'readers-says' }, words.says)),
      // A state whose line is the thing to do: shown at once.
      words.lineSays ? lineBlock('readers-do', words.lineSays, model.line, t('rdTheLine')) : null);
    // Off: Read again shows root's line; nothing is sent.
    const againSlot = h('div', { class: 'readers-again-slot' });
    const readAgain = model.state === 'off' && model.line
      ? h('div', { class: 'node-act readers-reopen' }, showLine(t('rdReadAgain'), againSlot, () => lineBlock('readers-again', t('rdAgainLine'), model.line, t('rdTheLine'))), againSlot)
      : model.state === 'off' ? h('p', { class: 'node-says readers-no-line' }, t('rdAgainNoLine')) : null;
    const row = (one, reading) => {
      const slot = h('div', { class: 'readers-unblock-slot' });
      const act = reading
        ? (closes ? doButton(app, { label: t('rdStop'), kind: 'readers.close', plain: true, size: 's', args: () => ({ device: one.id }), busy: t('rdStopping'), done: again }).el : null)
        : (one.line ? showLine(t('rdUnblock'), slot, () => lineBlock('readers-unblock', t('rdUnblockLine', { name: one.label }), one.line, t('rdTheLine'))) : null);
      return h('li', { class: 'readers-device', data: { reads: reading ? 'yes' : 'no' } },
        h('div', { class: 'readers-device-row' },
          h('span', { class: 'readers-device-name', title: one.name || one.id }, one.label),
          one.systemWords ? h('span', { class: 'readers-device-system' }, one.systemWords) : null,
          h('span', { class: 'readers-device-state' }, reading ? t('rdReadingNow') : t('rdClosed')),
          act),
        reading ? null : slot);
    };
    const reading = reads ? h('div', { class: 'readers-list readers-reading' },
      kit.sectionTitle('p', { class: 'col-title' }, t('rdDevicesReading', { n: model.readers.length })),
      model.readers.length ? h('ul', { class: 'readers-devices' }, model.readers.map((one) => row(one, true)))
        : h('p', { class: 'node-says readers-none' }, t('rdNoneReading'))) : null;
    const closed = model.closed.length ? h('div', { class: 'readers-list readers-closed' },
      kit.sectionTitle('p', { class: 'col-title' }, t('rdDevicesClosed', { n: model.closed.length })),
      h('ul', { class: 'readers-devices' }, model.closed.map((one) => row(one, false)))) : null;
    // Turn off: every device at once, asked twice; only while reads are on.
    const turnOff = reads && closes ? h('div', { class: 'node-act readers-off' }, h('p', { class: 'node-says' }, t('rdTurnOffWords')),
      doButton(app, { label: t('rdTurnOff'), kind: 'readers.close', danger: true, confirm: t('rdTurnOffSure'), busy: t('rdTurningOff'), args: () => ({ all: true }), done: again }).el) : null;
    // A page that reads without acting sees it all and closes nothing from here.
    const readsOnly = reads && !closes ? h('p', { class: 'confirm-note readers-reads-only' }, t('rdReadsOnly'), ' ', h('code', null, 'vibeswitcher web')) : null;
    el.replaceChildren(...[title, state, readAgain, reading, closed, turnOff, readsOnly].filter(Boolean));
  }

  function refresh(force = false) {
    if (!shown()) return;
    // A closing that lands while a read is out: that read may be from before it, so the state is read once more.
    if (asking) { if (force) stale = true; return; }
    if (!force && asked !== null && now() - asked < READERS_EVERY) return;
    asking = true;
    stale = false;
    asked = now();
    if (!model) draw();
    store.read('readers.state', {}).then((reply) => {
      asking = false;
      if (stale) return refresh(true);
      model = readersOf(reply);
      draw();
      changed();
    }, () => { asking = false; });
  }

  return { el, shown, refresh, words: () => (model ? readersWords(model) : { meta: '', tone: '' }), model: () => model };
}
