// The one next step as This node's banner shows it (js/nextstep.js, views/node.js nextBanner; the node value's `next`,
// the server's NextStep): the line `vibeswitcher doctor --next` and `status` say, its command whole and its reason, in
// English (the node's own words) and in Spanish (the page's, by the step's kind and values), with no placeholder.
// Drawn on tests/fakedom.test.mjs's stand-in DOM. Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { installDom, find, findAll, byClass } from './fakedom.test.mjs';

installDom();
const { setLanguage, TABLES } = await import('../js/i18n.js');
const { nextFacts } = await import('../js/nextstep.js');
const { nextBanner } = await import('../js/views/node.js');

const b = 'b'.repeat(40);
const vectors = JSON.parse(readFileSync(new URL('../wire/vectors.json', import.meta.url), 'utf8'));
const vectorNext = vectors['snapshot.node'].entries[0].value.next;
const PLACEHOLDER = /\b(COMMIT|CARD|FOLDER|TEXT|WORD)\b|<[^>]*>|\{[a-zA-Z]+\}|undefined|null/;

// As the server sends them (Sources/VibeNode/Start/NextStep.swift; NextStepTests has each state's line).
const steps = {
  held: { kind: 'held', command: 'vibeswitcher config accept local:card:held-1',
    reason: "the builds folder (/home/someone/.vibeswitcher/v2/builds) has a change you haven't accepted, so no update or switch runs until you do",
    values: { card: 'local:card:held-1', folder: '/home/someone/.vibeswitcher/v2/builds', builds: '1', others: '0' } },
  question: { kind: 'question', command: 'vibeswitcher answer local:card:q-1 yes', reason: "app's lead waits on your answer to “Ship it now?”",
    values: { card: 'local:card:q-1', project: 'app', question: 'Ship it now?' } },
  offerWaits: { kind: 'offerWaits', command: `vibeswitcher update ${b}`, reason: 'bbbbbbbbbbbb is a tip you pushed to v2; run it once ttypts4 has ended',
    values: { commit: b, teams: 'ttypts4 (Worker · fix-login)' } },
  hop: { kind: 'hop', command: `vibeswitcher update ${b}`, reason: 'the installed build’s installer doesn’t accept it', values: { hop: b, commit: '0123456789abcdef0123456789abcdef01234567' } },
  runbook: { kind: 'runbook', command: 'https://github.com/example/vibeswitcher/blob/v2/docs/process/v2-server-runbook.md', reason: 'the runbook’s 2c is the route', values: { commit: b, section: '2c' } },
  install: { kind: 'install', command: `cd /home/someone/src/vs && /usr/bin/env -i HOME=/home/someone PATH=/usr/bin:/bin /bin/bash /home/someone/src/vs/scripts/install-node.sh ${b}`,
    reason: 'no build is installed', values: { commit: b, folder: '/home/someone/src/vs', builds: '/home/someone/.vibeswitcher/v2/builds' } },
  clone: { kind: 'clone', command: 'git clone --branch v2 https://github.com/example/vibeswitcher.git /home/someone/vibeswitcher-v2', reason: 'no build, no checkout',
    values: { folder: '/home/someone/vibeswitcher-v2', builds: '/home/someone/.vibeswitcher/v2/builds' } },
  prerequisite: { kind: 'prerequisite', command: 'xcode-select --install', reason: "the node needs git, which isn't installed", values: { name: 'git', more: '0' } },
  start: { kind: 'start', command: 'vibeswitcher start', reason: "the node isn't running", values: {} },
  unlock: { kind: 'unlock', command: `/home/someone/.vibeswitcher/v2/builds/${b}/bin/vibeswitcher start`, reason: 'launchd started the job', values: { commit: b } },
  offer: vectorNext,
  nothing: { kind: 'nothing', reason: 'build aaaaaaaaaaaa runs; nothing waits on you', values: { build: 'a'.repeat(40), checkedAt: '2026-12-03T10:00:00.000Z' } },
};

test('the banner says the node\'s own line in English: its command whole, its reason as the node says it', () => {
  setLanguage('en');
  for (const [kind, step] of Object.entries(steps)) {
    const facts = nextFacts(step);
    assert.equal(facts.reason, step.reason, kind);
    assert.equal(facts.command, step.command ?? null, kind);
    const el = nextBanner(step);
    assert.ok(el.textContent.includes(step.reason), kind);
    if (step.command) {
      assert.equal(find(el, byClass('node-next-command')).textContent, step.command, kind);
      assert.equal(facts.tone, 'needs-you', kind);
    } else {
      assert.equal(findAll(el, byClass('node-next-command')).length, 0, kind);
      assert.match(el.textContent, /^Nothing to do\./);
    }
  }
  // The vectors' step, the server's own value: a newer build free to install.
  assert.equal(nextFacts(vectorNext).command, `vibeswitcher update ${b}`);
});

test('in Spanish the reason is the page\'s, by the step\'s kind and values; the command is the same line', () => {
  setLanguage('es');
  for (const [kind, step] of Object.entries(steps)) {
    const facts = nextFacts(step);
    assert.equal(facts.command, step.command ?? null, kind);
    assert.notEqual(facts.reason, step.reason, `${kind}: still the node's English`);
    assert.doesNotMatch(facts.reason, PLACEHOLDER, kind);
    assert.doesNotMatch(facts.head, PLACEHOLDER, kind);
  }
  assert.match(nextFacts(steps.held).reason, /^La carpeta de versiones \(\/home\/someone\/\.vibeswitcher\/v2\/builds\) tiene un cambio/);
  assert.match(nextFacts(steps.question).reason, /^El líder de app espera tu respuesta a «Ship it now\?»/);
  assert.match(nextFacts(steps.offerWaits).reason, /^bbbbbbbbbbbb es una punta que subiste a v2; ejecútalo cuando terminen ttypts4/);
  assert.equal(nextBanner(steps.held).textContent.startsWith('Siguiente paso:'), true);
  assert.match(nextBanner(steps.nothing).textContent, /^Nada que hacer\./);
  setLanguage('en');
});

test('every kind has its words in both languages, and a node that sends no step shows no banner', () => {
  for (const key of ['nsNext', 'nsNothing', 'nsCopy', 'nsPrerequisite', 'nsClone', 'nsInstall', 'nsStart', 'nsUnlock', 'nsHop', 'nsRunbook', 'nsHeldBuilds', 'nsHeld', 'nsQuestion', 'nsOfferWaits', 'nsOffer']) {
    assert.ok(TABLES.en[key] && TABLES.es[key], key);
  }
  assert.equal(nextFacts(undefined), null);
  assert.equal(nextFacts({ kind: 'something new', reason: 'x' }), null);
  assert.equal(nextBanner(null), null);
});
