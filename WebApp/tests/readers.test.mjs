// This node › Reading from your devices (the seamless design's slice 6): whether the user's other devices read this
// node's page and why not when they don't, the devices reading and the devices closed, Stop reading from this device
// and Turn off (`readers.close`, at once), and for Read again and Unblock only the one line to run, with Copy: reopening
// is root's, so the page never sends it. Read from the node's own page (`readers.state`); a reader over Tailscale is
// sent neither kind, so it has no panel and no buttons. Drawn on tests/fakedom.test.mjs's stand-in DOM.
// Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { installDom, find, findAll, byClass } from './fakedom.test.mjs';

process.env.TZ = 'UTC';
installDom();
const { setLanguage, t, TABLES } = await import('../js/i18n.js');
const { readersOf, readersWords, READER_STATES } = await import('../js/readers.js');
const { readersPanel } = await import('../js/views/readers.js');
const { nodeView } = await import('../js/views/node.js');

const flush = () => new Promise((resolve) => setImmediate(resolve));
const text = (node) => node?.textContent || '';
const buttonNamed = (el, words) => find(el, (node) => node.tag === 'button' && !node.hidden && node.textContent.trim() === words);
const lines = (el) => findAll(el, byClass('copy-text')).map(text);

const MAC = { id: 'nMacCNTRL11', name: 'studio-mac.tail1234.ts.net', system: 'macos' };
const PHONE = { id: 'nPhoneCNTRL2', name: 'phone.tail1234.ts.net', system: 'ios' };
const AGAIN = 'sudo -k /usr/local/libexec/vibeswitcher-trust --reads on --from 7';
const UNBLOCK = 'sudo -k /usr/local/libexec/vibeswitcher-trust --unblock nPhoneCNTRL2 --from 7';
const SETUP = "sudo -k sh -c 'install the endpoint'";
const ON = { state: 'on', readers: [MAC], closed: [{ ...PHONE, line: UNBLOCK }] };

// An app as the panel reads it: the kinds this connection may send, whether it acts, each request recorded and
// answered by `reply(kind, args)`.
function fakeApp({ kinds = ['readers.state', 'readers.close'], acts = true, reply = () => ({ ok: true, result: ON }), route = { name: 'node', group: 'readers' }, state = {} } = {}) {
  const sent = [];
  const answer = (kind, args) => { sent.push({ kind, args }); return Promise.resolve(reply(kind, args)); };
  const store = {
    state: { node: null, connection: 'live', phrase: null, pageWords: null, sessions: new Map(), leads: new Map(), boards: new Map(), cards: new Map(),
      cardKeys: new Map(), acting: new Map(), draftRefused: new Map(), sessionDraftRefused: new Map(), plugins: null, ...state },
    acts: () => acts,
    can: (kind) => kinds.includes(kind),
    subscribe() { return () => {}; },
    read: answer,
    request: answer,
    cardKey: (id) => id,
    draftOf: () => null,
    sessionDraftOf: () => null,
  };
  return { store, sent, ui: { state: { route }, subscribe() {}, go() {} }, later: () => () => {} };
}

async function panelOf(options) {
  const app = fakeApp(options);
  const panel = readersPanel(app);
  panel.refresh();
  await flush();
  return { app, panel, el: panel.el };
}

