// The page's copyable commands quote what they name (the round-four re-check of the first-visible branch, its third
// item: the prompt audit's command copied a raw folder, so `Client Work` gave two arguments and a name holding `$(…)`
// could run as shell syntax when pasted). One quoting function, actions.js's `shellWord`, writes byte for byte what the
// node's `ShellWord.quote` writes: both sides' tests read the same vectors, Tests/Fixtures/shell-words.json (the Swift
// test also has bash and zsh read each word back). And no command the page builds puts a value into it raw: every
// interpolation in a `vibeswitcher …` template, and every word of a command built as a list (`['vibeswitcher', …]` and
// each push onto it), is one whole `shellWord(…)` call or a plain string, or is listed below with why it can't hold a
// shell character.
// Run: node --test WebApp/tests/
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..');
globalThis.localStorage ??= { getItem: () => null, setItem() {}, removeItem() {} };
const { shellWord } = await import('../js/actions.js');

test('shellWord writes each shared vector byte for byte as the node’s ShellWord.quote does', () => {
  const { cases } = JSON.parse(readFileSync(join(root, '..', 'Tests', 'Fixtures', 'shell-words.json'), 'utf8'));
  assert.ok(cases.length >= 20 && cases.some((one) => one.home) && cases.some((one) => one.word.startsWith("$'")));
  for (const one of cases) assert.equal(shellWord(one.text, one.home || null), one.word, JSON.stringify(one.text));
  // The cases the review named, as one printable line each.
  assert.equal(shellWord('Client Work'), "'Client Work'");
  for (const name of ['x$(touch ran)', "it's", 'line\nbreak']) {
    const word = shellWord(name);
    assert.ok(word.startsWith("'") || word.startsWith("$'"), word);
    assert.ok(!word.includes('\n'), word);
  }
});

// Interpolations in a page command that are no path and hold no shell character: the file, the expression, and why.
const EXEMPT = [
  ['js/actions.js', 'sessionWord(session)', 'sessionWord always returns shellWord(...)'],
  ['js/actions.js', 'word', 'sessionWord(session), which always returns shellWord(...)'],
  ['js/actions.js', 'pause.flag', 'a fixed flag from PAUSES'],
  ['js/actions.js', "said ? ` --goal ${shellWord(said)}` : ''", 'a fixed flag, its value through shellWord (checked inside)'],
  ['js/actions.js', "where ? ` --in ${shellWord(where)}` : ''", 'a fixed flag, its value through shellWord (checked inside)'],
  ['js/actions.js', "chosen ? ` --model ${shellWord(chosen)}` : ''", 'a fixed flag, its value through shellWord (checked inside)'],
  ['js/actions.js', 'how', 'a fixed --agent flag, or --preset and shellWord(preset.name)'],
  ['js/views/drive.js', 'chosen + 1', 'an option’s number'],
  ['js/views/drive.js', 'typed', 'empty, or a space and shellWord(words)'],
  ['js/actions.js', 'op', 'add, edit or remove: presetLine’s own operations'],
  ['js/actions.js', "kind === 'shell' ? '--shell' : '--claude'", 'one of two fixed flags'],
  ['js/actions.js', "form.keepShell ? '--keep-shell' : '--no-keep-shell'", 'one of two fixed flags'],
  ['js/actions.js', "path.startsWith('~/') ? '~/' + shellWord(path.slice(2)) : shellWord(path)", 'a path as typed: ~/ left for the shell, the rest one shellWord'],
];

// The code of `file`, comments left out (a line that starts with //).
const code = (file) => readFileSync(join(root, file), 'utf8').split('\n').map((line) => (line.trim().startsWith('//') ? '' : line)).join('\n');

// The template literal whose opening backtick is at `at`: each top-level `${…}`'s expression, and where it ends.
function template(src, at) {
  const parts = [];
  let index = at + 1;
  while (index < src.length && src[index] !== '`') {
    if (src[index] === '\\') { index += 2; continue; }
    if (src[index] === '$' && src[index + 1] === '{') {
      let depth = 1, k = index + 2;
      while (k < src.length && depth) {
        if (src[k] === '`') { k = template(src, k).end + 1; continue; }
        if (src[k] === "'" || src[k] === '"') {
          const quote = src[k++];
          while (k < src.length && src[k] !== quote) k += src[k] === '\\' ? 2 : 1;
          k++;
          continue;
        }
        if (src[k] === '{') depth++;
        if (src[k] === '}') depth--;
        k++;
      }
      parts.push(src.slice(index + 2, k - 1));
      index = k;
      continue;
    }
    index++;
  }
  return { parts, end: index };
}

