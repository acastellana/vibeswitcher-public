// The node's live feed over its WebSocket (the wire contract, docs/superpowers/specs/2026-11-17-v2-live-wire-contract.md
// §2 to §4 and §10), in mock.js's place: the same four calls for the store (README.md, "The feed").
//
// - Pairing: the address `vibeswitcher web` prints carries a one-time code in its fragment (`#pair=…`). It is taken
//   off the address bar at once, sent in the first frame, and exchanged for a token the tab keeps (sessionStorage:
//   this origin's, this tab's) and sends on every later connection.
// - Following: one subscription per collection the page shows (node, sessions, leads, cards, boards), each with the `seq` it
//   holds. Per subscription, the contract's four rows: a snapshot is reconciled by id; a delta whose `prev` is ours is
//   applied; one already held is dropped; anything else applies nothing and subscribes again with `since`.
// - Reconnecting: every row stays as it is, the page shows a quiet mark, and the socket is opened again at 100, 200,
//   400 ms, then every second. After the next `hello` each subscription asks to resume from its `seq`: the server
//   sends what changed, or a snapshot when it can't (a restart), which is reconciled. Nothing empties, nothing blinks.
// - Chats: one subscription per chat the page shows (`chat`, keyed by the session), its snapshot the newest items and
//   its deltas ops (the contract §6). A `text` op whose `at` isn't the length this page holds is a gap: nothing of
//   that delta is applied, and the chat is asked again for a tail from that item. Shown again after a while, or after a
//   reconnect, a chat asks to resume from its `seq` and, across a restart, for a tail from its last item (`after`):
//   nothing lost, nothing twice. Older items come with `chat.page`, as the view scrolls up to them.
// - Trust: every frame goes through the validators generated from the node's own encoders (wire/validators.js) before
//   anything reads it; a frame that fails is dropped and said in the console.
// - Terminals (the contract's §9): binary frames are handed to `onBinary`'s listeners as they come, once the socket is
//   authenticated, and `sendBinary` sends one; `onLink` tells them when the connection is up (after each `hello`) and
//   when it dropped, since a terminal's stream goes with its connection (js/terminal.js opens it again).
// - Actions (the contract's §8): a request with an action id is sent again after a reconnect with the same id, and
//   `reached(collection, seq)` tells the store when a subscription holds an ack's `applied`, so an overlay is dropped
//   only once the stream shows what it stood for.
//
// Everything it touches is passed in, so tests/socket.test.mjs scripts it with a fake socket and clock.

import { session as sessionValue, leadsBySession, replacedBySession } from './wire.js';
import { READER, FOLLOWS, helloReads } from './reader.js';

// - A reader's page (`reader`: the endpoint's build, js/reader.js): its connection was admitted at the upgrade, on
//   facts no page sends, so it pairs with nothing and holds nothing: no code is read off the address, no token is kept
//   or sent, no acting secret is taken or shared between tabs, no binary frame goes either way. It follows the
//   collections a reader has and asks a chat's pages; a `bye` is only a close to come, and it tries again.
const ALL_COLLECTIONS = ['node', 'sessions', 'leads', 'cards', 'boards', 'errandCards', 'shows'];
const RETRY = [100, 200, 400];
const RETRY_AFTER = 1000;
// Refused proofs in a row (about half a minute at the retry's pace) before the tab says it hasn't been let in yet.
export const PROOFS_UNTIL_SAID = 30;
// The longest wait before a subscription the node refused is asked again (`subscribe`).
const REASK_MOST_MS = 60_000;
export const TOKEN_KEY = 'vibeswitcher.token';
// That this tab acted (a pairing confirmed in it), and that it reloaded before its pairing was confirmed: flags the
// tab keeps across a reload (sessionStorage), never the secret, so a reloaded tab can say why it no longer acts.
export const ACTED_KEY = 'vibeswitcher.acted';
export const UNCONFIRMED_KEY = 'vibeswitcher.unconfirmed';
// That this tab was confirmed in the terminal (it watched, whether or not it acted): a reload ends that, and the
// reloaded tab says so (the user guide's dead end 10, 2026-12-04: a page that only watched lost it silently).
export const CONFIRMED_KEY = 'vibeswitcher.confirmed';
// That this browser held a pairing confirmed in a terminal on this origin (no token, no secret: a flag in the origin's
// own storage, `remember`, which outlives the tab): a tab opened later with no token of its own (the browser restarted,
// so the tab's storage went) says its pairing ended when the browser closed, and names lasting pairing, rather than a
// bare "Not paired" (2026-12-06: the user lost the page to a Chrome restart and couldn't tell why).
export const PAIRED_HERE_KEY = 'vibeswitcher.pairedHere';

