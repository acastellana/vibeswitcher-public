// The cards sessions file for the user (the errands design's slice 1): a question (`ask.user`) or text a session made
// for the user's look (`ui.show`). Each is drawn in a frame of its own, apart from the lead's question cards. The frame's
// first line is the node's (who asks, from the host's record); everything the session wrote is inside a quoted block the
// page draws and labels "the session's words", as text, never markup; and beside the answer field, always, where the
// answer goes and what it can't be; above the answer controls, always, that the answer becomes part of the asking session's
// conversation, which pages that can read its chat can read (the slice's review, finding 3). A page that acts answers (`errand.answer`, decline, mute); one that only drafts
// leaves a draft (`errand.draft`) and shows the terminal's line instead of Send. The `notice` entry raises the page's
// local notification, in the node's words alone.
import * as kit from './kit.js';
import { h, setText } from './dom.js';
import { shellWord } from './actions.js';

export const WORDS_LABEL = "the session's words";
export const CONFIRM_SECRET = (session) => `This looks like a password or a key. Send it to session ${session} anyway?`;
export const terminalLine = (id) => `vibeswitcher errand answer ${shellWord(id)}`;
// The node says it on each card (`conversation`); these are the page's same words for a value without it.
export const CONVERSATION = (session) => `Your answer becomes part of session ${session}'s conversation, which pages that can read its chat can read.`;

// The open errand cards, oldest first (the notice entry is no card).
export function openErrands(errandCards) {
  return [...(errandCards?.values?.() ?? [])].filter((card) => card && card.kind !== 'notice' && card.open)
    .sort((a, b) => String(a.admittedAt).localeCompare(String(b.admittedAt)));
}

// The node's notice entry, if it has one.
export const noticeOf = (errandCards) => errandCards?.get?.('notice') ?? null;

// What a card shows, decided from its value and this connection's rights: nothing of a session's is ever markup.
export function errandFacts(card, { acts = false, drafts = true } = {}) {
  const words = card.words || {};
  return {
    id: card.id,
    frame: card.frame || '',
    recipient: card.recipient || '',
    conversation: card.conversation || CONVERSATION(card.session || ''),
    session: card.session || '',
    kind: card.kind,
    question: words.question || '',
    options: Array.isArray(words.options) ? words.options : [],
    proposal: words.proposal ?? null,
    whyNow: words.whyNow ?? null,
    blocks: (Array.isArray(words.blocks) ? words.blocks : []).map((block) => ({ text: block.text || '', caption: block.caption ?? null })),
    form: card.answerForm === 'text' ? 'text' : 'choice',
    draft: card.draft?.text ?? '',
    // The option the draft picked, by its index (two options may read alike: the label alone can't say which).
    draftChoice: Number.isInteger(card.draft?.choice) ? card.draft.choice : null,
    // A page that acts sends; one that only drafts shows the terminal's line instead of Send.
    send: acts,
    line: acts ? null : terminalLine(card.id),
    drafts: drafts && !acts,
  };
}

// The quoted block of the session's words, labelled so: every piece text, inert.
function sessionWords(facts) {
  const quote = h('blockquote', { class: 'errand-words', 'aria-label': WORDS_LABEL });
  quote.append(h('div', { class: 'errand-words-label' }, WORDS_LABEL));
  quote.append(h('p', { class: 'errand-question' }, facts.question));
  if (facts.whyNow) quote.append(h('p', { class: 'errand-why' }, `Why now: ${facts.whyNow}`));
  if (facts.options.length) {
    const list = h('ol', { class: 'errand-options', start: '0' });
    for (const option of facts.options) list.append(h('li', {}, option));
    quote.append(list);
  }
  if (facts.proposal) quote.append(h('p', { class: 'errand-proposal' }, `Its proposal: ${facts.proposal}`));
  for (const block of facts.blocks) {
    const shown = h('figure', { class: 'errand-block' });
    if (block.caption) shown.append(h('figcaption', {}, block.caption));
    shown.append(h('pre', {}, block.text));
    quote.append(shown);
  }
  return quote;
}

