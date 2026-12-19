// A reader's page: the one the endpoint serves to the user's other devices (the two-node design's "Readers: trusted
// page, relayed data, revocation that holds"). It shows sessions, cards, questions, boards, transcripts and Network,
// and nothing that acts: no message box, no settings, no terminal, no image. READER is the build's (readerbuild.js);
// a node's hello that says `reader: true` makes any page one too, for that connection (store.js's `reader`).
export { READER } from './readerbuild.js';

// The kinds a reader asks (the node's `ServeReader.reads`): whatever a hello lists, a reader's page asks no other.
// `network.peer` (the two-node design's T2b): the pinned peers' cards, for Network and Sessions' All nodes, read only;
// asked only of a node whose hello lists it (node links on).
export const READS = ['subscribe', 'unsubscribe', 'chat.page', 'network.peer'];
// The collections a reader follows (`ServeReader.collections`; a chat's is asked for by session).
export const FOLLOWS = ['node', 'sessions', 'leads', 'cards', 'boards'];

// Whether a hello is a reader's: the node's word for it, at its top or in its `auth`.
export const helloReads = (hello) => hello?.reader === true || hello?.auth?.reader === true;

// The machine a reader's page was served from, as its address names it ("linuxhost" of linuxhost.tail1234.ts.net).
export function hostName(host = globalThis.location?.hostname || '') {
  const first = String(host).split('.')[0];
  return /^[A-Za-z0-9-]{1,63}$/.test(first) && !/^\d+$/.test(first) ? first : '';
}