test('readersOf: fail closed; only a state the page knows, stable ids, MagicDNS names and one printable line', () => {
  for (const reply of [undefined, null, { ok: false, error: { code: 'voice' } }, { ok: true }, { ok: true, result: {} }, { ok: true, result: { state: 'open sesame' } },
    { ok: true, result: { state: ['on'] } }]) {
    assert.deepEqual(readersOf(reply), { state: 'unknown', operator: null, line: null, readers: [], closed: [] }, JSON.stringify(reply));
  }
  const got = readersOf({ ok: true, result: { state: 'on', line: 'sudo true\nrm -rf ~', operator: 'x', readers: [
    MAC, { ...MAC }, { id: 'bad id', name: 'x.tail1234.ts.net' }, { id: 'nOther0001', name: 'evil.example.com', system: 'plan 9' }, 'nMacCNTRL11', null,
  ], closed: [{ ...PHONE, line: UNBLOCK }, { id: 'nTablet0003', line: 'sudo -k x --unblock other --from 7‮' }, { id: '$(reboot)', line: 'sudo reboot' }] } });
  assert.equal(got.state, 'on');
  assert.equal(got.line, null, 'two lines are never one line to paste');
  assert.equal(got.operator, null, 'an operator is said only with its state');
  assert.deepEqual(got.readers.map((one) => [one.id, one.label, one.systemWords]), [['nMacCNTRL11', 'studio-mac', 'Mac'], ['nOther0001', 'nOther0001', null]]);
  assert.deepEqual(got.closed.map((one) => [one.id, one.label, one.line]), [['nPhoneCNTRL2', 'phone', UNBLOCK], ['nTablet0003', 'nTablet0003', null]]);
  assert.equal(readersOf({ ok: true, result: { state: 'operator', operator: 'someone' } }).operator, 'someone');
  assert.equal(readersOf({ ok: true, result: { state: 'operator', operator: 'al\u001b[31m\nbert' } }).operator, null);
  assert.equal(readersOf({ ok: true, result: { state: 'off', line: 'x'.repeat(3000) } }).line, null);
});

test('each state’s words: on, not set up, off, an operator by its name, the serve entry, custody, retired, needs updating, a Mac', async () => {
  setLanguage('en');
  const said = {
    on: /^On: your other devices read this node’s page with no code\./,
    'not-set-up': /^Not set up: reading from your other devices hasn’t been set up on this node\./,
    off: /^Off: reads are turned off, so none of your other devices reads this node\./,
    operator: /^Off: an account on this computer can change what Tailscale serves \(Tailscale’s operator: someone\)\. Clear it if nothing else needs it\./,
    'not-exact': /^Off: Tailscale’s serve entry for this node isn’t exactly the one the setup made/,
    custody: /^Off: this node can’t be sure its address has always been its own/,
    retired: /^Off for good at this address: it once served something that wasn’t this node’s\./,
    'needs-update': /^Off: the service that serves your other devices needs updating\./,
    mac: /^Reading from your other devices isn’t available on a Mac node yet\.$/,
    unknown: /^Not known: this node didn’t say/,
  };
  assert.deepEqual(Object.keys(said).sort(), [...READER_STATES, 'unknown'].sort(), 'every state has its words');
  for (const [state, words] of Object.entries(said)) {
    const model = readersOf({ ok: true, result: { state, operator: 'someone', line: SETUP } });
    assert.match(readersWords(model).says, words, state);
    const { el } = await panelOf({ reply: () => ({ ok: true, result: { state, operator: 'someone', line: state === 'on' || state === 'mac' ? undefined : SETUP } }) });
    assert.match(text(find(el, byClass('readers-says'))), words, `${state}: drawn`);
    assert.equal(find(el, byClass('readers-state')).dataset.state, state);
  }
  // In Spanish too: every word of the panel has its own.
  for (const key of Object.keys(TABLES.en).filter((one) => /^rd[A-Z]/.test(one))) assert.ok(TABLES.es[key], `es: ${key}`);
  setLanguage('es');
  assert.match(readersWords(readersOf({ ok: true, result: { state: 'mac' } })).says, /todavía no está disponible en un nodo Mac/);
  setLanguage('en');
});