// Each expression put raw into a `vibeswitcher …` command in `src` (file `file`): not through shellWord and not
// exempt, a nested template's own interpolations checked too.
export function rawInterpolations(file, src) {
  const found = [];
  const exempt = (expression) => EXEMPT.some(([where, what]) => where === file && what === expression);
  // An expression is fine when it is one shellWord(…) call and nothing else (not `shellWord(a) + b`), a string literal,
  // or listed; else it is raw, and a template inside it is checked in turn.
  const check = (expressions) => {
    for (const expression of expressions) {
      const trimmed = expression.trim();
      if (oneShellWord(trimmed) || literal(trimmed)) continue;
      if (!exempt(trimmed)) found.push(`${file}: ${trimmed}`);
      for (let k = 0; k < trimmed.length; k++) if (trimmed[k] === '`') { const inner = template(trimmed, k); check(inner.parts); k = inner.end; }
    }
  };
  const command = /\\?`vibeswitcher(?=[ `])/g;
  let match;
  while ((match = command.exec(src))) check(template(src, match.index + match[0].length - '`vibeswitcher'.length).parts);
  // A command built as a list of words: `const words = ['vibeswitcher', …]`, each element and every `words.push(…)`
  // argument in the file held to the same rule.
  const list = /\b(?:const|let)\s+([A-Za-z_$][\w$]*)\s*=\s*\[\s*'vibeswitcher'/g;
  const seen = new Set();
  while ((match = list.exec(src))) {
    const open = src.indexOf('[', match.index);
    check(splitTop(src.slice(open + 1, closing(src, open))));
    const pushes = new RegExp(`\\b${match[1].replace(/\$/g, '\\$')}\\.push\\(`, 'g');
    let push;
    while ((push = pushes.exec(src))) {
      const at = push.index + push[0].length - 1;
      if (seen.has(at)) continue;
      seen.add(at);
      check(splitTop(src.slice(at + 1, closing(src, at))));
    }
  }
  return found;
}

// Where the bracket at `open` closes (skipping strings and templates), in `src`.
function closing(src, open) {
  const pairs = { '(': ')', '[': ']', '{': '}' };
  const stack = [pairs[src[open]]];
  let k = open + 1;
  while (k < src.length && stack.length) {
    const c = src[k];
    if (c === '`') { k = template(src, k).end + 1; continue; }
    if (c === "'" || c === '"') { k++; while (k < src.length && src[k] !== c) k += src[k] === '\\' ? 2 : 1; k++; continue; }
    if (pairs[c]) stack.push(pairs[c]);
    else if (c === stack.at(-1)) stack.pop();
    k++;
  }
  return k - 1;
}

// `text` split at its top-level commas.
function splitTop(text) {
  const parts = [];
  let start = 0, k = 0;
  while (k < text.length) {
    const c = text[k];
    if ('([{'.includes(c) || c === '`' || c === "'" || c === '"') {
      k = c === '`' ? template(text, k).end + 1 : '([{'.includes(c) ? closing(text, k) + 1 : (() => { let j = k + 1; while (j < text.length && text[j] !== c) j += text[j] === '\\' ? 2 : 1; return j + 1; })();
      continue;
    }
    if (c === ',') { parts.push(text.slice(start, k)); start = k + 1; }
    k++;
  }
  if (text.slice(start).trim()) parts.push(text.slice(start));
  return parts;
}

// One shellWord(…) call, the whole expression.
const oneShellWord = (expression) => expression.startsWith('shellWord(') && closing(expression, 'shellWord'.length) === expression.length - 1;

// A plain string literal, no interpolation.
const literal = (expression) => /^'[^'\\]*'$/.test(expression) || /^"[^"\\]*"$/.test(expression);

test('no command the page offers puts a value into it raw: every interpolation goes through shellWord or is listed with why', () => {
  const files = ['app.js', ...readdirSync(join(root, 'js'), { recursive: true }).filter((name) => name.endsWith('.js')).map((name) => join('js', name))];
  const found = files.flatMap((file) => rawInterpolations(file, code(file)));
  assert.deepEqual(found, []);
  // The rule catches the review's case, and a nested one.
  assert.deepEqual(rawInterpolations('js/x.js', 'copyLine(`vibeswitcher prompt-audit ${audit.folder} snooze`)'), ['js/x.js: audit.folder']);
  assert.deepEqual(rawInterpolations('js/x.js', "`vibeswitcher lead ${shellWord(f)}${g ? ` --goal ${g}` : ''}`"), ["js/x.js: g ? ` --goal ${g}` : ''", 'js/x.js: g']);
  // Only a whole shellWord(…) call: not one with something after it (the blind check of round five).
  assert.deepEqual(rawInterpolations('js/x.js', '`vibeswitcher lead ${shellWord(a) + b}`'), ['js/x.js: shellWord(a) + b']);
  assert.deepEqual(rawInterpolations('js/x.js', '`vibeswitcher lead ${shellWord(`${a}=${b}`)}`'), [], 'what a shellWord call quotes is quoted');
  // A command built as a list of words: its elements and every push onto it.
  assert.deepEqual(rawInterpolations('js/x.js', "const words = ['vibeswitcher', 'set', root];\nwords.push('--folder', shellWord(f));\nwords.push(folder, shellWord(a) + b);"),
    ['js/x.js: root', 'js/x.js: folder', 'js/x.js: shellWord(a) + b']);
  // A listing that matches nothing is stale.
  const used = new Set(files.flatMap((file) => { const src = code(file); return EXEMPT.filter(([where, what]) => where === file && src.includes(what)).map(([where, what]) => where + what); }));
  assert.deepEqual(EXEMPT.filter(([where, what]) => !used.has(where + what)).map(([where, what]) => `${where}: ${what}`), []);
});

