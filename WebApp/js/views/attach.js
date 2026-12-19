// The images a message box carries from this device (2026-12-06: a session's Chat and the Lead view's box alike): picked
// with the + (its file picker), pasted or dropped into the box, each shown as a small picture over the box while it
// goes to the node in parts (`session.attach`, store.attach), then named by the message the box sends (`send`'s
// `images`, `session.draft`'s): the node types the paths it wrote in after the words, and the agent reads the files.
//
// - An image the node keeps as it is (PNG, JPEG, GIF, WebP, at most MAX_IMAGE) goes as it is; any other is drawn again
//   (at most 2048 pixels a side) as a PNG, or a JPEG when that is still too large. One still too large is refused here,
//   in words, before anything is sent; the node's own refusal is said in its words.
// - What each item is: { key, name, path, failed, thumb }: `path` once the node wrote it, `failed` the words why not.

import { h } from '../dom.js';
import { icon } from '../marks.js';
import { t } from '../i18n.js';
import { IMAGE_TYPES, MAX_IMAGE } from '../composing.js';
import { refusalWords } from '../acting.js';

// Why an image can't go: it is too large even drawn again.
export class TooLarge extends Error {}

// The bytes the node is sent for `file`, and their type. `draw` makes a canvas (tests give their own).
export async function prepared(file, draw = (width, height) => h('canvas', { width, height })) {
  if (IMAGE_TYPES.includes(file.type) && file.size <= MAX_IMAGE) return { bytes: new Uint8Array(await file.arrayBuffer()), type: file.type };
  const bitmap = await createImageBitmap(file);
  let canvas;
  try {
    const scale = Math.min(1, 2048 / Math.max(bitmap.width, bitmap.height));
    canvas = draw(Math.round(bitmap.width * scale), Math.round(bitmap.height * scale));
    const ctx = canvas.getContext('2d');
    if (!ctx) throw new Error('no 2d context');
    ctx.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
  } finally {
    bitmap.close?.();
  }
  const encode = (type, quality) => new Promise((resolve) => canvas.toBlob(resolve, type, quality));
  let blob = await encode('image/png');
  if (!blob || blob.size > MAX_IMAGE) blob = await encode('image/jpeg', 0.85);
  if (!blob || blob.size > MAX_IMAGE) throw new TooLarge();
  return { bytes: new Uint8Array(await blob.arrayBuffer()), type: blob.type };
}

// A small picture of `file`, drawn on a canvas (the page's policy loads no image but its own files).
async function thumbnail(file) {
  const bitmap = await createImageBitmap(file);
  try {
    const canvas = h('canvas', { class: 'attached-thumb', width: 112, height: 112, 'aria-hidden': 'true' });
    const ctx = canvas.getContext('2d');
    if (!ctx) return null;
    const side = Math.min(bitmap.width, bitmap.height);
    ctx.drawImage(bitmap, (bitmap.width - side) / 2, (bitmap.height - side) / 2, side, side, 0, 0, 112, 112);
    return canvas;
  } finally {
    bitmap.close?.();
  }
}

// Only the images among `list` (a FileList, files, or a paste's items made files).
export const imagesOf = (list) => [...(list || [])].filter((file) => file && String(file.type || '').startsWith('image/'));

// The tray: `el` (the small pictures, over the box); `items`; `paths()` (what the node holds, for the message);
// `uploading()`; `add(files)`; `take()` (the items, the tray emptied: what a send carries); `put(items)` (back, after a
// refusal or an Edit); `wire(input, form)` (paste into the box, a drop on it). `store.attach(session, bytes, type)`
// sends; `session()` is the session the images go to now; `can()` whether this page may attach to it; `say(words)`
// says something beside the box; `changed()` after any change (the box's Send follows it).
export function imageTray({ store, session, can, say, changed = () => {}, cannot = () => t('chThisPageCanTAttach') }) {
  let items = [];
  const el = h('div', { class: 'attached', hidden: true });
  function draw() {
    el.hidden = !items.length;
    el.replaceChildren(...items.map((item) => h('div', {
      class: 'attached-item' + (item.path ? '' : item.failed ? ' failed' : ' sending'), title: item.failed || item.name,
    }, item.thumb || h('span', { class: 'attached-name' }, item.name),
    h('button', { class: 'attached-remove', type: 'button', 'aria-label': t('chRemoveName', { name: item.name }), title: t('chRemoveThisImage'),
      onclick: () => { items = items.filter((one) => one !== item); draw(); changed(); } }, icon('close', 10)))));
    const failed = items.find((item) => item.failed);
    say(failed ? `${failed.name}: ${failed.failed}` : '');
  }
  async function addOne(file) {
    const item = { key: crypto.randomUUID(), name: file.name || t('chPastedImage'), path: null, failed: null, thumb: null };
    items.push(item);
    draw();
    changed();
    const to = session();
    try {
      item.thumb = await thumbnail(file).catch(() => null);
      if (items.includes(item)) draw();
      const { bytes, type } = await prepared(file);
      const reply = await store.attach(to, bytes, type);
      if (reply?.ok && reply.result?.path) item.path = reply.result.path;
      else item.failed = reply?.error ? refusalWords(reply.error) : t('chTheNodeDidnTKeep');
    } catch (error) {
      item.failed = error instanceof TooLarge ? t('chImageTooLarge', { mb: MAX_IMAGE >> 20 }) : t('chItCouldnTBeRead');
    }
    // Gone meanwhile (removed, sent, or the box moved to another session): nothing more to show of it.
    if (!items.includes(item) || session() !== to) return;
    draw();
    changed();
  }
  const api = {
    el,
    get items() { return items; },
    paths: () => items.filter((item) => item.path).map((item) => item.path),
    uploading: () => items.some((item) => !item.path && !item.failed),
    add(files) {
      if (!can()) { say(cannot()); return; }
      for (const file of files) addOne(file);
    },
    take() { const held = items; items = []; draw(); return held; },
    put(next) { items = [...next]; draw(); changed(); },
    clear() { items = []; el.hidden = true; el.replaceChildren(); },
    wire(input, form) {
      // A paste of an image alone (a screenshot) attaches it; one that holds words too (cells copied from a spreadsheet
      // come as their text and a picture of them) pastes the words, as the box always did. Where this page can't attach
      // here, the paste is the browser's own and the box says why no picture went.
      input.addEventListener('paste', (event) => {
        const entries = [...(event.clipboardData?.items || [])];
        const files = imagesOf(entries.filter((entry) => entry.kind === 'file').map((entry) => entry.getAsFile()));
        if (!files.length || entries.some((entry) => entry.kind === 'string' && entry.type === 'text/plain')) return;
        if (!can()) { say(cannot()); return; }
        event.preventDefault();
        api.add(files);
      });
      // `Files` is the type the browser gives a drag of files, in every language the page speaks (it is not a word to show).
      form.addEventListener('dragover', (event) => {
        if ([...(event.dataTransfer?.types || [])].includes('Files')) event.preventDefault();
      });
      form.addEventListener('drop', (event) => {
        const dropped = [...(event.dataTransfer?.files || [])];
        if (!dropped.length) return;
        event.preventDefault();
        const files = imagesOf(dropped);
        if (!can()) { say(cannot()); return; }
        if (files.length < dropped.length) say(t('chOnlyImagesGoInFrom'));
        api.add(files);
      });
    },
  };
  return api;
}
