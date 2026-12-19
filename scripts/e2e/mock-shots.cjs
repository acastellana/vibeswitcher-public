// Screenshots of the mock page (WebApp/serve.sh), light and dark, desktop and narrow, in headless Chrome: no node, no
// pairing. Each shot is an address (its query and hash) and what to wait for before taking it (a selector that must be
// on screen), so a loaded machine is only slower.
//
// Usage: node scripts/e2e/mock-shots.cjs BASE OUT [SET] [PREFIX]
//   BASE    the mock's address, e.g. http://127.0.0.1:8791/ (WebApp/serve.sh 8791)
//   OUT     the folder for the PNGs (PREFIXNAME-WIDTH-THEME.png) and PREFIXSET-titles.txt (each tab's title)
//   SET     which shots: node (default; the node you are on, 2026-11-29), before (the same views on any build), foot,
//           settings (every setting from the page, 2026-11-29: a plain setting set, its receipt)
//           network (the Network page, 2026-11-29)
//           readers (This node › Reading from your devices, each state: 2026-12-02)
//           peer (the pinned peer's card and Sessions' All nodes, 2026-12-02)
//           reader-peer (the reader page's Network with the peer's card, and All nodes: 2026-12-03; BASE a reader build)
//           notice (a tab whose confirmation a reload ended, 2026-12-04)
//           lasting (web_pairing's row, and a browser whose lasting pairing ended, 2026-12-05)
//           first (a first project on a fresh node, 2026-11-29: the lead's three states, a start's needs, the first look's
//           cards, the held card saying what it shows, the restart listing)
//           home (a project's held card left to the home folder's card, 2026-12-05)
//           glance (the one-glance design's mock, 2026-12-05: a project, a row open, every machine; English and Spanish)
//           waits (nothing that waits on the user sits unseen, 2026-12-05: a to-do waiting 12 min and a hold)
//           today (the one-glance slice, 2026-12-05: the real Lead view, a task's card, the roadmap and Network on ?today)
//           sent (what the user sends, as messages, 2026-12-06: `?sent`'s Lead view and Chat, a long one opened, an image
//           pasted into the lead's box and sent, the box grown; each shot says in OUT/sent-width.txt whether the page
//           got wider than the screen); sent-before (the same views on a build before them: ?sent's mock files copied in)
//   PREFIX  put before each file's name, e.g. nodeid- for WebApp/shots
// Chrome: $CHROME, else Google Chrome's or Chromium's usual paths.
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { launch, Protocol, findChrome } = require('./chrome-cdp.cjs');

