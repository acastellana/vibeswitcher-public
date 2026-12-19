// The node this page shows, as the page names it (2026-11-29, the web UI design's "The node you are on"): its
// machine's name and system (the `node` value's `machine`, from the node's own host name), whether it answers now, and
// the address the page came from. No page in it: views/nodeid.js draws it, app.js puts the name first in the tab's
// title. A page shows one node; the fleet view lists several of these.
//
// The name is the node's (made inert there): here it is text again, with what could act or hide taken out once more
// (controls, format and direction characters shown as a mark) and cut, so an odd or long name never breaks a line.

import { lang, t } from './i18n.js';

// The longest name shown, in characters (the node cuts at 64 too); the layout elides it further.
export const NAME_LIMIT = 64;
// The longest name a label or a line of words holds ("Folder on …", "Everything on …"): longer, it ends in "…", the
// whole on hover.
export const SHORT_LIMIT = 24;
// The longest name the tab's title starts with: a long one still leaves the view's name in sight.
export const TITLE_LIMIT = 32;
// How many tints the tile has: one picked from the name, so two nodes' tabs differ at a glance.
export const TINTS = 6;
// This browser's memory of the node it last showed here while paired (the origin's own storage, beside `vs.frame`).
export const REMEMBERED = 'vs.node';

const SYSTEMS = { linux: 'Linux', macos: 'macOS' };

// `raw` as a name to show: trimmed; controls, format, separators and private-use characters shown as a mark; cut at
// NAME_LIMIT with an ellipsis. Null when nothing is left.
export function shownName(raw) {
  if (typeof raw !== 'string') return null;
  // eslint-disable-next-line no-control-regex
  // Spaces, tabs and line breaks are one space first (a name is one line); then what could act or hide is a mark.
  const text = raw.replace(/\s+/g, ' ').trim().replace(/[\u0000-\u001f\u007f-\u009f]|\p{Cf}|\p{Zl}|\p{Zp}|\p{Co}/gu, '\ufffd');
  if (!text) return null;
  const chars = [...text];
  return chars.length > NAME_LIMIT ? chars.slice(0, NAME_LIMIT).join('') + '…' : text;
}

// The system in words: Linux, macOS; null for one this page doesn't know.
export const systemWords = (system) => SYSTEMS[system] || null;

// Whether the page reaches the node now, from the connection (store.state.connection) and app.js's `unreachable`:
// 'live', 'reconnecting', 'connecting', 'down' (no answer for a while), 'unpaired' (not paired, or access taken back).
export function reachOf(connection, unreachable = false) {
  if (connection === 'unpaired' || connection === 'revoked') return 'unpaired';
  if (connection === 'connecting') return unreachable ? 'down' : 'connecting';
  if (connection === 'reconnecting') return 'reconnecting';
  return 'live';
}
const REACH_WORDS = { live: 'niLive', reconnecting: 'niReconnecting', connecting: 'niConnecting', down: 'niDown', unpaired: 'niUnpaired' };
export const reachWords = (reach) => t(REACH_WORDS[reach] || 'niLive');

// `text` cut at `limit` characters, with an ellipsis.
export function cut(text, limit) {
  const chars = [...String(text || '')];
  return chars.length > limit ? chars.slice(0, limit - 1).join('') + '…' : chars.join('');
}

// The name's tint, 0 to TINTS - 1: the same name always the same.
export function tintOf(name) {
  let hash = 0;
  for (const char of String(name || '')) hash = (hash * 31 + char.codePointAt(0)) >>> 0;
  return hash % TINTS;
}

// The tile's letter: the name's first letter or digit, upper case; null when it has none (the node mark then).
export function initialOf(name) {
  const found = /[\p{L}\p{N}]/u.exec(String(name || ''));
  return found ? found[0].toLocaleUpperCase() : null;
}

// The name this browser last saw here while paired, read as untrusted (shown inert and cut): { name, system } or null.
export function recall(storage = globalThis.localStorage) {
  try {
    const kept = JSON.parse(storage?.getItem(REMEMBERED) || 'null');
    const name = shownName(kept?.name);
    return name ? { name, system: SYSTEMS[kept.system] ? kept.system : null } : null;
  } catch { return null; }
}
// Keeps the node's name for this address (a paired page's), or forgets it (`machine` null: the user revoked here).
export function remember(machine, storage = globalThis.localStorage) {
  try {
    if (!machine) { storage?.removeItem(REMEMBERED); return; }
    const kept = JSON.stringify({ name: machine.name, system: machine.system || null });
    if (storage?.getItem(REMEMBERED) !== kept) storage?.setItem(REMEMBERED, kept);
  } catch { /* a private window: nothing kept */ }
}

