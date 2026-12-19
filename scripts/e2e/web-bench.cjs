// The web bench (the design's "Real-time and slick" budgets, docs/superpowers/specs/2026-11-12-vibeswitcher-2-design.md
// :352-364, and its instrument, :957-960; the live plan's Task G1, cut to the readiness report's S1, S2, S3 and S5): the
// page in headless Chrome over the DevTools protocol (scripts/e2e/chrome-cdp.cjs, Node's own WebSocket: nothing
// installed), each measure run N times, its p50 and p95 against its budget. Run by scripts/web-bench.sh.
//
// Every time is taken inside the page, never across the protocol: a MutationObserver sees what the measure waits for,
// then one frame (requestAnimationFrame, then a task) is let pass, so the time is what was painted, not only what was
// put in the DOM. The page's own clock (performance.now) for what the page starts; for a status change, which starts
// on the node, the wall clock on both sides (the page's timeOrigin + now, the driver's stamp just before it writes the
// hook): one machine, one clock.
//
// - first-load (S1, 500 ms): a reload with the cache off, from the navigation's start to the left column's first
//   project row drawn with its name (a usable list).
// - switch-click (S2, 50 ms): a click on a session's row in Your own sessions to the first change on screen.
// - switch-10k (S2, 150 ms): the same click, to the first rows of that session's 10,000-row chat painted.
// - click-to-response (S3, 50 ms): Send clicked in a session's message box to the first change on screen (the box
//   emptied, Send busy). Beside it, not judged: send-shown, to the message itself shown (as the page's draft, or sent
//   where the page acts), which waits on the node's answer.
// - status-to-paint (S5, 100 ms at p95): a session's status changed, to its row in the list painted changed.
// Each verdict is its p95 against the budget (the design's "under N ms"; for S5 its "at p95"). Over the load threshold
// (the 1-minute load above the cores) the numbers are printed and not judged, as scripts/test.sh --perf's benches do.
//
// Two sources:
// - node: a scratch node (Tests/VibeNodeTests/WebBenchDriver.swift starts it, Linux only): the real server, wire and
//   page, the URL with its pairing code; EXPECT names the sessions and the control folder the driver flips statuses
//   through (`flip-<n>` asked, `flipped-<n>` answered with the stamp).
// - mock: the page's files served here over loopback (WebApp/, its ?still mock with ?rows=10000): the page's own share
//   of each measure, no node and no wire. Its numbers are page-only and never a node budget's verdict.
//
// Usage: node web-bench.cjs node URL EXPECT-JSON OUT CHROME [RUNS]
//        node web-bench.cjs mock WEBAPP-FOLDER OUT CHROME [RUNS]
// Writes OUT/web-bench.json and prints a table; exit 0 unless a measure couldn't be taken (a verdict over budget is
// the caller's to read, so a run on a loaded machine still records its numbers).
'use strict';
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { launch, Protocol, pause } = require('./chrome-cdp.cjs');

const BUDGETS = {
  'first-load': { line: 'S1', budget: 500, what: 'first load to a usable list' },
  'switch-click': { line: 'S2', budget: 50, what: 'a click on a session to the first change on screen' },
  'switch-10k': { line: 'S2', budget: 150, what: 'switching to a 10,000-row chat to its first paint' },
  'click-to-response': { line: 'S3', budget: 50, what: 'Send clicked to the message shown' },
  'status-to-paint': { line: 'S5', budget: 100, what: 'a status change to the list painting it' },
};
// Measured and printed beside them, with no budget of their own.
const INFO = { 'send-shown': { line: 'S3', what: 'Send clicked to the message shown' } };

