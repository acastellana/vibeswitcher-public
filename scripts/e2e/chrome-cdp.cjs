// Headless Chrome over the DevTools protocol, with Node's own WebSocket (Node 22): nothing installed. Shared by the
// page checks (scripts/e2e/real-page.cjs on the user's node, scripts/e2e/page-check.cjs on a scratch node in CI).
//
// - `launch(chromePath, out)`: Chrome on a profile of its own under `out`, or under $CHROME_SCRATCH where that names a
//   scratch folder (`--user-data-dir`), with the mock keychain (`--use-mock-keychain`: Chrome on a Mac never asks the
//   login keychain, so no dialog reaches the user's screen) and the basic password store; its DevTools endpoint.
//   Chrome is ended and its profile removed by `close`, and on every other way out of this process: its exit, an
//   uncaught error, SIGINT, SIGTERM, SIGHUP.
// - `Protocol`: one socket to it, each request answered by its id (30 s at most).
// - `Page`: one tab, its console errors collected (console.error, exceptions, the log's errors), `evaluate`, `until` (a
//   condition polled until it holds: the check waits on what it looks for, never a fixed time), `go`, `shot`.
'use strict';
const { spawn } = require('child_process');
const fs = require('fs');
const path = require('path');

const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// Chrome's whole process group (it is started as the group's leader), or Chrome alone if the group is gone.
function killGroup(chrome) {
  try { process.kill(-chrome.pid, 'SIGKILL'); } catch { try { chrome.kill('SIGKILL'); } catch { /* gone */ } }
}

// What ends Chrome when its parent can't: a node of its own (its own session, so a kill of the parent's group doesn't take
// it too) reading the pipe the parent holds the other end of. The pipe closes when the parent dies however it dies
// (SIGKILL, a timeout's kill, a crash): the watchdog then ends Chrome's group and removes the profile. The parent's
// close() says "done" first, so an orderly end leaves it nothing to do. On 2026-12-06 three Chromes of killed page checks
// ran for 35 hours, and with them alive the user's own Chrome would not launch.
const WATCHDOG = `
const fs = require('fs');
const { leaderHolds } = require(process.argv[3]);
const [pid, profile] = [Number(process.argv[1]), process.argv[2]];
let said = '';
process.stdin.on('data', (chunk) => { said += chunk; if (said.includes('done')) process.exit(0); });
process.stdin.on('end', () => {
  // Only the Chrome this launch started: a pid that is another process's by now (Chrome ended on its own, its number
  // reused) is left alone, and only the profile is removed.
  if (!leaderHolds(pid, profile)) { fs.rmSync(profile, { recursive: true, force: true, maxRetries: 20, retryDelay: 100 }); process.exit(0); }
  try { process.kill(-pid, 'SIGKILL'); } catch { /* gone */ }
  const end = Date.now() + 10000;
  const wait = () => {
    let running = true;
    try { process.kill(-pid, 0); } catch { running = false; }
    if (running && Date.now() < end) return setTimeout(wait, 50);
    fs.rmSync(profile, { recursive: true, force: true, maxRetries: 20, retryDelay: 100 });
    process.exit(0);
  };
  wait();
});
`;

// The command line of process `pid` (`ps`, read-only), or '' when there is none.
function commandOf(pid) {
  return (require('child_process').spawnSync('/bin/ps', ['-ww', '-o', 'command=', '-p', String(pid)], { encoding: 'utf8' }).stdout || '').trim();
}

// Whether `pid` is a process started with `--user-data-dir=<profile>` (that exact folder): the Chrome of one launch.
// `command` is the pid's command line; read from `ps` when not given.
function leaderHolds(pid, profile, command = commandOf(pid)) {
  return command.split(/ (?=--)/).includes(`--user-data-dir=${profile}`);
}

// What `close` would do, at once and synchronously, for a process on its way out (no await is run then).
function endNow(chrome, profile) {
  killGroup(chrome);
  try { fs.rmSync(profile, { recursive: true, force: true }); } catch { /* a helper still writing: the folder is scratch */ }
}