// One errand card's element. `send(kind, args)`: the store's request (resolves with the reply); `draft(card, text)`.
export function errandCard(card, { acts = false, drafts = true, send = null, draft = null, confirm = () => false } = {}) {
  const facts = errandFacts(card, { acts, drafts });
  const said = h('div', { class: 'errand-said', role: 'status' });
  const el = h('section', { class: 'errand-card', 'aria-label': facts.frame, data: { errand: facts.id } },
    h('div', { class: 'errand-frame-line' }, facts.frame), sessionWords(facts));
  const answer = h('div', { class: 'errand-answer' });
  // Above the answer controls, always: where an answer ends up, before the user gives one.
  answer.append(h('p', { class: 'errand-conversation' }, facts.conversation));
  let field = null;
  let picked = null;
  if (facts.form === 'text') {
    field = kit.field({ tag: 'textarea', class: 'errand-input', rows: '3', 'aria-label': 'Your answer', maxlength: '4096' });
    field.value = facts.draft;
    if (facts.drafts && draft) field.addEventListener('input', () => draft(facts.id, field.value));
    answer.append(field);
  } else {
    const choices = kit.segmented({ class: 'errand-choices', 'aria-label': 'Your answer' });
    facts.options.forEach((option, index) => {
      const chosen = facts.draftChoice === null ? facts.draft === option : facts.draftChoice === index;
      const button = kit.segment({ class: 'errand-choice', 'aria-pressed': chosen ? 'true' : 'false' }, option);
      button.addEventListener('click', () => {
        picked = index;
        for (const other of choices.children) other.setAttribute('aria-pressed', other === button ? 'true' : 'false');
        if (facts.drafts && draft) draft(facts.id, option, index);
      });
      choices.append(button);
    });
    answer.append(choices);
  }
  // Beside the answer field, always: where the answer goes and what it can't be.
  answer.append(h('p', { class: 'errand-recipient' }, facts.recipient));
  el.append(answer);
  const controls = h('div', { class: 'errand-controls' });
  if (facts.send && send) {
    const args = (extra) => ({ card: facts.id, code: card.code, version: card.version, ...extra });
    const reply = (kind, extra) => send(kind, args(extra)).then((answered) => {
      if (answered?.ok) return setText(said, kind === 'errand.mute' ? "This session's errands are muted for a day." : 'Sent.');
      // A reply shaped like a secret: a second confirmation, in the page's own words, before it goes.
      if (answered?.error?.code === 'confirm' && confirm(CONFIRM_SECRET(facts.session))) return reply(kind, { ...extra, confirmed: true });
      setText(said, answered?.error?.message || 'Not sent.');
    });
    const sendButton = kit.button('primary', { size: 's', class: 'errand-send' }, 'Send');
    sendButton.addEventListener('click', () => {
      if (facts.form === 'text') return reply('errand.answer', { text: field.value });
      if (picked === null) return setText(said, 'Pick an option first.');
      return reply('errand.answer', { choice: picked });
    });
    const decline = kit.button('quiet', { size: 's', class: 'errand-decline' }, 'Decline');
    decline.addEventListener('click', () => reply('errand.decline', {}));
    const mute = kit.button('quiet', { size: 's', class: 'errand-mute' }, 'Mute this session');
    mute.addEventListener('click', () => send('errand.mute', { card: facts.id, code: card.code }).then((answered) => setText(said, answered?.ok ? "This session's errands are muted for a day." : answered?.error?.message || 'Not muted.')));
    controls.append(sendButton, decline, mute);
  } else {
    controls.append(h('p', { class: 'errand-terminal' }, 'Confirm it in a terminal: ', h('code', {}, facts.line)));
  }
  el.append(controls, said);
  return el;
}

// The errand cards' tray: one frame a card, drawn again when the collection changes; nothing while there is none.
export function errandTray(app) {
  const el = h('div', { class: 'errand-tray', 'aria-label': 'Sessions ask you' });
  const title = kit.sectionTitle('h2', { class: 'errand-tray-title' }, 'Sessions ask you');
  // Each card's element, kept while what it shows is the same: the user's typing, pick and focus survive every other
  // change (another card, a notice, a draft echoed back). The draft is left out of the comparison: it is the user's own.
  const drawn = new Map();
  let lastNotice = null;
  function update() {
    const store = app.store;
    const cards = openErrands(store.state.errandCards);
    el.hidden = cards.length === 0;
    const acts = typeof store.acts === 'function' && store.acts();
    const kept = new Map();
    for (const card of cards) {
      const { draft: _draft, ...shown } = card;
      const sig = JSON.stringify([shown, acts]);
      const old = drawn.get(card.id);
      kept.set(card.id, old && old.sig === sig ? old : { sig, el: errandCard(card, {
        acts, drafts: store.can?.('errand.draft') !== false,
        send: (kind, args) => store.request(kind, args),
        draft: (id, text, choice) => store.request(text ? 'errand.draft' : 'errand.draft.clear',
          text ? { card: id, text, version: card.version, ...(Number.isInteger(choice) ? { choice } : {}) } : { card: id }),
        confirm: (words) => (typeof globalThis.confirm === 'function' ? globalThis.confirm(words) : false),
      }) });
    }
    drawn.clear();
    for (const [id, entry] of kept) drawn.set(id, entry);
    const wanted = [...(cards.length ? [title] : []), ...[...kept.values()].map((entry) => entry.el)];
    if (wanted.length !== el.children.length || wanted.some((node, index) => el.children[index] !== node)) el.replaceChildren(...wanted);
    // The node's notice: the page's local notification, in the node's words alone.
    const notice = noticeOf(store.state.errandCards);
    if (notice && notice.serial !== lastNotice) {
      lastNotice = notice.serial;
      app.notifyErrand?.(notice.notice);
    }
  }
  update();
  return { el, update };
}