// The page's side, in every new document before its own scripts: the first-load mark and the helpers the measures call.
const IN_PAGE = `(() => {
  const bench = window.__bench = { firstList: null };
  // One frame after a change: what was put in the DOM, painted.
  const painted = () => new Promise((resolve) => requestAnimationFrame(() => setTimeout(() => resolve(performance.now()), 0)));
  bench.painted = painted;
  // Resolves with the painted time once cond() holds (looked at on each DOM change), or null after ms.
  bench.when = (cond, ms = 30000) => new Promise((resolve) => {
    let done = false;
    const finish = (value) => { if (done) return; done = true; observer.disconnect(); clearTimeout(timer); resolve(value); };
    const observer = new MutationObserver(() => { if (!done && cond()) { done = true; observer.disconnect(); clearTimeout(timer); painted().then(resolve); } });
    observer.observe(document, { childList: true, subtree: true, characterData: true, attributes: true });
    const timer = setTimeout(() => finish(null), ms);
    if (cond()) { done = true; observer.disconnect(); clearTimeout(timer); painted().then(resolve); }
  });
  const listed = () => [...document.querySelectorAll('nav.left .projects a.project .project-name')].some((el) => el.textContent.trim());
  bench.when(listed, 60000).then((at) => { bench.firstList = at; });
  // The visible link to a session (its id in the address), or null.
  bench.link = (id) => [...document.querySelectorAll('a[href]')].find((a) => a.getAttribute('href').includes(encodeURIComponent(id)) && a.offsetParent) || null;
  // To session id by a click on its row (or its address, when no row shows it): the first change on screen, and the
  // first row of its chat that wasn't there before.
  bench.switchTo = async (id) => {
    for (const row of document.querySelectorAll('.chat-row')) row.dataset.benchOld = '1';
    const link = bench.link(id);
    // The flag down and its watcher made before the wait's own observer: observers run in the order they were made, so
    // the wait sees this click's first change, never the last switch's flag (the blind check's finding).
    bench.mutated = false;
    const watcher = new MutationObserver(() => { bench.mutated = true; });
    watcher.observe(document.body, { childList: true, subtree: true, characterData: true, attributes: true });
    const changed = bench.when(() => bench.mutated, 30000);
    const rows = bench.when(() => location.hash.includes(encodeURIComponent(id)) && document.querySelector('.chat .chat-row:not([data-bench-old])'), 30000);
    const start = performance.now();
    if (link) link.click(); else location.hash = '#/s/' + encodeURIComponent(id);
    const [first, shown] = await Promise.all([changed, rows]);
    watcher.disconnect();
    return { click: first === null ? null : first - start, rows: shown === null ? null : shown - start, by: link ? 'click' : 'address' };
  };
  // Send clicked in the open session's box with words no row holds yet, to those words shown on the page.
  bench.send = async (words) => {
    const input = document.querySelector('.chat textarea.composer-input');
    const send = document.querySelector('.chat button.send');
    if (!input || !send) return { error: 'no message box' };
    input.value = words;
    input.dispatchEvent(new Event('input', { bubbles: true }));
    await bench.painted();
    if (send.disabled) return { error: 'Send stayed disabled' };
    const chat = document.querySelector('.chat');
    bench.mutated = false;
    const watcher = new MutationObserver(() => { bench.mutated = true; });
    watcher.observe(document.body, { childList: true, subtree: true, characterData: true, attributes: true });
    const changed = bench.when(() => bench.mutated, 30000);
    const shown = bench.when(() => chat.innerText.includes(words), 30000);
    const start = performance.now();
    send.click();
    const [first, at] = await Promise.all([changed, shown]);
    watcher.disconnect();
    return { first: first === null ? null : first - start, shown: at === null ? null : at - start };
  };
  // Session id's status marks on screen: the mark in each visible row linking to it, and the open session's header
  // when it is id. Only their state is watched: a row's age text redraws on its own, and isn't a status change.
  const shown = (el) => el.getClientRects().length > 0;
  bench.marks = (id) => {
    const marks = [];
    for (const a of document.querySelectorAll('a[href]')) {
      if (!a.getAttribute('href').includes(encodeURIComponent(id)) || !shown(a)) continue;
      const mark = (a.closest('[role=listitem], li') || a).querySelector('svg.mark[data-state]');
      if (mark && shown(mark)) marks.push(mark);
    }
    const head = location.hash.includes(encodeURIComponent(id)) && document.querySelector('.head-state svg.mark[data-state]');
    if (head && shown(head)) marks.push(head);
    return marks;
  };
  // Arms a wait for session id's status mark to leave the state it shows now: its state then, or null when none shows.
  // bench.statusAt: the wall time the new state painted (null after 30 s).
  bench.armStatus = (id) => {
    const marks = bench.marks(id);
    if (!marks.length) return null;
    const was = marks[0].dataset.state;
    bench.statusAt = undefined;
    bench.when(() => bench.marks(id).some((mark) => mark.dataset.state !== was), 30000).then((at) => { bench.statusAt = at === null ? null : performance.timeOrigin + at; });
    return was;
  };
})();`;

