// scripts/e2e/v2-ready.sh's reader: the manifest (scripts/e2e/v2-ready.tsv), the tests the sources hold, and the run's
// results folded into one line per bar line (the readiness report's section 5 designs it). Node only, nothing
// installed.
//
//   check MANIFEST REPO                      exit 0 when the manifest is sound, else 1 with one line per fault: each
//                                            filter of a works or untested line matches a Swift Testing test in REPO's
//                                            Tests/ (each alternative of a `(a|b)` group on its own), each web file is
//                                            in WebApp/tests/, a not built line names no test that exists (the manifest
//                                            would lag the code), every line not works says its contract or stamp.
//   plan MANIFEST PLATFORM REPO              the run's `swift test --filter` (one regex) on line 1, empty when none.
//   fold MANIFEST PLATFORM REPO EVENTS CONSOLE BENCH   the lines and the count; exit 0 only when every line is pass,
//                                            dropped or deferred. EVENTS is Swift Testing's event stream of the run,
//                                            CONSOLE its console (the web tests' WEB TEST FAILED lines), BENCH the web
//                                            bench's result file (scripts/web-bench.sh), each "-" when there is none.
//   tests REPO                               every Swift Testing test the sources hold, one ID a line (Module.Suite/name).
//
// PLATFORM is linux or mac. The manifest is tab-separated, one row per bar line, `#` lines and blank lines aside:
//   id  words  state  linux  mac  web  note
// - state: works, untested, not built, deferred (to phase 2, with the user's stamp), dropped (with the stamp).
// - linux, mac: Swift filters run on that platform's run, separated by spaces, "-" for none: `Suite`, `Suite/test`, or
//   `Suite/(test1|test2)`. In mac, `walk` stands for the Mac walk's test of this line (B7: a test of
//   MacAcceptanceWalkTests named after the line, `b04New` for B04): until one exists the line prints `not built` there.
// - web: WebApp/tests/ files, "-" for none. They run on both platforms.
// - note: the contract or decision stamp (needed when the state isn't works), and anything the line says beside.
// A line with no filter for this platform, no walk and no web file is the other platform's: `skip`.
'use strict';
const fs = require('fs');
const path = require('path');

const STATES = ['works', 'untested', 'not built', 'deferred', 'dropped'];
// The Mac walk (B7): one test a bar line, named by it (b01Status for B01, b07a… for B07a).
const WALK_SUITE = 'MacAcceptanceWalkTests';
// The speed lines read the web bench's verdicts (scripts/web-bench.sh writes them); the script times nothing itself.
const BENCH_LINES = { S01: ['first-load'], S02: ['switch-10k', 'switch-click'], S03: ['click-to-response'], S05: ['status-to-paint'] };

function readManifest(file, { all = false } = {}) {
  // V2_READY_ONLY (v2-ready.sh's --only): those lines alone, for a run and its fold; the check reads every line.
  const only = !all && process.env.V2_READY_ONLY ? new Set(process.env.V2_READY_ONLY.split(',')) : null;
  const rows = [];
  const faults = [];
  fs.readFileSync(file, 'utf8').split('\n').forEach((line, index) => {
    if (line.trim() === '' || line.startsWith('#')) return;
    const cells = line.split('\t');
    if (cells.length !== 7) { faults.push(`line ${index + 1}: ${cells.length} cells, not 7 (id words state linux mac web note)`); return; }
    const [id, words, state, linux, mac, web, note] = cells.map((cell) => cell.trim());
    const list = (cell) => (cell === '-' || cell === '' ? [] : cell.split(/\s+/));
    if (only && !only.has(id.trim())) return;
    rows.push({ line: index + 1, id, words, state, linux: list(linux), mac: list(mac), web: list(web), note: note === '-' ? '' : note });
  });
  // An id --only names that no line has is a mistake, not an empty bar that passes.
  for (const id of only || []) if (!rows.some((row) => row.id === id)) faults.push(`--only ${id}: no line of the manifest has that id`);
  return { rows, faults };
}