// Whether this browser keeps the node's name now (`vs.node`): a page that shows the node live, its name from the node,
// and differing from what is kept; never again in a page whose user revoked from it (`forgotten`), whatever the node
// value it still holds says (a revoked page keeps its last value, and its connection changes after).
export function keepsName(id, { connection, kept = null, forgotten = false } = {}) {
  return !forgotten && connection === 'live' && id.from === 'node' && !!id.name && (kept?.name !== id.name || kept?.system !== id.system);
}

// The node's identity now: {
//   name       the machine's name, or null (an older node, or not known yet)
//   from       where the name comes from: 'node' (its value), 'remembered' (this browser's memory, while the page
//              connects with its token), or null
//   system     'linux' | 'macos' | null, and `systemWords`
//   reach      reachOf, and `reachWords`
//   host       the address the page came from (location.host)
//   label      what names it in a line: the name, else the address, else "This node"
//   short      the label cut at SHORT_LIMIT, for a label or a line of words
//   older      true when the node answers but sends no name (a build before it)
//   initial, tint   the tile's
// }
export function identity(state, { unreachable = false, host = globalThis.location?.host || '', remembered = null } = {}) {
  const reach = reachOf(state?.connection, unreachable);
  const machine = state?.node?.machine;
  const sent = shownName(machine?.name);
  // While paired and waiting for the node (its token in this tab), this browser's memory; never on a page that isn't
  // paired, which knows only its address.
  const kept = !sent && (reach === 'connecting' || reach === 'down') && remembered ? remembered : null;
  const name = sent || kept?.name || null;
  const system = sent ? (SYSTEMS[machine.system] ? machine.system : null) : kept?.system || null;
  return {
    name,
    from: sent ? 'node' : kept ? 'remembered' : null,
    system,
    systemWords: systemWords(system),
    reach,
    reachWords: reachWords(reach),
    room: reach === 'live' ? state?.node?.room : null,
    host: String(host || ''),
    label: name || host || t('thisNode'),
    short: cut(name || host || t('thisNode'), SHORT_LIMIT),
    older: !sent && !!state?.node && reach !== 'unpaired',
    initial: initialOf(name),
    tint: tintOf(name || host),
  };
}

// The line under the name: its system and whether it answers ("Linux · Connected"); without a name (the address is
// the name line then: `label`), whether it answers alone.
export function subLine(id) {
  return [id.name ? id.systemWords : null, id.reachWords].filter(Boolean).join(' · ');
}

// The tab's title: the node first, so two nodes' tabs differ in the tab bar ("devbox — example-site · VibeSwitcher";
// "devbox — VibeSwitcher" with no view). Without a name, the address. notify.js's count goes after the name.
export function tabTitle(id, view = '') {
  // The title's own separator never comes from the name.
  const head = cut(String(id.name || id.host || '').replace(/\s+—\s+/g, ' - '), TITLE_LIMIT);
  const tail = view ? `${view} · VibeSwitcher` : 'VibeSwitcher';
  return head ? `${head} — ${tail}` : tail;
}

// The identity as a view finds it: the page's (app.js's `app.identity`, which knows the reach and this browser's
// memory), else read from the store's state alone (a view on its own, a test).
export function nodeOf(app) {
  return app?.identity ? app.identity() : identity(app?.store?.state);
}

const roomNumberFormats = Object.fromEntries(['en', 'es'].map((code) => [code, Object.fromEntries(
  [1, 21].map((digits) => [digits, new Intl.NumberFormat(code, digits === 1 ? { maximumFractionDigits: 1 } : { maximumSignificantDigits: 21 })]),
)]));

// The node's memory as a person reads it: "12.4 GB free of 31.2 GB" (the room's `memoryFree`, `memoryTotal`, in
// bytes, 2026-11-29); null when the node doesn't send them.
export function memoryWords(room) {
  const free = Number(room?.memoryFree);
  const total = Number(room?.memoryTotal);
  if (room?.memoryFree == null || room?.memoryTotal == null || !Number.isFinite(free) || !Number.isFinite(total) || total <= 0) return null;
  const gb = (bytes) => new Intl.NumberFormat(lang(), { maximumFractionDigits: 1, minimumFractionDigits: 1 }).format(bytes / 1024 ** 3);
  return t('roomMemoryFree', { free: gb(Math.max(0, Math.min(free, total))), total: gb(total) });
}