export function connectSocket(store, options) {
  const {
    url, WebSocket, storage, validate, build = Promise.resolve(null), rebuild = null,
    // The tabs of this origin, for sharing acting (a BroadcastChannel, or none): `options.share`, read below.
    tabId =globalThis.crypto?.randomUUID?.() || String(Math.random()),
    setTimeout: later = globalThis.setTimeout, clearTimeout: cancel = globalThis.clearTimeout,
    location = globalThis.location, history = globalThis.history, reload = () => globalThis.location.reload(),
    log = (...args) => console.warn(...args),
    // The address's fragment changing in this tab (a `hashchange` listener; a test gives its own).
    onHash = (fn) => globalThis.addEventListener?.('hashchange', fn),
    reader = READER,
    // A lasting pairing's key store (js/lasting.js: `web_pairing lasting`), or none: a page without one pairs as ever.
    lasting = null,
    now = () => Date.now(),
    // This origin's storage that outlives the tab (localStorage), for `PAIRED_HERE_KEY` alone; none: nothing said.
    remember = null,
  } = options;
  const COLLECTIONS = reader ? FOLLOWS : ALL_COLLECTIONS;
  // A reader shares nothing between tabs, whatever channel it was given.
  const share = reader ? null : options.share ?? null;

  // Per subscription: its collection, the epoch and seq it holds (null: nothing yet), and whether it asked again. A
  // chat's also names its session (`key`), whether the page still shows it (`open`), and whether it waits for the
  // session's first transcript (`waiting`: the node refused it, the session having none yet).
  const subs = new Map(COLLECTIONS.map((collection, index) => ['s' + index, { collection, epoch: null, seq: null, asking: false }]));
  // The chats' subscriptions by session; their names are c1, c2, ….
  const chats = new Map();
  let nextChat = 1;
  // What the node sent, before the views' shapes: a session's `lead` needs the leads.
  const raw = { sessions: new Map(), leads: new Map() };
  let leadOf = new Map();
  let replacedOf = new Map();
  let socket = null;
  let authed = false;
  // The second secret a pairing confirmed in the terminal gets (`paired.act`): kept in this variable only, never in
  // storage, the address or a log; sent with the token on a reconnect without a reload. It brings "watch" (terminals),
  // and "act" while the node's level lets pages act. A reload loses it: the page then reads and drafts until it is
  // paired again.
  let actSecret = null;
  // The tabs of one origin share acting, memory to memory (`share`, a BroadcastChannel named per node): a tab without
  // the secret asks; one that acts answers with it and the token it belongs to; the asker connects again with them.
  // A secret the node refused here (`acts-ended`, or a hello without "watch" after taking it) isn't taken again, and
  // an `acts-ended` is told to the others, which drop it too. Nothing is written to any storage but the token, as ever.
  const refused = new Set();
  // The secret came from a sibling and no hello has confirmed it here yet.
  let borrowed = false;
  function ask() { share?.postMessage({ type: 'ask', from: tabId }); }
  function shared(message) {
    if (!message || typeof message !== 'object') return;
    if (message.type === 'ask' && message.from !== tabId && actSecret && !borrowed && token()) {
      share.postMessage({ type: 'give', to: message.from, token: token(), act: actSecret });
    } else if (message.type === 'give' && (!message.to || message.to === tabId) && !actSecret
               // A tab holding a lasting key takes no gift: it proves its own at each connection (`open`).
               && !lastingKey
               && typeof message.act === 'string' && typeof message.token === 'string' && !refused.has(message.act)
               // A tab holding another pairing's token never swaps it for this one silently.
               && (!token() || token() === message.token)) {
      actSecret = message.act;
      borrowed = true;
      keep(message.token);
      pair = null;
      // Connect again with them: now, or at once if this tab had stopped (unpaired).
      if (reloading) return;
      if (!socket || stopped) {
        stopped = false;
        detachSocket({ failAll: false });
        open();
      } else socket.close();
    } else if (message.type === 'ended' && typeof message.act === 'string') {
      refused.add(message.act);
      if (actSecret === message.act) {
        actSecret = null;
        store.setActsLost('ended');
        socket?.close();
      }
    }
  }
  if (share) share.onmessage = (event) => shared(event.data);
  let stopped = false;
  let attempts = 0;
  let timer = null;
  let nextId = 1;
  let mine = null;     // the page's own build (/build.json's `assets`)
  let reloading = false;
  let pair = takePair();
  // This browser's lasting key (`lasting.load()` at start), proved at each connection.
  let lastingKey = null;
  let proving = false;
  // Whether this tab's secret is its lasting key's (a proof's hello gave it, or this connection kept the key): then each
  // connection proves the key again, never sends the secret. A secret a terminal's confirmation gave (`paired`) is sent
  // as ever, so a key the node no longer keeps can't end a pairing just confirmed.
  let secretByKey = false;
  // Proofs refused in a row (`auth`: the node starting, or a refusal that doesn't heal by itself, such as a clock far
  // off): past `PROOFS_UNTIL_SAID` the tab says so, with what to do if it never pairs (the review's N2).
  let proofsRefused = 0;
  // Each open's turn: a proof signed for an open that another has since replaced is dropped.
  let opening = 0;
  // A new `#pair=` address opened in this tab (F24 of 2026-11-29: the tab's own banner said to open the address here,
  // and the tab ignored it; only a fresh tab took it): the code taken off the bar, the connection opened again with it.
  onHash(() => {
    const code = takePair();
    if (!code || stopped) return;
    pair = code;
    detachSocket({ failAll: false });
    open();
  });
  store.state.follows = [...COLLECTIONS];
  // Requests in flight by id: { message, resolve }. An action's is sent again after a reconnect, with the same id.
  const pending = new Map();
  // Who waits for a collection's subscription to reach a seq: { collection, seq, epoch, resolve }.
  let waiters = [];
  // The terminals' listeners: binary frames, and the connection going up or down.
  const binaryListeners = new Set();
  const linkListeners = new Set();
  const linked = (how) => { for (const fn of [...linkListeners]) fn(how); };

  // `#pair=CODE` read and taken off the address bar, so neither the history nor a bookmark keeps it.
  function takePair() {
    if (reader) return null;
    const match = /^#pair=([A-Za-z0-9_-]{1,64})$/.exec(location?.hash || '');
    if (!match) return null;
    history?.replaceState(null, '', location.pathname + location.search);
    return match[1];
  }

  function token() {
    if (reader) return null;
    try { return storage?.getItem(TOKEN_KEY) || null; } catch { return null; }
  }
  function flag(key, on) {
    try { if (on) storage?.setItem(key, '1'); else storage?.removeItem(key); } catch { /* a private window */ }
  }
  function flagged(key) {
    try { return storage?.getItem(key) === '1'; } catch { return false; }
  }
  function pairedHere(on) {
    if (reader) return on === undefined ? false : undefined;
    if (on === undefined) { try { return remember?.getItem(PAIRED_HERE_KEY) === '1'; } catch { return false; } }
    try { if (on) remember?.setItem(PAIRED_HERE_KEY, '1'); else remember?.removeItem(PAIRED_HERE_KEY); } catch { /* a private window */ }
  }
  // Said once the first hello is in: this tab acted before its reload, or reloaded before the terminal confirmed it.
  let acted = flagged(ACTED_KEY);
  let unconfirmed = flagged(UNCONFIRMED_KEY);
  let confirmedBefore = flagged(CONFIRMED_KEY);
  function keep(value) {
    if (reader) return;
    try { if (value) storage?.setItem(TOKEN_KEY, value); else storage?.removeItem(TOKEN_KEY); } catch { /* a private window: this tab pairs again */ }
  }

  function send(message) {
    if (socket && socket.readyState === 1) socket.send(JSON.stringify(message));
  }

  function open() {
    timer = null;
    const turn = ++opening;
    if (stopped) return;
    // A lasting key, and no secret or the key's own: its proof pairs this page (a reload, a reconnect, the node's restart,
    // days later), with the tab's token when it has one, never the secret of an earlier connection: typing on a lasting
    // pairing alone is the proven pairing's, which the node marks in its memory, so a reconnect to a restarted node proves
    // again. Signed for this origin alone, fresh each time; the key itself never leaves the browser.
    if (!reader && !pair && lastingKey && lasting && (!actSecret || secretByKey)) {
      const key = lastingKey;
      actSecret = null;
      return lasting.proof(key, location.host, now()).then((proof) => {
        if (turn !== opening) return;
        if (stopped || lastingKey !== key || pair) return open();
        proving = true;
        connect({ ...(token() ? { token: token() } : {}), lasting: proof });
      }, () => { lastingKey = null; open(); });
    }
    proving = false;
    // A reader sends no credential: its connection is the admitted one, or the endpoint closed it unread.
    const credential = reader ? {} : pair ? { pair } : token() ? { token: token() } : null;
    if (!credential) {
      ask();
      // No token in this tab, but this browser was paired here: it ended with the browser (a tab's pairing lives in
      // the tab), unless a lasting key pairs it, which then doesn't get here.
      store.setUnpairedWhy?.(pairedHere() ? 'browserClosed' : null);
      return store.setConnection('unpaired');
    }
    connect(credential);
  }

  function closeSocket(ws) {
    if (!ws) return;
    ws.onopen = ws.onmessage = ws.onclose = ws.onerror = null;
    try { ws.close(); } catch { /* already closed */ }
  }

  function detachSocket({ failAll = false, code = 'not-yet', message = 'The node isn’t answering.' } = {}) {
    if (timer !== null) { cancel(timer); timer = null; }
    clearSubTimers();
    const wasUp = authed;
    authed = false;
    const old = socket;
    socket = null;
    closeSocket(old);
    failPending(code, message, failAll);
    if (wasUp) linked('down');
  }

  function connect(credential) {
    authed = false;
    if (timer) { cancel(timer); timer = null; }
    const old = socket;
    const ws = new WebSocket(url);
    socket = ws;
    closeSocket(old);
    ws.binaryType = 'arraybuffer';
    ws.onopen = () => {
      if (socket !== ws) return;
      send({ v: 1, id: '0', kind: 'auth', args: { ...credential, ...(actSecret && credential.token ? { act: actSecret } : {}), client: 'webapp', ...(mine ? { assets: mine } : {}) } });
    };
    ws.onmessage = (event) => {
      if (socket !== ws) return;
      if (typeof event.data === 'string') return receive(event.data);
      if (authed && !reader) for (const fn of [...binaryListeners]) fn(event.data);
    };
    ws.onclose = () => { if (socket === ws) dropped(); };
    ws.onerror = () => {};
  }

  // The socket closed: the rows stay, the mark says so, and it tries again.
  function dropped() {
    socket = null;
    const wasUp = authed;
    authed = false;
    if (wasUp) linked('down');
    for (const [id, waiting] of pending) {
      if (stopped || !waiting.message.action) { pending.delete(id); waiting.resolve({ ok: false, error: { code: 'not-yet', message: 'The node isn’t answering.' } }); }
    }
    if (stopped) return;
    const held = [...subs.values()].some((sub) => sub.collection !== 'chat' && sub.seq !== null);
    if (held) store.setConnection('reconnecting');
    const wait = attempts < RETRY.length ? RETRY[attempts] : RETRY_AFTER;
    attempts += 1;
    timer = later(open, wait);
  }

  function receive(text) {
    let message;
    try { message = JSON.parse(text); } catch { return log('VibeSwitcher: a frame that isn’t JSON, dropped'); }
    const failed = validate('frame', message);
    if (failed !== null) return log('VibeSwitcher: a frame that doesn’t match the wire, dropped:', failed);
    if (message.re !== undefined) return replied(message);
    if (reader && message.kind !== 'hello' && message.kind !== 'snapshot' && message.kind !== 'delta') {
      // A reader takes a hello and its streams. A pairing, a passkey offer and a bye's verdict aren't a reader's: after
      // a bye the close follows and the page tries again; an event that must be understood reloads, as ever.
      if (message.must === true && !['paired', 'passkey', 'bye'].includes(message.kind)) reload();
      return;
    }
    switch (message.kind) {
      case 'hello': return hello(message);
      case 'paired': return paired(message);
      case 'passkey': return passkey(message);
      case 'bye': return bye(message);
      case 'snapshot':
      case 'delta': return event(message);
      default:
        // Rule 3: an event this page doesn't know is skipped, unless the server says it must be understood.
        if (message.must === true) reload();
    }
  }

  function hello(message) {
    authed = true;
    attempts = 0;
    // The node says this connection is a reader's: the page only reads from here on (the store's `reader`). A reader's
    // page takes nothing a hello's `auth` carries: no token, no acting secret, no right.
    if (reader || helloReads(message)) {
      store.setReader?.(true);
      actSecret = null;
    }
    const reads = reader || helloReads(message);
    // A lasting key, and a hello that doesn't watch on a connection that wasn't its proof (the tab's token and secret,
    // its pairing ended at its token's end or with a node's restart): it connects again with the proof instead. Not a
    // pairing waiting for its words (a `#pair=` code's: those words are shown).
    if (!reads && lasting && lastingKey && !proving && !(message.auth?.rights || []).includes('watch') && typeof message.auth?.phrase !== 'string') {
      actSecret = null;
      socket?.close();
      return;
    }
    if (!reads && message.auth?.token) keep(message.auth.token);
    if (!reads && typeof message.auth?.act === 'string') {
      actSecret = message.auth.act;
      secretByKey = proving;
    }
    if (proving) {
      proofsRefused = 0;
      store.setLastingSlow?.(false);
    }
    const rights = reads ? [] : message.auth?.rights || [];
    // A hello without "watch": this connection's pairing isn't a confirmed one (any more): the secret goes, and the
    // tab says it no longer acts (its pairing ended: run out, ended in the terminal, acting lowered).
    if (!rights.includes('watch') && actSecret) {
      // A sibling's secret this node didn't take here: not asked for again, and nothing said to the others.
      refused.add(actSecret);
      if (!borrowed) store.setActsLost('ended');
      actSecret = null;
    }
    borrowed = false;
    // Acting here (its own pairing, or a sibling's): this tab acted, and has nothing to say about not acting.
    if (rights.includes('act') && actSecret) {
      flag(ACTED_KEY, true);
      store.setActsLost(null);
    }
    if (rights.includes('watch') && actSecret) {
      flag(CONFIRMED_KEY, true);
      pairedHere(true);
    }
    if (rights.includes('watch')) store.setUnpairedWhy?.(null);
    // The words: a pairing waiting for the terminal (no "watch" yet) shows them to be typed there; a confirmed one
    // keeps them as this page's name (the terminal names a page by them, as when it adds a passkey).
    const words = !reads && typeof message.auth?.phrase === 'string' ? message.auth.phrase : null;
    const phrase = rights.includes('watch') ? null : words;
    store.setPageWords(rights.includes('watch') ? words : null);
    const newer = !!(mine && message.assets && message.assets !== mine);
    pair = null;
    // A code just redeemed by a page older than the node's build: reloaded before any phrase shows (the confirmation
    // is this connection's, so the reloaded page says to fetch a new address); never after a pairing is confirmed.
    if (newer && phrase) {
      flag(UNCONFIRMED_KEY, true);
      stopped = true;
      return reload();
    }
    // A page that just redeemed a code: the words `vibeswitcher web` asks the user to type, until they're confirmed.
    store.setPhrase(phrase);
    if (unconfirmed && !phrase && !actSecret) store.setActsLost('unconfirmed');
    else if (acted && !actSecret && !rights.includes('act')) store.setActsLost('reloaded');
    else if (confirmedBefore && !actSecret && !rights.includes('watch') && !phrase) store.setActsLost('confirmationReloaded');
    // A new address being confirmed in this tab: the old confirmation's notice is done with (`paired` flags it again).
    if (phrase) {
      flag(CONFIRMED_KEY, false);
      if (store.state.actsLost === 'confirmationReloaded') store.setActsLost(null);
    }
    unconfirmed = false;
    acted = false;
    confirmedBefore = false;
    flag(UNCONFIRMED_KEY, false);
    store.setUntil?.(reads ? null : message.auth?.expiresAt ?? null);
    store.setKinds(Array.isArray(message.kinds) ? message.kinds : [], message.plugins, rights);
    // Not acting here: a sibling tab may be.
    if (!actSecret) ask();
    // The page's own build unknown (/build.json failed at its load): asked again, so the next switch is seen.
    if (!mine && message.assets && rebuild) Promise.resolve(rebuild()).then((assets) => { if (assets && !mine) mine = assets; }, () => {});
    if (newer && actSecret) {
      // A tab that acts isn't reloaded behind the user's back (its pairing lives in this tab's memory): it says the
      // node has a newer page, and reloading is theirs.
      store.setNewerBuild(true);
    } else if (newer) {
      reloading = true;
      idle();
      // Held off (an action of its own waits for its reply): it says so meanwhile, and reloads once that settles.
      if (reloading) store.setNewerBuild(true);
    }
    // The actions that had no answer go again first, with their own ids (the server answers a repeat as before).
    for (const waiting of [...pending.values()]) send(waiting.message);
    // A node restarted on a newer build may stream what the last one didn't: each collection is asked for again.
    store.state.follows = [...COLLECTIONS];
    for (const [name, sub] of subs) {
      sub.missing = false;
      if (sub.open !== false) subscribe(name, sub);
    }
    settle();
    linked('up');
  }

  // The user confirmed this page in the terminal: on this same connection, its secret and its new rights. Without the
  // kinds those rights bring, the page connects again (token and secret) for a hello that lists them.
  function paired(message) {
    if (typeof message.act !== 'string' || !Array.isArray(message.rights)) return;
    // A new secret is the terminal's confirmation's; the same one again (a level raised under the open page) keeps
    // what it was, a proof's included.
    if (message.act !== actSecret) secretByKey = false;
    actSecret = message.act;
    store.setPhrase(null);
    if (typeof message.phrase === 'string') store.setPageWords(message.phrase);
    if (message.rights.includes('watch')) {
      flag(CONFIRMED_KEY, true);
      pairedHere(true);
      if (store.state.actsLost === 'confirmationReloaded') store.setActsLost(null);
    }
    // Also sent again when the level rises under an open page: "act" then may come, or not (127.0.0.1 at confirm). Only
    // a pairing that acts counts as this tab having acted; then the other tabs of this origin act with it too.
    if (message.rights.includes('act')) {
      store.setActsLost(null);
      flag(ACTED_KEY, true);
      if (token()) share?.postMessage({ type: 'give', to: null, token: token(), act: actSecret });
    }
    // A lasting confirmation (`web_pairing lasting`, the terminal's words said so): this browser makes its key and the
    // node keeps its public half, on this connection, once. Kept here only once the node said it kept it.
    if (message.lasting === true && lasting && message.rights.includes('watch')) {
      const ws = socket, secret = actSecret;
      lasting.make().then((made) => request({ v: 1, id: 'sub-' + nextId++, kind: 'web.lasting', args: { publicKey: made.publicKey } })
        .then((reply) => {
          if (!reply.ok || reply.result?.id !== made.id) return log('VibeSwitcher: the lasting key wasn’t kept:', reply.error?.message || 'no id');
          return lasting.keep(made).then(() => {
            lastingKey = { id: made.id, privateKey: made.privateKey };
            // This connection's pairing is the key's from here: the node marked it so.
            if (actSecret === secret) secretByKey = true;
            store.setLasting?.(true);
          });
        }))
        .catch((error) => log('VibeSwitcher: no lasting key in this browser:', String(error?.message || error)))
        .finally(() => { if (!Array.isArray(message.kinds) && socket === ws) socket?.close(); });
      if (Array.isArray(message.kinds)) return store.setKinds(message.kinds, message.plugins ?? store.state.plugins, message.rights);
      return store.setKinds(store.state.kinds, store.state.plugins, message.rights);
    }
    if (Array.isArray(message.kinds)) return store.setKinds(message.kinds, message.plugins ?? store.state.plugins, message.rights);
    store.setKinds(store.state.kinds, store.state.plugins, message.rights);
    socket?.close();
  }

  // The terminal asks to add a passkey (`vibeswitcher web --passkey`): its offer, until it ends here or elsewhere.
  // `waiting`: the offer, with no challenge (the tab clicked asks for it, `passkey.ask`); `register` (a node before
  // the review's K1) carried it.
  function passkey(message) {
    if (message.op === 'waiting' && typeof message.register === 'string') store.setPasskeyOffer({ register: message.register, expires: message.expires || null });
    else if (message.op === 'register' && typeof message.register === 'string' && message.challenge && message.user?.id) store.setPasskeyOffer(message);
    else if (message.op === 'ended' && (!message.register || store.state.passkeyOffer?.register === message.register)) store.setPasskeyOffer(null);
  }

  function bye(message) {
    // This browser's lasting key is no longer the node's (revoked, web_pairing off, web_acts off): forgotten here, said
    // once; the page goes on as an unconfirmed one (its token, if still good, reads and drafts).
    if (message.code === 'lasting-ended') {
      lastingKey = null;
      lasting?.forget();
      store.setLasting?.(false);
      store.setActsLost('lastingEnded');
      return;
    }
    // A proof refused without that word (the node starting or updating, its vault not answered yet): the key is kept
    // and the page tries again, at the backoff's pace, for as long as it takes; never "go to a terminal" for it.
    if (message.code === 'auth' && proving && lastingKey) {
      proofsRefused += 1;
      if (proofsRefused >= PROOFS_UNTIL_SAID) store.setLastingSlow?.(true);
      return;
    }
    // Refused or revoked on the tab's token and secret (its token ran out, the node restarted, or a revoke) with a
    // lasting key held: the proof is tried next; a revoke answers it with `lasting-ended`.
    if ((message.code === 'revoked' || (message.code === 'auth' && !proving)) && lasting && lastingKey) {
      actSecret = null;
      keep(null);
      return;
    }
    // The node's vault started over (its session host's restart where it keeps none, Linux): this pairing is gone, and
    // the page says so and why, with the one command, never as a revoke.
    if (message.code === 'auth' || message.code === 'revoked' || message.code === 'forgotten') {
      stopped = true;
      if (timer !== null) { cancel(timer); timer = null; }
      clearSubTimers();
      const wasUp = authed;
      authed = false;
      keep(null);
      forgetShows();
      failPending(message.code, message.reason || 'This page is no longer paired.');
      pairedHere(false);
      store.setUnpairedWhy?.(message.code === 'forgotten' ? 'vaultForgot' : null);
      store.setConnection(message.code === 'revoked' ? 'revoked' : 'unpaired');
      if (wasUp) linked('down');
    } else if (message.code === 'version') {
      stopped = true;
      if (timer !== null) { cancel(timer); timer = null; }
      clearSubTimers();
      const wasUp = authed;
      authed = false;
      failPending('version', message.reason || 'A newer page is on the node.');
      if (wasUp) linked('down');
      reload();
    }
    // Any other (`acts-off` too: the user turned web_acts off, so the page connects again, now without `act`; `starting`:
    // the node just restarted and its vault hasn't answered yet, so the token and secret are kept): the close follows,
    // and the page connects again.
  }

  function clearSubTimers() {
    for (const sub of subs.values()) {
      sub.ask = null;
      sub.asking = false;
      if (sub.retryTimer != null) { cancel(sub.retryTimer); sub.retryTimer = null; }
    }
  }

  function failPending(code, message, failAll = true) {
    for (const [id, waiting] of pending) {
      if (!failAll && waiting.message.action) continue;
      pending.delete(id);
      waiting.resolve({ ok: false, error: { code, message } });
    }
  }

  // Access refused or taken back for good (a terminal bye): what sessions showed is forgotten, with the right to list
  // them, the follow of them, where the page would resume and the parts of a snapshot not yet whole, so a signed-out tab
  // keeps no word of a show (round eight's item 4, round nine's item B). The other rows stay readable, as before.
  function forgetShows() {
    for (const sub of subs.values()) {
      if (sub.collection !== 'shows') continue;
      sub.seq = null;
      sub.epoch = null;
      // A snapshot in parts whose last part never came (the connection lost between them): its bodies go too (round
      // nine's item B).
      sub.parting = null;
      sub.asking = false;
    }
    // A shows request still waiting (a dismissal kept to be sent again on reconnect) is answered: there is no reconnect.
    for (const [id, waiting] of pending) {
      if (!String(waiting.message.kind).startsWith('show.')) continue;
      pending.delete(id);
      waiting.resolve({ ok: false, error: { code: 'voice', message: 'This page may no longer read what sessions show.' } });
    }
    if (Array.isArray(store.state.follows)) store.state.follows = store.state.follows.filter((collection) => collection !== 'shows');
    if (Array.isArray(store.state.kinds)) store.state.kinds = store.state.kinds.filter((kind) => !kind.startsWith('show.'));
    store.reconcile('shows', []);
  }

  function subscribe(name, sub, { tailFrom = null } = {}) {
    const args = { sub: name, collection: sub.collection };
    if (sub.collection === 'chat') {
      args.key = sub.key;
      const held = store.state.chats.get(sub.key)?.items.filter((item) => !item.pending) || [];
      const after = tailFrom || held[held.length - 1]?.id || null;
      if (after) args.after = after;
      if (sub.seq !== null && !tailFrom) args.since = { epoch: sub.epoch, seq: sub.seq };
    } else {
      // Snapshots in parts (the contract's §4, "Snapshots in parts"): each part a message of at most 256 KiB.
      args.parts = true;
      if (sub.seq !== null) args.since = { epoch: sub.epoch, seq: sub.seq };
    }
    sub.parting = null;
    sub.asking = true;
    sub.waiting = false;
    if (sub.retryTimer != null) { cancel(sub.retryTimer); sub.retryTimer = null; }
    // Its own ids (`sub-N`, for subscribe, unsubscribe and chat.page), apart from the store's (`1`, `2`…): a reply is
    // matched to its request by id alone.
    const ask = 'sub-' + nextId++;
    sub.ask = ask;
    request({ v: 1, id: ask, kind: 'subscribe', args }).then((reply) => {
      if (stopped || sub.ask !== ask) return;
      if (reply.ok) { sub.refusals = 0; return; }
      // A node from before the boards: the page goes live without them, and says where a board would be that it has none.
      if (sub.collection === 'boards' && reply.error?.code === 'bad-args') {
        sub.missing = true;
        store.state.follows = store.state.follows.filter((collection) => collection !== 'boards');
        return settle();
      }
      // A node before errands (or shows), or a connection that may not read them: the page goes live without them, and
      // forgets what it held of them (a page that read shows and came back without the right to: none left drawn).
      if (sub.collection === 'errandCards' || sub.collection === 'shows') {
        sub.missing = true;
        sub.seq = null;
        store.state.follows = store.state.follows.filter((collection) => collection !== sub.collection);
        store.reconcile(sub.collection, []);
        return settle();
      }
      // A new session's chat before its transcript is written (acceptance run, 2026-11-20: the page logged this and
      // showed nothing): no conversation yet, shown as such, and asked for again once the session has a transcript.
      if (sub.collection === 'chat' && reply.error?.code === 'gone' && raw.sessions.get(sub.key)?.hasTranscript === false) {
        sub.asking = false;
        sub.waiting = true;
        if (!store.state.chats.get(sub.key)?.loaded) store.chatSnapshot(sub.key, { items: [] });
        return;
      }
      log('VibeSwitcher: the node refused a subscription:', reply.error?.message);
      // Asked again by a later gap, not never (it would stay behind until a reconnect), and not at once: after a wait
      // that doubles with each refusal in a row, 1 s up to a minute, so a node that keeps refusing isn't asked once per
      // delta. A newer ask (a reconnect's) owns the subscription meanwhile, and one lost with its connection (`not-yet`)
      // is asked again by the reconnect.
      if (reply.error?.code === 'not-yet') return;
      sub.refusals = (sub.refusals || 0) + 1;
      sub.retryTimer = later(() => { sub.retryTimer = null; if (!stopped && sub.ask === ask) sub.asking = false; }, Math.min(REASK_MOST_MS, 1000 * 2 ** (sub.refusals - 1)));
    });
  }

  // The chats waiting for their session's first transcript whose session has one now: asked for again.
  function transcriptsCame() {
    for (const [name, sub] of subs) {
      if (sub.waiting && sub.open && authed && raw.sessions.get(sub.key)?.hasTranscript) subscribe(name, sub);
    }
  }

  function event(message) {
    const sub = subs.get(message.sub);
    if (!sub || sub.open === false) return; // a subscription this page doesn't hold (one it replaced or left): dropped
    if (message.kind === 'snapshot') {
      if (message.collection !== sub.collection) return;
      const failed = validate('snapshot', message);
      if (failed !== null) return log('VibeSwitcher: a snapshot that doesn’t match the wire, dropped:', failed);
      let entries = message.entries || [];
      if (typeof message.part === 'number') {
        // A snapshot in parts: held until its last part, then taken whole, as one snapshot. A part out of its place (it
        // can't be, on one ordered socket) drops what was held, and the subscription is asked for again.
        if (message.part === 0) sub.parting = { epoch: message.epoch, seq: message.seq, next: 0, entries: [], withheld: [] };
        const held = sub.parting;
        if (!held || held.next !== message.part || held.epoch !== message.epoch || held.seq !== message.seq) {
          sub.parting = null;
          log('VibeSwitcher: a snapshot part out of its place, asked for again');
          return subscribe(message.sub, sub);
        }
        held.entries.push(...entries);
        held.withheld.push(...(message.withheld || []));
        held.next += 1;
        if (message.final !== true) return;
        sub.parting = null;
        entries = held.entries;
        // An entry too large for a part, withheld whole (never cut): its stub, when its collection gives one, takes its
        // place (a card drawn as too large to show here, with the command that shows it); any other is said and left out.
        const stubs = held.withheld.filter((item) => item.stub && typeof item.stub === 'object');
        entries = entries.concat(stubs.map((item) => ({ id: item.id, value: item.stub })));
        const unshown = held.withheld.filter((item) => !stubs.includes(item));
        if (unshown.length) log(`VibeSwitcher: ${unshown.length} ${sub.collection} too large to send, not shown:`, unshown.map((item) => item.id).join(', '));
      }
      sub.epoch = message.epoch;
      sub.seq = message.seq;
      sub.asking = false;
      if (sub.collection === 'chat') return store.chatSnapshot(sub.key, { items: message.items || [], after: message.after ?? null, more: !!message.more });
      take(sub.collection, entries, true);
      wake();
      return settle();
    }
    if (sub.seq === null) return;
    const failed = validate('delta.' + sub.collection, message);
    if (failed !== null) return log('VibeSwitcher: a delta that doesn’t match the wire, dropped:', failed);
    if (message.seq <= sub.seq) return;                       // held already
    if (message.prev !== sub.seq) {                            // a gap, or one that overlaps: ask again from ours
      if (!sub.asking) subscribe(message.sub, sub);
      return;
    }
    if (sub.collection === 'chat') {
      if (store.chatOps(sub.key, message.ops || []) === 'gap') {
        // What this page holds of an item isn't the node's: nothing of the delta is applied, and the item and what
        // follows it are asked for again.
        const op = (message.ops || []).find((each) => each.op === 'text' || each.op === 'set');
        if (!sub.asking) subscribe(message.sub, sub, { tailFrom: op?.id || op?.item?.id || null });
        return;
      }
      sub.seq = message.seq;
      sub.asking = false;
      return;
    }
    sub.seq = message.seq;
    sub.asking = false;
    take(sub.collection, message.changes || [], false);
    wake();
  }

  // The subscription that follows `collection`.
  const following = (collection) => [...subs.values()].find((sub) => sub.collection === collection);

  // Waiters whose subscription now holds their seq are told; so is one whose server restarted since (a new epoch's
  // snapshot is the whole truth: there is nothing left to wait for).
  function wake() {
    waiters = waiters.filter((waiter) => {
      const sub = following(waiter.collection);
      const done = !sub || (sub.seq !== null && (sub.epoch !== waiter.epoch || sub.seq >= waiter.seq));
      if (done) waiter.resolve();
      return !done;
    });
  }

  // Resolves once `collection`'s subscription holds `seq` of the epoch it holds now.
  function reached(collection, seq) {
    return new Promise((resolve) => {
      const sub = following(collection);
      waiters.push({ collection, seq, epoch: sub?.epoch ?? null, resolve });
      wake();
    });
  }

  // Entries ({id, value}) of one collection into the store, in the views' shapes.
  function take(collection, entries, whole) {
    if (collection === 'sessions' || collection === 'leads') {
      const map = raw[collection];
      if (whole) map.clear();
      for (const entry of entries) {
        if (entry.value === null) map.delete(entry.id); else map.set(entry.id, entry.value);
      }
    }
    if (collection === 'sessions') {
      const shaped = (entry) => (entry.value === null ? entry : { id: entry.id, value: sessionValue(entry.value, leadOf, replacedOf) });
      if (whole) store.reconcile('sessions', entries.map(shaped).map((entry) => entry.value));
      else store.change('sessions', entries.map(shaped));
      transcriptsCame();
      return;
    }
    // The errand cards' notice entry is keyed by the entry's id alone (its value carries none).
    if (whole) store.reconcile(collection, entries.map((entry) => (collection === 'errandCards' ? { id: entry.id, ...entry.value } : entry.value)));
    else store.change(collection, entries);
    if (collection === 'leads') {
      // A lead session's `lead` comes from here: the sessions whose lead changed are given again.
      const next = leadsBySession(raw.leads), nextReplaced = replacedBySession(raw.leads);
      const moved = [...raw.sessions.keys()].filter((id) => leadOf.get(id) !== next.get(id) || replacedOf.get(id) !== nextReplaced.get(id));
      leadOf = next;
      replacedOf = nextReplaced;
      if (moved.length) store.change('sessions', moved.map((id) => ({ id, value: sessionValue(raw.sessions.get(id), leadOf, replacedOf) })));
    }
  }

  // Live once every subscription holds something: the first load shows its lists whole, not one at a time.
  function settle() {
    if (authed && [...subs.values()].every((sub) => sub.collection === 'chat' || sub.missing || sub.seq !== null)) store.setConnection('live');
  }

  function replied(message) {
    const waiting = pending.get(message.re);
    if (!waiting) return;
    pending.delete(message.re);
    waiting.resolve(message);
    idle();
  }

  // A newer build of the page is on the node: it reloads once nothing it sent waits for an answer.
  function idle() {
    if (reloading && ![...pending.values()].some((waiting) => waiting.message.action)) {
      reloading = false;
      stopped = true;
      reload();
    }
  }

  function request(message) {
    return new Promise((resolve) => {
      if (stopped || (!authed && !message.action)) return resolve({ ok: false, error: { code: 'not-yet', message: 'Not connected to the node yet.' } });
      pending.set(message.id, { message, resolve });
      if (authed) send(message);
    });
  }

  return {
    // Try the node again now, not at the backoff's next turn ("Try again now" on the page that says the node isn't
    // answering): only while it waits between two tries, so an open attempt is never doubled.
    retryNow() {
      if (stopped || !timer) return false;
      cancel(timer);
      timer = null;
      attempts = 0;
      open();
      return true;
    },
    // This page no longer acts (the node's `acts-ended`: the pairing ended, the level was lowered, it was revoked).
    dropAct() {
      if (actSecret) {
        refused.add(actSecret);
        share?.postMessage({ type: 'ended', act: actSecret });
      }
      actSecret = null;
    },
    // The user dismissed "this tab no longer acts": it isn't said again after a reload either.
    forgetActed() { flag(ACTED_KEY, false); flag(CONFIRMED_KEY, false); },
    // The user's own reload, for a newer build: the tab then says it no longer acts.
    reloadNow() { stopped = true; reload(); },
    start() {
      return Promise.resolve(build).then((assets) => { mine = assets || null; }, () => {})
        .then(() => (lasting && !reader ? lasting.load() : null))
        .then((key) => { lastingKey = key || null; if (lastingKey) store.setLasting?.(true); }, () => {})
        .then(open);
    },
    // The store's own gap check is the mock's; here each subscription keeps its own.
    resync() {},
    // How many entries of `collection` this page holds outside the store, in a snapshot whose last part hasn't come (a
    // test's look: a page whose access ended holds none).
    partsHeld(collection) {
      return [...subs.values()].filter((sub) => sub.collection === collection && sub.parting)
        .reduce((count, sub) => count + sub.parting.entries.length + sub.parting.withheld.length, 0);
    },
    reached,
    // A chat the page shows: followed (again, from what it holds, when it was before).
    subscribeChat(session) {
      let name = chats.get(session);
      if (!name) {
        name = 'c' + nextChat++;
        chats.set(session, name);
        subs.set(name, { collection: 'chat', key: session, epoch: null, seq: null, asking: false, open: true });
      }
      const sub = subs.get(name);
      sub.open = true;
      if (authed) subscribe(name, sub);
    },
    // A chat the page no longer shows: no longer followed; what it holds stays, with its seq, to resume from.
    unsubscribeChat(session) {
      const name = chats.get(session);
      const sub = name && subs.get(name);
      if (!sub || !sub.open) return;
      sub.open = false;
      if (authed) request({ v: 1, id: 'sub-' + nextId++, kind: 'unsubscribe', args: { sub: name } });
    },
    // The items before `before` (`chat.page`): a promise of the reply.
    pageChat(session, before) {
      return request({ v: 1, id: 'sub-' + nextId++, kind: 'chat.page', args: { session, before, limit: 200 } });
    },
    // A terminal's binary frame (an ArrayBuffer or a typed array), sent if the socket is up: whether it was.
    sendBinary(bytes) {
      if (reader || !authed || !socket || socket.readyState !== 1) return false;
      socket.send(bytes);
      return true;
    },
    // Binary frames from the node, as ArrayBuffers: a function that stops them.
    onBinary(fn) { binaryListeners.add(fn); return () => binaryListeners.delete(fn); },
    // 'up' after each hello, 'down' when an authenticated connection dropped: a function that stops them.
    onLink(fn) { linkListeners.add(fn); return () => linkListeners.delete(fn); },
    request(message) {
      if (!store.can(message.kind)) {
        return Promise.resolve({ ok: false, error: { code: 'unknown-kind', message: 'This page can’t do that yet: use `vibeswitcher` in a terminal.' } });
      }
      return request(message);
    },
    stop() {
      stopped = true;
      detachSocket({ failAll: true });
    },
  };
}
