// Starting a project's lead while its first look holds it (2026-12-06, after the node's restart onto build 7): "Start
// a fresh one" was refused with "accept them in a terminal (`vibeswitcher config held …`), then start the lead again"
// while the very cards it meant had an Accept lower on the same page, and after that Accept nothing started until a
// second click. Here the holds that keep the lead from starting are found from the page's own cards; where the page may
// accept every one of them, one intent does both, Accept and start: each card accepted, then the start the user asked
// for. A card the page may not accept (a first accept, a first head, rules not recorded: the node's `pageMayAccept`)
// stays its terminal line, and the start waits on it as before.

import { heldSummary } from './heldconfig.js';
import { cardArgs } from './acting.js';

// The open cards that hold `root`'s lead back from starting: its held config (and the home folder's card it leaves
// things to, `sharedHome`), and its base's first head (a first look's: never a page's to accept). { cards, page,
// terminal, notWhole, items }: every one, those this page may accept, those it may not; and of the things `page` holds,
// how many the page can't show whole, of how many (the security review's I1: Accept and start says so beside it, as each
// card's own Accept does). `acts(kind)`: whether the page acts for that kind; `configOf(card)`: the card's config as the
// page shows it (what a Show what changed returned, `disclosedConfig`).
export function startHolds(cards, root, acts = () => true, configOf = (card) => card.config || {}) {
  const open = [...cards.values()].filter((card) => card.open !== false && card.blocking !== false);
  const rooted = open.filter((card) => card.root === root && (card.kind === 'config' || (card.kind === 'base' && card.base?.fromIs === 'none')));
  const homes = rooted.filter((card) => card.kind === 'config').map((card) => card.config?.sharedHome?.card).filter(Boolean);
  const held = [...rooted, ...open.filter((card) => card.kind === 'config' && homes.includes(card.id) && !rooted.includes(card))];
  // A card of nothing but what it leaves to the home's card is settled by that card: no hold of its own.
  const holding = held.filter((card) => !leftToHome(card));
  const page = [], terminal = [];
  let notWhole = 0, items = 0;
  for (const card of holding) {
    if (!pageMayAccept(card, acts)) { terminal.push(card); continue; }
    page.push(card);
    const summary = heldSummary(configOf(card));
    notWhole += summary.notWhole;
    items += summary.items;
  }
  return { cards: holding, page, terminal, notWhole, items };
}

// Whether this page may accept `card` (a held config's own Accept, as its card draws it): never a first head's base
// card, never one the node said needs the terminal, never a card whose things are all left to the home's.
export function pageMayAccept(card, acts = () => true) {
  if (card.kind !== 'config' || !acts('config.accept')) return false;
  const config = card.config || {};
  const summary = heldSummary(config);
  if (summary.terminal || summary.confirmOnly) return false;
  return !leftToHome(card);
}

// Whether `card` holds nothing but what it leaves to the home folder's card (`sharedHome`): that card's to accept.
function leftToHome(card) {
  const config = card.config || {};
  if (card.kind !== 'config' || !config.sharedHome || (config.items || []).length) return false;
  const summary = heldSummary(config);
  return !summary.changed.length && !summary.first;
}

// The holds as one key: each card's id and what it was drawn from (`seen`), in order.
export const holdsKey = (holds) => JSON.stringify((holds?.cards || []).map((card) => [card.id, card.seen ?? null]));

// One intent: every card of `holds.page` accepted, in order (the home's last, after the project's that leaves things
// to it), then the start (`lead` with `startArgs`). The first refusal stops it, said as the node said it, nothing
// started; `step(i, card)` before each accept. Returns the last reply, the start's when everything went. Bound to what
// the user saw when they clicked (the security review's I1 and N1): nothing is sent where the holds are not still the
// ones the button was drawn for (`now()`, the holds as they are: `why: 'changed'`, what the page can't show of them
// counted again), where one is not this page's to accept (`why: 'terminal'`), or where a card is not drawn on this page
// (`shown(card)`: `why: 'unshown'`, the home's card among them).
export async function acceptThenStart(store, holds, startArgs, step = () => {}, { now = () => holds, shown = () => true } = {}) {
  const current = now();
  if (holdsKey(current) !== holdsKey(holds) || current.notWhole !== holds.notWhole) return { ok: false, why: 'changed' };
  if (holds.terminal?.length) return { ok: false, why: 'terminal' };
  const missing = holds.page.find((card) => !shown(card));
  if (missing) return { ok: false, why: 'unshown', accepting: missing };
  const ordered = [...holds.page].sort((a, b) => Number(!!b.config?.sharedHome) - Number(!!a.config?.sharedHome));
  for (const [index, card] of ordered.entries()) {
    step(index, card);
    const reply = await store.request('config.accept', cardArgs(card));
    if (!reply.ok) return { ...reply, accepting: card };
  }
  return store.request('lead', startArgs);
}

// What a start refused for its first look (the node's `FirstLookOwed`) said, as the page reads its words.
export const firstLookRefusal = (error) => /first look waits on you/.test(error?.message || '');
