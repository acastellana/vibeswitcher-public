// xterm.js's CSS under the page's policy (js/xtermstyle.js): a truecolor cell's style attribute is set property by
// property only when it is nothing but colours and a letter spacing, and a <style> element xterm.js appends is never
// put in the page, its text adopted as a script-made stylesheet. Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { cellDeclarations, takeXtermStyles, releaseXtermStyles } from '../js/xtermstyle.js';
import { safeHttpHref, safeOrigin } from '../js/text.js';

test('a cell style of colours and a letter spacing is read; anything else is not', () => {
  assert.deepEqual(cellDeclarations('color:#ff0000;'), [['color', '#ff0000']]);
  // Its own text read back (serialized by the browser), then the next declaration.
  assert.deepEqual(cellDeclarations('background-color: rgb(0, 0, 255);color:#ff00007f;'),
    [['background-color', 'rgb(0, 0, 255)'], ['color', '#ff00007f']]);
  assert.deepEqual(cellDeclarations('letter-spacing: -0.5px; color: rgba(1, 2, 3, 0.5);'), [['letter-spacing', '-0.5px'], ['color', 'rgba(1, 2, 3, 0.5)']]);
  for (const text of ['', ';', 'color:red', 'color:#ff0000;background:url(x)', 'background-image:none', 'color:#ff0000 !important',
    'color:expression(1)', 'color:#ff0000;}x{color:red', 'position:fixed', 'color:rgb(1,2,3);width:100px']) {
    assert.equal(cellDeclarations(text), null, text);
  }
});

test('the hooks set a cell\'s colours as properties, adopt <style> only under .xterm, and clean up on remove/release', () => {
  const restore = {};
  for (const name of ['Node', 'Element', 'HTMLSpanElement', 'HTMLStyleElement', 'MutationObserver', 'CSSStyleSheet', 'document']) restore[name] = globalThis[name];
  try {
    const appended = [];
    const attributes = [];
    globalThis.Node = class {
      constructor() { this.parentNode = null; }
      appendChild(child) { child.parentNode = this; appended.push(child); return child; }
      contains(other) { for (let p = other; p; p = p.parentNode) if (p === this) return true; return false; }
    };
    globalThis.Element = class extends globalThis.Node {
      constructor(classes = []) {
        super();
        const set = new Set(classes);
        this.classList = { contains: (c) => set.has(c) };
      }
      closest(sel) {
        const cls = sel.startsWith('.') ? sel.slice(1) : sel;
        for (let p = this; p; p = p.parentNode) if (p.classList?.contains?.(cls)) return p;
        return null;
      }
      setAttribute(name, value) { attributes.push([name, value]); }
      remove() { this.removed = true; }
    };
    globalThis.HTMLSpanElement = class extends globalThis.Element {
      constructor() { super(); this.style = { set: [], setProperty: (p, v) => this.style.set.push([p, v]) }; }
    };
    globalThis.HTMLStyleElement = class extends globalThis.Element { constructor() { super(); this.textContent = ''; } };
    const observers = [];
    globalThis.MutationObserver = class {
      constructor(fire) { this.fire = fire; this.disconnected = false; observers.push(this); }
      observe() {}
      disconnect() { this.disconnected = true; }
    };
    globalThis.CSSStyleSheet = class { replaceSync(text) { this.text = text; } };
    globalThis.document = { adoptedStyleSheets: [] };

    takeXtermStyles();
    const cell = new globalThis.HTMLSpanElement();
    cell.setAttribute('style', 'color:#ff0000;');
    cell.setAttribute('style', 'position:fixed');
    cell.setAttribute('class', 'xterm-fg-1');
    assert.deepEqual(cell.style.set, [['color', '#ff0000']]);
    assert.deepEqual(attributes, [['style', 'position:fixed'], ['class', 'xterm-fg-1']]);

    // Non-.xterm container must NOT adopt <style> (falls through to appendChild / CSP style-src 'self').
    const head = new globalThis.Element(['head']);
    const foreignStyle = new globalThis.HTMLStyleElement();
    head.appendChild(foreignStyle);
    assert.deepEqual(appended, [foreignStyle]);
    assert.equal(globalThis.document.adoptedStyleSheets.length, 0);

    // .xterm and descendant .xterm-screen DO adopt <style> with isolated per-element observers.
    const wrapper = new globalThis.Element(['terminal-screen']);
    const xterm = new globalThis.Element(['terminal', 'xterm']);
    const xtermScreen = new globalThis.Element(['xterm-screen']);
    wrapper.appendChild(xterm);
    xterm.appendChild(xtermScreen);
    appended.length = 0;

    const style1 = new globalThis.HTMLStyleElement();
    assert.equal(xtermScreen.appendChild(style1), style1);
    const other = new globalThis.Element();
    xtermScreen.appendChild(other);
    assert.deepEqual(appended, [other]);
    assert.equal(globalThis.document.adoptedStyleSheets.length, 1);
    style1.textContent = '.xterm-rows span { height: 15px; }';
    observers[0].fire();
    assert.equal(globalThis.document.adoptedStyleSheets[0].text, '.xterm-rows span { height: 15px; }');

    // Calling element.remove() (as xterm.dispose() does) disconnects its observer and drops the adopted sheet.
    style1.remove();
    assert.equal(style1.removed, true);
    assert.equal(observers[0].disconnected, true);
    assert.equal(globalThis.document.adoptedStyleSheets.length, 0);

    // releaseXtermStyles(root) cleans up only styles under that root.
    const style2 = new globalThis.HTMLStyleElement();
    const otherXterm = new globalThis.Element(['xterm']);
    const style3 = new globalThis.HTMLStyleElement();
    xtermScreen.appendChild(style2);
    otherXterm.appendChild(style3);
    assert.equal(globalThis.document.adoptedStyleSheets.length, 2);
    releaseXtermStyles(wrapper);
    assert.equal(globalThis.document.adoptedStyleSheets.length, 1);
    assert.equal(observers[1].disconnected, true);
    assert.equal(observers[2].disconnected, false);
    releaseXtermStyles();
    assert.equal(globalThis.document.adoptedStyleSheets.length, 0);
    assert.equal(observers[2].disconnected, true);
  } finally {
    Object.assign(globalThis, restore);
  }
});