const quantile = (values, q) => {
  const sorted = [...values].sort((a, b) => a - b);
  if (!sorted.length) return null;
  return sorted[Math.min(sorted.length - 1, Math.max(0, Math.ceil(q * sorted.length) - 1))];
};
const round = (ms) => (ms === null || ms === undefined ? null : Math.round(ms * 10) / 10);

// The page's files over loopback for the mock, as the node serves them (the content types of WebAssets), with the
// mock's internals reachable for the status measure: `__benchMock.flip(id, status)` emits a session's change the way the
// mock's own story does. Only this bench's copy of mock.js is patched, in memory.
const TYPES = { html: 'text/html; charset=utf-8', js: 'text/javascript; charset=utf-8', mjs: 'text/javascript; charset=utf-8', css: 'text/css; charset=utf-8',
  json: 'application/json', png: 'image/png', ico: 'image/x-icon', woff2: 'font/woff2', webmanifest: 'application/manifest+json' };
function serve(root, patches = {}) {
  const server = http.createServer((request, response) => {
    const name = decodeURIComponent(new URL(request.url, 'http://x').pathname).replace(/^\/+/, '') || 'index.html';
    const file = path.join(root, name);
    if (!file.startsWith(root + path.sep) || name.split('/').some((part) => part.startsWith('.'))) { response.writeHead(404).end(); return; }
    fs.readFile(file, (error, data) => {
      if (error) { response.writeHead(404).end(); return; }
      let body = data;
      if (patches[name]) body = Buffer.from(patches[name](data.toString('utf8')));
      response.writeHead(200, { 'content-type': TYPES[path.extname(name).slice(1)] || 'application/octet-stream', 'cache-control': 'no-store' }).end(body);
    });
  });
  return new Promise((resolve) => server.listen(0, '127.0.0.1', () => resolve({ server, origin: `http://127.0.0.1:${server.address().port}` })));
}
const MOCK_PATCH = {
  'js/mock.js': (text) => {
    const anchor = '  function refreshLead(';
    if (!text.includes(anchor)) return text;
    return text.replace(anchor, "  globalThis.__benchMock = { flip: (sid, status) => emit(setSession(sid, { status, since: new Date().toISOString() })) };\n" + anchor);
  },
};
// The mock's sessions: two of Your own sessions, one of them the long chat ?rows=10000 makes.
const MOCK = { small: 'local:3f6b8c21-4f6a-4c1e-9b7d-2e5a8c0d1f3b', big: 'local:a47e9d05-4f6a-4c1e-9b7d-2e5a8c0d1f3b' };