test('on: the devices reading, each with Stop reading from this device, and Turn off; each sends readers.close and the panel reads again', async () => {
  setLanguage('en');
  let now = ON;
  const { app, el } = await panelOf({ reply: (kind, args) => {
    if (kind === 'readers.close') {
      now = args.all ? { state: 'off', line: AGAIN, closed: ON.closed } : { state: 'on', readers: [], closed: [{ ...MAC, line: 'sudo -k /usr/local/libexec/vibeswitcher-trust --unblock nMacCNTRL11 --from 7' }, ...ON.closed] };
      return { ok: true, result: { closed: args.all ? 'all' : 'device' } };
    }
    return { ok: true, result: now };
  } });
  const reading = findAll(el, byClass('readers-device')).filter((row) => row.dataset.reads === 'yes');
  assert.deepEqual(reading.map((row) => text(find(row, byClass('readers-device-name')))), ['studio-mac']);
  assert.match(text(reading[0]), /Mac/);
  buttonNamed(reading[0], t('rdStop')).click();
  await flush();
  assert.deepEqual(app.sent.map((one) => [one.kind, one.args]), [['readers.state', {}], ['readers.close', { device: 'nMacCNTRL11' }], ['readers.state', {}]]);
  assert.equal(findAll(el, byClass('readers-device')).filter((row) => row.dataset.reads === 'yes').length, 0, 'it reads no more');
  assert.match(text(find(el, byClass('readers-none'))), /No device is reading now\./);
  // Turn off asks first (a second click), then closes them all.
  const off = buttonNamed(el, t('rdTurnOff'));
  off.click();
  assert.equal(app.sent.length, 3, 'the first click only asks');
  off.click();
  await flush();
  assert.deepEqual(app.sent.slice(3).map((one) => [one.kind, one.args]), [['readers.close', { all: true }], ['readers.state', {}]]);
  assert.equal(find(el, byClass('readers-state')).dataset.state, 'off');
  assert.equal(buttonNamed(el, t('rdTurnOff')), null, 'nothing to turn off once off');
});

test('the reopen line is shown, never run: Read again and Unblock only show the one line with Copy; no request is sent', async () => {
  setLanguage('en');
  const { app, el } = await panelOf({ reply: () => ({ ok: true, result: { state: 'off', line: AGAIN, closed: [{ ...PHONE, line: UNBLOCK }, { id: 'nTablet0003' }] } }) });
  assert.deepEqual(lines(el), [], 'no line until it is asked for');
  buttonNamed(el, t('rdReadAgain')).click();
  await flush();
  assert.deepEqual(lines(el), [AGAIN]);
  assert.match(text(find(el, byClass('readers-again'))), /Turning reads back on is done as root on this computer/);
  assert.ok(find(el, byClass('copy-button')), 'with Copy');
  const closed = findAll(el, byClass('readers-device')).filter((row) => row.dataset.reads === 'no');
  assert.deepEqual(closed.map((row) => text(find(row, byClass('readers-device-name')))), ['phone', 'nTablet0003']);
  buttonNamed(closed[0], t('rdUnblock')).click();
  await flush();
  assert.deepEqual(lines(el), [AGAIN, UNBLOCK]);
  // A closed device the node gave no line for has no Unblock to show.
  assert.equal(buttonNamed(closed[1], t('rdUnblock')), null);
  assert.deepEqual(app.sent.map((one) => one.kind), ['readers.state'], 'reading the state is all the page ever sent');
  // The lines are text: nothing in the panel is a link or a form that could run one.
  assert.deepEqual(findAll(el, (node) => node.tag === 'a' || node.tag === 'form' || node.tag === 'input'), []);
});

test('the states with a line show it at once: the setup line, the operator’s, the update’s', async () => {
  setLanguage('en');
  for (const state of ['not-set-up', 'operator', 'retired', 'needs-update']) {
    const { app, el } = await panelOf({ reply: () => ({ ok: true, result: { state, operator: 'someone', line: SETUP } }) });
    assert.deepEqual(lines(el), [SETUP], state);
    assert.equal(buttonNamed(el, t('rdTurnOff')), null, `${state}: nothing reads, nothing to turn off`);
    assert.deepEqual(app.sent.map((one) => one.kind), ['readers.state']);
  }
  // With the kill switch off the node says only "not set up": no line, no device, no button.
  const { el } = await panelOf({ reply: () => ({ ok: true, result: { state: 'not-set-up' } }) });
  assert.deepEqual(lines(el), []);
  assert.deepEqual(findAll(el, (node) => node.tag === 'button'), []);
  assert.deepEqual(findAll(el, byClass('readers-device')), []);
});