async function launch(chromePath, out, extraArgs = []) {
  const root = process.env.CHROME_SCRATCH || out;
  const profile = path.join(root, `chrome-profile-${process.pid}-${Date.now()}`);
  fs.mkdirSync(profile, { recursive: true });
  const chrome = spawn(chromePath, ['--headless=new', '--no-sandbox', '--remote-debugging-port=0', `--user-data-dir=${profile}`,
    '--use-mock-keychain', '--password-store=basic',
    '--no-first-run', '--no-default-browser-check', '--disable-extensions', '--window-size=1500,950', ...extraArgs, 'about:blank'],
  { stdio: ['ignore', 'ignore', 'pipe'], detached: true });
  chrome.stderr.on('data', () => {});
  // The watchdog covers a parent that can't clean up (SIGKILL, a timeout's kill, a crash).
  const watchdog = spawn(process.execPath, ['-e', WATCHDOG, String(chrome.pid), profile, __filename], { stdio: ['pipe', 'ignore', 'ignore'], detached: true });
  watchdog.on('error', () => {});
  watchdog.stdin.on('error', () => {});
  watchdog.unref();
  watchdog.stdin.unref();
  // Every way out of this process ends Chrome and removes its profile: its exit (a process.exit after a failure
  // included), and the signals that would end it before `close` runs.
  const onExit = () => endNow(chrome, profile);
  const onSignal = (signal) => { endNow(chrome, profile); process.exit(128 + ({ SIGINT: 2, SIGTERM: 15, SIGHUP: 1 }[signal] || 1)); };
  process.once('exit', onExit);
  for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.once(signal, onSignal);
  const forget = () => { process.removeListener('exit', onExit); for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.removeListener(signal, onSignal); };
  const portFile = path.join(profile, 'DevToolsActivePort');
  // Chrome writes the file once it listens; a loaded machine may take a while.
  const end = Date.now() + 60000;
  while (!fs.existsSync(portFile) && Date.now() < end) await pause(100);
  if (!fs.existsSync(portFile)) {
    forget();
    endNow(chrome, profile);
    watchdog.stdin.end('done');
    throw new Error(`Chrome at ${chromePath} didn't open its DevTools port in 60 s`);
  }
  const [port, browserPath] = fs.readFileSync(portFile, 'utf8').split('\n');
  return {
    chrome, profile, endpoint: `ws://127.0.0.1:${port}${browserPath}`,
    // Chrome and its helpers (its own process group) ended, then its profile removed: a helper that outlived the
    // browser a moment may still write there, so the removal retries.
    async close() {
      const exited = new Promise((resolve) => { if (chrome.exitCode !== null || chrome.signalCode) resolve(); else chrome.once('exit', resolve); });
      killGroup(chrome);
      await exited;
      fs.rmSync(profile, { recursive: true, force: true, maxRetries: 20, retryDelay: 100 });
      forget();
      watchdog.stdin.end('done');
    },
  };
}

// The headless Chromes still running whose --user-data-dir is under `root` (a check's scratch folder): [{pid, command}].
// Read-only (`ps`), and only what the root names: another Chrome, the user's own included, is never listed.
function strayChromes(root) {
  const real = (() => { try { return fs.realpathSync(root); } catch { return root; } })();
  const listing = require('child_process').spawnSync('/bin/ps', ['-axww', '-o', 'pid=,command='], { encoding: 'utf8' }).stdout || '';
  const found = [];
  for (const line of listing.split('\n')) {
    const match = line.match(/^\s*(\d+)\s+(.*)$/);
    if (!match || !/--headless/.test(match[2])) continue;
    // The folder's name may hold spaces: up to the next ' --' or the line's end.
    const dir = match[2].match(/--user-data-dir=(.*?)(?= --|$)/);
    if (dir && [root, real].some((base) => dir[1] === base || dir[1].startsWith(base + path.sep))) found.push({ pid: Number(match[1]), command: match[2].slice(0, 200) });
  }
  return found;
}

