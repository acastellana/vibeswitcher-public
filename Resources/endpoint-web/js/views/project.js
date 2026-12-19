// The centre column on a project (the redesign's "Centre"): a header saying what needs the user, Lead | Roadmap, the
// noise dial, the team strip, and then either the lead conversation or the roadmap.
//
// - Lead: only what passes between the lead and the user, one line each, oldest first: the questions it asked with the
//   user's answers under them (muted once answered), its results, and with the dial at Everything its decisions, which
//   are its status updates. A line's whole text opens in the side sheet (`sheet=` in the address). What waits on the
//   user sits at the bottom, above the message box: the cards (views/cards.js: a pick leaves a draft and shows the line
//   that confirms it in a terminal, as before), the lead's push, held config and a base move.
// - Roadmap, without goals (the node keeps none yet): the tasks in motion, the blocked ones with whom they wait on when
//   the board says, and the queue as one band that opens. No dates: they come with the workers' estimates.
//
// Every line is the sessions' writing, drawn as text.

import * as kit from '../kit.js';
import { h, s, setText, setClass, framed } from '../dom.js';
import { icon } from '../marks.js';
import { clock, moment, tilde, lastPart, taskLine, since, dayWords } from '../words.js';
import { t, listed, lang, nodeWords } from '../i18n.js';
import { hasDates, dated, timeAxis, axisPoints, landingWords, basisWords, honestTime } from '../forecast.js';
import { leadLines, shownLines, dialCounts, waitingCards, waitingCount, unseenAsks, withPushLines, cut, shortHashes, teamCounts, standing, taskTone, taskStep, lineKey } from '../conversation.js';
import { projectHref, routeHref, sessionHref } from '../ui.js';
import { questionStack, pluginCard, copyLine, cardSheet, optionWords, waitedTime } from './cards.js';
import { heldParts, sinceWord } from './sheet.js';
import { promptCard, leadStartOrLine, leadStartNote, baseMoveOf, startOrLine } from './drive.js';
import { startHolds, acceptThenStart, firstLookRefusal, holdsKey } from '../acceptstart.js';
import { tellLine, shellWord, leadLine } from '../actions.js';
import { pushReceipt } from '../push.js';
import { pluginFacts } from '../plugincard.js';
import { actsFor, doButton, cardArgs, refusalWords } from '../acting.js';
import { projectWaits, stoppedWords, lengthWords, askFor } from '../waits.js';
import { waysFor, sendArgs, sentWords } from '../sendways.js';
import { heldSummary, itemLabel, itemShown } from '../heldconfig.js';
import { sendMenu } from './sendmenu.js';
import { composer as messageBox, keepFor } from './composer.js';
import { sentBubble } from './sent.js';
import { imageTray, imagesOf } from './attach.js';
import { allDoneView, unseenAllDone, dismissAllDone } from './alldone.js';
import { leadTurn } from '../conversation.js';
import { leadErrorAdvice, leadTurnLine } from '../leadwords.js';
import { nodeOf } from '../nodeid.js';
import { withTalk, toldActions } from '../talk.js';
import { taskNow, holdLine } from '../glance.js';
import { goalBandsView } from './roadmap.js';

// The line marks: a diamond for a question (filled while open, an outline once answered), a check for a result, a
// small dot for a status update.
function lineMark(kind) {
  const svg = (...children) => s('svg', { class: `line-mark mark-${kind}`, width: 16, height: 16, viewBox: '0 0 18 18', 'aria-hidden': 'true' }, ...children);
  if (kind === 'ask') return svg(s('path', { d: 'M9 2 16 9 9 16 2 9z' }));
  if (kind === 'result') return svg(s('circle', { cx: 9, cy: 9, r: 7.5 }), s('path', { class: 'tick', d: 'M5.4 9.3 8 11.8l4.6-5.3' }));
  return svg(s('circle', { cx: 9, cy: 9, r: 3 }));
}

// Whether a base card's Accept is the page's: only a move from the head the vault recorded (the node reads that head
// again when it records the move). A first head, a start the reader gave and the restart snapshot's are the terminal's.
export function baseIsThePages(base) {
  return Boolean(base && base.from && base.fromIs === 'recorded');
}

// The five steps (queued, working, audit, ready to merge, merged) as a bar in the task's colour.
export function stepBar(task) {
  const step = taskStep(task);
  return h('span', { class: `steps tone-${taskTone(task)}`, title: t('steps'), 'aria-hidden': 'true' },
    [1, 2, 3, 4, 5].map((n) => h('i', { class: n <= step ? 'on' : '' })));
}

// The tasks of a board the node didn't send (BoardValue: at most 150 a board, fewer past its bytes; the rest counted in
// `more`), and the line that lists them all: null when it sent the board whole. Every count the page draws is of the
// tasks it was sent.
export function boardMore(board, home = null) {
  const n = Number(board?.more);
  if (!Number.isInteger(n) || n <= 0) return null;
  return { n, shown: (board.tasks || []).length, line: `vibeswitcher board ${shellWord(board.root || '', home)}` };
}

// "and N more: vibeswitcher board FOLDER", then that the counts above cover the tasks shown (the Team tab, the roadmap).
export function boardMoreLine(board, home = null) {
  const more = boardMore(board, home);
  if (!more) return null;
  return h('p', { class: 'col-foot board-more' }, t('boardMoreLine', { n: more.n }), h('code', null, more.line), '. ', t('boardMoreCounts', { n: more.shown }));
}

// The team strip's counts, each with its colour; past what the node sent, "and N more", saying the counts are the
// tasks shown and the line that lists them all.
export function stripCounts(board, home = null) {
  const counts = teamCounts(board);
  const parts = ['working', 'review', 'ready', 'blocked', 'held', 'queued', 'merged'].filter((tone) => counts[tone])
    .map((tone) => h('span', { class: 'strip-part' }, h('i', { class: `dot tone-${tone}` }), t(tone, { n: counts[tone] })));
  const more = boardMore(board, home);
  if (more) parts.push(h('span', { class: 'strip-part board-more', title: t('boardMoreTitle', { n: more.shown, line: more.line }) }, t('boardMore', { n: more.n })));
  return parts.length ? parts : [h('span', { class: 'strip-part' }, t('noTasks'))];
}

// A project's one sentence (the one-glance design's): how many tasks move, what needs you (its count, the header's),
// how many the lead set aside. "2 tasks moving. 2 things need you. 3 tasks on hold." Held config that stops the project
// comes first, as its state, with where its Accept is (js/waits.js `stoppedBy`): "Stopped: waiting for you to accept a
// change, 6 min. Accept is at the top of this project. Nothing is moving. 1 thing needs you."
export function glanceSentence(board, waiting, stop = null, now = Date.now()) {
  const team = standing(board);
  const moving = team.motion.length;
  return [stop ? stoppedWords(stop, now) : null, moving ? `${t('glTasksMoving', { n: moving })}.` : t('glSentenceStill'), waiting ? t('glSentenceYou', { n: waiting }) : t('glSentenceNotYou'),
    team.aside.length ? t('glSentenceAside', { n: team.aside.length }) : null].filter(Boolean).join(' ');
}

