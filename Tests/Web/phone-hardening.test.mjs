// Regression tests for legacy Web/app.js hardening (WA-3):
// 1. vs.previousToken kept in memory/sessionStorage only (never written to localStorage; purged on startup/401/unpair).
// 2. openDevPage & showDevPageLink validate http(s) URLs and pass 'noopener,noreferrer'.
// 3. <details> open state preserved across redraws (qRevised, allDoneTasks, toolRow + toolResult replaceWith).
// 4. Dictation stops & discards without POSTing /api/dictation on show(view !== 'session'), openSession(), pagehide, and post-getUserMedia race.
// Run: node --test Tests/Web/phone-hardening.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const source = readFileSync(new URL('../../Web/app.js', import.meta.url), 'utf8');
const page = readFileSync(new URL('../../Web/index.html', import.meta.url), 'utf8');

function createHarness({ initialLocal = {}, hash = '', fetchImpl = null, getUserMediaImpl = null } = {}) {
  let ready = null;
  class FakeClassList {
    constructor(node) { this.node = node; }
    get names() { return new Set(this.node.className.split(/\s+/).filter(Boolean)); }
    set(names) { this.node.className = [...names].join(' '); }
    add(...names) { const s = this.names; names.forEach(n => s.add(n)); this.set(s); }
    remove(...names) { const s = this.names; names.forEach(n => s.delete(n)); this.set(s); }
    contains(name) { return this.names.has(name); }
    toggle(name, force) { const on = force === undefined ? !this.contains(name) : Boolean(force); if (on) this.add(name); else this.remove(name); return on; }
  }
  class FakeText {
    constructor(text) { this.text = String(text); }
    get textContent() { return this.text; }
  }
  class FakeElement {
    constructor(tag) {
      this.tagName = tag.toUpperCase();
      this.className = '';
      this.childNodes = [];
      this.parentNode = null;
      this.hidden = false;
      this.disabled = false;
      this.open = false;
      this.value = '';
      this.dataset = {};
      this.attributes = {};
      this.listeners = {};
      this.style = { setProperty() {} };
      this.offsetHeight = 0;
      this.scrollHeight = 0;
      this.scrollTop = 0;
      this.clientHeight = 0;
      this.classList = new FakeClassList(this);
    }
    get children() { return this.childNodes.filter(n => n instanceof FakeElement); }
    get textContent() { return this.childNodes.map(n => n.textContent).join(''); }
    set textContent(text) { this.childNodes = text === '' ? [] : [new FakeText(text)]; }
    append(...nodes) {
      for (const node of nodes) {
        if (node instanceof FakeFragment) {
          for (const child of node.childNodes) { if (child instanceof FakeElement) child.parentNode = this; this.childNodes.push(child); }
        } else if (node instanceof FakeElement) {
          node.parentNode = this;
          this.childNodes.push(node);
        } else {
          this.childNodes.push(node instanceof FakeText ? node : new FakeText(node));
        }
      }
    }
    replaceChildren(...nodes) { this.childNodes = []; this.append(...nodes); }
    replaceWith(next) {
      if (!this.parentNode) return;
      const idx = this.parentNode.childNodes.indexOf(this);
      if (idx >= 0) { next.parentNode = this.parentNode; this.parentNode.childNodes[idx] = next; }
    }
    remove() {
      if (!this.parentNode) return;
      const idx = this.parentNode.childNodes.indexOf(this);
      if (idx >= 0) this.parentNode.childNodes.splice(idx, 1);
      this.parentNode = null;
    }
    querySelectorAll(sel) {
      const out = [];
      const walk = (n) => {
        for (const c of n.children) {
          if (matches(c, sel)) out.push(c);
          walk(c);
        }
      };
      walk(this);
      return out;
    }
    querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
    setAttribute(name, value) { this.attributes[name] = String(value); }
    getAttribute(name) { return this.attributes[name] ?? null; }
    addEventListener(type, handler) { (this.listeners[type] ||= []).push(handler); }
    dispatch(type, event = {}) { for (const handler of this.listeners[type] || []) handler({ preventDefault() {}, target: this, ...event }); }
    click() { if (!this.disabled) this.dispatch('click'); }
    focus() {}
    requestSubmit() {}
  }
  function matches(node, sel) {
    const toolMatch = /^\.toolRow\[data-id="(.+)"\]$/.exec(sel);
    if (toolMatch) return node.classList.contains('toolRow') && node.dataset.id === toolMatch[1];
    if (sel.startsWith('.')) return node.classList.contains(sel.slice(1));
    return node.tagName === sel.toUpperCase();
  }
  class FakeFragment extends FakeElement { constructor() { super('#fragment'); } }

  const elements = new Map();
  const document = {
    hidden: false,
    body: new FakeElement('body'),
    documentElement: new FakeElement('html'),
    getElementById(id) {
      if (!elements.has(id)) elements.set(id, new FakeElement(id === 'reply' ? 'textarea' : 'div'));
      return elements.get(id);
    },
    createElement: tag => new FakeElement(tag),
    createDocumentFragment: () => new FakeFragment(),
    querySelector: () => new FakeElement('header'),
    querySelectorAll: () => [],
    listeners: {},
    addEventListener(type, handler) { if (type === 'DOMContentLoaded') ready = handler; else (this.listeners[type] ||= []).push(handler); },
  };
  for (const [, attributes] of page.matchAll(/<\w+\s([^>]*\bid="[^"]+"[^>]*)>/g)) {
    const node = document.getElementById(attributes.match(/\bid="([^"]+)"/)[1]);
    node.hidden = /(^|\s)hidden(\s|$|=)/.test(attributes);
  }

  const localStore = new Map(Object.entries(initialLocal));
  const sessionStore = new Map();
  const makeStorage = (map) => ({
    getItem: k => (map.has(k) ? map.get(k) : null),
    setItem: (k, v) => map.set(k, String(v)),
    removeItem: k => map.delete(k),
  });

  const openedWindows = [];
  const windowListeners = {};
  const windowObj = {
    innerHeight: 800,
    visualViewport: null,
    open(url, target, features) { openedWindows.push({ url, target, features }); return null; },
    addEventListener(type, fn) { (windowListeners[type] ||= []).push(fn); },
    dispatch(type) { for (const fn of windowListeners[type] || []) fn({}); },
  };

  const tracks = [];
  const recorders = [];
  class FakeMediaRecorder {
    constructor(stream, opts) {
      this.stream = stream;
      this.mimeType = opts?.mimeType || 'audio/webm';
      this.state = 'inactive';
      this.listeners = {};
      recorders.push(this);
    }
    static isTypeSupported() { return true; }
    addEventListener(type, fn) { (this.listeners[type] ||= []).push(fn); }
    start() { this.state = 'recording'; }
    stop() {
      if (this.state === 'inactive') return;
      this.state = 'inactive';
      for (const fn of this.listeners.dataavailable || []) fn({ data: new Uint8Array([1, 2, 3, 4]) });
      for (const fn of this.listeners.stop || []) fn();
    }
  }

  const requests = [];
  const fetch = async (path, options = {}) => {
    requests.push({ path, options });
    if (fetchImpl) return fetchImpl(path, options);
    return { ok: true, status: 200, async json() { return { device: { push: false }, sessions: [], leads: [], inputAllowed: true, dictation: 'ready', devPagesAllowed: true }; } };
  };

  const context = {
    document,
    window: windowObj,
    navigator: {
      userAgent: 'TestPhone',
      mediaDevices: {
        getUserMedia: getUserMediaImpl || (async () => {
          const track = { stopped: false, stop() { this.stopped = true; } };
          tracks.push(track);
          return { getTracks: () => [track] };
        }),
      },
    },
    MediaRecorder: FakeMediaRecorder,
    Blob: class FakeBlob { constructor(parts, opts) { this.parts = parts; this.type = opts?.type || ''; this.size = parts.reduce((n, p) => n + (p?.length || p?.size || 0), 0); } },
    CSS: { escape: (s) => String(s) },
    URL,
    URLSearchParams,
    AbortController,
    localStorage: makeStorage(localStore),
    sessionStorage: makeStorage(sessionStore),
    location: { hash, protocol: 'https:', host: 'mac.ts.net' },
    history: { replaceState() {} },
    fetch,
    setTimeout,
    clearTimeout,
    setInterval: () => 0,
    clearInterval: () => {},
    console,
  };
  vm.runInNewContext(source, context, { filename: 'Web/app.js' });
  ready();
  return { context, document, $, localStore, sessionStore, openedWindows, windowObj, tracks, recorders, requests };
  function $(id) { return document.getElementById(id); }
}

const settle = () => new Promise(r => setTimeout(r, 15));

// 1. Token hygiene: vs.previousToken purged from localStorage on startup, never written to localStorage, sent on re-pair and cleared on success/401.
{
  const h = createHarness({
    initialLocal: { 'vs.token': 'old-tok', 'vs.previousToken': 'stale-leaked-tok' },
    hash: '#pair=CODE123',
    fetchImpl: async (path, opts) => {
      if (path === '/api/pair') {
        const body = JSON.parse(opts.body);
        assert.equal(body.previous, 'old-tok', 'previous token passed to /api/pair from memory/sessionStorage');
        return { ok: true, status: 200, async json() { return { token: 'new-tok' }; } };
      }
      return { ok: true, status: 200, async json() { return { device: { push: false }, sessions: [], leads: [] }; } };
    },
  });
  assert.equal(h.localStore.has('vs.previousToken'), false, 'vs.previousToken never written to localStorage');
  assert.equal(h.sessionStore.get('vs.previousToken'), 'old-tok', 'vs.previousToken kept in sessionStorage during re-pair');
  await h.context.pair({ preventDefault() {} });
  assert.equal(h.localStore.get('vs.token'), 'new-tok');
  assert.equal(h.localStore.has('vs.previousToken'), false);
  assert.equal(h.sessionStore.has('vs.previousToken'), false, 'cleared from sessionStorage after pair');

  // 401 clears previousToken too.
  h.context.setPreviousToken('should-clear');
  h.context.forgetToken('Unpaired');
  assert.equal(h.sessionStore.has('vs.previousToken'), false, '401/forgetToken clears previousToken');
}

// 2. openDevPage & showDevPageLink: reject unsafe schemes and pass noopener,noreferrer for valid http(s).
{
  let previewReturn = 'javascript:alert(1)';
  const h = createHarness({
    initialLocal: { 'vs.token': 'tok' },
    fetchImpl: async (path) => {
      if (path === '/api/preview') return { ok: true, status: 200, async json() { return { open: previewReturn }; } };
      return { ok: true, status: 200, async json() { return { device: { push: false }, sessions: [], leads: [] }; } };
    },
  });
  const row = h.document.createElement('button');
  await h.context.openDevPage({ id: 'tab1' }, row);
  assert.equal(h.openedWindows.length, 0, 'javascript: preview URL must not call window.open');
  assert.match(h.$('devPagesError').textContent, /invalid preview address/i);

  previewReturn = 'data:text/html,<h1>x</h1>';
  await h.context.openDevPage({ id: 'tab1' }, row);
  assert.equal(h.openedWindows.length, 0, 'data: preview URL must not call window.open');

  // Credential-bearing / userinfo URLs must be rejected in both openDevPage and showDevPageLink.
  for (const hostile of [
    'https://trusted.ts.net@evil.example/preview',
    'http://user:pass@localhost:8080/',
    'http://:secret@127.0.0.1:3000/',
    'http://admin@mac.example/',
    'http://@localhost:8080/',
  ]) {
    previewReturn = hostile;
    h.$('devPagesError').textContent = '';
    h.$('devPagesHint').replaceChildren();
    await h.context.openDevPage({ id: 'tab1' }, row);
    assert.equal(h.openedWindows.length, 0, `openDevPage must block userinfo URL: ${hostile}`);
    assert.match(h.$('devPagesError').textContent, /invalid preview address/i, `openDevPage error for ${hostile}`);
    assert.equal(h.$('devPagesHint').querySelector('.devPageLink'), null, `openDevPage must not render link for ${hostile}`);

    h.$('devPagesError').textContent = '';
    h.$('devPagesHint').replaceChildren();
    h.context.showDevPageLink(hostile);
    assert.match(h.$('devPagesError').textContent, /invalid preview address/i, `showDevPageLink error for ${hostile}`);
    assert.equal(h.$('devPagesHint').querySelector('.devPageLink'), null, `showDevPageLink must not render link for ${hostile}`);
  }

  previewReturn = 'https://mac.ts.net/preview/abc';
  await h.context.openDevPage({ id: 'tab1' }, row);
  assert.equal(h.openedWindows.length, 1);
  assert.equal(h.openedWindows[0].url, 'https://mac.ts.net/preview/abc');
  assert.equal(h.openedWindows[0].target, '_blank');
  assert.equal(h.openedWindows[0].features, 'noopener,noreferrer');
  // Fallback link uses safe URL and rel="noopener noreferrer".
  const fallbackLink = h.$('devPagesHint').querySelector('.devPageLink');
  assert.ok(fallbackLink);
  assert.equal(fallbackLink.href, 'https://mac.ts.net/preview/abc');
  assert.equal(fallbackLink.rel, 'noopener noreferrer');
}

// 3. <details> open state preserved across redraws (qRevised, allDoneTasks, toolRow + toolResult).
{
  const h = createHarness({ initialLocal: { 'vs.token': 'tok' } });
  const lead = { id: 'l1', name: 'Proj', status: 'working', questions: [], tasks: [] };
  const q = {
    id: 'q1', priority: 'important', text: 'Ship?', askedAt: 1700000000, options: ['Yes'],
    revised: { at: 1700000100, note: 'clarified', earlier: [{ version: 1, until: 1700000050, text: 'Old?', options: [] }] },
  };
  const card1 = h.context.questionCard(lead, q);
  const rev1 = card1.querySelector('.qRevised');
  assert.equal(rev1.open, false);
  rev1.open = true;
  rev1.dispatch('toggle');
  const card2 = h.context.questionCard(lead, q);
  assert.equal(card2.querySelector('.qRevised').open, true, 'qRevised stays open across redraw');

  const mark = { at: 1700000200, count: '2 tasks', summary: 'Done', bullets: ['a'], tasks: [{ title: 't1', outcome: 'done' }] };
  const done1 = h.context.allDoneCard(mark);
  const tasks1 = done1.querySelector('.allDoneTasks');
  tasks1.open = true;
  tasks1.dispatch('toggle');
  const done2 = h.context.allDoneCard(mark);
  assert.equal(done2.querySelector('.allDoneTasks').open, true, 'allDoneTasks stays open across redraw');

  h.context.applyEntries([{ kind: 'tool', id: 'tool-1', tool: 'Bash', text: 'ls', at: 1700000000 }]);
  const tool1 = h.$('conversation').querySelector('.toolRow[data-id="tool-1"]');
  tool1.open = true;
  tool1.dispatch('toggle');
  h.context.applyEntries([{ kind: 'toolResult', id: 'tool-1', output: 'ok', at: 1700000002, failed: false }]);
  const tool2 = h.$('conversation').querySelector('.toolRow[data-id="tool-1"]');
  assert.equal(tool2.open, true, 'toolRow stays open after toolResult replaceWith');

  h.context.resetConversation();
  h.context.applyEntries([{ kind: 'tool', id: 'tool-1', tool: 'Bash', text: 'ls', at: 1700000000 }]);
  assert.equal(h.$('conversation').querySelector('.toolRow[data-id="tool-1"]').open, false, 'resetConversation clears tool: open state');
}

// 4. Dictation teardown on show(view !== 'session'), openSession(), pagehide, and post-getUserMedia navigation.
{
  let resolveMic = null;
  let delayedMic = false;
  const h = createHarness({
    initialLocal: { 'vs.token': 'tok', 'vs.dictationNoted': '1' },
    getUserMediaImpl: async () => {
      const track = { stopped: false, stop() { this.stopped = true; } };
      h.tracks.push(track);
      if (delayedMic) await new Promise(r => { resolveMic = r; });
      return { getTracks: () => [track] };
    },
    fetchImpl: async (path) => {
      if (path.startsWith('/api/state')) {
        return { ok: true, status: 200, async json() { return { device: { push: false }, sessions: [{ tty: 'ttys001', sid: 's1', name: 'A', status: 'idle' }, { tty: 'ttys002', sid: 's2', name: 'B', status: 'idle' }], leads: [], inputAllowed: true, dictation: 'ready' }; } };
      }
      return { ok: true, status: 200, async json() { return { text: 'should not post', screen: '', seq: 1 }; } };
    },
  });
  await settle();

  // Case A: show('list') stops & discards active dictation without posting /api/dictation.
  h.context.openSession('ttys001');
  await h.context.startDictation();
  assert.equal(h.recorders.length, 1);
  assert.equal(h.recorders[0].state, 'recording');
  h.context.show('list');
  await settle();
  assert.equal(h.tracks[0].stopped, true, 'track stopped on show(list)');
  assert.equal(h.recorders[0].state, 'inactive');
  assert.equal(h.requests.filter(r => r.path.startsWith('/api/dictation')).length, 0, 'no /api/dictation POST on show(list)');

  // Case B: openSession('ttys002') stops & discards active dictation.
  h.context.openSession('ttys001');
  await h.context.startDictation();
  h.context.openSession('ttys002');
  await settle();
  assert.equal(h.tracks[1].stopped, true, 'track stopped on session switch');
  assert.equal(h.requests.filter(r => r.path.startsWith('/api/dictation')).length, 0, 'no /api/dictation POST on session switch');

  // Case C: pagehide stops & discards active dictation.
  await h.context.startDictation();
  h.windowObj.dispatch('pagehide');
  await settle();
  assert.equal(h.tracks[2].stopped, true, 'track stopped on pagehide');
  assert.equal(h.requests.filter(r => r.path.startsWith('/api/dictation')).length, 0, 'no /api/dictation POST on pagehide');

  // Case D: switching session while getUserMedia is pending stops returned tracks immediately.
  delayedMic = true;
  const starting = h.context.startDictation();
  h.context.openSession('ttys001');
  resolveMic();
  await starting;
  assert.equal(h.tracks[3].stopped, true, 'track stopped when session changed during getUserMedia');
  assert.equal(h.recorders.length, 3, 'no MediaRecorder created after navigation');
}

console.log('phone-hardening: ok');
