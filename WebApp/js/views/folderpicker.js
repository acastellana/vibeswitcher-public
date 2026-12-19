// The folder picker (the v2 design's "Browsing the node's folders"): the node's folders, browsed from the folder field of
// New project and New session, where the user can't see the node's disk. It opens under the field (no sheet: the form
// stays where it is, at a phone's width too), shows the node's name and the path as breadcrumbs (the home is `~`),
// lists the sub-folders with what the node says of each (a git repository, a project already), and takes the keyboard:
// ↑ ↓ to choose, ↩ or → to go in, ⌫ or ← to go up, Esc to close. "Use <folder>" puts the folder shown in the field,
// which stays a typed field as before: the picker only fills it, and what it can't reach is typed.
//
// It asks the node `folder.list`, one level a time, and shows nothing of its own: a refusal is the node's sentence (in
// the page's language where the page knows it), and a sub-folder the node lists closed (another disk, a name it can't
// show exactly) is drawn dimmed with why, never a dead end: each says a path can still be typed.
//
// The button is there only where the page may ask: it acts, the node lists the kind, and acting isn't at the level
// `confirm` (a passkey for each folder opened: the typed path needs none). An older node, or a page that only reads,
// keeps the field as it was.

import { h, setText } from '../dom.js';
import * as kit from '../kit.js';
import { icon } from '../marks.js';
import { t } from '../i18n.js';
import { tilde } from '../words.js';
import { actsFor, refusalWords } from '../acting.js';
import { nodeOf } from '../nodeid.js';

// Whether this page browses the node's folders now.
export function browses(app) {
  const acts = app.store.state.node?.web?.acts;
  const level = acts?.level ?? (acts?.on === false ? 'off' : 'trust');
  return actsFor(app, 'folder.list') && level !== 'confirm';
}

// The node's name at the head of the breadcrumbs. The page has none of its own yet, so it is the node's name when the
// node gives one, else "This node"; a frame that draws the node's identity (`app.nodeIdentity()`, an element) is taken
// as it is, here and nowhere else.
export function nodeCrumb(app) {
  const made = app.nodeIdentity?.();
  if (made) return made;
  return h('span', { class: 'fp-node' }, icon('node', 14), h('span', null, nodeOf(app).name || t('fpThisNode')));
}

// The node's own sentences for `folder.list` (`FolderListWords`), in the page's words: one for everything it doesn't
// list, there or not; a folder it can't read; a disk that didn't answer; two listings under way.
const NODE_WORDS = {
  "The page lists only folders inside your home that aren't hidden, links or other disks. A folder elsewhere: type its path.": 'fpNotListed',
  "This folder can't be read by the node. You can still type its path.": 'fpUnreadable',
  "The node's disk didn't answer in time. You can still type the path.": 'fpSlow',
  'Two folder listings are under way: ask again in a moment.': 'fpBusy',
};
export function folderRefusal(error) {
  const key = error?.code === 'refused' ? NODE_WORDS[error.message] : null;
  if (key) return t(key);
  // Any other refusal (the page stopped acting, the node isn't there yet): its words, and that the field still works.
  return `${refusalWords(error, t('fpBrowse'))} ${t('fpTypeInstead')}`;
}

let pickers = 0;

