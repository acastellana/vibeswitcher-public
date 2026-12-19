// The incident of 2026-12-06: three headless test Chromes from a page check ran 35 hours after their runs ended
// (launch() in scripts/e2e/chrome-cdp.cjs started Chrome detached, and a run killed by SIGKILL or a timeout never reached
// close()); with them alive the user's own Chrome would not launch. Here launch() starts a FAKE chrome (a shell script
// that writes DevToolsActivePort as Chrome does, then waits: never the real Chrome), and
//  - a parent killed with SIGKILL must leave neither the fake nor its profile behind (a bounded wait, on the fake's pid);
//  - close() ends the fake and removes the profile.
// Run: node WebApp/tests/chrome-cdp-leak.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import net from 'node:net';
import { mkdtempSync, writeFileSync, chmodSync, existsSync, readdirSync, readFileSync, rmSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const cdp = join(here, '..', '..', 'scripts', 'e2e', 'chrome-cdp.cjs');
const require = createRequire(import.meta.url);

const alive = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };
const until = async (condition, ms = 30000) => {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (await condition()) return true; await new Promise((r) => setTimeout(r, 50)); }
  return false;
};

function scratch() {
  const root = mkdtempSync(join(tmpdir(), 'vibeswitcher-chrome-leak-'));
  const fake = join(root, 'fake-chrome');
  // As Chrome does: the DevTools port file in the --user-data-dir, then it stays until ended.
  writeFileSync(fake, `#!/bin/sh
for arg in "$@"; do case "$arg" in --user-data-dir=*) dir="\${arg#--user-data-dir=}";; esac; done
printf '%s\\n/devtools/browser/fake\\n' "$(cat "${root}/port" 2>/dev/null || echo 1)" > "$dir/DevToolsActivePort"
echo $$ > "${root}/chrome.pid"
sleep 600 &
wait
`);
  chmodSync(fake, 0o755);
  return { root, fake, pidFile: join(root, 'chrome.pid') };
}

const ofRun = (root) => readdirSync(root).filter((name) => name.startsWith('chrome-profile-'));

test('a parent killed with SIGKILL takes its Chrome and profile with it', async (t) => {
  const { root, fake, pidFile } = scratch();
  let chromePid = 0;
  t.after(() => { if (chromePid) { try { process.kill(-chromePid, 'SIGKILL'); } catch { /* gone */ } } rmSync(root, { recursive: true, force: true }); });
  const parent = spawn(process.execPath, ['-e', `
    const { launch } = require(${JSON.stringify(cdp)});
    launch(${JSON.stringify(fake)}, ${JSON.stringify(root)}).then((b) => { console.log('up ' + b.chrome.pid); setInterval(() => {}, 1000); });
  `], { stdio: ['ignore', 'pipe', 'inherit'] });
  const said = await new Promise((resolve) => { let text = ''; parent.stdout.on('data', (d) => { text += d; if (/up \d+/.test(text)) resolve(text); }); });
  chromePid = Number(said.match(/up (\d+)/)[1]);
  assert.ok(alive(chromePid), 'the fake Chrome never started');
  assert.ok(existsSync(pidFile));
  parent.kill('SIGKILL');
  const ended = await until(() => !alive(chromePid));
  assert.ok(ended, `the parent was killed with SIGKILL and Chrome (pid ${chromePid}) still runs 30 s after`);
  assert.ok(await until(() => ofRun(root).length === 0), `its profile is left in ${root}: ${ofRun(root)}`);
});

test('close() ends Chrome and removes its profile', async (t) => {
  const { root, fake } = scratch();
  const { launch } = require(cdp);
  const browser = await launch(fake, root);
  t.after(() => { try { process.kill(-browser.chrome.pid, 'SIGKILL'); } catch { /* gone */ } rmSync(root, { recursive: true, force: true }); });
  assert.ok(alive(browser.chrome.pid));
  await browser.close();
  assert.ok(await until(() => !alive(browser.chrome.pid)), 'Chrome still runs after close()');
  assert.deepEqual(ofRun(root), []);
});

