// xterm.js's DOM renderer writes CSS two ways the page's policy (style-src 'self') refuses, each refusal an error in the
// console and nothing applied (acceptance run, 2026-11-20: a terminal pane logged them by the dozen):
// - <style> elements it makes and puts in the page (a cell's size, the theme, the scrollbar), refused even empty;
// - a truecolor cell's colour as its style attribute (`setAttribute('style', 'color:#rrggbb;')`, its `_addStyle`), on
//   every row it draws: the colours Claude Code draws with were lost, shown in the default colour.
// `takeXtermStyles` hands both to script-made CSS, which the policy doesn't govern (as it lets xterm.js set
// `span.style.letterSpacing`), so the policy stays as it is: a <style> element appended anywhere isn't put in the page,
// its text goes to a stylesheet made by script (adoptedStyleSheets) and follows its later texts; a span's style
// attribute that is only a colour, a background colour or a letter spacing (`cellDeclarations`) is set property by
// property. Anything else goes on to the browser as before, and is refused. Nothing the program in the session prints
// becomes CSS: xterm.js builds the text from this page's options and from colours its parser has already turned into
// numbers. Nothing on the page but xterm.js makes <style> elements or style attributes (the policy refuses them);
// the hooks go in only when xterm.js is loaded (views/terminal.js), never on a page that shows no terminal.

const COLOUR = /^(color|background-color)\s*:\s*(#[0-9a-f]{6}|#[0-9a-f]{8}|rgba?\(\s*\d{1,3}\s*,\s*\d{1,3}\s*,\s*\d{1,3}\s*(,\s*[0-9.]+\s*)?\))$/i;
const SPACING = /^(letter-spacing)\s*:\s*(-?\d+(\.\d+)?px)$/i;

// `color:#ff0000;background-color: rgb(0, 0, 255);` → [['color', '#ff0000'], ['background-color', 'rgb(0, 0, 255)']]:
// a cell's style as xterm.js writes it (its own earlier text read back, serialized, then the new declaration). Null
// when any declaration is something else.
export function cellDeclarations(text) {
  const declarations = [];
  for (const part of String(text).split(';')) {
    const trimmed = part.trim();
    if (!trimmed) continue;
    const match = COLOUR.exec(trimmed) || SPACING.exec(trimmed);
    if (!match) return null;
    declarations.push([match[1].toLowerCase(), match[2]]);
  }
  return declarations.length ? declarations : null;
}

const HOOKED = Symbol('vibeswitcher.xtermstyle');
let activeRelease = null;

// Releases adopted xterm stylesheets (all, or those whose host is inside `root`).
export function releaseXtermStyles(root = null) {
  activeRelease?.(root);
}

// Once per page, before the first terminal opens.
export function takeXtermStyles() {
  if (Node.prototype.appendChild?.[HOOKED]) return;
  const sheets = new Map();
  const isXtermHost = (node) => !!(node instanceof Element && (node.classList?.contains?.('xterm') || node.closest?.('.xterm')));
  function drop(element) {
    const entry = sheets.get(element);
    if (!entry) return;
    sheets.delete(element);
    entry.observer.disconnect();
    document.adoptedStyleSheets = document.adoptedStyleSheets.filter((sheet) => sheet !== entry.css);
  }
  function copy(element) {
    const entry = sheets.get(element);
    if (!entry) return;
    const text = element.textContent;
    if (entry.text !== text) { entry.text = text; entry.css.replaceSync(text); }
  }
  function adopt(element, host) {
    if (sheets.has(element)) return;
    const css = new CSSStyleSheet();
    const observer = new MutationObserver(() => copy(element));
    sheets.set(element, { css, text: null, observer, host });
    copy(element);
    document.adoptedStyleSheets = [...document.adoptedStyleSheets, css];
    observer.observe(element, { childList: true, characterData: true, subtree: true });
    const origRemove = element.remove;
    element.remove = function remove() {
      drop(element);
      return origRemove?.call(this);
    };
  }
  activeRelease = (root = null) => {
    for (const [element, entry] of [...sheets]) {
      if (!root || entry.host === root || root.contains?.(entry.host)) drop(element);
    }
  };
  const append = Node.prototype.appendChild;
  function appendChild(child) {
    if (child instanceof HTMLStyleElement && isXtermHost(this)) { adopt(child, this); return child; }
    return append.call(this, child);
  }
  appendChild[HOOKED] = true;
  Node.prototype.appendChild = appendChild;
  const setAttribute = Element.prototype.setAttribute;
  HTMLSpanElement.prototype.setAttribute = function cellSetAttribute(name, value) {
    const declarations = String(name).toLowerCase() === 'style' ? cellDeclarations(value) : null;
    if (!declarations) return setAttribute.call(this, name, value);
    for (const [property, setting] of declarations) this.style.setProperty(property, setting);
  };
}