test('UI-H1: adversarial paste-breakout and shell metacharacters are quoted across all command builders', async () => {
  const { installDom, findAll } = await import('./fakedom.test.mjs');
  installDom();
  const actions = await import('../js/actions.js');
  const { pluginFacts } = await import('../js/plugincard.js');
  const { setLine } = await import('../js/settings.js');
  const { terminalLine } = await import('../js/errandcards.js');
  const { questionCard } = await import('../js/views/cards.js');
  const { draftBox } = await import('../js/views/drive.js');

  const hostile = ['\x1b[201~\x03id\r', '$(id)', ';id', '`id`', '"quoted"'];
  const assertSafeLine = (line, label) => {
    assert.ok(typeof line === 'string' && line.startsWith('vibeswitcher '), label);
    assert.ok(!/[\x00-\x1f\x7f]/.test(line), `${label}: raw control char in ${JSON.stringify(line)}`);
  };

  for (const payload of hostile) {
    // actions.js: sessionWord, renameLine, pauseLine, endLine, resumeLine
    const hosted = { id: `local:${payload}`, hosted: true, name: 'old' };
    assertSafeLine(actions.renameLine(hosted, 'new'), `renameLine(${payload})`);
    assertSafeLine(actions.pauseLine(hosted, 'hour'), `pauseLine(${payload})`);
    assertSafeLine(actions.endLine(hosted), `endLine(${payload})`);
    assertSafeLine(actions.resumeLine({ session: `local:${payload}`, conversation: 'conv-1' }), `resumeLine(${payload})`);
    assert.equal(actions.sessionWord(hosted), shellWord(actions.sessionShort(hosted.id)));

    // plugincard.js: short and action.word
    const facts = pluginFacts({ id: `local:card:${payload}`, plugin: { actions: [{ word: payload, label: 'Run', short: 'run' }] } });
    assertSafeLine(facts.actions[0].line, `pluginFacts(${payload})`);
    assert.equal(facts.actions[0].line, `vibeswitcher answer ${shellWord(payload.slice(0, 8))} ${shellWord(payload)}`);

    // settings.js: setting.key and value
    const settingCmd = setLine({ key: payload, scope: 'node' }, payload, null);
    assertSafeLine(settingCmd, `setLine(${payload})`);
    assert.equal(settingCmd, `vibeswitcher set ${shellWord(payload)} ${shellWord(payload)}`);

    // errandcards.js: terminalLine
    const errandCmd = terminalLine(payload);
    assertSafeLine(errandCmd, `terminalLine(${payload})`);
    assert.equal(errandCmd, `vibeswitcher errand answer ${shellWord(payload)}`);

    // cards.js: read-only question card option + card id + hold timer
    const app = {
      store: {
        state: { acting: new Map(), boards: new Map(), draftRefused: new Map(), node: { web: { acts: { level: 'off' } } } },
        can: () => false,
        acts: () => false,
        draftOf: () => null,
        cardKey: (id) => id,
      },
      ui: { state: { route: null } },
    };
    const card = {
      id: `local:card:${payload}`,
      kind: 'question',
      project: 'p1',
      open: true,
      at: new Date().toISOString(),
      question: {
        text: 'Pick one?',
        options: [payload],
        priority: 'important',
        proposal: payload,
        decideBy: new Date(Date.now() + 60000).toISOString(),
        state: 'open',
      },
    };
    const rendered = questionCard(app, card);
    const codes = findAll(rendered.el, (n) => n.tagName === 'CODE').map((n) => n.textContent);
    assert.equal(codes.length, 2, `cards.js codes for ${payload}`);
    for (const c of codes) assertSafeLine(c, `cards.js(${payload})`);
    assert.equal(codes[0], `vibeswitcher answer ${shellWord(payload.slice(0, 8))} ${shellWord(payload)}`);
    assert.equal(codes[1], `vibeswitcher hold ${shellWord(payload.slice(0, 8))}`);
    rendered.dispose();

    // drive.js: draftBox command
    const driveApp = {
      store: {
        state: { acting: new Map(), sessionDraftRefused: new Map() },
        can: () => false,
        acts: () => false,
        sessionDraftOf: () => ({ text: 'hi' }),
        sessionDraft() {},
      },
    };
    const box = draftBox(driveApp, { edit() {} });
    box.update({ id: `local:${payload}`, agent: 'claude', hosted: true });
    const driveCodes = findAll(box.el, (n) => n.tagName === 'CODE').map((n) => n.textContent);
    assert.equal(driveCodes.length, 1);
    assertSafeLine(driveCodes[0], `drive.js(${payload})`);
    assert.equal(driveCodes[0], `vibeswitcher send ${shellWord(payload.slice(0, 8))}`);
  }
});