test('strayChromes names a headless Chrome of the folder, and only that', async (t) => {
  const { strayChromes } = require(cdp);
  const root = mkdtempSync(join(tmpdir(), 'vibeswitcher-chrome-leak-'));
  const spawnLike = (dir) => spawn('/bin/sh', ['-c', 'sleep 600 & wait', '--headless=new', `--user-data-dir=${dir}`], { stdio: 'ignore', detached: true });
  const mine = spawnLike(join(root, 'chrome-profile-1'));
  const other = spawnLike(join(tmpdir(), 'somebody-elses-profile'));
  t.after(() => { for (const p of [mine, other]) { try { process.kill(-p.pid, 'SIGKILL'); } catch { /* gone */ } } rmSync(root, { recursive: true, force: true }); });
  assert.ok(await until(() => strayChromes(root).length > 0), 'a Chrome under the folder was not found');
  assert.deepEqual(strayChromes(root).map((s) => s.pid), [mine.pid]);
});

test('the watchdog kills only a process holding this launch\'s profile', () => {
  const { leaderHolds } = require(cdp);
  const profile = '/tmp/vs x/chrome-profile-1';
  assert.ok(leaderHolds(1, profile, `/bin/sh fake --headless=new --user-data-dir=${profile} --no-first-run about:blank`));
  assert.ok(leaderHolds(1, profile, `/bin/sh fake --headless=new --user-data-dir=${profile}`));
  assert.ok(!leaderHolds(1, profile, '/usr/bin/sleep 600'), 'an unrelated command');
  assert.ok(!leaderHolds(1, profile, `/bin/sh fake --user-data-dir=${profile}-2 --no-first-run`), 'a profile that only starts the same');
  assert.ok(!leaderHolds(1, profile, `/bin/sh fake --user-data-dir=/tmp/other`), 'another profile');
  assert.ok(!leaderHolds(2147483000, profile), 'no such process');
});

test('strayChromes finds a Chrome whose scratch folder has spaces in its path', async (t) => {
  const { strayChromes } = require(cdp);
  const root = mkdtempSync(join(tmpdir(), 'vibeswitcher chrome leak '));
  const like = spawn('/bin/sh', ['-c', 'sleep 600 & wait', '--headless=new', `--user-data-dir=${join(root, 'chrome-profile 1')}`, '--no-first-run'], { stdio: 'ignore', detached: true });
  t.after(() => { try { process.kill(-like.pid, 'SIGKILL'); } catch { /* gone */ } rmSync(root, { recursive: true, force: true }); });
  assert.ok(await until(() => strayChromes(root).length > 0), 'a Chrome under a folder with spaces was not found');
  assert.deepEqual(strayChromes(root).map((s) => s.pid), [like.pid]);
});

test('webauthn-vectors.cjs killed with SIGKILL leaves no Chrome or profile (it launches through launch())', async (t) => {
  const { root, fake, pidFile } = scratch();
  // A DevTools endpoint that accepts the connection and never answers: the script waits on it while the test kills it.
  const held = [];
  const server = net.createServer((socket) => held.push(socket)).listen(0, '127.0.0.1');
  await new Promise((resolve) => server.once('listening', resolve));
  writeFileSync(join(root, 'port'), String(server.address().port));
  let chromePid = 0;
  t.after(() => { for (const s of held) s.destroy(); server.close(); if (chromePid) { try { process.kill(-chromePid, 'SIGKILL'); } catch { /* gone */ } } rmSync(root, { recursive: true, force: true }); });
  const script = spawn(process.execPath, [join(here, '..', '..', 'scripts', 'e2e', 'webauthn-vectors.cjs'), '--out', root, '--fixture', join(root, 'fixture.swift')],
    { stdio: 'ignore', env: { ...process.env, CHROME: fake } });
  assert.ok(await until(() => existsSync(pidFile) && held.length > 0), 'the script never started the fake Chrome');
  chromePid = Number(readFileSync(pidFile, 'utf8'));
  assert.ok(alive(chromePid));
  script.kill('SIGKILL');
  assert.ok(await until(() => !alive(chromePid)), `webauthn-vectors.cjs was killed and Chrome (pid ${chromePid}) still runs`);
  assert.ok(await until(() => ofRun(root).length === 0), `its profile is left in ${root}`);
});