export function projectView(app, { sheet }) {
  const { store, ui } = app;
  const big = h('h1', { class: 'big' });
  const name = h('span', { class: 'pname' });
  const leadLink = kit.segment({ tag: 'a' }, t('lead'));
  const roadLink = kit.segment({ tag: 'a' }, t('roadmap'));
  const switcher = kit.segmented({ tag: 'nav', 'aria-label': t('lead') + ' / ' + t('roadmap') }, leadLink, roadLink);
  const dialLinks = ['asks', 'decisions', 'all'].map((level) => {
    const count = h('small');
    return { level, count, el: kit.segment({ tag: 'a' }, t({ asks: 'dialAsks', decisions: 'dialDecisions', all: 'dialAll' }[level]), count) };
  });
  const dial = kit.segmented({ tag: 'nav', class: 'dial', 'aria-label': t('dialLabel') }, dialLinks.map((link) => link.el));
  // On a phone (style.css's 760 px) the header is one row (the menu, the project's name, what needs you as a count, the
  // team), with Lead | Roadmap under it and the dial folded behind one button there: the level shown and its count,
  // opening the same three links as a menu. Wider, neither the count nor the fold shows and the dial stays as it is.
  const phoneQuery = globalThis.matchMedia?.('(max-width: 760px)');
  const phone = () => !!phoneQuery?.matches;
  const count = h('span', { class: 'head-count', hidden: true, 'aria-hidden': 'true' });
  const foldWords = h('span');
  const foldCount = h('small');
  const dialFold = h('button', { class: 'dial-fold', type: 'button', 'aria-haspopup': 'true', 'aria-expanded': 'false', onclick: () => foldDial(!dialOpen) },
    foldWords, foldCount, icon('chevron', 12));
  let dialOpen = false;
  function foldDial(open) {
    dialOpen = open;
    setClass(dial, 'open', open);
    dialFold.setAttribute('aria-expanded', String(open));
  }
  // A link chosen, Esc, or a touch outside it closes it.
  dial.addEventListener('click', (event) => { if (dialOpen && event.target.closest?.('a')) foldDial(false); });
  dial.addEventListener('keydown', (event) => { if (dialOpen && event.key === 'Escape') { event.stopPropagation(); foldDial(false); dialFold.focus(); } });
  globalThis.document?.addEventListener?.('click', (event) => { if (dialOpen && !dial.contains(event.target) && !dialFold.contains(event.target)) foldDial(false); });
  const menuButton = kit.iconButton({ class: 'phone-only', 'aria-label': t('menu'), onclick: () => app.drawer('left') }, icon('menu', 16));
  const teamButton = kit.iconButton({ class: 'phone-only team-button', 'aria-label': t('showTeam'), onclick: () => app.drawer('right') }, icon('team', 16));
  // One row, the left and right columns' header height, in Lead and in Roadmap alike (D11): the switch first, where
  // nothing that grows or shrinks moves it; then what needs you and the project's name; the dial at the right end.
  // What the lead is doing now (F8, F10 of 2026-11-29): working with a moving dot and its step, waiting on an answer,
  // or stopped on a failed turn with the cause in plain words; hidden while it has finished its turn or isn't live.
  const nowDot = h('i', { class: 'lead-now-dot', 'aria-hidden': 'true' });
  const nowWords = h('b', { class: 'lead-now-words' });
  const nowDetail = h('span', { class: 'lead-now-detail' });
  const leadNow = h('p', { class: 'lead-now', hidden: true, role: 'status' }, nowDot, nowWords, nowDetail);
  const head = h('header', { class: 'centre-head' }, menuButton, switcher, count, h('div', { class: 'head-words' }, big, name), h('span', { class: 'grow' }), dialFold, dial, teamButton);
  const strip = h('div', { class: 'team-strip' });
  // The team strip is one row, whole counts only, that opens to all of them at a click or a touch (Lead and Roadmap
  // share it, so it is the same height in both).
  const stripFold = h('button', { class: 'strip-fold', type: 'button', hidden: true, 'aria-expanded': 'false', 'aria-label': t('stripAll') }, icon('chevron', 12));
  let stripOpen = false;
  strip.addEventListener('click', () => {
    if (stripFold.hidden) return;
    stripOpen = !stripOpen;
    setClass(strip, 'open', stripOpen);
    stripFold.setAttribute('aria-expanded', String(stripOpen));
  });
  const col = h('div', { class: 'col' });
  const talk = h('div', { class: 'talk' }, col);
  // What waits on the user, at the bottom above the message box: never more than about 60% of the centre's height
  // (it scrolls inside itself beyond that), so the conversation stays in sight above it. At "What waits on me"
  // (`show=asks`, the class `show-asks`) there is no conversation: it takes the centre, the one thing that scrolls.
  const waitBox = h('section', { class: 'wait-box', hidden: true, 'aria-label': t('cQuestionsForYou') });
  const toWho = h('span', { class: 'to' });
  // The one message box (views/composer.js), as a session's: Enter sends to the lead at its next step (`tell`, as the
  // lead's mail), ⌘↩ / Ctrl+↩ now and ⌥↩ after this turn where its agent takes them; Shift+Enter a new line. With the
  // `act` right the arrow beside Send opens every way the lead's agent takes a message (js/sendways.js): the others
  // `send` to the lead's session with `when`. Where the page doesn't act, Enter drafts the note and its line.
  const sender = sendMenu({ className: 'lead-send', send: (way) => note({ way }), main: false });
  // An image from this device into the lead's box (views/attach.js, as a session's Chat): the + opens the file picker,
  // a paste or a drop works too. It goes to the lead's own session (`session.attach`), and the message that names it
  // with `send` to that session, at its next step: `tell` carries words only.
  const pick = h('input', { class: 'file-pick', type: 'file', accept: 'image/*', multiple: true, hidden: true, 'aria-hidden': 'true' });
  const attachButton = kit.iconButton({ class: 'composer-attach', round: true, title: t('chAddAnImage'), 'aria-label': t('chAddAnImage'), onclick: () => {
    if (!attachable()) { box.say(t('ldImagesNeedSession')); return; }
    pick.click();
  } }, icon('plus', 15));
  const box = messageBox({
    className: 'composer lead-box', label: t('messageLead'), placeholder: t('messageLead'), maxLength: 4000, menu: sender.el, before: [attachButton],
    onSend: (way) => note({ way: way === 'send' ? 'step' : way }),
  });
  const input = box.input;
  box.el.append(pick);
  // The lead's session, where this page may attach an image to it and send it the message that names it.
  const leadSessionNow = () => store.state.leads.get(ui.state.route.id)?.session || null;
  const attachable = () => store.can('session.attach') && sendsTo(store.state.leads.get(ui.state.route.id));
  const tray = imageTray({ store, session: leadSessionNow, can: attachable, say: (words) => box.say(words), changed: () => box.grow(),
    cannot: () => t('ldImagesNeedSession') });
  tray.wire(input, box.el);
  pick.addEventListener('change', () => { const files = imagesOf(pick.files); pick.value = ''; tray.add(files); });
  box.setEmpty(() => tray.uploading() || (!input.value.trim() && !tray.paths().length));
  const composer = h('div', { class: 'composer-lead' }, box.notice, tray.el, toWho, box.el);
  // Your long messages opened (Show more), by their key, while this view lives; the pictures a message of this tab
  // carried (the tray's items, their small pictures), by its action.
  const unfolded = new Set();
  const pictures = new Map();
  // A small picture drawn again on a canvas of its own (a node is in one place only), or null.
  function copyThumb(thumb) {
    if (!thumb) return null;
    const copy = h('canvas', { class: 'attached-thumb', width: thumb.width, height: thumb.height, 'aria-hidden': 'true' });
    try { copy.getContext('2d').drawImage(thumb, 0, 0); } catch { return null; }
    return copy;
  }
  // Your message as a bubble (views/sent.js), its footer `foot`, and what goes under it (a draft's line).
  function mineEl({ key, text, foot, refused = false, anchor = null, pictures = [], under = [] }) {
    const bubble = sentBubble({ key: () => key, opened: unfolded, className: refused ? 'refused' : '' });
    bubble.set(text);
    bubble.images.hidden = !pictures.length;
    bubble.images.replaceChildren(...pictures);
    bubble.foot.append(h('p', { class: 'confirm-note' + (refused ? ' refused' : '') }, foot));
    return h('div', { class: 'said-msg', ...(anchor ? { data: { anchor } } : {}) }, bubble.el, under);
  }
  // While an answer is being changed here: its line's key, and what the node said if it refused.
  const changing = new Map();
  // A project whose lead isn't running: how to start it again, plainly (the line, and New project's lead form).
  const quietWords = h('p', { class: 'quiet-words' });
  const quietLines = h('div', { class: 'quiet-lines' });
  const quietForm = h('a', { class: 'link', href: '#/new' }, t('quietForm'));
  const quietNote = h('span');
  const quiet = h('section', { class: 'quiet-block', hidden: true, 'aria-label': t('quietProject') },
    h('h2', { class: 'quiet-title' }, t('quietProject')), quietWords, quietLines, h('p', { class: 'confirm-note' }, quietNote, ' ', quietForm));
  let quietDrawn = '';
  const gone = kit.empty({ size: 'page', class: 'empty-state', hidden: true }, h('h2', null, t('goneProject')), h('p', null, t('goneProjectSub')), kit.button('plain', { tag: 'a', href: '#/' }, t('seStartPage')));
  // The conversation and what waits on the user: two panes wide (the waiting block under the conversation, scrolling
  // in itself), one scroll on a phone (what waits first, the conversation under it): style.css's `.centre-scroll`.
  const scroller = h('div', { class: 'centre-scroll' }, talk, waitBox);
  const scrollBox = () => scroller;
  // The reading position across a redraw (D10): the line, or the waiting block, nearest the top of what shows, and
  // how far from that top it was; put back there after, so a card arriving or answered moves nothing being read.
  waitBox.dataset.anchor = 'wait';
  function readingAt(box) {
    if (typeof box.getBoundingClientRect !== 'function') return null;
    const view = box.getBoundingClientRect();
    let best = null;
    for (const node of box.querySelectorAll('[data-anchor]')) {
      const rect = node.getBoundingClientRect();
      if (rect.bottom <= view.top || rect.top >= view.bottom || (!rect.height && !rect.width)) continue;
      const offset = rect.top - view.top;
      if (!best || Math.abs(offset) < Math.abs(best.offset)) best = { key: node.dataset.anchor, offset };
    }
    return best;
  }
  // Where the reader is, as last seen: noted on every scroll and after every draw, so a change the waiting block makes
  // by itself before the draw (a card arriving above on a phone, an answered one leaving) is measured from where the
  // reader was, not from after it moved.
  let seen = { atEnd: true, reading: null };
  function noteReading() {
    const atEnd = scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight < 40;
    seen = { atEnd, reading: atEnd ? null : readingAt(scroller) };
  }
  scroller.addEventListener('scroll', noteReading, { passive: true });
  // Where a project opens on a desktop: the conversation's end with what waits under it; where the waiting block is
  // taller than about 60% of the view, its top at 40% down, the conversation's end above it (the old capped block's
  // place), never the bottom of its last card.
  function opening(box) {
    if (phone() || waitBox.hidden || ui.state.route.show === 'asks' || typeof box.getBoundingClientRect !== 'function') return box.scrollHeight;
    const view = box.getBoundingClientRect();
    const wait = waitBox.getBoundingClientRect();
    if (!wait.height || wait.height <= view.height * 0.6) return box.scrollHeight;
    return box.scrollTop + (wait.top - view.top) - view.height * 0.4;
  }
  function keepReading(box, at) {
    if (!at) return;
    const node = [...box.querySelectorAll('[data-anchor]')].find((one) => one.dataset.anchor === at.key);
    if (!node) return;
    const moved = node.getBoundingClientRect().top - box.getBoundingClientRect().top - at.offset;
    if (Math.abs(moved) >= 1) box.scrollTop += moved;
  }
  // The project in one sentence at its top (the one-glance slice, DESIGN-one-glance.md b): what moves, what needs you,
  // what is set aside; and Brief me beside it, the briefing's plain words one click from the top, not only in a corner.
  const glanceWords = h('span', { class: 'glance-words' });
  const briefTop = kit.button('plain', { class: 'glance-brief', onclick: () => app.brief?.() }, icon('note', 14), t('briefMe'));
  const limitCard = promptCard(app);
  const recovery = h('div', { class: 'stop-recovery', hidden: true });
  const glanceLine = h('div', { class: 'glance-line', role: 'status' }, glanceWords, recovery, briefTop);
  let lastRecovery = '';
  const el = h('section', { class: 'centre project-view', 'aria-label': t('lead') }, head, glanceLine, limitCard.el, strip, leadNow, quiet, scroller, composer, gone);
  // The project's name beside "N things need you" shrinks to an ellipsis; squeezed to a mark, it goes (the right
  // column's head names the project).
  const fitName = () => {
    name.classList.remove('squeezed');
    if (name.textContent && name.clientWidth < 56 && name.scrollWidth > name.clientWidth) name.classList.add('squeezed');
  };
  // Wider than a phone the row never wraps: where it doesn't fit, the dial folds behind its one button (the level and
  // its count, opening the three as a menu, as on a phone), then the sentence gives way to its count. A phone's
  // header is its own (style.css's 760 px block), the dial always folded.
  function fitHead() {
    const narrow = phone();
    setClass(head, 'dial-folded', narrow);
    setClass(head, 'words-short', false);
    name.classList.remove('squeezed');
    if (!narrow && head.clientWidth) {
      const over = () => head.scrollWidth > head.clientWidth + 1 || (!!name.textContent && name.scrollWidth > name.clientWidth + 1);
      if (!dial.hidden && over()) setClass(head, 'dial-folded', true);
      if (over() && !big.classList.contains('stopped')) setClass(head, 'words-short', true);
    }
    if (!head.classList.contains('dial-folded') && dialOpen) foldDial(false);
    fitName();
  }
  if (typeof ResizeObserver === 'function') new ResizeObserver(fitHead).observe(head);
  // The strip's fold only where a count is past its first line (or it is open): measured while the strip has a
  // layout (not while the keyboard hides it, nor before the view is placed), and again as its width changes.
  function fitStrip() {
    if (stripOpen) { stripFold.hidden = false; return; }
    if (!strip.clientHeight) return;
    stripFold.hidden = !(strip.scrollHeight > strip.clientHeight + 1);
  }
  if (typeof ResizeObserver === 'function') new ResizeObserver(() => fitStrip()).observe(strip);

  // The waiting block's cards, one stack a project (it keeps what was typed in a card across updates).
  const stacks = new Map();
  const stackOf = (project) => {
    if (!stacks.has(project)) stacks.set(project, questionStack(app, project, { onChange: () => { drawn = ''; render(); }, others: () => othersOf(project) }));
    return stacks.get(project);
  };
  // The project's other cards (held config, a base move, a plugin's request) for the stack to place by priority: each
  // drawn again only when it or what the page may do changed, so a button's refusal under it stays.
  const others = new Map();
  // What the side sheet's reads returned of each held thing (`noteDisclosed`), by card, thing and hash.
  const disclosed = new Map();
  const disclosedKey = (card, item) => JSON.stringify([card.id, item.name, item.hash || '']);
  const othersOf = (project) => {
    const cards = waitingCards(store.state.cards.values(), project).filter((card) => !['question', 'approval'].includes(card.kind));
    for (const id of others.keys()) if (!cards.some((card) => card.id === id)) others.delete(id);
    return cards.map((card) => {
      // A card that leaves its things to the home folder's card is drawn again as that card comes or closes (`homeCardLine`).
      const home = card.config?.sharedHome ? !!store.state.cards.get(card.config.sharedHome.card)?.open : null;
      const shape = JSON.stringify([card, store.acts(), lang(), card.kind === 'config' && card.config ? disclosedConfig(card).items : null, home]);
      if (others.get(card.id)?.shape !== shape) others.set(card.id, { shape, el: otherCard(card) });
      return { key: card.id, at: card.at, priority: card.kind === 'plugin' ? pluginFacts(card).severity : 'blocking', el: others.get(card.id).el };
    });
  };
  // Notes drafted for a lead, this page's only: the line that tells it from a terminal.
  const notes = new Map();
  // What Dismiss on a project's all-done card did, by project, for its mark's id: { id, text, failed }.
  const doneSaid = new Map();
  async function dismissDone(project, mark) {
    doneSaid.set(project, { id: mark.id, text: t('adDismissed') });
    const asked = dismissAllDone(store, project, mark);
    drawn = '';
    render();
    const result = await asked;
    if (!result.ok) doneSaid.set(project, { id: mark.id, text: t('adDismissFailed', { why: result.why }), failed: true });
    drawn = '';
    render();
  }
  let drawn = '';
  let lastProject = null;
  let lastLevel = null;
  let sheetShown = null;
  let waitShown = false;
  let lastWaiting = 0;
  // The roadmap shown last (its project): drawn again in place, it keeps where it was scrolled.
  let roadShown = null;

  // The ways past the next step reach the lead's own session (`send`): that kind and a live lead session.
  const sendsTo = (lead) => actsFor(app, 'send') && !!lead?.session && store.state.sessions.has(lead.session);
  const waysNow = () => {
    const lead = store.state.leads.get(ui.state.route.id);
    return sendsTo(lead) ? waysFor(store.state.sessions.get(lead.session)) : ['step'];
  };
  // A message told at the lead's next step (`tell`): what the node says of it (`leads[…].told`, by its action): read
  // by the lead, or not yet (then it can be taken back). Nothing when the node doesn't say.
  const toldOf = (lead, entry) => (Array.isArray(lead?.told) ? lead.told.find((one) => one.action === entry.action) || null : undefined);
  function noteState(lead, entry) {
    if (entry.state === 'sending') return [t('acSending')];
    if (entry.state === 'retracted') return [t('swTakenBack')];
    if (entry.state !== 'sent') return [entry.why];
    if (entry.way !== 'step' || entry.viaSend) return [sentWords(entry.way, entry.result)];
    const told = toldOf(lead, entry);
    if (told?.delivered) return [t('swReadByLead')];
    const back = told && actsFor(app, 'tell.retract')
      ? kit.button('plain', { size: 's', class: 'take-back', onclick: () => takeBack(entry) }, t('swTakeBack')) : null;
    return [entry.said || t('acToldLead'), back ? ' ' : null, back, entry.backWhy ? h('span', { class: 'refused' }, ' ', entry.backWhy) : null];
  }
  // A message of the user's the node keeps (js/talk.js): read by the lead and when, or on its way (then it can be taken
  // back, where the page may).
  function saidState(line) {
    if (line.delivered) return [t('swReadByLeadAt', { time: clock(line.delivered) }), ...(line.answered ? [] : answerIn())];
    const back = actsFor(app, 'tell.retract') ? kit.button('plain', { size: 's', class: 'take-back', onclick: () => takeBack(line) }, t('swTakeBack')) : null;
    return [t('acToldLead'), back ? ' ' : null, back, line.backWhy ? h('span', { class: 'refused' }, ' ', line.backWhy) : null];
  }
  // Where the lead's answer to a read message is when it posted none (`reply_user`) after it: its chat, one click away
  // (its session's Chat pane) (2026-12-05: the user was left guessing).
  function answerIn() {
    const lead = store.state.leads.get(ui.state.route.id);
    if (!lead?.session || !store.state.sessions.has(lead.session)) return [];
    const link = h('a', { class: 'link said-answer', href: sessionHref(lead.session) }, t('swAnswerInChat'));
    link.onclick = () => ui.setPane(lead.session, 'chat');
    return [' ', link];
  }
  // Takes back a message the lead hasn't read (`tell.retract`); the node refuses once it has (`delivered`).
  function takeBack(entry) {
    store.request('tell.retract', { action: entry.action }).then((reply) => {
      if (reply.ok) {
        entry.state = 'retracted';
        for (const list of notes.values()) for (const one of list) if (one.action === entry.action) one.state = 'retracted';
      }
      else entry.backWhy = reply.error?.code === 'delivered' ? t('swAlreadyRead') : refusalWords(reply.error);
      drawn = '';
      render();
    });
  }

  // A note for the lead: with the `act` right it is sent (`tell`), and said as sent or refused under it; else drafted,
  // with the line that sends it from a terminal.
  function note({ way = 'step' } = {}) {
    const route = ui.state.route;
    const text = box.value.trim();
    const lead = store.state.leads.get(route.id);
    const images = tray.paths();
    if ((!text && !images.length) || !lead?.root || tray.uploading()) return;
    // With images it goes to the lead's session (`send`, which takes them; `tell` doesn't), at its next step unless
    // another way was chosen.
    const withImages = images.length > 0 && sendsTo(lead);
    if (images.length && !withImages) { box.say(t('ldImagesNeedSession')); return; }
    const sends = (withImages || way !== 'step') && sendsTo(lead) && waysNow().includes(way);
    const chosen = sends ? way : 'step';
    const action = crypto.randomUUID();
    const held = withImages ? tray.take() : [];
    const entry = { text, way: chosen, action, state: actsFor(app, 'tell') || sends || withImages ? 'sending' : 'draft', why: '', images, viaSend: withImages };
    // The message keeps a copy of each small picture: the tray's own go back to the box if the node refuses it.
    if (held.length) pictures.set(action, held.map((item) => ({ ...item, thumb: copyThumb(item.thumb) })));
    notes.set(route.id, [...(notes.get(route.id) || []), entry]);
    box.clear();
    if (entry.state === 'sending') {
      const asked = sends || withImages ? store.request('send', sendArgs(store.state.sessions.get(lead.session), text, chosen, images), action) : store.request('tell', { folder: lead.root, text }, action);
      asked.then((reply) => {
        entry.state = reply.ok ? 'sent' : 'refused';
        entry.why = reply.ok ? '' : refusalWords(reply.error);
        // What became of it, in the node's words where it gives them.
        entry.result = reply.ok ? reply.result || {} : null;
        entry.said = reply.ok ? reply.result?.said || null : null;
        // Refused: why, beside the box, with Try again, the words back in it; but only in this project's box. Moved to
        // another project meanwhile, the words wait in this one's (its conversation says it was refused).
        if (!reply.ok && ui.state.route.name === 'project' && ui.state.route.id === route.id) {
          if (held.length && !tray.items.length) tray.put(held);
          box.refused(t('cmRefused', { why: entry.why }), text, () => note({ way: chosen }));
        }
        else if (!reply.ok) keepFor('lead:' + route.id, text);
        drawn = '';
        render();
      });
    }
    drawn = '';
    render();
    // What was sent and what comes of it: the note's line at the conversation's end, in sight (on a desktop the waiting
    // block is under it, so not the scroll's end).
    // In a frame queued after the draw's own (which keeps a reader at the end at the scroll's end), so this is the last word.
    requestAnimationFrame(() => {
      const sent = col.lastElementChild;
      if (typeof sent?.scrollIntoView === 'function') sent.scrollIntoView({ block: 'nearest' });
      else scroller.scrollTop = scroller.scrollHeight;
      noteReading();
    });
  }

  // An answer's state under its pill, as the node says it (`delivered`): read by the lead, or not yet, when it can be
  // changed (`answer.replace`, by its card and version); nothing when the node doesn't say.
  function answerState(line) {
    if (line.state !== 'answered' || line.delivered === undefined) return [];
    // Read: and if a Change was open here meanwhile, it says the change can't be made (the node's refusal, or the mark).
    if (line.delivered) {
      return [h('p', { class: 'answer-state' }, t('swReadByLead')),
        changing.has(line.key) ? h('p', { class: 'card-notice answer-state', role: 'alert' }, changing.get(line.key) || t('swAlreadyReadAnswer')) : null].filter(Boolean);
    }
    // Change only where the node says it would take it (`replaceable`), by the card it names.
    const card = line.card ? store.state.cards.get(line.card) : null;
    const cardId = line.card;
    if (!cardId || !line.replaceable || !actsFor(app, 'answer.replace')) return [h('p', { class: 'answer-state' }, t('swNotReadYet'))];
    const open = changing.has(line.key);
    const why = changing.get(line.key) || '';
    if (!open) {
      return [h('p', { class: 'answer-state' }, t('swNotReadYet'), ' ',
        kit.button('quiet', { size: 's', onclick: () => { changing.set(line.key, ''); drawn = ''; render(); } }, t('swChange')))];
    }
    const replace = (text) => {
      if (!text.trim()) return;
      store.request('answer.replace', { card: cardId, seen: card?.seen ?? null, version: line.version ?? card?.question?.version ?? null, text: text.trim() }).then((reply) => {
        if (reply.ok) changing.delete(line.key);
        else changing.set(line.key, reply.error?.code === 'delivered' ? t('swAlreadyReadAnswer') : refusalWords(reply.error));
        drawn = '';
        render();
      });
    };
    const options = (card?.question?.options || []).filter((option) => option !== line.answer);
    const own = kit.field({ class: 'answer-input', type: 'text', placeholder: t('cOwnWords'), 'aria-label': t('yourAnswer'), autocomplete: 'off', maxlength: 4000 });
    return [h('div', { class: 'answer-change' },
      h('p', { class: 'answer-state' }, t('swChangeTo')),
      options.length ? h('div', { class: 'options' }, options.map((option) => h('button', { class: 'option', type: 'button', onclick: () => replace(option) }, h('span', { class: 'option-text' }, option)))) : null,
      h('form', { class: 'answer', onsubmit: (event) => { event.preventDefault(); replace(own.value); } }, own, kit.button('primary', { type: 'submit' }, t('cAnswer')),
        kit.button('plain', { onclick: () => { changing.delete(line.key); drawn = ''; render(); } }, t('swKeep'))),
      why ? h('p', { class: 'card-notice', role: 'alert' }, why) : null)];
  }

  function lineEl(line, route) {
    // A push settled from this page: what came of it, one quiet line (the lead hears it from the node).
    if (line.kind === 'push') return [h('p', { class: `line kind-push ${line.outcome}`, data: { anchor: `push:${line.key}` } }, icon(line.outcome === 'declined' ? 'close' : 'check', 13), h('span', { class: 'line-text' }, line.head), h('time', null, clock(line.at)))];
    // The user's message as the node keeps it (js/talk.js), whole, and whether the lead has read it and when.
    // A goal reached: a milestone, with its evidence; it opens the roadmap.
    if (line.kind === 'goal') {
      return [h('a', { class: 'line kind-goal', href: projectHref(route.id, { view: 'roadmap' }), data: { anchor: line.key } }, lineMark('result'),
        h('span', { class: 'line-text' }, h('b', null, t('rmFeedReached', { title: line.head })), line.full ? ` ${line.full}` : ''), h('time', null, clock(line.at)))];
    }
    if (line.kind === 'said') return [mineEl({ key: line.key, anchor: line.key, text: line.full, foot: [h('time', { class: 'sent-time' }, clock(line.at)), ' · ', ...saidState(line)] })];
    // The lead's answer to the user (`leads[].replies`, its sealed post), whole.
    if (line.kind === 'reply') {
      return [h('div', { class: 'line kind-reply', data: { anchor: line.key } }, lineMark('update'),
        h('span', { class: 'line-text' }, h('small', { class: 'line-who' }, t('leadAnswered')), ' ', line.full), h('time', null, clock(line.at)))];
    }
    const answered = line.kind === 'ask';
    const button = h('a', { class: `line kind-${line.kind}${answered ? ' answered' : ''}`, href: routeHref(route, { sheet: line.key }), data: { anchor: line.key } },
      // The lead's own lines whole (2026-12-05: cut at 140 characters, they read as cut off); the rest one line each.
      lineMark(line.kind), h('span', { class: 'line-text' }, line.kind === 'update' ? shortHashes(line.full || line.head) : cut(shortHashes(line.head), 140)), h('time', null, clock(line.at)));
    // A question the lead withdrew: nobody answers it now, and the line under it says so, with the lead's reason.
    if (answered && line.state === 'withdrawn') return [button, h('p', { class: 'withdrawn-note' }, t('withdrawn') + (line.why ? `: ${cut(shortHashes(line.why), 160)}` : ''))];
    if (!answered || !line.answer) return [button];
    // An approval's answer as its button said it (Approve merging 4e1c9a7b into landing-base, Not yet), by its card;
    // with the card gone, an answer that names a whole commit to approve still says it in words.
    const answerCard = (line.card ? store.state.cards.get(line.card) : null)
      || (/^Approve ([0-9a-f]{40}|[0-9a-f]{64})$/i.test(String(line.answer || '').trim()) ? { kind: 'approval' } : null);
    const answer = optionWords(answerCard, line.answer);
    const said = line.state === 'autoDecided' ? t('wentAhead', { x: cut(answer, 60) }) : cut(shortHashes(answer), 140);
    const pill = h('p', { class: 'mine' + (line.state === 'autoDecided' ? ' auto' : '') }, said);
    return [button, pill, ...answerState(line)];
  }

  // A held config change or a base move, as a card: what it holds and the lines that settle it.
  // What a held config or a base move holds, whole, from the node (never the lead's words): shown before a click acts.
  function heldFacts(card) {
    const fact = (name, ...value) => [h('dt', null, name), h('dd', null, value)];
    if (card.kind === 'config' && card.config) {
      const items = card.config.items || [];
      const rails = card.config.guarded || [];
      return h('div', { class: 'facts' }, h('div', { class: 'facts-head' }, t('cFacts')), h('dl', null,
        // A held folder's files as the node sends them ({ path, change }; a name alone from an older one).
        items.map((item) => fact(item.name, [item.change || '', item.files?.length ? h('ul', { class: 'files' }, item.files.map((file) => h('li', null, h('code', null, typeof file === 'string' ? file : file?.path || ''),
          typeof file === 'object' && file?.change ? ` · ${t({ added: 'shAdded', changed: 'shChanged', removed: 'shRemoved' }[file.change] || 'shChanged')}` : ''))) : null])),
        rails.map((rail) => fact(rail.key, h('code', null, rail.value), rail.sinceAccept ? ` (${sinceWord(rail.sinceAccept)})` : ''))));
    }
    if (card.kind === 'base' && card.base) {
      const base = card.base;
      return h('div', { class: 'facts' }, h('div', { class: 'facts-head' }, t('cFacts')), h('dl', null,
        fact(t('acBranch'), h('code', null, base.branch)),
        fact(t('acMove'), h('code', null, `${base.from || '?'} → ${base.to}`), base.fromIs && base.fromIs !== 'recorded' ? ` (${base.fromIs})` : ''),
        base.reason ? fact(t('acWhy'), base.reason) : null,
        (base.commits || []).length ? fact(t('cCommits'), h('ul', { class: 'files' }, base.commits.map((commit) => h('li', null, h('code', null, [String(commit.sha || '').slice(0, 8), commit.subject || ''].filter(Boolean).join(' ')))))) : null));
    }
    return null;
  }

  // A held-config card, four blocks before a click (the Mac's economy): what changed (the things named under it), what
  // it holds back (the node's `blocking`), the rules that would change (only those), and Accept or the node's `settle`
  // line when the page may not accept; the whole in the side sheet (Show it whole).
  // The starts of a project whose lead isn't running, where the page acts: back in its conversation (only where the node
  // kept one) and fresh, or the one fresh start. While its first look holds it and the page may accept every hold, one
  // intent instead: Accept and start (each card accepted, then that start), the holds named above it. A hold only a
  // terminal accepts is said, and the starts stay (the node's refusal says the rest).
  function quietStarts(root, resumes, holds) {
    const remember = (args) => (reply) => { if (!reply.ok && firstLookRefusal(reply.error)) { pendingStarts.set(root, { args, at: Date.now() }); startRefused.delete(root); } };
    // A start the node refused and kept to go after the page's Accept (`acceptedHere`), said where the starts are; and
    // the refusal of that start once it went, as the node said it.
    const pending = pendingStarts.has(root) ? h('p', { class: 'confirm-note accept-start-pending' }, t('asPending')) : null;
    const refusedThen = startRefused.has(root) ? h('p', { class: 'act-said refused' }, startRefused.get(root)) : null;
    if (holds.cards.length && !holds.terminal.length) {
      const names = holds.page.map((card) => heldSummary(card.config || {}).title).filter(Boolean);
      const go = (args, label, plain) => acceptStartButton(root, args, label, plain, holds);
      // What it takes that the page can't show whole, said beside the button that takes it (the security review's I1, as
      // each card's own Accept says it: the user's decision of 2026-11-29).
      return [h('p', { class: 'confirm-note accept-start-what' }, t('asHolds', { n: holds.page.length, what: listed(names) })),
        holds.notWhole ? h('p', { class: 'confirm-note accept-start-not-whole' }, t('asNotWhole', { n: holds.notWhole, m: holds.items })) : null,
        h('div', { class: 'card-acts quiet-starts accept-start' },
          go(resumes ? { resume: true } : {}, t(resumes ? 'asAcceptResume' : 'asAcceptStart'), false),
          resumes ? go({}, t('asAcceptFresh'), true) : null), refusedThen].filter(Boolean);
    }
    const terminal = holds.terminal.length ? h('p', { class: 'confirm-note accept-start-what' }, t('asHoldsTerminal', { n: holds.terminal.length })) : null;
    const starts = resumes
      ? [...leadStartOrLine(app, { folder: root, extra: () => ({ resume: true }), label: t('acResumeLead'), refused: remember({ resume: true }) }),
        ...leadStartOrLine(app, { folder: root, label: t('acFreshLead'), plain: true, baseChoice: false, refused: remember({}) })]
      : leadStartOrLine(app, { folder: root, label: t('acStartLead'), refused: remember({}) });
    return [terminal, pending, h('div', { class: 'card-acts quiet-starts' }, ...starts), refusedThen].filter(Boolean);
  }

  // Accept and start: one button, one intent. Each hold accepted, then the start (`lead`, the folder and `args`); a
  // refusal on the way said under it, as the node said it, and nothing more is sent.
  // Drawn just after the holds changed, it waits a moment, said so, before it takes a click (the security review's N1:
  // a card raised an instant before the click went with it).
  function acceptStartButton(root, args, label, plain, holds) {
    const said = h('span', { class: 'act-said', role: 'status' });
    const button = kit.button(plain ? 'plain' : 'primary', { class: 'start-button' }, label);
    const changedAt = holdsChanged.get(root);
    const settling = changedAt != null && Date.now() - changedAt < SETTLE_MS;
    if (settling) {
      button.disabled = true;
      setText(said, t('asJustChanged'));
      setTimeout(() => { if (said.textContent === t('asJustChanged')) { button.disabled = false; setText(said, ''); } }, SETTLE_MS - (Date.now() - changedAt));
    }
    button.addEventListener('click', () => {
      button.disabled = true;
      button.setAttribute('aria-busy', 'true');
      setText(said, '');
      said.classList.remove('refused', 'receipt');
      // Only what this page draws, as it was drawn: the holds as they are now, each card on the page.
      const now = () => startHolds(store.state.cards, root, (kind) => actsFor(app, kind), disclosedConfig);
      acceptThenStart(store, holds, { folder: root, ...args }, () => { button.textContent = t('asAccepting'); }, { now, shown: (card) => !!findCard(card.id) }).then((reply) => {
        button.removeAttribute('aria-busy');
        button.textContent = label;
        if (reply.ok) {
          // What the node said of the start (it waits, runs without its role, needs a terminal), else that it started.
          setText(said, leadStartNote(app, reply.result) || t('asStarted'));
          said.classList.add('receipt');
          pendingStarts.delete(root);
          return;
        }
        button.disabled = false;
        setText(said, reply.why === 'changed' ? t('asJustChanged') : reply.why === 'terminal' ? t('asHoldsTerminal', { n: holds.terminal.length })
          : reply.why === 'unshown' ? t('asUnshown') : refusalWords(reply.error, label));
        said.classList.add('refused');
        if (reply.why === 'changed') { quietDrawn = ''; schedule(); }
      });
    });
    return h('span', { class: 'act' }, button, said);
  }

  // A start the node refused for its first look (`firstLookRefusal`), kept by the project's root for a while: once
  // the page's own Accept settles the last hold, that start goes ahead by itself (one intent, not a second click).
  // Accepted in a terminal instead, nothing starts from here.
  // Only the start of the project this page shows (the security review's N2: the home's card accepted while reading
  // project B started project A's lead), said in its starts while it waits (`asPending`); a refusal when it goes, said
  // there too (`startRefused`).
  const pendingStarts = new Map();
  const startRefused = new Map();
  const PENDING_FOR_MS = 15 * 60_000;
  // When each project's holds last changed while drawn (`acceptStartButton`'s moment), and the holds drawn.
  const holdsChanged = new Map();
  const holdsDrawn = new Map();
  const SETTLE_MS = 1500;
  let shownRoot = null;
  function acceptedHere(card) {
    for (const [root, pending] of pendingStarts) {
      if (Date.now() - pending.at > PENDING_FOR_MS) { pendingStarts.delete(root); continue; }
      if (root !== shownRoot) continue;
      const left = startHolds(store.state.cards, root).cards.filter((one) => one.id !== card.id);
      const related = card.root === root || startHolds(store.state.cards, root).cards.some((one) => one.id === card.id);
      if (!related || left.length) continue;
      pendingStarts.delete(root);
      store.request('lead', { folder: root, ...pending.args }).then((reply) => {
        if (!reply?.ok) startRefused.set(root, refusalWords(reply?.error, t('acStartLead')));
        else { const note = leadStartNote(app, reply.result); if (note) startRefused.set(root, note); }
        quietDrawn = '';
        schedule();
      });
    }
  }

  function configCard(card) {
    const root = card.root || '';
    const summary = heldSummary(disclosedConfig(card));
    // Blocking unless the node says it isn't (a card with nothing held holds nothing back).
    const head = h('header', { class: 'card-head' }, card.blocking === false ? h('span', { class: 'priority important' }, t('cImportant')) : h('span', { class: 'priority blocking' }, t('blocking')),
      h('time', { class: 'asked' }, t('askedAt', { who: t('vibeswitcher'), time: clock(card.at) })), card.open ? waitedTime(app, card.at) : null);
    // The command that settles this card in one step, as the node says it (the card's `settle`); without it, the one
    // that shows the card and how to accept it. Never `approve` composed here: it sets aside a card with rules to record.
    const settle = card.settle || `vibeswitcher config held ${shellWord(root)} --long`;
    const terminalLine = (words) => h('div', { class: 'hc-terminal' }, h('span', null, words),
      card.settle ? null : h('span', null, t('hcViewHeld')), copyLine(settle, card.settle ? 'the command that settles it' : 'the command that shows it'));
    // Nothing held and no sealed accept (`firstLook`): the node only wants this project's rules confirmed once; the
    // command shows them and takes the accept (`approve` doesn't list such a card).
    if (summary.confirmOnly) {
      return h('article', { class: 'card held-config confirm-only' }, head,
        h('div', { class: 'hc-action' }, terminalLine(t('hcConfirmOnly')), showWhole(card, t('hcShowRules')).el));
    }
    // One way to see it whole: Show it whole, the side sheet (paths, the rules' table, the technical details).
    const whole = showWhole(card);
    // What it leaves to the home folder's card (`sharedHome`): that card accepts it, for every project. With nothing of
    // its own to accept (no held thing, no rule that changes or is recorded), this card's accept would clear nothing:
    // no Accept here, the home's card instead (2026-12-05).
    const shared = card.config?.sharedHome;
    const leftOnly = !!shared && !(card.config.items || []).length && !summary.changed.length && !summary.first;
    const acts = actsFor(app, 'config.accept') && !summary.terminal && !leftOnly;
    const shown = summary.changed.slice(0, 5);
    const more = summary.changed.length - shown.length;
    return h('article', { class: 'card held-config', 'data-card': card.id }, head,
      // The title block: the count with the things named under it (each its own line, the updates past three counted),
      // or a single thing as the title.
      h('div', { class: 'hc-title' },
        h('h3', { class: 'card-question' }, summary.title),
        summary.line ? h('p', { class: 'hc-line' }, summary.line) : null,
        summary.lines?.length > 1 || summary.moreUpdates ? h('ul', { class: 'hc-things' }, summary.lines.map((line) => h('li', null, line)),
          summary.moreUpdates ? h('li', { class: 'hc-quiet' }, t('hcMoreUpdates', { n: summary.moreUpdates })) : null) : null),
      // What it holds back, only when the node says it holds work (`blocking`); a card that only records rules doesn't.
      card.blocking === false ? null
        : h('p', { class: 'card-why' }, summary.holdsEvery || (!summary.holds && card.config?.sharedHome) ? t('hcHoldsAll') : t('hcHolds', { project: summary.holds || lastPart(root) || root })),
      // A first accept records the rules: those set away from their defaults listed, the defaults counted.
      summary.first ? h('div', { class: 'hc-rules' }, h('p', { class: 'hc-rules-label' }, t('hcFirstRules')),
        summary.first.shown.map((rail) => h('p', { class: 'hc-rail' }, h('code', null, rail.key), ': ', rail.value)),
        summary.first.more ? h('p', { class: 'hc-quiet' }, t('hcMoreSet', { n: summary.first.more })) : null,
        summary.first.defaults ? h('p', { class: 'hc-quiet' }, t('hcAtDefaults', { n: summary.first.defaults })) : null) : null,
      // The rules that would change: five at most, the rest one click away.
      shown.length ? h('div', { class: 'hc-rules' }, h('p', { class: 'hc-rules-label' }, t('hcRulesChange')),
        shown.map((rail) => h('p', { class: 'hc-rail' }, h('code', null, rail.key), ': ',
          rail.state === 'new' ? [rail.value, ' ', t('hcNew')] : rail.state === 'records' ? [rail.value, ' ', t('hcRecords')]
            : rail.before == null ? [rail.value, ' ', t('hcChangedNote')] : [rail.before, ' → ', rail.value])),
        more > 0 ? h('p', { class: 'hc-quiet' }, t('hcMoreRules', { n: more }), ' ', kit.button('quiet', { size: 's', onclick: () => whole.open() }, t('hcShowThem'))) : null) : null,
      summary.unknown ? h('p', { class: 'hc-quiet' }, t('hcUnknown', { n: summary.unknown }), ' ', kit.button('quiet', { size: 's', onclick: () => whole.open() }, t('hcShowThem'))) : null,
      // What Accept takes that the page can't show whole (the user's decision of 2026-11-29: keep the click, make the card
      // honest): how many, that the click accepts all of it, and the command that lists every one.
      acts && summary.notWhole ? h('div', { class: 'hc-not-whole' },
        h('p', { class: 'hc-quiet' }, t('hcNotWhole', { n: summary.notWhole, m: summary.items }), ' ', kit.button('quiet', { size: 's', onclick: () => whole.open() }, t('hcShowThem'))),
        h('div', { class: 'hc-terminal' }, h('span', null, t('hcAllOfIt')), copyLine(`vibeswitcher config held ${shellWord(root)} --long`, 'the command that lists every held thing'))) : null,
      shared ? homeCardLine(shared, leftOnly) : null,
      // The action block: Accept where the page may (a click wins), else the node's `settle` line; Show it whole beside.
      leftOnly ? null : h('div', { class: 'hc-action' },
        acts ? h('div', { class: 'card-acts' },
          doButton(app, { label: t('acAccept'), kind: 'config.accept', args: () => cardArgs(card), done: () => { acceptedHere(card); receipt(t('hcAcceptedN', { what: summary.holdsEvery ? t('hcHomeConfig') : summary.holds || lastPart(root) || root, n: (card.config?.items || []).length })); } }).el)
          : terminalLine(summary.changed.length ? t('hcNeedsTerminal') : t('hcNeedsTerminalUnknown')),
        whole.el));
  }

  // What a held card leaves to the home folder's card (`sharedHome`: its names, its card, its folder), and the way there:
  // that card in this Needs you (`waitingCards` brings it), one click away; else the line that shows it in a terminal.
  function homeCardLine(shared, only) {
    const names = (shared.names || []).join(', ');
    const there = store.state.cards.get(shared.card);
    const go = () => {
      const target = findCard(shared.card);
      target?.scrollIntoView?.({ block: 'center', behavior: 'smooth' });
      target?.querySelector?.('button')?.focus?.();
    };
    return h('div', { class: 'hc-home' },
      h('p', { class: 'card-why' }, t(only ? 'hcLeftToHome' : 'hcAlsoHome', { names })),
      there?.open ? h('div', { class: 'card-acts' }, kit.button('plain', { onclick: go }, t('hcGoHome')))
        : h('div', { class: 'hc-terminal' }, h('span', null, t('hcHomeElsewhere')), copyLine(`vibeswitcher config held ${shellWord(shared.folder || '')} --long`, 'the command that shows it')));
  }
  const findCard = (id) => [...(el.querySelectorAll?.('[data-card]') || [])].find((node) => node.getAttribute('data-card') === id) || null;

  // A one-line record of what was done from the page, kept in the conversation (this page's). A config accept's counts
  // the held things only, as the terminal's does (its rules aren't changes).
  function receipt(text) {
    const project = ui.state.route.id;
    notes.set(project, [...(notes.get(project) || []), { text, state: 'receipt' }]);
    drawn = '';
    render();
  }

  // What a Show what changed in the side sheet returned of each held thing (`config.held` with `diff`: its `shown`, from
  // the reading its lines came from), by card, thing and hash: the card's count of what can't be shown whole is drawn
  // from it once there is one (the round-four re-check), never only from the card as first drawn.
  function disclosedConfig(card) {
    const config = card.config || {};
    const items = (config.items || []).map((item) => {
      const returned = disclosed.get(disclosedKey(card, item));
      return returned ? { ...item, shown: returned.shown, linesShown: returned.linesShown, linesChanged: returned.linesChanged } : item;
    });
    return { ...config, items };
  }

  // A read's `shown` for `item` noted, and the card drawn again only when it says other than the card did.
  function noteDisclosed(card, item, returned) {
    const key = disclosedKey(card, item);
    const said = (one) => JSON.stringify([itemShown(one).state, one?.linesShown ?? null, one?.linesChanged ?? null]);
    if (said(disclosed.get(key) || item) === said(returned)) return;
    disclosed.set(key, { shown: returned?.shown, linesShown: returned?.linesShown, linesChanged: returned?.linesChanged });
    drawn = '';
    render();
  }

  // Show it whole: the node asked for the card as it is now (`config.held` or `base.show`, the project's folder), and the
  // side sheet opens with it whole; Reading… meanwhile, the node's refusal beside the button. Where this tab may not
  // ask, the sheet opens with the card as the page has it. Returns { el, open }.
  function showWhole(card, label = t('shShowWhole')) {
    const config = card.kind === 'config';
    const kind = config ? 'config.held' : 'base.show';
    const said = h('span', { class: 'act-said', role: 'status' });
    const open = () => {
      if (!actsFor(app, kind)) { sheet.open(heldParts(card, { root: card.root, kicker: lastPart(card.root) })); return; }
      button.click();
    };
    const button = kit.button('plain', { onclick: () => {
      button.disabled = true;
      button.setAttribute('aria-busy', 'true');
      button.textContent = t('shReading');
      said.classList.remove('refused');
      setText(said, '');
      store.read(kind, { folder: card.root }).then((reply) => {
        button.disabled = false;
        button.removeAttribute('aria-busy');
        button.textContent = label;
        const result = reply?.ok ? reply.result : null;
        if (result?.card) {
          const onShown = config ? (item, returned) => noteDisclosed(result.card, item, returned) : null;
          sheet.open(heldParts(result.card, { root: card.root, kicker: lastPart(card.root), read: store.read, kind, onShown }));
          return;
        }
        // The base hasn't moved since (`unmoved`), or an answer without its card: said, nothing opened.
        setText(said, result?.unmoved ? t('shUnmoved', { branch: result.branch || '' }) : refusalWords(reply?.error, t('shShowWhole')));
        if (!result?.unmoved) said.classList.add('refused');
      });
    } }, label);
    // A tab that may not ask the node reads the card it has: the same button, opening the sheet at once.
    const el = h('div', { class: 'card-acts show-whole' }, h('span', { class: 'act' }, actsFor(app, kind) ? button
      : kit.button('plain', { onclick: () => open() }, label), said));
    return { el, open };
  }

  function otherCard(card) {
    if (card.kind === 'plugin') return pluginCard(card, app);
    if (card.kind === 'config' && card.config) return configCard(card);
    const root = card.root || '';
    const config = card.kind === 'config';
    // With the `act` right: accept the held config, or accept or keep the base, from here (the card and its seen).
    // Only a move from the head the vault recorded is the page's (the node reads it again when it records the move); a
    // first head, a start the reader gave and the restart snapshot's (unverified) are the terminal's: its line, never
    // Accept here.
    const acts = config ? actsFor(app, 'config.accept') : actsFor(app, 'base.accept') && baseIsThePages(card.base);
    const whole = actsFor(app, config ? 'config.held' : 'base.show');
    return h('article', { class: 'card' },
      h('header', { class: 'card-head' }, h('span', { class: 'priority blocking' }, t('blocking')), h('time', { class: 'asked' }, t('askedAt', { who: t('vibeswitcher'), time: clock(card.at) })),
        card.open ? waitedTime(app, card.at) : null),
      h('h3', { class: 'card-question' }, t(config ? 'heldConfig' : 'baseMove')),
      h('p', { class: 'card-why' }, t(config ? 'heldConfigWhy' : 'baseMoveWhy')),
      heldFacts(card),
      // To see it whole first: Show it whole where the node lists the read (`config.held`, `base.show`), in the side
      // sheet; else the terminal's line beside the buttons when this tab acts, or one click away, never the pile of them.
      whole ? showWhole(card).el : null,
      acts ? h('div', { class: 'card-acts' },
        doButton(app, { label: t(config ? 'acAccept' : 'acAcceptMove'), kind: config ? 'config.accept' : 'base.accept', args: () => cardArgs(card) }).el,
        !config && actsFor(app, 'base.keep') ? doButton(app, { label: t('acKeepBase'), kind: 'base.keep', plain: true, args: () => cardArgs(card) }).el : null) : null,
      acts && whole ? null
      : acts ? h('div', { class: 'card-command' }, h('span', { class: 'card-command-label' }, t('acSeeFirst')),
        config ? copyLine(`vibeswitcher config held ${shellWord(root)} --long`, 'the command that shows it') : copyLine(`vibeswitcher base show ${shellWord(root)}`, 'the command that shows it'))
        : h('details', { class: 'card-terminal' }, h('summary', null, t('cUseTerminal')),
          h('div', { class: 'card-command' }, h('span', { class: 'card-command-label' }, t('settleInTerminal')),
            // The one command that settles it, as the node says it (`settle`); else the one that shows it.
            card.settle ? copyLine(card.settle, 'the command that settles it') : copyLine(`vibeswitcher base show ${shellWord(root)}`, 'the command that shows it'))));
  }

  function drawLead(route, board, lead) {
    // The board's lines with the user's messages among them (js/talk.js).
    const lines = withTalk(leadLines(board), lead);
    const cards = waitingCards(store.state.cards.values(), route.id);
    const waiting = waitingCount(store.state, route.id);
    const counts = dialCounts(lines, waiting);
    for (const link of dialLinks) {
      link.el.setAttribute('href', routeHref(route, { show: link.level, sheet: null }));
      if (link.level === route.show) link.el.setAttribute('aria-current', 'true'); else link.el.removeAttribute('aria-current');
      setText(link.count, String(counts[link.level]));
    }
    setText(foldWords, t({ asks: 'dialAsks', decisions: 'dialDecisionsShort', all: 'dialAll' }[route.show] || 'dialDecisionsShort'));
    setText(foldCount, String(counts[route.show] ?? ''));
    dialFold.setAttribute('aria-label', `${t('dialLabel')}: ${t({ asks: 'dialAsks', decisions: 'dialDecisions', all: 'dialAll' }[route.show] || 'dialDecisions')}`);
    fitHead();
    const stack = stackOf(route.id);
    stack.update();
    const extra = cards.filter((card) => !['question', 'approval'].includes(card.kind));
    // The tab's own notes, but for the messages the node now carries with their words (drawn as its lines above).
    const known = toldActions(lead);
    // Also while its own `tell` waits on its reply (up to the node's bound): the node's line is drawn at once.
    const mine = (notes.get(route.id) || []).filter((entry) => !(['sending', 'sent'].includes(entry.state) && entry.way === 'step' && known.has(entry.action)));
    const pushes = stack.receipts();
    // The all-done mark (views/alldone.js): its card at the conversation's end until dismissed, then what that did.
    const done = unseenAllDone(board);
    const said = board?.allDone && doneSaid.get(route.id)?.id === board.allDone.id ? doneSaid.get(route.id) : null;
    const key = JSON.stringify([route.id, route.show, lines.map((line) => [line.key, line.answer, line.state, line.delivered, line.replaceable]), extra.map((card) => [card.id, card.seen]), mine, waiting, lang(), store.acts(),
      lead?.told || null, [...changing], pushes, stack.el.hidden, done, said, store.can('seen')]);
    if (key === drawn) return;
    const box = scrollBox();
    const { atEnd, reading } = seen;
    drawn = key;
    const asks = route.show === 'asks';
    setClass(el, 'show-asks', asks);
    const shown = withPushLines(shownLines(lines, route.show), asks ? [] : pushes, pushReceipt);
    const children = [];
    let day = null;
    for (const line of shown) {
      const words = dayWords(line.at);
      if (words !== day) { day = words; children.push(kit.dayLine({}, words)); }
      children.push(...lineEl(line, route));
    }
    // A short conversation leaves the centre bare: the lead's latest statement at its top, quietly, opening its sheet.
    const latest = lines.filter((line) => line.kind === 'update').at(-1);
    if (shown.length < 3 && latest && !shown.includes(latest)) {
      children.unshift(h('a', { class: 'latest-said', href: routeHref(route, { sheet: latest.key }) }, h('small', null, t('leadSaid', { time: moment(latest.at) })), cut(shortHashes(latest.head), 220)),
        h('span', { class: 'col-gap' }));
    }
    // Only when nothing has passed: no line at this level and no message of this tab's.
    if (!shown.length && !asks && !mine.length) children.push(kit.empty({ tag: 'p', size: 'page', class: 'empty-line' }, t('emptyTalk')));
    const waits = [];
    if (asks && !waiting) waits.push(kit.empty({ tag: 'p', size: 'page', class: 'empty-line' }, t('emptyAsks')));
    if (waiting) {
      const push = lead?.push ? 1 : 0;
      // Questions while every card is one; a to-do or a hold among them is a thing to do, not a question.
      const questions = waitingCards(store.state.cards.values(), route.id).every((card) => card.kind === 'question' && !card.question?.todo);
      waits.push(h('h2', { class: 'asked-title' }, push && waiting === 1 ? t('pushWaits') : t(questions ? 'questionsForYou' : 'thingsNeedYou', { n: waiting - push }) + (push ? t('andAPush') : '')));
      // Its questions this page has no card for: said, and where they are (its session), never left out of the count.
      const elsewhere = unseenAsks(store.state, route.id);
      if (elsewhere) {
        waits.push(h('p', { class: 'asks-elsewhere tone-text-asked' }, t('asksElsewhere', { n: elsewhere }), ' ',
          lead?.session && store.state.sessions.has(lead.session) ? h('a', { class: 'link', href: sessionHref(lead.session) }, t('glOpenLead')) : null));
      }
    }
    waits.push(stack.el);
    const inner = h('div', { class: 'wait-col' }, waits);
    waitBox.replaceChildren(inner);
    waitShown = asks || !!waiting || !stack.el.hidden;
    waitBox.hidden = !waitShown;
    for (const entry of mine) {
      if (entry.state === 'receipt') { children.push(h('p', { class: 'receipt' }, icon('check', 12), ' ', entry.text)); continue; }
      if (entry.state === 'draft') {
        children.push(mineEl({ key: entry.action, text: entry.text, foot: [t('tellNote')], under: [copyLine(tellLine(lead.root, entry.text), 'the command that tells the lead')] }));
      } else {
        children.push(mineEl({ key: entry.action, text: entry.text, foot: noteState(lead, entry), refused: entry.state === 'refused',
          pictures: (pictures.get(entry.action) || []).filter((item) => item.path).map((item) => item.thumb || h('span', { class: 'image-note' }, icon('file', 12), item.name)) }));
      }
    }
    if (done && !asks) {
      children.push(h('div', { class: 'lead-all-done', data: { anchor: 'all-done' } },
        allDoneView(done, { className: 'all-done', dismiss: store.can('seen') ? () => dismissDone(route.id, done) : null }),
        said?.failed ? h('p', { class: 'confirm-note refused', role: 'status' }, said.text) : null));
    } else if (said && !said.failed && !asks) {
      children.push(h('p', { class: 'receipt all-done-said', role: 'status' }, icon('check', 12), ' ', said.text));
    }
    col.replaceChildren(...children);
    const changedView = lastProject !== route.id || lastLevel !== route.show;
    lastProject = route.id;
    lastLevel = route.show;
    // Opened on a phone with something waiting: its top, where the waiting comes first; else the conversation's end.
    // The last thing waiting answered there: the conversation's end, the lead's latest words, not its oldest lines.
    const top = changedView && phone() && waitShown && !asks;
    const settled = !changedView && phone() && !asks && lastWaiting > 0 && !waiting;
    lastWaiting = waiting;
    if (changedView || atEnd || settled) requestAnimationFrame(() => { box.scrollTop = top ? 0 : changedView ? opening(box) : box.scrollHeight; noteReading(); });
    else { keepReading(box, reading); noteReading(); }
  }

  // The date column: the landing as the node says it, its range under it, and where it comes from on hover and focus
  // (every date an estimate). Empty, it takes no room (the estimates aren't there yet).
  function whenEl(landing, basis, context = {}) {
    const said = landingWords(landing, Date.now(), context);
    if (!said.date) return h('span', { class: 'road-when' });
    basis = basis || said.hover || '';
    return h('span', { class: 'road-when' + (said.late ? ' late' : '') + (landing?.basis === 'blocked' ? ' nodate' : ''), tabindex: basis ? 0 : null, data: basis ? { basis } : null, 'aria-label': [said.date, said.range, said.note, basis].filter(Boolean).join('. ') },
      h('b', null, said.date), said.range || said.note ? h('small', null, [said.range, said.note].filter(Boolean).join(' · ')) : null);
  }

  // A row's track on the axis: the grid (each tick, each midnight, now), a bar from its start to its likely landing,
  // the likely–worst range as a band, a dot where it lands, a mark per task landing (a goal's), a diamond at now for
  // what is blocked, and a bar to now in the late colour for what runs past its worst case.
  function trackEl(axis, { start = null, landing = null, tone = 'working', marks = [], blocked = false }) {
    const at = (node, from, to = null) => {
      node.style.setProperty('left', `${axis.x(from)}%`);
      if (to !== null) node.style.setProperty('width', `${Math.max(axis.x(to) - axis.x(from), 0.6)}%`);
      return node;
    };
    const parts = [h('i', { class: 'track-base' }), ...axis.ticks.map((tick) => at(h('i', { class: 'track-tick' + (tick.day ? ' day' : '') }), tick.at)), at(h('i', { class: 'track-now' }), axis.now)];
    const likely = dated(landing) ? Date.parse(landing.likely) : null;
    const worst = dated(landing) && Date.parse(landing.worst || '') ? Date.parse(landing.worst) : null;
    if (likely !== null) {
      if (worst !== null && worst > likely) parts.push(at(h('i', { class: `track-band tone-${tone}` }), likely, worst));
      const from = start !== null ? Math.max(start, axis.from) : Math.min(axis.now, likely);
      parts.push(at(h('i', { class: `track-bar tone-${tone}` }), from, likely), at(h('i', { class: `track-dot tone-${tone}` }), likely));
    } else if (landing?.basis === 'overdue' && start !== null) {
      parts.push(at(h('i', { class: 'track-bar late' }), Math.max(start, axis.from), axis.now));
    }
    for (const mark of marks) parts.push(at(h('i', { class: `track-mark tone-${mark.tone}` + (mark.blocked ? ' blocked' : '') }), mark.at));
    if (blocked) parts.push(at(h('i', { class: 'track-mark tone-blocked blocked now' }), axis.now));
    return h('span', { class: 'track', 'aria-hidden': 'true' }, parts);
  }

  // The axis's labels over the rows: now, the hours, each midnight.
  function axisHead(axis) {
    const label = (tick) => { const el = h('span', { class: 'axis-tick' + (tick.day ? ' day' : '') }, tick.label); el.style.setProperty('left', `${axis.x(tick.at)}%`); return el; };
    const now = h('span', { class: 'axis-tick now' }, t('now'));
    now.style.setProperty('left', `${axis.x(axis.now)}%`);
    return h('div', { class: 'axis-row' }, h('span'), h('span', { class: 'axis' }, ...axis.ticks.filter((tick) => Math.abs(axis.x(tick.at) - axis.x(axis.now)) > 4).map(label), now), h('span'), h('span'));
  }

  // A task's line: its title and state (its note under them when dated), its five steps or its bar, its date.
  function taskLine2(task, note, { axis, score, cls, board = null }) {
    // Without dates, only a time that says what is true (a finished task waiting to merge, one taking longer than estimated).
    const honest = !axis && honestTime(task, task.forecast, Date.now());
    if (!axis) return h('div', { class: cls }, h('span', { class: 'road-title' }, task.title, h('small', null, nodeWords(task.state))), stepBar(task), h('span', { class: 'road-note' }, ...note),
      honest ? whenEl(task.forecast, '', { task, board }) : h('span', { class: 'road-when' }));
    const start = Date.parse(task.startedAt || '') || null;
    return h('div', { class: cls },
      h('span', { class: 'road-title' }, task.title, h('small', null, [nodeWords(task.state), ...note.map((one) => (typeof one === 'string' ? one : one.textContent))].filter(Boolean).join(' · '))),
      trackEl(axis, { start, landing: task.forecast, tone: taskTone(task), blocked: task.forecast?.basis === 'blocked' || (!task.forecast && taskTone(task) === 'blocked') }),
      whenEl(task.forecast, basisWords(task.forecast, { estimate: task.estimate, score }), { task, board }));
  }

  function taskRow(task, extra = [], dates = {}) {
    return taskLine2(task, extra, { ...dates, cls: 'road-row' + (dates.axis ? ' dated' : '') });
  }

  // On what a blocked task waits, in words (your answer and the question, other tasks, what its blocker says, or that
  // the lead hasn't said), from the one-glance vocabulary (js/glance.js): never a bare "Blocked".
  function waitsWords(task, board, cards) {
    const now = taskNow(task, { cards, titles: Object.fromEntries((board?.tasks || []).map((one) => [one.slug, one.title])), project: board?.project || null });
    return h('span', { class: now.you ? 'tone-text-asked' : '' }, cut(shortHashes(nodeWords(now.line)), 160));
  }

  // A task's line in the one-glance vocabulary (js/glance.js): what it does, waits on, or why it stands as it does.
  function nowLine(task, board, cards) {
    return cut(shortHashes(nodeWords(taskNow(task, { cards, titles: Object.fromEntries((board?.tasks || []).map((one) => [one.slug, one.title])), project: board?.project || null }).line)), 120);
  }

  // A task's note on the roadmap: what it does now, whom it waits on, or what it comes after; never its state's word
  // alone (a task with no line of its own says its state's line).
  function roadNote(task, board, cards, where) {
    if (where === 'blocked') return [waitsWords(task, board, cards)];
    if (where === 'aside') return [holdLine(task.hold)];
    if (where === 'queued') return task.after?.length ? [t('after', { list: listed(task.after.map((slug) => board.tasks.find((one) => one.slug === slug)?.title || slug)) })] : [nowLine(task, board, cards)];
    return [cut(shortHashes(nodeWords(taskLine(task))), 120) || nowLine(task, board, cards)];
  }

  // The address with `id` opened or closed among the roadmap's open rows.
  const toggled = (route, id) => projectHref(route.id, { view: 'roadmap', open: route.open.includes(id) ? route.open.filter((one) => one !== id) : [...route.open, id] });

  // A roadmap opened (or another project's): from its top; drawn again in place (a goal opened, a minute on), where it was.
  function roadTop(route) {
    roadOpen = { id: route.id, open: [...route.open] };
    if (roadShown === route.id) return;
    roadShown = route.id;
    scroller.scrollTop = 0;
  }

  // What the roadmap showed open last, and what folds away: a goal, the done goals and the queue open and close in
  // place over the short motion (D22), once, as the address changes them; drawn again for any other reason (a minute
  // on, a task moved), they are just there.
  let roadOpen = null;
  const roadClosing = new Set();
  function roadChanged(route) {
    if (roadOpen?.id !== route.id) roadClosing.clear();
    else for (const id of roadOpen.open) if (!route.open.includes(id)) roadClosing.add(id);
    for (const id of route.open) roadClosing.delete(id);
  }
  function roadUnfold(route, id, body) {
    if (!route.open.includes(id)) return kit.unfold({ motion: 'closing', onclosed: () => { roadClosing.delete(id); drawn = ''; render(); } }, body);
    return kit.unfold({ motion: roadOpen?.id === route.id && !roadOpen.open.includes(id) ? 'opening' : null }, body);
  }

  // With goals: the goals in their bands (views/roadmap.js): Now, Next, Reached, On hold and Dropped folded, with the
  // project's goal line, its measures and the recent changes on top. The task lines, tracks and dates are this view's.
  function drawGoals(route, board, cards, axis) {
    const team = standing(board);
    const score = board.score || null;
    const whereOf = (task) => (team.motion.includes(task) ? 'motion' : team.blocked.includes(task) ? 'blocked' : team.queued.includes(task) ? 'queued' : team.aside.includes(task) ? 'aside' : 'merged');
    const children = goalBandsView({
      board, cards, now: Date.now(), axis, score, axisHead, trackEl, whenEl, basisWords,
      open: (id) => route.open.includes(id), closing: (id) => !route.open.includes(id) && roadClosing.has(id), toggle: (id) => ui.go(toggled(route, id)),
      unfold: (id, body) => roadUnfold(route, id, body),
      taskEl: (task, cls) => taskLine2(task, roadNote(task, board, cards, whereOf(task)), { axis, score, board, cls }),
      mergedHref: () => projectHref(route.id, { tab: 'team' }),
    });
    children.push(boardMoreLine(board, store.state.node?.home));
    col.replaceChildren(...children.filter(Boolean));
    setClass(col, 'dated', !!axis);
    roadTop(route);
  }

  function drawRoadmap(route, board) {
    const team = standing(board);
    const cards = [...store.state.cards.values()];
    const key = JSON.stringify([route, board?.tasks, board?.more, board?.goals, board?.score, cards.map((card) => [card.id, card.open]), lang(), Math.floor(Date.now() / 60000)]);
    if (key === drawn) return;
    drawn = key;
    roadChanged(route);
    // With estimates, the time axis; without, what the roadmap drew before them.
    const axis = hasDates(board) ? timeAxis(axisPoints(board)) : null;
    if (board?.goals?.length) { drawGoals(route, board, cards, axis); return; }
    const dates = { axis, score: board?.score || null, board };
    const open = route.open.includes('queue');
    const children = [h('p', { class: 'road-intro' }, axis ? [t('roadDated'), board.score?.line ? ' ' + board.score.line : ''].join('') : t('roadIntro'))];
    if (axis) children.push(axisHead(axis));
    if (team.motion.length) children.push(h('h2', { class: 'road-head' }, t('roadMotion')), ...team.motion.map((task) => taskRow(task, roadNote(task, board, cards, 'motion'), dates)));
    if (team.blocked.length) children.push(h('h2', { class: 'road-head' }, t('roadBlocked')), ...team.blocked.map((task) => taskRow(task, [waitsWords(task, board, cards)], dates)));
    if (team.queued.length) {
      // A plain open and close of the row (the address keeps it, so back closes it again).
      const band = h('button', { class: 'road-band', type: 'button', 'aria-expanded': String(open), onclick: () => ui.go(toggled(route, 'queue')) },
        h('span', { class: 'road-band-bar' }), h('span', null, t('roadQueue', { n: team.queued.length })),
        axis ? whenEl(lastLanding(team.queued), '') : null,
        h('span', { class: 'road-band-toggle' }, open ? t('roadQueueClose') : t('roadQueueOpen'), icon('chevron', 10)));
      children.push(h('h2', { class: 'road-head' }, t('roadQueued')), band);
      if (open || roadClosing.has('queue')) children.push(roadUnfold(route, 'queue', h('div', { class: 'road-queue' }, team.queued.map((task) => taskRow(task, roadNote(task, board, cards, 'queued'), dates)))));
    }
    if (team.aside.length) children.push(h('h2', { class: 'road-head' }, t('roadHeld')), ...team.aside.map((task) => taskRow(task, [holdLine(task.hold)], dates)));
    if (!team.motion.length && !team.blocked.length && !team.queued.length && !team.aside.length) children.push(kit.empty({ tag: 'p', size: 'page', class: 'empty-line' }, t('roadNothing')));
    children.push(boardMoreLine(board, store.state.node?.home));
    col.replaceChildren(...children.filter(Boolean));
    setClass(col, 'dated', !!axis);
    roadTop(route);
  }

  // The queue's band says when its last dated task lands ("all by …").
  function lastLanding(tasks) {
    const last = tasks.filter((task) => dated(task.forecast)).sort((a, b) => Date.parse(b.forecast.likely) - Date.parse(a.forecast.likely))[0];
    return last ? { ...last.forecast, basis: tasks.every((task) => dated(task.forecast)) ? last.forecast.basis : 'partial', undated: tasks.filter((task) => !dated(task.forecast)).length } : null;
  }

  // The sheet the address names, opened over this project's lines; closing it takes `sheet=` off the address.
  function drawSheet(route, board) {
    if (route.view !== 'lead' || !route.sheet) {
      if (sheetShown && sheet.shown()) { sheetShown = null; sheet.close(); }
      sheetShown = null;
      return;
    }
    if (sheetShown === route.sheet && sheet.shown()) return;
    const close = () => {
      if (sheetShown !== route.sheet) return;
      sheetShown = null;
      const now = ui.state.route;
      if (now.name === 'project' && now.sheet) ui.go(routeHref(now, { sheet: null }));
    };
    // A waiting card's whole text ("Read it all"): its key is the card's first id's.
    const card = [...store.state.cards.values()].find((one) => one.project === route.id && one.question && lineKey('card', store.cardKey(one.id)) === route.sheet);
    if (card) {
      sheetShown = route.sheet;
      sheet.open(cardSheet(card), close);
      return;
    }
    const line = leadLines(board).find((one) => one.key === route.sheet);
    if (!line) return;
    sheetShown = route.sheet;
    const more = [];
    if (line.kind === 'ask' && line.answer) more.push(h('h3', { class: 'sheet-sub' }, line.state === 'autoDecided' ? t('wentAhead', { x: '' }).replace(/\s*$/, '') : t('yourAnswer')), h('p', { class: 'mine' }, line.answer));
    if (line.kind === 'ask' && line.state === 'withdrawn') more.push(h('p', { class: 'sheet-sub' }, t('withdrawn') + (line.why ? `: ${line.why}` : '')));
    if (line.kind === 'update' && line.why) more.push(h('h3', { class: 'sheet-sub' }, t('why')), h('p', null, line.why));
    const kicker = { ask: 'question', result: 'result', update: 'decision' }[line.kind];
    sheet.open({ kicker: t(kicker), title: line.kind === 'result' ? line.title : line.head, at: line.at, text: line.full, more }, close);
  }

  function render() {
    const route = ui.state.route;
    if (route.name !== 'project') { limitCard.update(null); return; }
    const state = store.state;
    const lead = state.leads.get(route.id) || null;
    const board = state.boards.get(route.id) || null;
    const known = !!lead || !!board;
    const connecting = state.connection === 'connecting';
    for (const part of [head, glanceLine, strip, talk, composer]) part.hidden = !known && !connecting;
    if (!known && !connecting) waitBox.hidden = true;
    gone.hidden = known || connecting;
    if (!known) { limitCard.update(null); return; }
    const root = lead?.root || board?.root || '';
    const waiting = waitingCount(state, route.id);
    const clock = (app.now || Date.now)();
    const turn = leadTurn(lead, state.sessions);
    const now = leadTurnLine(turn, nodeOf(app).short, clock);
    leadNow.hidden = !now;
    if (now) {
      leadNow.className = `lead-now tone-${now.tone}` + (now.live ? ' live' : '');
      setText(nowWords, now.words);
      setText(nowDetail, now.detail ? ` · ${now.detail}` : '');
      leadNow.title = now.title || '';
    }
    // Held config that stops the project is its state, said first (js/waits.js); else what needs you, warm once the
    // oldest has waited past the node's threshold (each card says how long, the left column and the tab's title too).
    const waits = projectWaits(state, route.id, clock, waiting, actsFor(app, 'config.accept'));
    const question = state.sessions.get(lead?.session)?.prompt?.question;
    const counted = waiting ? t('thingsHereNeedYou', { n: waiting }) : '';
    let headline = counted || t('nothingHereNeedsYou');
    let command = '', guidance = '', session = '', linkWords = '';
    // The usage menu a Claude terminal shows is a card of its own (limitCard); the page then says no `tell continue`
    // line beside it, but for a menu it cannot answer (limitMenu) the line stays.
    const limited = ['limit', 'limitMenu', 'limitUnattributed'].includes(turn.state) && !waits.stop;
    const leadSession = state.sessions.get(lead?.session);
    const menuOpen = limited && leadSession?.prompt?.usageLimit;
    limitCard.update(menuOpen ? leadSession : null);
    if (waits.stop) {
      headline = stoppedWords(waits.stop, clock, { where: false });
      guidance = t(waits.stop.here ? 'wtAcceptHere' : 'wtAcceptTerminal');
      command = waits.stop.settle || '';
    } else if (limited) {
      // The count of what needs you stays the heading while anything does (the line under it counts the same).
      headline = counted || now.words;
      if (!menuOpen || turn.state === 'limitMenu') command = tellLine(root, 'continue');
      // What to do with the line is said only where the line is shown (not beside the menu's own card).
      if (command && turn.state === 'limit') guidance = t(turn.otherLogin ? 'ltContinueLogin' : Date.parse(turn.limitReset) <= clock ? 'ltContinueNow' : 'ltAfterReset');
    } else if (turn.state === 'failed') {
      // The error is a transcript's text: it sits in the advice's line, never in the heading.
      headline = counted || now.words;
      guidance = leadErrorAdvice(turn.error, nodeOf(app).short);
      session = lead.session;
      linkWords = t('ltCheckError');
    } else if (turn.state === 'asking' || question) {
      headline = counted || t('ltAskedQuestion');
      guidance = question || turn.doing || '';
      session = lead.session;
      linkWords = t('glOpenLead');
    }
    const hasRecovery = !!(guidance || command || session);
    const stopped = hasRecovery || limited;
    recovery.hidden = !hasRecovery;
    const recoveryKey = JSON.stringify([command, guidance, session, linkWords, lang()]);
    if (recoveryKey !== lastRecovery) {
      lastRecovery = recoveryKey;
      recovery.replaceChildren(...[guidance, command && copyLine(command, command),
        session && h('a', { class: 'link', href: sessionHref(session) }, linkWords)].filter(Boolean));
    }
    leadNow.hidden = !now || stopped;
    setText(big, headline);
    big.title = !waits.stop && waits.late && waits.longest != null ? t('wtWaiting', { d: lengthWords(waits.longest) }) : '';
    setClass(big, 'stopped', stopped);
    setClass(big, 'late-wait', stopped || waits.late);
    const currentBoard = lead?.endedByRestart ? null : board;
    setText(glanceWords, stopped && !waiting ? '' : glanceSentence(currentBoard, waiting));
    briefTop.hidden = !app.brief || !store.can?.('brief');
    setClass(big, 'asked', waiting > 0 || stopped);
    setText(count, String(waiting));
    count.hidden = !waiting;
    setText(name, lastPart(root));
    name.title = tilde(root, state.node?.home);
    leadLink.setAttribute('href', projectHref(route.id));
    roadLink.setAttribute('href', projectHref(route.id, { view: 'roadmap' }));
    if (route.view === 'roadmap') { roadLink.setAttribute('aria-current', 'page'); leadLink.removeAttribute('aria-current'); } else { leadLink.setAttribute('aria-current', 'page'); roadLink.removeAttribute('aria-current'); }
    dial.hidden = route.view !== 'lead';
    dialFold.hidden = dial.hidden;
    if (dial.hidden && dialOpen) foldDial(false);
    fitHead();
    composer.hidden = route.view !== 'lead';
    waitBox.hidden = route.view !== 'lead' || !waitShown;
    strip.replaceChildren(h('b', null, t('team')), ...stripCounts(currentBoard, state.node?.home), stripFold);
    // Its fold only where a count is past the first line (or it is open).
    strip.hidden = !!lead?.endedByRestart;
    fitStrip();
    const live = !!lead?.session && state.sessions.has(lead.session);
    setText(toWho, lead?.root ? t('toLead', { p: lastPart(root) }) : t('noLeadToTell'));
    // On a phone the header names the project: the line over the box shows only when there is no lead to tell.
    setClass(toWho, 'no-lead', !lead?.root);
    input.disabled = !lead?.root;
    // What was typed for this lead and not sent comes back with it.
    if (box.key !== 'lead:' + route.id) tray.take();
    box.setKey('lead:' + route.id);
    attachButton.hidden = !store.can('session.attach') || !lead?.root;
    const tells = actsFor(app, 'tell') || sendsTo(lead);
    box.setMode({ word: tells ? t('swSend') : t('cmDraft'), title: tells ? t('cmLeadSendTitle') : t('cmLeadDraftTitle'), way: 'step', disabled: !lead?.root });
    // The buttons only where the page sends: next step with `tell`; now with `send` to a live lead session.
    sender.el.hidden = !lead?.root || (!actsFor(app, 'tell') && !sendsTo(lead));
    sender.update(waysNow());
    setClass(el, 'quiet', !live);
    quiet.hidden = live || route.view !== 'lead' || !root;
    // The holds that keep its lead from starting (its first look's cards): in the key, so the start's words and a
    // refusal said under it go once their cause is gone (2026-12-06: two stale red refusals stayed after the Accept).
    // Read as the page shows them (`disclosedConfig`: what a Show what changed returned).
    const holds = startHolds(state.cards, root, (kind) => actsFor(app, kind), disclosedConfig);
    shownRoot = root;
    const drawnHolds = holdsKey(holds);
    if (holdsDrawn.has(root) && holdsDrawn.get(root) !== drawnHolds && holds.cards.length) holdsChanged.set(root, Date.now());
    holdsDrawn.set(root, drawnHolds);
    const quietKey = JSON.stringify([root, live, lang(), store.acts(), store.can('lead'), baseMoveOf(app, root)?.id ?? null, lead?.endedByRestart ?? null,
      lead?.resumable === true, drawnHolds, holds.notWhole, pendingStarts.has(root), startRefused.get(root) ?? null]);
    if (!quiet.hidden && quietKey !== quietDrawn) {
      quietDrawn = quietKey;
      // With the `act` right, the two starts are buttons (`lead`, back in its conversation or fresh), and where its base
      // moved, Take the base as it is with what it does (views/drive.js); the lines where the page doesn't start it.
      // The words say which (F6, 2026-11-29: "Start it again from a terminal" stood above buttons that start it here).
      const acts = actsFor(app, 'lead');
      // A lead the node's restart ended says so first (F22, 2026-11-29: the project vanished from the page after a restart).
      const restarted = lead?.endedByRestart ? t('quietRestart', { time: moment(lead.endedByRestart) }) + ' ' : '';
      // Back in its conversation only where the node kept one (`resumable`, 2026-12-06: offered with none kept, and the
      // start failed): else one start, fresh from its records.
      const resumes = lead?.resumable === true;
      setText(quietWords, restarted + t(acts ? (resumes ? 'quietWordsActs' : 'quietWordsFresh') : (resumes ? 'quietWords' : 'quietWordsFreshLine')));
      // The terminal's note only where the lines are the terminal's (F6).
      setText(quietNote, acts ? t('quietNoteActs') : t('quietNote'));
      quietLines.replaceChildren(...(acts ? quietStarts(root, resumes, holds)
        : [resumes ? copyLine(`${leadLine(root)} --resume`, 'the command that starts its lead again in its conversation') : null,
          copyLine(leadLine(root), 'the command that starts a new lead there')].filter(Boolean)));
      quietForm.onclick = (event) => { event.preventDefault(); app.startLead?.(root); };
    }
    if (route.view === 'roadmap') { lastProject = null; setClass(el, 'show-asks', false); drawRoadmap(route, board); } else { roadShown = null; roadOpen = null; drawLead(route, board, lead); }
    drawSheet(route, board);
  }

  const schedule = framed(render);
  for (const topic of ['boards', 'leads', 'cards', 'sessions', 'connection', 'node', 'clock']) store.subscribe(topic, schedule);
  return { el, render };
}