// Every Swift Testing test under REPO/Tests: [{ id: 'Module.Outer/Inner/name', module, chain, name }]. A test's suite is
// each type or extension it sits in, found by indentation (the sources are formatted: four spaces a level).
function swiftTests(repo) {
  const root = path.join(repo, 'Tests');
  const found = [];
  const walk = (dir) => {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) walk(full);
      else if (entry.name.endsWith('.swift')) scanFile(full);
    }
  };
  const scanFile = (file) => {
    const module = path.relative(root, file).split(path.sep)[0];
    const lines = fs.readFileSync(file, 'utf8').split('\n');
    const scopes = [];
    let testAttribute = -1;
    lines.forEach((line, index) => {
      const text = line.trim();
      if (text === '' || text.startsWith('//')) return;
      const indent = line.length - line.trimStart().length;
      while (scopes.length && (indent < scopes.at(-1).indent || (indent === scopes.at(-1).indent && text.startsWith('}')))) scopes.pop();
      const type = text.match(/^(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|private|fileprivate|internal|final)\s+)*(?:struct|class|extension|enum|actor)\s+(\w+)/);
      if (type) { scopes.push({ indent, name: type[1] }); }
      if (/^@Test\b/.test(text)) testAttribute = index;
      const func = text.match(/(?:^|\s)func\s+(\w+)\s*\(/);
      if (func && testAttribute >= 0 && index - testAttribute <= 6) {
        const chain = scopes.filter((scope) => scope.indent < indent).map((scope) => scope.name);
        found.push({ id: `${module}.${chain.join('/')}${chain.length ? '/' : ''}${func[1]}`, module, chain, name: func[1] });
        testAttribute = -1;
      }
    });
  };
  if (fs.existsSync(root)) walk(root);
  return found;
}

// A manifest filter as the regex swift test is given: anchored on the suite's name (".Suite/"), a test's name followed
// by its "(", so `SendTests` never takes `ResendTests` nor `a12Board` `a12BoardX`.
function regex(filter) {
  const slash = filter.indexOf('/');
  if (slash < 0) return `\\.${filter}/`;
  const rest = filter.slice(slash + 1);
  return `\\.${filter.slice(0, slash)}/${rest}${rest.endsWith('/') ? '' : '\\('}`;
}