class Protocol {
  constructor(endpoint) {
    this.next = 1;
    this.waiting = new Map();
    this.listeners = [];
    this.socket = new WebSocket(endpoint);
    this.opened = new Promise((resolve, reject) => { this.socket.onopen = resolve; this.socket.onerror = reject; });
    this.socket.onmessage = (event) => {
      const message = JSON.parse(event.data);
      if (message.id && this.waiting.has(message.id)) {
        const { resolve, reject } = this.waiting.get(message.id);
        this.waiting.delete(message.id);
        if (message.error) reject(new Error(message.error.message)); else resolve(message.result);
      } else if (message.method) {
        for (const listener of this.listeners) listener(message);
      }
    };
  }

  send(method, params = {}, sessionId) {
    const id = this.next++;
    this.socket.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
    return new Promise((resolve, reject) => {
      this.waiting.set(id, { resolve, reject });
      setTimeout(() => { if (this.waiting.delete(id)) reject(new Error(`${method}: no answer in 30 s`)); }, 30000);
    });
  }

  // A new tab, attached, its page, runtime and log on.
  async tab(out) {
    const { targetId } = await this.send('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await this.send('Target.attachToTarget', { targetId, flatten: true });
    const page = new Page(this, sessionId, out);
    await Promise.all(['Page.enable', 'Runtime.enable', 'Log.enable'].map((method) => page.send(method)));
    return page;
  }
}

class Page {
  constructor(protocol, sessionId, out) {
    this.protocol = protocol;
    this.sessionId = sessionId;
    this.out = out;
    this.consoleErrors = [];
    protocol.listeners.push((message) => {
      if (message.sessionId !== sessionId) return;
      if (message.method === 'Runtime.consoleAPICalled' && message.params.type === 'error') {
        this.consoleErrors.push(message.params.args.map((arg) => arg.value ?? arg.description ?? '').join(' '));
      } else if (message.method === 'Runtime.exceptionThrown') {
        this.consoleErrors.push('exception: ' + (message.params.exceptionDetails.exception?.description || message.params.exceptionDetails.text));
      } else if (message.method === 'Log.entryAdded' && message.params.entry.level === 'error') {
        this.consoleErrors.push('log: ' + message.params.entry.text);
      }
    });
  }

  send(method, params) { return this.protocol.send(method, params, this.sessionId); }

  async evaluate(expression) {
    const result = await this.send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception?.description || result.exceptionDetails.text);
    return result.result.value;
  }

  // Waits until `expression` is truthy (its value), or `ms`: the value, or null.
  async until(expression, ms = 10000) {
    const end = Date.now() + ms;
    while (Date.now() < end) {
      const value = await this.evaluate(expression).catch(() => null);
      if (value) return value;
      await pause(150);
    }
    return null;
  }

  // The page's own routing (`location.hash`): what it draws is waited on by the caller's `until`.
  async go(hash) {
    await this.evaluate(`location.hash = ${JSON.stringify(hash)}`);
  }

  async shot(name) {
    const { data } = await this.send('Page.captureScreenshot', { format: 'png' });
    fs.writeFileSync(path.join(this.out, `${name}.png`), Buffer.from(data, 'base64'));
  }
}

// Where Chrome is on this machine: `$CHROME` when it names one, else Google Chrome's or Chromium's usual paths. Null
// for none.
function findChrome(env = process.env) {
  const candidates = [env.CHROME, '/opt/google/chrome/chrome', '/usr/bin/google-chrome', '/usr/bin/google-chrome-stable', '/usr/bin/chromium',
    '/usr/bin/chromium-browser'].filter(Boolean);
  return candidates.find((candidate) => { try { fs.accessSync(candidate, fs.constants.X_OK); return true; } catch { return false; } }) || null;
}

module.exports = { launch, strayChromes, leaderHolds, Protocol, Page, pause, findChrome, killGroup };