async function measure({ source, url, expect, out, chromePath, runs }) {
  const browser = await launch(chromePath, out);
  const protocol = new Protocol(browser.endpoint);
  const results = {};
  const notes = [];
  try {
    await protocol.opened;
    const page = await protocol.tab(out);
    await page.send('Page.addScriptToEvaluateOnNewDocument', { source: IN_PAGE });
    await page.send('Network.enable');
    await page.send('Page.navigate', { url });
    if (!await page.until('window.__bench && window.__bench.firstList !== null', 90000)) throw new Error(`the page at ${url.replace(/#pair=.*/, '#pair=…')} drew no list in 90 s: ${page.consoleErrors.join(' | ')}`);
    // S1: reloads with the cache off (the pairing's token is the tab's, kept across a reload).
    await page.send('Network.setCacheDisabled', { cacheDisabled: true });
    const firstLoads = [];
    for (let n = 0; n < runs; n++) {
      // The reload's answer comes before its document: wait for a new one (another time origin), never the old page's
      // mark (the blind check's finding).
      const before = await page.evaluate('performance.timeOrigin');
      await page.send('Page.reload', { ignoreCache: true });
      const at = await page.until(`performance.timeOrigin !== ${before} && window.__bench && window.__bench.firstList`, 60000);
      if (at) firstLoads.push(at); else notes.push(`first-load run ${n + 1}: no list in 60 s`);
    }
    await page.send('Network.setCacheDisabled', { cacheDisabled: false });
    results['first-load'] = firstLoads;

    // S2: from the small session to the big one by a click, and back (not timed).
    const { small, big } = expect;
    await page.go('#/s/' + encodeURIComponent(small));
    await page.until(`!!document.querySelector('.chat .chat-row')`, 30000);
    const clicks = [], tenK = [];
    let by = '';
    for (let n = 0; n < runs; n++) {
      const there = await page.evaluate(`window.__bench.switchTo(${JSON.stringify(big)})`);
      by = there.by;
      if (there.click !== null) clicks.push(there.click);
      if (there.rows !== null) tenK.push(there.rows); else notes.push(`switch-10k run ${n + 1}: no new chat row in 30 s`);
      await page.evaluate(`window.__bench.switchTo(${JSON.stringify(small)})`);
    }
    if (by === 'address') notes.push('switch: no row of the big session showed, so its address was set instead of a click');
    results['switch-click'] = clicks;
    results['switch-10k'] = tenK;

    // S3: Send in the small session's box.
    const sends = [], shownSends = [];
    for (let n = 0; n < runs; n++) {
      const sent = await page.evaluate(`window.__bench.send(${JSON.stringify(`bench message ${n + 1} ${Date.now()}`)})`);
      if (sent.error) { notes.push(`click-to-response: ${sent.error}`); break; }
      if (sent.first !== null) sends.push(sent.first); else notes.push(`click-to-response run ${n + 1}: nothing changed on screen in 30 s`);
      if (sent.shown !== null) shownSends.push(sent.shown); else notes.push(`send-shown run ${n + 1}: the message didn't show in 30 s`);
    }
    results['click-to-response'] = sends;
    results['send-shown'] = shownSends;

    // S5: the flip session's status, changed by the node (or the mock), to its row painted.
    const statuses = [];
    for (let n = 0; n < runs; n++) {
      const was = await page.evaluate(`window.__bench.armStatus(${JSON.stringify(expect.flip)})`);
      if (!was) { notes.push('status-to-paint: no status mark of the session is on screen'); break; }
      let stamp;
      if (source === 'node') {
        stamp = await askDriver(expect.control, n);
      } else {
        // The mock's session to the other state than the one it shows.
        const next = was === 'working' ? 'idle' : 'working';
        stamp = await page.evaluate(`(() => { const at = performance.timeOrigin + performance.now(); window.__benchMock.flip(${JSON.stringify(expect.flip)}, ${JSON.stringify(next)}); return at; })()`);
      }
      const painted = await page.until('window.__bench.statusAt !== undefined && window.__bench.statusAt', 30000);
      if (painted && stamp && painted >= stamp) statuses.push(painted - stamp);
      else notes.push(`status-to-paint run ${n + 1}: ${painted && stamp ? 'the mark changed before the status did' : 'no change painted in 30 s'}`);
      // Let the row settle before the next change.
      await pause(200);
    }
    results['status-to-paint'] = statuses;
    if (page.consoleErrors.length) notes.push(`console errors: ${page.consoleErrors.slice(0, 3).join(' | ')}`);
  } finally {
    protocol.socket.close();
    await browser.close();
  }
  return { results, notes };
}

// The driver's flip: asks with `flip-<n>`, its answer `flipped-<n>` the wall time (ms) just before it wrote the hook.
async function askDriver(control, n) {
  fs.writeFileSync(path.join(control, `.flip-${n}`), 'flip');
  fs.renameSync(path.join(control, `.flip-${n}`), path.join(control, `flip-${n}`));
  const answer = path.join(control, `flipped-${n}`);
  const end = Date.now() + 30000;
  while (!fs.existsSync(answer) && Date.now() < end) await pause(5);
  if (!fs.existsSync(answer)) return null;
  return Number(fs.readFileSync(answer, 'utf8').trim()) || null;
}