// Each alternative a filter names, as a filter of its own: `S/(a|b)` is `S/a` and `S/b`.
function alternatives(filter) {
  const group = filter.match(/^([^(]*)\(([^()]*)\)(.*)$/);
  if (!group) return [filter];
  return group[2].split('|').map((choice) => group[1] + choice + group[3]);
}

const matches = (filter, id) => new RegExp(regex(filter)).test(id + '(');

function walkTest(tests, id) {
  const named = new RegExp(`^${id.toLowerCase()}(?![a-z0-9])`);
  return tests.filter((test) => test.chain.at(-1) === WALK_SUITE && named.test(test.name));
}

// The filters a line runs on PLATFORM: its own, and on the Mac its walk's test when it has one (the walk named, or nil).
function lineFilters(row, platform, tests) {
  const own = platform === 'linux' ? row.linux : row.mac;
  const filters = own.filter((filter) => filter !== 'walk');
  const wantsWalk = own.includes('walk');
  const walks = wantsWalk ? walkTest(tests, row.id).map((test) => `${WALK_SUITE}/${test.name}`) : [];
  return { filters: filters.concat(walks), wantsWalk, walkMissing: wantsWalk && walks.length === 0 };
}

function check(manifest, repo) {
  const { rows, faults } = readManifest(manifest, { all: true });
  const tests = swiftTests(repo);
  const ids = new Set();
  for (const row of rows) {
    const at = `${row.id} (line ${row.line})`;
    if (!/^[BPS][0-9]{2}[a-z]?$/.test(row.id)) faults.push(`${at}: an id is B, P or S and two digits (B07a)`);
    if (ids.has(row.id)) faults.push(`${at}: the id is there twice`);
    ids.add(row.id);
    if (!STATES.includes(row.state)) faults.push(`${at}: state "${row.state}" isn't one of ${STATES.join(', ')}`);
    if (row.state !== 'works' && row.note === '') faults.push(`${at}: a ${row.state} line says its contract or stamp`);
    if (row.linux.includes('walk')) faults.push(`${at}: walk is the Mac walk's, in the mac column only`);
    for (const file of row.web) {
      if (!/^[\w.-]+\.test\.mjs$/.test(file) || !fs.existsSync(path.join(repo, 'WebApp/tests', file))) faults.push(`${at}: no web test WebApp/tests/${file}`);
    }
    for (const filter of row.linux.concat(row.mac).filter((f) => f !== 'walk')) {
      if (!/^[A-Za-z]\w*(\/[\w|()/]*)?$/.test(filter)) { faults.push(`${at}: "${filter}" isn't a filter (Suite, Suite/test, Suite/(a|b))`); continue; }
      for (const choice of alternatives(filter)) {
        const hit = tests.some((test) => matches(choice, test.id));
        if (row.state === 'not built' && hit) faults.push(`${at}: not built, but ${choice} matches a test: the manifest lags the code (works, or another filter)`);
        if ((row.state === 'works' || row.state === 'untested') && !hit) faults.push(`${at}: ${choice} matches no test in Tests/`);
      }
    }
    if (row.state === 'works' && !BENCH_LINES[row.id] && row.linux.length + row.mac.length + row.web.length === 0) faults.push(`${at}: works, but names no test`);
  }
  for (const fault of faults) console.log(fault);
  if (faults.length === 0) console.log(`v2-ready.tsv: ${rows.length} lines, every filter matches a test (${tests.length} tests in Tests/)`);
  return faults.length ? 1 : 0;
}

function plan(manifest, platform, repo) {
  const { rows, faults } = readManifest(manifest);
  if (faults.length) { for (const fault of faults) console.error(fault); return 64; }
  const tests = swiftTests(repo);
  const all = new Set();
  for (const row of rows) {
    if (row.state === 'dropped' || row.state === 'deferred') continue;
    for (const filter of lineFilters(row, platform, tests).filters) all.add(regex(filter));
  }
  console.log([...all].map((r) => `(${r})`).join('|'));
  return 0;
}

// Swift Testing's event stream: each test function's outcome by ID ("Module.Suite/name"): passed, failed, skipped.
function outcomes(events) {
  const result = new Map();
  if (!events || events === '-' || !fs.existsSync(events)) return result;
  const kinds = new Map();
  for (const line of fs.readFileSync(events, 'utf8').split('\n')) {
    if (!line.trim()) continue;
    let record;
    try { record = JSON.parse(line); } catch { continue; }
    const payload = record.payload || {};
    if (record.kind === 'test') { kinds.set(payload.id, payload.kind); continue; }
    if (record.kind !== 'event' || !payload.testID) continue;
    // "Module.Suite/name()/File.swift:12:6": the function's ID, without its parentheses and source place.
    const id = payload.testID.replace(/\(.*$/, '');
    if (kinds.get(payload.testID) && kinds.get(payload.testID) !== 'function') continue;
    if (payload.kind === 'testSkipped') result.set(id, 'skipped');
    else if (payload.kind === 'issueRecorded' && payload.issue?.isKnown !== true && payload.issue?.isFailure !== false
      && payload.issue?._severity !== 'warning') result.set(id, 'failed');
    else if (payload.kind === 'testEnded' && result.get(id) !== 'failed') result.set(id, result.get(id) === 'skipped' ? 'skipped' : 'passed');
  }
  return result;
}

// The web tests' results from the run's console: run_web_tests says each failing file (WEB TEST FAILED: …) and, per
// folder, "web tests: N of M passed". A file passed when WebApp/tests' line was said and it isn't among the failed.
function webOutcomes(consoleFile, repo) {
  if (!consoleFile || consoleFile === '-' || !fs.existsSync(consoleFile)) return null;
  const files = fs.readdirSync(path.join(repo, 'WebApp/tests')).filter((name) => name.endsWith('.test.mjs')).length;
  const text = fs.readFileSync(consoleFile, 'utf8');
  const failed = new Set([...text.matchAll(/WEB TEST FAILED: (?:\S*\/)?WebApp\/tests\/([\w.-]+\.test\.mjs)/g)].map((m) => m[1]));
  // run_web_tests' count line for WebApp/tests: as many files as the folder holds.
  const ran = [...text.matchAll(/^web tests: \d+ of (\d+) passed/gm)].some((m) => Number(m[1]) === files);
  return ran ? failed : null;
}

// The bench's verdicts: "measure<TAB>source<TAB>p50<TAB>p95<TAB>budget<TAB>verdict<TAB>commit" per line.
function benchVerdicts(file) {
  const verdicts = new Map();
  if (!file || file === '-' || !fs.existsSync(file)) return verdicts;
  for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
    const [measure, source, p50, p95, budget, verdict, commit] = line.split('\t');
    if (measure && verdict) verdicts.set(measure, { source, p50, p95, budget, verdict, commit });
  }
  return verdicts;
}

function fold(manifest, platform, repo, events, consoleFile, bench, commit) {
  const { rows, faults } = readManifest(manifest);
  if (faults.length) { for (const fault of faults) console.error(fault); return 64; }
  const tests = swiftTests(repo);
  const swift = outcomes(events);
  const web = webOutcomes(consoleFile, repo);
  const verdicts = benchVerdicts(bench);
  const counts = { pass: 0, fail: 0, 'not built': 0, deferred: 0, dropped: 0, untested: 0, skip: 0 };
  const lines = [];
  const say = (row, outcome, detail, count = outcome) => {
    counts[count] = (counts[count] || 0) + 1;
    lines.push(`${row.id.padEnd(4)} ${row.words.slice(0, 48).padEnd(48)} ${outcome.padEnd(10)} ${detail}`);
  };
  for (const row of rows) {
    if (row.state === 'dropped' || row.state === 'deferred') { say(row, row.state, row.note); continue; }
    if (BENCH_LINES[row.id] && row.state === 'works') {
      const got = BENCH_LINES[row.id].map((measure) => verdicts.get(measure)).filter(Boolean);
      if (got.length === 0) { say(row, 'untested', `no web bench verdict here: bash scripts/web-bench.sh --node (${row.note})`, 'untested'); continue; }
      const page = got.filter((v) => v.source !== 'node');
      const detail = got.map((v) => `${v.source} p50 ${v.p50} p95 ${v.p95} / ${v.budget} ms: ${v.verdict}`).join('; ');
      if (page.length) { say(row, 'untested', `page-only (--mock) numbers, not the node's: ${detail}`, 'untested'); continue; }
      const stale = got.filter((v) => commit && v.commit && v.commit !== commit);
      if (stale.length) { say(row, 'untested', `the bench ran on ${stale[0].commit}, not this commit: ${detail}`, 'untested'); continue; }
      if (got.some((v) => v.verdict !== 'pass' && v.verdict !== 'over')) { say(row, 'untested', `not judged: ${detail}`, 'untested'); continue; }
      say(row, got.every((v) => v.verdict === 'pass') ? 'pass' : 'fail', detail);
      continue;
    }
    const { filters, wantsWalk, walkMissing } = lineFilters(row, platform, tests);
    const otherOnly = filters.length === 0 && !wantsWalk && row.web.length === 0
      && (platform === 'linux' ? row.mac.length : row.linux.length) > 0;
    if (otherOnly) { say(row, 'skip', `no ${platform === 'linux' ? 'Linux' : 'Mac'} test names it: --${platform === 'linux' ? 'mac' : 'linux'} runs its tests`); continue; }
    if (walkMissing && row.state !== 'not built') { say(row, 'not built', `the Mac walk (B7) has no ${WALK_SUITE}/${row.id.toLowerCase()}… yet`); continue; }
    // Each filter's tests as the run saw them, and each web file's.
    const seen = [];
    for (const filter of filters) {
      const hits = [...swift.entries()].filter(([id]) => matches(filter, id));
      if (hits.length === 0) seen.push({ name: filter, outcome: 'not run' });
      for (const [id, outcome] of hits) seen.push({ name: id.replace(/^[^.]*\./, ''), outcome });
    }
    for (const file of row.web) seen.push({ name: file, outcome: web === null ? 'not run' : web.has(file) ? 'failed' : 'passed' });
    const named = (outcome) => seen.filter((s) => s.outcome === outcome).map((s) => s.name);
    const passed = named('passed'), failed = named('failed'), skipped = named('skipped'), missing = named('not run');
    if (row.state === 'not built') {
      if (seen.length && passed.length && !failed.length) say(row, 'pass (manifest says not built)', `its tests now pass: mark it works (${row.note})`, 'fail');
      else say(row, 'not built', row.note);
      continue;
    }
    if (row.state === 'untested' && seen.length === 0) { say(row, 'untested', row.note); continue; }
    if (seen.length === 0) { say(row, 'fail', 'marked works but names no test'); continue; }
    const aside = [skipped.length ? `skipped here: ${skipped.join(', ')}` : '', missing.length ? `not run: ${missing.join(', ')}` : ''].filter(Boolean).join('; ');
    if (failed.length) { say(row, 'fail', failed.join(', ') + (aside ? `; ${aside}` : '')); continue; }
    if (passed.length === 0) { say(row, 'fail', `no named test passed here${aside ? `: ${aside}` : ''}`); continue; }
    if (missing.length) { say(row, 'fail', `${passed.length} passed; ${aside}`); continue; }
    if (row.state === 'untested') { say(row, 'untested', `${passed.length} passed, but ${row.note}`); continue; }
    say(row, 'pass', `${passed.length} passed${aside ? `; ${aside}` : ''}`);
  }
  for (const line of lines) console.log(line);
  const red = counts.fail + counts['not built'] + counts.untested;
  const parts = ['pass', 'fail', 'not built', 'untested', 'deferred', 'dropped', 'skip'].filter((k) => counts[k]).map((k) => `${counts[k]} ${k}`);
  console.log(`bar (${platform}): ${parts.join(' · ')}    exit ${red ? 1 : 0}`);
  return red ? 1 : 0;
}

function main(argv) {
  const [command, ...rest] = argv;
  switch (command) {
    case 'check': return check(rest[0], rest[1]);
    case 'plan': return plan(rest[0], rest[1], rest[2]);
    case 'fold': return fold(rest[0], rest[1], rest[2], rest[3], rest[4], rest[5], rest[6]);
    case 'tests': for (const test of swiftTests(rest[0])) console.log(test.id); return 0;
    default:
      console.error('usage: v2-ready.cjs check MANIFEST REPO | plan MANIFEST linux|mac REPO | fold MANIFEST linux|mac REPO EVENTS CONSOLE BENCH [COMMIT] | tests REPO');
      return 64;
  }
}

if (require.main === module) process.exit(main(process.argv.slice(2)));
module.exports = { readManifest, swiftTests, regex, alternatives, matches, outcomes };