// `current()`: the folder in the field now (a full path, or ''); `pick(folder)`: put it in the field.
// Returns { button, panel, update() }: the Browse button for beside the field, the panel for under it, and `update()`
// for when what the page may do changes.
export function folderBrowse(app, { current, pick }) {
  const id = `fp-${++pickers}`;
  let open = false;
  let root = null;
  let folder = null;
  let rows = [];
  let chosen = 0;
  let asked = 0;

  const button = kit.button('quiet', { size: 's', class: 'folder-browse', 'aria-expanded': 'false', 'aria-controls': id, hidden: true, onclick: () => (open ? shut(true) : show()) }, t('fpBrowse'));
  const crumbs = h('nav', { class: 'fp-crumbs', 'aria-label': t('fpWhere') });
  const list = h('ul', { class: 'fp-list', role: 'listbox', tabindex: '0', 'aria-label': t('fpFolders') });
  const said = h('p', { class: 'fp-said', role: 'status' });
  const use = kit.button('primary', { size: 's', class: 'fp-use', onclick: () => choose() }, t('fpUseThis'));
  const close = kit.button('plain', { size: 's', class: 'fp-close', onclick: () => shut(true) }, t('fpClose'));
  const panel = h('div', { class: 'folder-picker', id, role: 'group', 'aria-label': t('fpTitle'), hidden: true },
    crumbs, list, said, h('div', { class: 'fp-actions' }, use, close), h('p', { class: 'fp-note' }, t('fpNote')));

  const home = () => root || app.store.state.node?.home || null;
  const parent = () => (folder && root && folder !== root ? folder.slice(0, folder.lastIndexOf('/')) : null);

  function show() {
    open = true;
    panel.hidden = false;
    button.setAttribute('aria-expanded', 'true');
    // Where the field points, when that is in the home; a folder the node doesn't list starts at the home instead.
    const typed = current();
    const base = app.store.state.node?.home;
    // The keyboard goes to the list once it has something to show (it is drawn, empty or not, so its keys always work).
    load(typed && base && typed.startsWith(base + '/') ? typed : null, { orHome: true, focus: true });
  }

  function shut(focusBack) {
    open = false;
    asked += 1;
    panel.hidden = true;
    button.setAttribute('aria-expanded', 'false');
    if (focusBack) button.focus?.();
  }

  function load(target, { orHome = false, focus = false } = {}) {
    const mine = ++asked;
    list.setAttribute('aria-busy', 'true');
    app.store.read('folder.list', target ? { folder: target } : {}).then((reply) => {
      if (mine !== asked || !open) return;
      list.removeAttribute('aria-busy');
      const result = reply?.ok ? reply.result : null;
      if (result && typeof result.folder === 'string' && typeof result.root === 'string' && Array.isArray(result.folders)) {
        root = result.root;
        folder = result.folder;
        rows = result.folders.filter((row) => typeof row?.name === 'string');
        chosen = 0;
        draw(result.more === true ? t('fpMore') : rows.length ? '' : t('fpEmpty'));
        if (focus) list.focus?.();
        return;
      }
      if (orHome && target) { load(null, { focus }); return; }
      // Refused: what was listed stays (the way back is still there), with the node's reason.
      draw(folderRefusal(reply?.error), true);
      if (focus) list.focus?.();
    });
  }

  function crumb(label, target, last) {
    if (last) return h('span', { class: 'fp-crumb here', 'aria-current': 'true' }, label);
    return kit.button('quiet', { size: 's', class: 'fp-crumb', onclick: () => { load(target); list.focus?.(); } }, label);
  }

  function draw(words = '', refused = false) {
    const parts = folder && root && folder !== root ? folder.slice(root.length + 1).split('/') : [];
    const trail = [nodeCrumb(app)];
    if (home()) {
      trail.push(crumb('~', null, parts.length === 0));
      parts.forEach((part, index) => trail.push(crumb(part, `${root}/${parts.slice(0, index + 1).join('/')}`, index === parts.length - 1)));
    }
    crumbs.replaceChildren(...trail.flatMap((one, index) => (index ? [h('span', { class: 'fp-sep', 'aria-hidden': 'true' }, icon('chevron', 12)), one] : [one])));
    list.replaceChildren(...rows.map((row, index) => {
      const why = row.closed === 'mount' ? t('fpClosedMount') : row.closed ? t('fpClosedName') : null;
      return h('li', { class: `fp-row${why ? ' closed' : ''}`, id: `${id}-${index}`, role: 'option', 'aria-selected': String(index === chosen),
        ...(why ? { 'aria-disabled': 'true' } : {}), onclick: () => { chosen = index; mark(); enter(); } },
      h('span', { class: 'fp-icon' }, icon('folder', 15)), h('span', { class: 'fp-name' }, row.name),
      row.repository === true ? kit.badge('neutral', t('fpRepository')) : null,
      row.project === true ? kit.badge('working', t('fpProject')) : null,
      why ? h('span', { class: 'fp-why' }, why) : null);
    }));
    setText(said, words);
    said.classList.toggle('refused', refused);
    use.disabled = !folder;
    setText(use, folder ? t('fpUse', { folder: tilde(folder, root) }) : t('fpUseThis'));
    mark();
  }

  function mark() {
    [...list.children].forEach((row, index) => row.setAttribute('aria-selected', String(index === chosen)));
    if (rows.length) list.setAttribute('aria-activedescendant', `${id}-${chosen}`); else list.removeAttribute('aria-activedescendant');
    list.children[chosen]?.scrollIntoView?.({ block: 'nearest' });
  }

  // Into the chosen sub-folder; a closed one says why instead, and that its path can be typed.
  function enter() {
    const row = rows[chosen];
    if (!row || !folder) return;
    if (row.closed) { setText(said, row.closed === 'mount' ? t('fpClosedMountWhy') : t('fpClosedNameWhy')); said.classList.remove('refused'); return; }
    load(`${folder}/${row.name}`);
  }

  function up() {
    const above = parent();
    if (above) load(above === root ? null : above);
  }

  function choose() {
    if (!folder) return;
    pick(folder);
    shut(true);
  }

  list.addEventListener('keydown', (event) => {
    const move = { ArrowDown: 1, ArrowUp: -1 }[event.key];
    if (move) chosen = Math.max(0, Math.min(rows.length - 1, chosen + move));
    else if (event.key === 'Home') chosen = 0;
    else if (event.key === 'End') chosen = Math.max(0, rows.length - 1);
    else if (event.key === 'Enter' || event.key === 'ArrowRight') enter();
    else if (event.key === 'Backspace' || event.key === 'ArrowLeft') up();
    else return;
    event.preventDefault();
    mark();
  });
  panel.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape') return;
    event.preventDefault();
    event.stopPropagation();
    shut(true);
  });

  function update() {
    const may = browses(app);
    button.hidden = !may;
    if (!may && open) shut(false);
  }
  update();
  return { button, panel, update };
}