test('UI-H2: safeHttpHref and safeOrigin reject non-http(s) schemes and non-origin strings, and acting.js renders invalid passkeyOrigin as text', async () => {
  assert.equal(safeHttpHref('https://node.ts.net:47830/'), 'https://node.ts.net:47830/');
  assert.equal(safeHttpHref('http://localhost:47830/path?x=1'), 'http://localhost:47830/path?x=1');
  assert.equal(safeHttpHref('mailto:user@example.com'), null);
  assert.equal(safeHttpHref('javascript:alert(1)'), null);
  assert.equal(safeHttpHref('data:text/html,<script>alert(1)</script>'), null);
  assert.equal(safeHttpHref('//evil.example'), null);
  assert.equal(safeHttpHref('http://user:pass@localhost:8080'), null);
  assert.equal(safeHttpHref('http://user@localhost:8080/path'), null);
  assert.equal(safeHttpHref('http://:pass@localhost:8080/path'), null);
  assert.equal(safeHttpHref('https://trusted.ts.net@evil.example/'), null);

  assert.equal(safeOrigin('http://localhost:47830'), 'http://localhost:47830');
  assert.equal(safeOrigin('https://node.ts.net'), 'https://node.ts.net');
  assert.equal(safeOrigin('http://localhost:47830/'), null);
  assert.equal(safeOrigin('http://localhost:47830/path'), null);
  assert.equal(safeOrigin('http://user:pass@localhost:47830'), null);
  assert.equal(safeOrigin('javascript:alert(1)'), null);

  const { installDom, findAll } = await import('./fakedom.test.mjs');
  installDom();
  globalThis.location = { origin: 'http://127.0.0.1:47830' };
  const { actsLine } = await import('../js/acting.js');
  const makeApp = (passkeyOrigin) => ({
    store: {
      state: { node: { web: { acts: { level: 'confirm', passkeyOrigin } } }, phrase: null, pageWords: null },
      acts: () => false,
      can: () => false,
    },
  });
  const bad = actsLine(makeApp('javascript:alert(1)'));
  assert.equal(findAll(bad, (n) => n.tagName === 'A').length, 0, 'malicious passkeyOrigin must not render an anchor');
  assert.ok(bad.textContent.includes('javascript:alert(1)'));

  const good = actsLine(makeApp('http://localhost:47830'));
  const links = findAll(good, (n) => n.tagName === 'A');
  assert.equal(links.length, 1);
  assert.equal(links[0].getAttribute('href'), 'http://localhost:47830');
});