// Read the cached gate sample only while connected. The server decides what waits.
export function roomWords(room, system) {
  if (!room) return null;
  const number = (n, digits = 1) => n == null ? t('roomUnknown') : roomNumberFormats[lang()][digits].format(Number(n));
  const pressure = (p) => ({ normal: t('roomNormal'), warning: t('roomWarning'), critical: t('roomCritical') }[p] || t('roomUnknown'));
  const sessions = t(room.sessions === 1 ? 'roomOneSession' : 'roomManySessions', { n: room.sessions });
  const team = room.sessions == null || room.projects == null ? t('roomUnknownTeam') :
    t(room.projects === 1 ? 'roomOneProject' : 'roomManyProjects', { sessions, n: room.projects });
  const load = number(room.load);
  const limit = number(room.loadLimit, 21);
  const reasons = {
    // The load holds merge tests alone, for at most `loadWaitMin` minutes, then they run anyway (0 or absent: no cap).
    load: t(Number(room.loadWaitMin) > 0 ? 'roomHoldLoad' : 'roomHoldLoadNoCap',
      { value: Math.round(Number(room.load) * 10) / 10 <= Number(room.loadLimit) ? number(room.load, 21) : load, limit, wait: number(room.loadWaitMin, 21) }),
    loadUnknown: t('roomHoldUnknown'),
    sessions: t('roomHoldSessions', { limit: room.sessionLimit }),
    slots: t('roomHoldSlots', { limit: room.slotLimit }),
    pressure: t('roomHoldPressure', { value: pressure(room.pressure) }),
    swap: t('roomHoldSwap', { limit: number(room.swapLimit, 21) }),
  };
  const holds = (room.holds || []).map((key) => reasons[key]).filter(Boolean);
  // What each hold holds, truly (the one-glance slice, 2026-12-05): the load holds merges' tests (LeadToolset's
  // waitForLoad), not worker starts; sessions and memory hold new workers; slots hold builds and test runs.
  const shortReasons = { load: 'roomWorkersLoad', loadUnknown: 'roomMergesLoadUnknown', sessions: 'roomWorkersSessions',
    pressure: 'roomWorkersMemory', swap: 'roomWorkersMemory', slots: 'roomBuildsSlots' };
  const first = (room.holds || []).find((key) => Object.hasOwn(shortReasons, key));
  const missing = system ? t('roomNotRead', { system }) : t('roomUnknown');
  const fact = (key, label, value, threshold) => [t(label), room[key] == null ? missing : [value, t('roomLimit', { n: threshold }),
    room.raised?.includes(key) ? t('roomBoost') : null].filter(Boolean).join(' · ')];
  return {
    summary: [t('roomLoad', { n: load }), team].join(' · '),
    short: [t('roomLoad', { n: load }), room.sessions == null ? t('roomUnknownTeam') :
      t(room.sessions === 1 ? 'roomShortOne' : 'roomShortMany', { n: room.sessions })].join(' · '),
    // The load said finely enough to read above its limit (as roomHoldLoad's): never "load 48 over 48".
    shortHold: first ? t(shortReasons[first], { value: Math.round(Number(room.load) * 10) / 10 <= Number(room.loadLimit) ? number(room.load, 21) : load, limit }) : '',
    holds,
    // Whether a hold is shown warm: a wait for the load ends by itself (it needs no one), so it reads as waiting.
    holdWaits: (room.holds || []).length > 0 && room.holds.every((key) => key === 'load' || key === 'loadUnknown'),
    facts: [
      fact('load', 'roomLoadTitle', [load, room.minutes && t('roomMinutes', { n: room.minutes })].filter(Boolean).join(' · '), limit),
      fact('sessions', 'roomSessions', team, room.sessionLimit),
      fact('slots', 'roomSlots', number(room.slots), room.slotLimit),
      // The memory free, when the node reads it (2026-11-29); then the pressure and swap-out, or that they aren't read.
      ...(memoryWords(room) ? [[t('roomMemory'), memoryWords(room)]] : []),
      ...(room.pressure == null && room.swap == null ? (memoryWords(room) ? [] : [[t('roomMemory'), system ? t('roomNoMemory', { system }) : t('roomNoMemoryHere')]]) : [
        fact('pressure', 'roomPressure', pressure(room.pressure), room.pressureLimit ? pressure(room.pressureLimit) : t('roomOff')),
        fact('swap', 'roomSwap', number(room.swap), room.swapLimit == null ? t('roomOff') : number(room.swapLimit, 21)),
      ]),
    ],
  };
}