function table(source, measured, notes, load) {
  const cores = os.cpus().length;
  const calm = load <= cores;
  const rows = Object.entries(BUDGETS).map(([name, { line, budget, what }]) => {
    const values = measured[name] || [];
    const p50 = round(quantile(values, 0.5)), p95 = round(quantile(values, 0.95));
    const verdict = !values.length ? 'not measured' : !calm ? 'unjudged (load)' : source !== 'node' ? (p95 <= budget ? 'page-only, under' : 'page-only, OVER') : p95 <= budget ? 'pass' : 'OVER';
    return { measure: name, line, what, runs: values.length, p50, p95, budget, verdict };
  }).concat(Object.entries(INFO).map(([name, { line, what }]) => {
    const values = measured[name] || [];
    return { measure: name, line, what, runs: values.length, p50: round(quantile(values, 0.5)), p95: round(quantile(values, 0.95)), budget: null, verdict: 'not judged' };
  }));
  return { source, load, cores, calm, rows, notes, at: new Date().toISOString() };
}

async function main(argv) {
  const [source, ...rest] = argv;
  let report;
  if (source === 'node') {
    const [url, expectFile, out, chromePath, runs = '20'] = rest;
    if (!url || !expectFile || !out || !chromePath) return usage();
    const expect = JSON.parse(fs.readFileSync(expectFile, 'utf8'));
    fs.mkdirSync(out, { recursive: true });
    const { results, notes } = await measure({ source, url, expect, out, chromePath, runs: Number(runs) });
    report = table(source, results, notes, os.loadavg()[0]);
  } else if (source === 'mock') {
    const [webapp, out, chromePath, runs = '20'] = rest;
    if (!webapp || !out || !chromePath) return usage();
    fs.mkdirSync(out, { recursive: true });
    const { server, origin } = await serve(path.resolve(webapp), MOCK_PATCH);
    try {
      const expect = { small: MOCK.small, big: MOCK.big, flip: MOCK.small };
      const { results, notes } = await measure({ source, url: `${origin}/?still&rows=10000`, expect, out, chromePath, runs: Number(runs) });
      report = table(source, results, notes, os.loadavg()[0]);
    } finally {
      server.close();
    }
  } else {
    return usage();
  }
  fs.writeFileSync(path.join(argv[0] === 'node' ? rest[2] : rest[1], 'web-bench.json'), JSON.stringify(report, null, 2));
  console.log(`web bench (${report.source}${report.source === 'mock' ? ': the page alone, no node' : ': a scratch node'}), 1-minute load ${report.load.toFixed(2)} on ${report.cores} cores${report.calm ? '' : ': over the threshold, not judged'}`);
  console.log(`${'line'.padEnd(4)} ${'measure'.padEnd(18)} ${'runs'.padStart(4)} ${'p50 ms'.padStart(8)} ${'p95 ms'.padStart(8)} ${'budget'.padStart(7)}  verdict`);
  for (const row of report.rows) {
    console.log(`${row.line.padEnd(4)} ${row.measure.padEnd(18)} ${String(row.runs).padStart(4)} ${String(row.p50 ?? '-').padStart(8)} ${String(row.p95 ?? '-').padStart(8)} ${String(row.budget ?? '-').padStart(7)}  ${row.verdict}`);
  }
  for (const note of report.notes) console.log(`note: ${note}`);
  return report.rows.filter((row) => row.budget !== null).every((row) => row.runs > 0) ? 0 : 1;
}

function usage() {
  console.error('usage: node web-bench.cjs node URL EXPECT-JSON OUT CHROME [RUNS] | node web-bench.cjs mock WEBAPP-FOLDER OUT CHROME [RUNS]');
  return 64;
}

if (require.main === module) main(process.argv.slice(2)).then((code) => process.exit(code), (error) => { console.error(`web bench: ${error.message}`); process.exit(1); });
module.exports = { serve, quantile, BUDGETS, INFO, MOCK_PATCH, IN_PAGE };
