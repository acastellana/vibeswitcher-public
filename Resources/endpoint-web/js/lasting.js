// A lasting pairing (the node's `web_pairing lasting`, the user's setting of 2026-12-05): once the user confirmed this
// page in a terminal with lasting words, the page makes a P-256 key in this browser and the node keeps its public half.
// From then on each load proves the key (a signature over this origin, the key's id, the time and a fresh nonce) and
// the node pairs the page again, with no terminal step, until the user revokes it.
//
// Where the key lives, the least exposed place a page on http://localhost has: a WebCrypto private key made
// non-extractable (no script, this page's own included, can read its bytes out; it signs, nothing else), kept in this
// origin's IndexedDB as the CryptoKey object itself. It is never in storage as text, never in the address, never sent:
// only signatures travel, each good once. Another origin (127.0.0.1 and localhost are two), another profile or another
// browser has none and pairs as before. Whatever runs script on this origin while the page is open, or reads the
// profile's files, can use it: the setting's own words say so.
//
// `lastingStore()` is the browser's; `lastingStore({ db, crypto })` takes a stand-in for IndexedDB (tests).

const DB = 'vibeswitcher-lasting';
const STORE = 'keys';
const RECORD = 'key';

// The bytes a proof signs: the node's `LastingPairing.message`, line for line.
export function proofText(origin, id, at, nonce) {
  return `vibeswitcher-lasting-v1\n${origin}\n${id}\n${at}\n${nonce}`;
}

export function base64url(bytes) {
  let text = '';
  for (const byte of bytes) text += String.fromCharCode(byte);
  return btoa(text).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

const hex = (bytes) => [...bytes].map((byte) => byte.toString(16).padStart(2, '0')).join('');

// This origin's IndexedDB as three calls on one record: get, put, delete (each a promise).
function indexed(indexedDB) {
  const opened = () => new Promise((resolve, reject) => {
    const asked = indexedDB.open(DB, 1);
    asked.onupgradeneeded = () => asked.result.createObjectStore(STORE);
    asked.onsuccess = () => resolve(asked.result);
    asked.onerror = () => reject(asked.error);
  });
  const run = (mode, work) => opened().then((db) => new Promise((resolve, reject) => {
    const tx = db.transaction(STORE, mode);
    const asked = work(tx.objectStore(STORE));
    tx.oncomplete = () => { db.close(); resolve(asked.result); };
    tx.onerror = tx.onabort = () => { db.close(); reject(tx.error); };
  }));
  return {
    get: () => run('readonly', (store) => store.get(RECORD)),
    put: (value) => run('readwrite', (store) => store.put(value, RECORD)),
    delete: () => run('readwrite', (store) => store.delete(RECORD)),
  };
}

// The key's store, or null where the browser has no WebCrypto or no IndexedDB (a private window may refuse it: then
// the page pairs as a session's).
export function lastingStore({ db = null, crypto = globalThis.crypto, native = globalThis.__vibeWindowLasting } = {}) {
  // The Mac window (Vibe Node.app) stands in its own store: its key is the app's, never this page's.
  if (native) return native;
  const subtle = crypto?.subtle;
  const records = db || (globalThis.indexedDB ? indexed(globalThis.indexedDB) : null);
  if (!subtle || !records) return null;
  // A record is the key's id and its private half, a CryptoKey that can't be exported.
  const sound = (record) => record && typeof record.id === 'string' && /^[0-9a-f]{64}$/.test(record.id)
    && record.privateKey && record.privateKey.extractable === false && record.privateKey.algorithm?.name === 'ECDSA';
  return {
    // The kept key, or null.
    async load() {
      try {
        const record = await records.get();
        return sound(record) ? record : null;
      } catch { return null; }
    },
    // A new key, not kept yet (`keep`, once the node kept its public half): its id, its public half to send, and its
    // private half, non-extractable.
    async make() {
      const pair = await subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
      const raw = new Uint8Array(await subtle.exportKey('raw', pair.publicKey));
      const id = hex(new Uint8Array(await subtle.digest('SHA-256', raw)));
      return { id, publicKey: base64url(raw), privateKey: pair.privateKey };
    },
    // Kept in this origin's IndexedDB: the id and the private half alone.
    async keep(made) {
      await records.put({ id: made.id, privateKey: made.privateKey });
    },
    async forget() {
      try { await records.delete(); } catch { /* nothing kept */ }
    },
    // A proof for `origin` (host:port) at `at` (ms): signed now, a fresh nonce.
    async proof(record, origin, at) {
      const nonce = base64url(crypto.getRandomValues(new Uint8Array(16)));
      const signature = await subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, record.privateKey, new TextEncoder().encode(proofText(origin, record.id, at, nonce)));
      return { id: record.id, at, nonce, sig: base64url(new Uint8Array(signature)) };
    },
  };
}