test('the buttons are absent for a reader: a page that isn’t sent the kinds has no panel; one that reads without acting has no Stop or Turn off', async () => {
  setLanguage('en');
  // A reader over Tailscale: its hello lists neither kind. Nothing is asked and nothing is drawn.
  const reader = await panelOf({ kinds: ['status', 'questions', 'subscribe'], acts: false });
  assert.equal(reader.panel.shown(), false);
  assert.deepEqual(reader.app.sent, []);
  assert.deepEqual(findAll(reader.el, (node) => node.tag === 'button'), []);
  // The node's own page, reading only: the state and the devices, no button that closes; the lines still shown.
  const reads = await panelOf({ kinds: ['readers.state'], acts: false });
  assert.equal(reads.panel.shown(), true);
  assert.equal(buttonNamed(reads.el, t('rdStop')), null);
  assert.equal(buttonNamed(reads.el, t('rdTurnOff')), null);
  assert.match(text(find(reads.el, byClass('readers-reads-only'))), /This page only reads/);
  assert.ok(buttonNamed(reads.el, t('rdUnblock')), 'a line to copy is no act');
  // Acting, but the node doesn't list the closing (an older node): no button either.
  const older = await panelOf({ kinds: ['readers.state'], acts: true });
  assert.equal(buttonNamed(older.el, t('rdTurnOff')), null);
  // This node's list has the group only for a page that may read the state.
  const node = JSON.parse(readFileSync(new URL('../wire/vectors.json', import.meta.url), 'utf8'))['snapshot.node'].entries[0].value;
  const listed = (kinds) => {
    const view = nodeView(fakeApp({ kinds, route: { name: 'node' }, state: { node } }));
    return findAll(view.el, (one) => one.getAttribute?.('href') === '#/node/readers').length;
  };
  assert.equal(listed(['status', 'subscribe']), 0);
  assert.ok(listed(['readers.state']) >= 1);
});

test('a closing that lands while a read is out is followed by one more read: the panel never keeps the answer from before it', async () => {
  setLanguage('en');
  const waiting = [];
  let closed = false;
  const app = fakeApp({ reply: (kind) => {
    if (kind === 'readers.close') { closed = true; return { ok: true, result: { closed: 'device' } }; }
    const answer = closed ? { state: 'on', readers: [] } : ON;
    return new Promise((resolve) => waiting.push(() => resolve({ ok: true, result: answer })));
  } });
  const panel = readersPanel(app);
  panel.refresh();
  waiting.shift()();
  await flush();
  // A read goes out (the 30 s look), still answering from before; Stop lands meanwhile.
  panel.refresh(true);
  buttonNamed(panel.el, t('rdStop')).click();
  await flush();
  waiting.shift()();
  await flush();
  assert.equal(waiting.length, 1, 'read once more after the closing');
  waiting.shift()();
  await flush();
  assert.equal(findAll(panel.el, byClass('readers-device')).filter((row) => row.dataset.reads === 'yes').length, 0);
});

test('a refusal is said in place: the node’s words beside the button, nothing drawn as closed', async () => {
  setLanguage('en');
  const { el } = await panelOf({ reply: (kind) => (kind === 'readers.close'
    ? { ok: false, error: { code: 'refused', message: 'the endpoint isn’t running' } } : { ok: true, result: ON }) });
  const row = findAll(el, byClass('readers-device')).find((one) => one.dataset.reads === 'yes');
  buttonNamed(row, t('rdStop')).click();
  await flush();
  assert.match(text(find(el, byClass('refused'))), /the endpoint isn’t running/);
  assert.equal(findAll(el, byClass('readers-device')).filter((one) => one.dataset.reads === 'yes').length, 1);
});
