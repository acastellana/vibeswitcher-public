// This node › Reading from your devices (the seamless design's slice 6): the node's answer to `readers.state` as the
// page draws it, and its words. The node's own page reads whether the user's other devices read this node over
// Tailscale, why not when they don't, the devices reading and the devices closed, and the one line to run where a
// change is root's (turning reads back on, unblocking a device, the setup). The page shows such a line to be copied;
// it never sends it anywhere.

import { t } from './i18n.js';
import { isTailnetName, SYSTEM_WORDS } from './network.js';

// The states the node says (`WireKinds.ReadersState.states`); anything else is drawn as not known.
export const READER_STATES = ['on', 'not-set-up', 'off', 'operator', 'not-exact', 'custody', 'retired', 'needs-update', 'mac'];
// How long an answer is taken as current while This node is shown (the design's "30 s look").
export const READERS_EVERY = 30_000;

// A Tailscale stable id as the node takes one for `readers.close`: 4 to 40 letters and digits.
const isStableID = (id) => typeof id === 'string' && /^[A-Za-z0-9]{4,40}$/.test(id);
// A line to paste: one line of printable ASCII. Anything else (a second line, a control or bidirectional character
// that would show one thing and paste another) is never shown as a line.
const lineOf = (line) => (typeof line === 'string' && /^[\x20-\x7e]{1,2000}$/.test(line) ? line : null);
// An operator's name: short, with no control or format character.
const nameOf = (name) => (typeof name === 'string' && /^[^\p{C}�]{1,64}$/u.test(name) ? name : null);

// One device as a row shows it: { id, name, label (its machine name, else its id), systemWords, line }.
function device(value) {
  if (!value || !isStableID(value.id)) return null;
  const name = isTailnetName(value.name) ? value.name : null;
  const system = typeof value.system === 'string' && /^[a-z0-9]{1,16}$/.test(value.system) ? value.system : null;
  return { id: value.id, name, label: name ? name.split('.')[0] : value.id, systemWords: system ? SYSTEM_WORDS[system] || system : null, line: lineOf(value.line) };
}

function devices(list) {
  const seen = new Set();
  const out = [];
  for (const value of Array.isArray(list) ? list : []) {
    const one = device(value);
    if (!one || seen.has(one.id)) continue;
    seen.add(one.id);
    out.push(one);
  }
  return out;
}

// The node's reply (`store.read('readers.state')`) as the panel draws it. Fail closed: a refusal, an older node or a
// state this page doesn't know is `unknown`, with no device and no line.
// { state, operator, line, readers: [device], closed: [device] }.
export function readersOf(reply) {
  const result = reply?.ok ? reply.result : null;
  if (!result || !READER_STATES.includes(result.state)) return { state: 'unknown', operator: null, line: null, readers: [], closed: [] };
  const { state } = result;
  return {
    state,
    operator: state === 'operator' ? nameOf(result.operator) : null,
    line: lineOf(result.line),
    readers: state === 'on' ? devices(result.readers).map((one) => ({ ...one, line: null })) : [],
    closed: state === 'mac' || state === 'not-set-up' ? [] : devices(result.closed),
  };
}

const SAYS = { on: 'rdOn', 'not-set-up': 'rdNotSetUp', off: 'rdOff', 'not-exact': 'rdNotExact', custody: 'rdCustody', retired: 'rdRetired',
  'needs-update': 'rdNeedsUpdate', mac: 'rdMac', unknown: 'rdUnknown' };
// What introduces the state's line, where it has one shown at once (Read again's is shown when asked for).
const LINE_SAYS = { 'not-set-up': 'rdSetupLine', operator: 'rdOperatorLine', retired: 'rdRetiredLine', 'needs-update': 'rdUpdateLine' };

// A model's words: { says (the state, and why not when reads aren't on), meta (the list's one word), tone,
// lineSays (what introduces its line; null when none is shown at once) }.
export function readersWords(model) {
  const { state } = model;
  const says = state === 'operator' ? (model.operator ? t('rdOperator', { name: model.operator }) : t('rdOperatorUnnamed')) : t(SAYS[state] || 'rdUnknown');
  const meta = state === 'on' ? t('noOn') : state === 'not-set-up' ? t('rdMetaNotSetUp') : state === 'mac' ? t('rdMetaNotYet') : state === 'unknown' ? '' : t('noOff');
  return { says, meta, tone: state === 'on' ? 'done' : '', lineSays: model.line && LINE_SAYS[state] ? t(LINE_SAYS[state]) : null };
}