const [base, out, set = 'node', prefix = ''] = process.argv.slice(2);
if (!base || !out) {
  console.error('usage: node scripts/e2e/mock-shots.cjs BASE OUT [SET]');
  process.exit(64);
}
const chromePath = findChrome({ ...process.env, CHROME: process.env.CHROME || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' });
if (!chromePath) { console.error('no Chrome found: set CHROME'); process.exit(69); }

const WIDTHS = { desktop: { width: 1440, height: 900, deviceScaleFactor: 1, mobile: false }, narrow: { width: 390, height: 844, deviceScaleFactor: 2, mobile: true } };
// The `sent` set's steps. The Lead view's last message in sight; build 7's lines have no bubble.
const SENT_LAST = "[...document.querySelectorAll('.said-msg')].pop()?.scrollIntoView({ block: 'end' })";
const BEFORE_LAST = "[...document.querySelectorAll('.talk .mine')].pop()?.scrollIntoView({ block: 'end' })";
// An image pasted into the lead's box: a picture drawn on a canvas here, as a file on the clipboard.
const PASTE = `(async () => {
  const canvas = document.createElement('canvas');
  canvas.width = 640; canvas.height = 400;
  const g = canvas.getContext('2d');
  g.fillStyle = '#e9eef5'; g.fillRect(0, 0, 640, 400);
  g.fillStyle = '#3b6fd8'; g.fillRect(0, 0, 640, 64);
  g.fillStyle = '#ffffff'; g.fillRect(40, 40, 260, 160); g.fillRect(340, 40, 260, 160);
  g.fillStyle = '#c33'; g.fillRect(40, 230, 560, 6);
  const blob = await new Promise((resolve) => canvas.toBlob(resolve, 'image/png'));
  const data = new DataTransfer();
  data.items.add(new File([blob], 'layout.png', { type: 'image/png' }));
  document.querySelector('.lead-box .composer-input').dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
})()`;
const TYPE = (text) => `(() => { const box = document.querySelector('.lead-box .composer-input'); box.value = ${JSON.stringify(text)}; box.dispatchEvent(new Event('input', { bubbles: true })); return true; })()`;
const TYPE_AND_SEND = (text) => `(() => { ${TYPE(text)}; document.querySelector('.lead-box button.send').click(); return true; })()`;

// name, query, hash, the selector to wait for, and what to do first (an expression run before the shot).
const SETS = {
  load: [
    { name: 'calm', query: '?still', hash: '#/', wait: '.node-room:not([hidden])' },
    { name: 'held', query: '?still&held', hash: '#/node', wait: '.node-identity .node-room-hold:not([hidden])' },
  ],
  node: [
    // A browser that never paired here: the address alone.
    { name: 'not-paired-fresh', query: '', hash: '#/', wait: '.frame-unpaired' },
    { name: 'home', query: '?still', hash: '#/', wait: '.node-id .node-id-name' },
    { name: 'home-es', query: '?still&lang=es', hash: '#/', wait: '.node-id .node-id-name' },
    { name: 'session', query: '?still', hash: '#/s/local:a47e9d05-4f6a-4c1e-9b7d-2e5a8c0d1f3b', wait: '.node-id .node-id-name' },
    { name: 'this-node', query: '?still', hash: '#/node', wait: '.node-identity' },
    { name: 'this-node-es', query: '?still&lang=es', hash: '#/node', wait: '.node-identity' },
    // The same browser after a paired page showed devbox: its memory of the name, said as such.
    { name: 'not-paired', query: '', hash: '#/', wait: '.frame-unpaired' },
    { name: 'not-paired-es', query: '?lang=es', hash: '#/', wait: '.frame-unpaired' },
    { name: 'new-project', query: '?still', hash: '#/new', wait: '.node-title .node-tag' },
    { name: 'new-project-es', query: '?still&lang=es', hash: '#/new', wait: '.node-title .node-tag' },
    { name: 'new-session', query: '?still', hash: '#/sessions/new', wait: '.start-label' },
    { name: 'other-home', query: '?still&node=other', hash: '#/', wait: '.node-id .node-id-name' },
    { name: 'other-new-session', query: '?still&node=other', hash: '#/sessions/new', wait: '.start-label' },
    { name: 'long-name', query: '?still&node=long', hash: '#/new', wait: '.start-label' },
    { name: 'older-node', query: '?still&node=none', hash: '#/', wait: '.node-id' },
  ],
  // Network (2026-11-29): where this browser is, the node, what it can do, what runs where, what to do from here.
  network: [
    // This node and the mock's two other devices (`network.peers`, the seamless design's part 3: links only).
    { name: 'network', query: '?still', hash: '#/network', wait: '.network-peer' },
    { name: 'network-runs', query: '?still', hash: '#/network', wait: '.network-card', scroll: '.network-can' },
    { name: 'network-es', query: '?still&lang=es', hash: '#/network', wait: '.network-peer' },
    // This node's Tailscale status couldn't be read: not known, no list.
    { name: 'network-peers-unknown', query: '?still&peers=unknown', hash: '#/network', wait: '.network-peers-unknown' },
    { name: 'network-older', query: '?still&node=none', hash: '#/network', wait: '.network-card' },
  ],
  // The endpoint's reader page (contract C of the seamless report): BASE serves a reader build with the mock in it
  // (`scripts/endpoint-web-build.sh --out DIR --with-mock`, then `python3 -m http.server` in DIR), where the page is
  // a reader's whatever the address says. A lead's conversation with its questions, the roadmap, a session's chat,
  // Your own sessions, Network, and the node behind the endpoint not running (the mock that never answers).
  reader: [
    { name: 'reader-lead', query: '?still', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead', wait: '.centre-scroll [data-anchor]' },
    { name: 'reader-roadmap', query: '?still', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/roadmap', wait: '.reader-note' },
    { name: 'reader-session', query: '?still', hash: '#/s/local:a47e9d05-4f6a-4c1e-9b7d-2e5a8c0d1f3b', wait: '.session .head' },
    { name: 'reader-sessions', query: '?still', hash: '#/sessions', wait: '.reader-note' },
    { name: 'reader-network', query: '?still', hash: '#/network', wait: '.network-card' },
    { name: 'reader-node-down', query: '?mock&delay=never', hash: '#/', wait: '.frame-reader-down' },
    { name: 'reader-node-down-es', query: '?mock&delay=never&lang=es', hash: '#/', wait: '.frame-reader-down' },
  ],
  // The reader page with the pinned peer (the two-node design's T2b): BASE serves the reader build with the mock, as for
  // `reader`, `?peer=linked`: Network with the peer's card (no pin line: a reader is sent the card alone), and
  // Sessions with All nodes on (the peer's rows, read only).
  'reader-peer': [
    { name: 'reader-peer-network', query: '?still&peer=linked', hash: '#/network', wait: '.network-pinned', scroll: '.network-nodes' },
    { name: 'reader-peer-all-nodes', query: '?still&peer=linked', hash: '#/sessions', wait: '.tc-all-nodes:not([hidden])',
      act: "document.querySelector('.tc-all-switch').click()", after: '.tc-row.remote' },
  ],
  // This node › Reading from your devices (the seamless design's slice 6): each state the node can say, the lines
  // shown where reopening is root's (Read again, Unblock: a click shows the line, nothing is sent).
  readers: [
    { name: 'readers-on', query: '?still', hash: '#/node/readers', wait: '.readers-state[data-state=on]' },
    { name: 'readers-on-es', query: '?still&lang=es', hash: '#/node/readers', wait: '.readers-state[data-state=on]' },
    { name: 'readers-unblock', query: '?still', hash: '#/node/readers', wait: '.readers-state[data-state=on]',
      act: "document.querySelector('.readers-device[data-reads=no] button').click()", after: '.readers-unblock' },
    { name: 'readers-off', query: '?still&readers=off', hash: '#/node/readers', wait: '.readers-state[data-state=off]' },
    { name: 'readers-read-again', query: '?still&readers=off', hash: '#/node/readers', wait: '.readers-state[data-state=off]',
      act: "document.querySelector('.readers-reopen button').click()", after: '.readers-again' },
    { name: 'readers-not-set-up', query: '?still&readers=not-set-up', hash: '#/node/readers', wait: '.readers-state[data-state=not-set-up]' },
    { name: 'readers-operator', query: '?still&readers=operator', hash: '#/node/readers', wait: '.readers-state[data-state=operator]' },
    { name: 'readers-not-exact', query: '?still&readers=not-exact', hash: '#/node/readers', wait: '.readers-state[data-state=not-exact]' },
    { name: 'readers-custody', query: '?still&readers=custody', hash: '#/node/readers', wait: '.readers-state[data-state=custody]' },
    { name: 'readers-retired', query: '?still&readers=retired', hash: '#/node/readers', wait: '.readers-state[data-state=retired]' },
    { name: 'readers-needs-update', query: '?still&readers=needs-update', hash: '#/node/readers', wait: '.readers-state[data-state=needs-update]' },
    { name: 'readers-mac', query: '?still&readers=mac', hash: '#/node/readers', wait: '.readers-state[data-state=mac]' },
  ],
  // The pinned peer (2026-12-02, the two-node design; the mock's `?peer=`): its card linked and down, this node's pin
  // line with no peer yet, what this node still needs, and Sessions with All nodes on (the peer's rows, read only).
  peer: [
    { name: 'peer-linked', query: '?still&peer=linked', hash: '#/network', wait: '.network-pinned', scroll: '.network-nodes' },
    { name: 'peer-two', query: '?still&peer=two', hash: '#/network', wait: '.network-pinned + .network-pinned', scroll: '.network-nodes' },
    { name: 'peer-down', query: '?still&peer=down', hash: '#/network', wait: '.network-pinned.unreachable', scroll: '.network-nodes' },
    { name: 'peer-none', query: '?still&peer=none', hash: '#/network', wait: '.network-pin-line', scroll: '.network-nodes' },
    { name: 'peer-needs', query: '?still&peer=needs', hash: '#/network', wait: '.network-link-needs', scroll: '.network-nodes' },
    { name: 'peer-all-nodes', query: '?still&peer=linked', hash: '#/sessions', wait: '.tc-all-nodes:not([hidden])',
      act: "document.querySelector('.tc-all-switch').click()", after: '.tc-row.remote' },
    { name: 'peer-two-all-nodes', query: '?still&peer=two', hash: '#/sessions', wait: '.tc-all-nodes:not([hidden])',
      act: "document.querySelector('.tc-all-switch').click()", after: '.tc-row.remote' },
    { name: 'peer-all-nodes-es', query: '?still&peer=linked&lang=es', hash: '#/sessions', wait: '.tc-all-nodes:not([hidden])',
      act: "document.querySelector('.tc-all-switch').click()", after: '.tc-row.remote' },
  ],
  // The same views before the node's identity was drawn (any build): waits on the brand only.
  before: [
    { name: 'home', query: '?still', hash: '#/', wait: '.left .brand' },
    { name: 'session', query: '?still', hash: '#/s/local:a47e9d05-4f6a-4c1e-9b7d-2e5a8c0d1f3b', wait: '.left .brand' },
    { name: 'this-node', query: '?still', hash: '#/node', wait: '.left .brand' },
    { name: 'new-project', query: '?still', hash: '#/new', wait: '.left .brand' },
    { name: 'new-session', query: '?still', hash: '#/sessions/new', wait: '.left .brand' },
    { name: 'not-paired', query: '', hash: '#/', wait: '.frame-unpaired' },
  ],
  // Every setting from the page (docs/superpowers/specs/2026-11-29-v2-settings-in-page-design.md). `act`: an expression
  // run once the page shows `wait` (its own promise awaited), then `after`, a selector waited for before the shot.
  settings: [
    // Class (a): max_workers, a guard rail the page sets, changed with Set: the row says the value now and before.
    { name: 'settings-plain-set', query: '?still', hash: '#/settings/local%3Aproject%3AZx3kQ0aVtLmN/team', wait: '.setting[data-key=max_workers]',
      act: `(async () => { const row = () => document.querySelector('.setting[data-key=max_workers]');
        const until = async (find) => { for (let i = 0; i < 100; i += 1) { const found = find(); if (found) return found; await new Promise((r) => setTimeout(r, 20)); } throw new Error('never drawn'); };
        row().querySelector('.setting-change').click();
        const field = await until(() => row().querySelector('.setting-input'));
        field.value = '6'; field.dispatchEvent(new Event('input', { bubbles: true }));
        (await until(() => row().querySelector('.setting-editor .act .button:not(.plain):not(.quiet)'))).click(); })()`,
      after: '.setting[data-key=max_workers] .setting-receipt' },
  ],
  // The cards sessions file for the user (errands, slice 1): a question and a look at text, each in its own frame.
  errands: [
    // The tray sits above the project's view, which scrolls to its newest line: the tray is brought into view first.
    { name: 'errand-cards', query: '?still&errands', hash: '#/', wait: '.errand-card', first: "document.querySelector('.errand-tray').scrollIntoView({ block: 'start' })" },
  ],
  // A tab whose confirmation a reload ended (the user guide's dead end 10, 2026-12-04): its banner, and the line.
  notice: [
    { name: 'confirmation-reloaded', query: '?still&lost=confirmationReloaded', hash: '#/', wait: '.tab-banner:not([hidden])' },
  ],
  // A lasting pairing (`web_pairing lasting`, 2026-12-05): the setting's row in This node's settings, and the banner of a
  // browser whose lasting pairing the node ended (revoked, or turned off).
  lasting: [
    { name: 'lasting-setting', query: '?still', hash: '#/settings', wait: '.setting[data-key=web_pairing]',
      first: "document.querySelector('.setting[data-key=web_pairing]').scrollIntoView({ block: 'center' })" },
    { name: 'lasting-ended', query: '?still&lost=lastingEnded', hash: '#/', wait: '.tab-banner:not([hidden])' },
    // A lasting browser's tab not admitted yet (a node starting): it says it connects by itself, no command.
    { name: 'lasting-connecting', query: '?still&lasting', hash: '#/', wait: '.tab-banner:not([hidden])' },
  ],
  // A first project on a fresh node (the security document's S13, 2026-11-29): only what the page shows.
  // A project's first minutes as the user saw them (2026-12-05, `?seen`): the Lead view's conversation at its default
  // level and at Everything.
  seen: [
    { name: 'seen-lead', query: '?still&seen', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead', wait: '.lead-now' },
    { name: 'seen-lead-all', query: '?still&seen', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead?show=all', wait: '.dial' },
  ],
  first: [
    { name: 'lead-working', query: '?still&first=working', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead', wait: '.lead-now:not([hidden])' },
    { name: 'lead-waiting', query: '?still&first=waiting', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead', wait: '.stop-recovery:not([hidden])' },
    { name: 'lead-failed', query: '?still&first=failed', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead', wait: '.stop-recovery:not([hidden])' },
    // New project's lead form with ~ in the folder, started: what it needs, the command to copy.
    { name: 'start-needs', query: '?still', hash: '#/new', wait: '.start-label',
      act: `(async () => { const until = async (find) => { for (let i = 0; i < 100; i += 1) { const found = find(); if (found) return found; await new Promise((r) => setTimeout(r, 20)); } throw new Error('never drawn'); };
        const field = await until(() => [...document.querySelectorAll('input.answer-input')].find((one) => one.getClientRects().length && /folder/i.test(one.getAttribute('aria-label') || '')));
        field.value = '~/projects/x'; field.dispatchEvent(new Event('input', { bubbles: true }));
        (await until(() => [...document.querySelectorAll('.start-button')].find((one) => one.getClientRects().length && !one.disabled))).click(); })()`,
      after: '.lead-needs' },
    { name: 'first-look-cards', query: '?still&first=cards', hash: '#/p/local%3Aproject%3AF1rstPr0jXyz/lead', wait: '.held-config' },
    { name: 'held-honest', query: '?still&first=honest', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead', wait: '.hc-not-whole',
      first: "document.querySelector('.hc-not-whole')?.scrollIntoView({ block: 'center' })" },
    // After a restart: the card's Show it whole opens the sheet, every item and rule listed.
    { name: 'restart-listing', query: '?still&first=restart', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead', wait: '.held-config',
      act: `(async () => { const until = async (find) => { for (let i = 0; i < 100; i += 1) { const found = find(); if (found) return found; await new Promise((r) => setTimeout(r, 20)); } throw new Error('never drawn'); };
        (await until(() => [...document.querySelectorAll('.held-config .button')].find((one) => one.getClientRects().length && /whole|entera|entero/i.test(one.textContent)))).click(); })()`,
      after: '.hc-rails' },
  ],
  // A project's held card that leaves its held things to the home folder's card (2026-12-05): no Accept on it, the home's
  // card in the project's Needs you, one click away. The same shot on a build before it shows what the user had.
  home: [
    { name: 'home-held', query: '?still&first=home', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead', wait: '.held-config',
      first: "document.querySelector('.held-config')?.scrollIntoView({ block: 'start' })" },
  ],
  // Nothing that waits on the user sits unseen (2026-12-05, `?first=waits`): the lead's to-do waiting 12 min first, the
  // hold that stops the project said as its state (header, briefing's first sentence, left row), the blocked task naming
  // the to-do; in Spanish too.
  'lead-state': [
    ...['working', 'blockedaudit', 'afterrestart', 'limit', 'changedlogin', 'failed-without-cards', 'asking-without-cards', 'waits', 'clear'].map((state) => ({
      name: 'lead-state-' + state, query: '?still&first=' + state, hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead',
      wait: ({ working: '.lead-now.live', clear: '.centre-head .big:not(.asked)', blockedaudit: '.card.todo-card', afterrestart: '.quiet-block:not([hidden])' })[state] || '.stop-recovery:not([hidden])',
    })),
  ],
  waits: [
    { name: 'waits-lead', query: '?still&first=waits', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead', wait: '.card.todo-card' },
    { name: 'waits-blocked-card', query: '?still&first=waits', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead?task=submit-docs', wait: '.card.todo-card' },
    { name: 'waits-lead-es', query: '?still&first=waits&lang=es', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead', wait: '.card.todo-card' },
  ],
  // One glance (DESIGN-one-glance.md, 2026-12-05): the project, one row open to its detail, every machine; in Spanish too.
  glance: [
    { name: 'glance-project', query: '?still&glance', hash: '#/glance/local%3Aproject%3AGl4nceSh0p01', wait: '.gl-page' },
    { name: 'glance-project-open', query: '?still&glance', hash: '#/glance/local%3Aproject%3AGl4nceSh0p01?open=image-resize', wait: '.gl-detail',
      act: "document.querySelector('.gl-detail [data-act=stop]').click()", after: '.gl-said:not(:empty)', first: "document.querySelector('.gl-item.open').scrollIntoView({ block: 'start' })" },
    { name: 'glance-node', query: '?still&glance', hash: '#/glance', wait: '.gl-machines' },
    { name: 'glance-node-projects', query: '?still&glance', hash: '#/glance', wait: '.gl-machines', scroll: '.gl-machines-section' },
    { name: 'glance-project-es', query: '?still&glance&lang=es', hash: '#/glance/local%3Aproject%3AGl4nceSh0p01', wait: '.gl-page' },
    { name: 'glance-node-es', query: '?still&glance&lang=es', hash: '#/glance', wait: '.gl-machines' },
  ],
  // The one-glance slice on the real views (2026-12-05, `?today`): the Lead view, a held task's card, the blocked task's
  // card, the roadmap and Network; the Lead view in Spanish. The same set on the build before is the "before".
  today: [
    { name: 'today-lead', query: '?still&today', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead', wait: '.lead-now' },
    { name: 'today-held-card', query: '?still&today', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead?task=old-browsers', wait: '.lead-now' },
    { name: 'today-blocked-card', query: '?still&today', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead?task=payment-webhooks', wait: '.lead-now' },
    { name: 'today-roadmap', query: '?still&today', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/roadmap', wait: '.lead-now' },
    { name: 'today-network', query: '?still&today', hash: '#/network', wait: '.network-card' },
    { name: 'today-lead-es', query: '?still&today&lang=es', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead', wait: '.lead-now' },
  ],
  // What sessions show the user (slice 1a): the tray, its header the node's, each item's line the node's.
  shows: [
    { name: 'show-tray', query: '?still&shows', hash: '#/', wait: '.show-item', first: "document.querySelector('.show-tray').scrollIntoView({ block: 'start' })" },
    // A label of combining marks (round seven's finding 5): the node's line whole, the role and the warning there.
    { name: 'show-tray-label', query: '?still&shows', hash: '#/', wait: '.show-item',
      // The item alone, wherever it is in the tray: its own rectangle.
      clip: `(() => { const box = document.querySelector('[data-show="local:show:3c4d5e6f-7a8b-4c9d-8e0f-1a2b3c4d5e6f"]').getBoundingClientRect();
        return { x: box.left, y: box.top, width: box.width, height: box.height, scale: 1 }; })()` },
  ],
  // What the user sends, as messages (2026-12-06, `?sent`): the Lead view (a read message, a long one folded, one with a
  // list, code and a table not read yet), the long one opened, an image pasted into the lead's box and sent, the box
  // grown with a long draft and an image waiting; a session's Chat with the same and a screenshot it was sent.
  sent: [
    { name: 'sent-lead', query: '?still&sent', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead?show=all', wait: '.said-msg .sent-msg',
      first: SENT_LAST },
    { name: 'sent-lead-long', query: '?still&sent', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead?show=all', wait: '.said-msg .sent-msg.folded',
      first: "document.querySelector('.sent-msg.folded').scrollIntoView({ block: 'start' })" },
    { name: 'sent-lead-long-open', query: '?still&sent', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead?show=all', wait: '.said-msg .sent-msg.folded',
      act: "document.querySelector('.sent-msg.folded .sent-more').click()", after: '.sent-more[aria-expanded=true]',
      first: "document.querySelector('.sent-more[aria-expanded=true]').closest('.sent-msg').scrollIntoView({ block: 'end' })" },
    // The message with a table opened: at 390 px its table scrolls inside its own region.
    { name: 'sent-lead-table-open', query: '?still&sent', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead?show=all', wait: '.said-msg .sent-msg',
      act: "(() => { const more = [...document.querySelectorAll('.said-msg')].pop().querySelector('.sent-more'); if (!more.hidden) more.click(); return true; })()",
      after: '.said-msg .table', first: SENT_LAST },
    { name: 'sent-lead-image', query: '?still&sent', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead?show=all', wait: '.lead-box .composer-attach',
      act: `${PASTE}.then(() => true)`, after: '.composer-lead .attached-item:not(.sending) .attached-thumb',
      then: TYPE_AND_SEND('This is the layout I mean: the cards overlap the header.'), thenAfter: '.said-msg .sent-images:not([hidden]) .attached-thumb',
      // Once the node's answer has drawn its footer (the view's own scroll after a send has run by then).
      first: `new Promise((resolve) => setTimeout(resolve, 600)).then(() => ${SENT_LAST})` },
    { name: 'sent-lead-composer', query: '?still&sent', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead?show=all', wait: '.lead-box .composer-attach',
      act: `${PASTE}.then(() => true)`, after: '.composer-lead .attached-item:not(.sending) .attached-thumb',
      then: TYPE(Array.from({ length: 30 }, (_, i) => `Line ${i + 1}: a long message grows the box to about 40% of the screen, then it scrolls.`).join('\n')), thenAfter: '.composer-lead .composer-input' },
    { name: 'sent-chat', query: '?still&sent', hash: '#/s/local:a47e9d05-4f6a-4c1e-9b7d-2e5a8c0d1f3b', wait: '.chat-row.prompt .sent-msg' },
    { name: 'sent-chat-image', query: '?still&sent', hash: '#/s/local:a47e9d05-4f6a-4c1e-9b7d-2e5a8c0d1f3b', wait: '.chat-row.prompt .sent-images:not([hidden])',
      first: "document.querySelector('.chat-row.prompt .sent-images:not([hidden])').closest('.chat-row').scrollIntoView({ block: 'center' })" },
  ],
  // The same views on a build before 2026-12-06 (its WebApp with ?sent's mock.js and app.js copied in).
  'sent-before': [
    { name: 'sent-lead', query: '?still&sent', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead?show=all', wait: '.talk .mine', first: BEFORE_LAST },
    { name: 'sent-lead-long', query: '?still&sent', hash: '#/p/local%3Aproject%3AZx3kQ0aVtLmN/lead?show=all', wait: '.talk .mine',
      first: "[...document.querySelectorAll('.talk .mine')].find((el) => el.innerText.length > 1500)?.scrollIntoView({ block: 'start' })" },
    { name: 'sent-chat', query: '?still&sent', hash: '#/s/local:a47e9d05-4f6a-4c1e-9b7d-2e5a8c0d1f3b', wait: '.chat-row.prompt .bubble' },
    { name: 'sent-chat-image', query: '?still&sent', hash: '#/s/local:a47e9d05-4f6a-4c1e-9b7d-2e5a8c0d1f3b', wait: '.chat-row.prompt .row-images:not([hidden])',
      first: "document.querySelector('.chat-row.prompt .row-images:not([hidden])').closest('.chat-row').scrollIntoView({ block: 'center' })" },
  ],
  foot: [
    // The left column from its places down: Your own sessions, This node, Settings, the summary, the acting row.
    { name: 'foot', query: '?still', hash: '#/', wait: '.left-summary', drawer: true,
      clip: `(() => { const nav = document.querySelector('nav.left').getBoundingClientRect();
        const top = document.querySelector('.left [data-place=ownSessions]').getBoundingClientRect().top - 12;
        return { x: nav.left, y: top, width: nav.width, height: nav.bottom - top, scale: 1 }; })()` },
  ],
};

async function main() {
  fs.mkdirSync(out, { recursive: true });
  // Chrome's profile in a scratch folder of its own, never in OUT (the repository's shots): $CHROME_SCRATCH, else a new
  // folder in the system's temporary one, removed with the profile on every way out.
  if (!process.env.CHROME_SCRATCH) fs.mkdirSync(os.tmpdir(), { recursive: true });
  const scratch = process.env.CHROME_SCRATCH || fs.mkdtempSync(path.join(os.tmpdir(), 'mock-shots-'));
  if (!process.env.CHROME_SCRATCH) process.once('exit', () => { try { fs.rmSync(scratch, { recursive: true, force: true }); } catch { /* gone */ } });
  const chrome = await launch(chromePath, scratch);
  const titles = [];
  try {
    const protocol = new Protocol(chrome.endpoint);
    await protocol.opened;
    const page = await protocol.tab(out);
    // A first load to warm the server and the browser: the shots' own loads then wait only on the page.
    await page.send('Page.navigate', { url: base });
    await page.until('document.readyState === "complete"', 15000);
    for (const shot of SETS[set]) {
      for (const [widthName, metrics] of Object.entries(WIDTHS)) {
        await page.send('Emulation.setDeviceMetricsOverride', metrics);
        for (const theme of ['light', 'dark']) {
          await page.send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: theme }] });
          // A fresh load each time: the hash alone doesn't reload a page whose query changed. WebApp/serve.sh's Python
          // server can drop a request of a cold burst (the page asks ~70 modules at once): a load that never draws is
          // tried again, twice at most.
          let seen = null;
          for (let attempt = 0; attempt < 3 && !seen; attempt++) {
            await page.send('Page.navigate', { url: 'about:blank' });
            await page.send('Page.navigate', { url: `${base}${shot.query}${shot.hash}` });
            seen = await page.until(`(() => { const el = document.querySelector(${JSON.stringify(shot.wait)}); return !!el && el.getClientRects().length > 0 || (!!el && ${widthName === 'narrow'}); })()`, 15000);
          }
          if (!seen) console.error(`${shot.name} ${widthName} ${theme}: ${shot.wait} never showed`);
          if (shot.act) {
            await page.evaluate(shot.act);
            if (shot.after && !await page.until(`!!document.querySelector(${JSON.stringify(shot.after)})`, 15000)) {
              console.error(`${shot.name} ${widthName} ${theme}: ${shot.after} never showed`);
            }
          }
          if (shot.then) {
            await page.evaluate(shot.then);
            if (shot.thenAfter && !await page.until(`!!document.querySelector(${JSON.stringify(shot.thenAfter)})`, 15000)) {
              console.error(`${shot.name} ${widthName} ${theme}: ${shot.thenAfter} never showed`);
            }
          }
          if (shot.drawer && widthName === 'narrow') await page.evaluate("document.getElementById('app').dataset.drawer = 'left'");
          if (shot.first) await page.evaluate(shot.first);
          // A part lower on the page scrolled to the top of its pane (`scroll`: its selector).
          if (shot.scroll) await page.evaluate(`document.querySelector(${JSON.stringify(shot.scroll)})?.scrollIntoView({ block: 'start' })`);
          // Fonts and the drawer's slide settle (a frame or two).
          await page.evaluate('new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => setTimeout(resolve, 350))))');
          const file = `${prefix}${shot.name}-${widthName}-${theme}`;
          if (shot.clip) {
            const { data } = await page.send('Page.captureScreenshot', { format: 'png', clip: await page.evaluate(shot.clip), captureBeyondViewport: true });
            fs.writeFileSync(path.join(out, `${file}.png`), Buffer.from(data, 'base64'));
          } else await page.shot(file);
          // Whether anything made the page wider than the screen (a table, a long line): it scrolls inside its own region.
          if (set.startsWith('sent')) {
            const wide = await page.evaluate('document.documentElement.scrollWidth - window.innerWidth');
            fs.appendFileSync(path.join(out, `${prefix}${set}-width.txt`), `${file}: page wider than the screen by ${wide} px\n`);
          }
          if (widthName === 'desktop' && theme === 'light') titles.push(`${shot.name}: ${await page.evaluate('document.title')}`);
        }
      }
    }
    fs.writeFileSync(path.join(out, `${prefix}${set}-titles.txt`), titles.join('\n') + '\n');
    console.log(titles.join('\n'));
    if (page.consoleErrors.length) console.error('console errors:\n' + page.consoleErrors.join('\n'));
  } finally {
    await chrome.close();
  }
}
main().catch((error) => { console.error(error); process.exit(1); });
