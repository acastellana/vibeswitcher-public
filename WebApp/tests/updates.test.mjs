// Check for Updates on This node (js/updates.js, the server's UpdateWatch.value).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { updateFacts, checkedWords, checkNowLine, updateLine } from '../js/updates.js';

const commit = 'a'.repeat(40);

test('up to date says so, with the line that checks now', () => {
  const facts = updateFacts({ checkedAt: '2026-11-22T08:00:00.000Z', commit: null, aheadBy: null, install: null, problem: null });
  assert.equal(facts.tone, 'done');
  assert.match(facts.state, /^Up to date/);
  assert.deepEqual(facts.lines.map((line) => line.text), [checkNowLine]);
  assert.equal(facts.checkedAt, '2026-11-22T08:00:00.000Z');
});

test('a newer build names it, with the one line that installs it and switches to it, and no switch line', () => {
  const facts = updateFacts({ checkedAt: '2026-11-22T08:00:00.000Z', commit, aheadBy: 3, install: 'vibeswitcher update', problem: null });
  assert.equal(facts.tone, 'needs-you');
  // The short hash a person reads (D18): 7 characters.
  assert.match(facts.state, /: aaaaaaa \(3 commits ahead\)/);
  assert.deepEqual(facts.lines.map((line) => line.text), [updateLine, checkNowLine]);
  assert.equal(updateLine, 'vibeswitcher update');
  // Never install-then-switch (2026-12-03: after `update` a `switch` line is a no-op at best), whatever an older
  // server's install text says.
  const older = updateFacts({ checkedAt: '2026-11-22T08:00:00.000Z', commit, aheadBy: 3, install: `scripts/install-node.sh ${commit}`, problem: null });
  assert.deepEqual(older.lines.map((line) => line.text), [updateLine, checkNowLine]);
  for (const line of [...facts.lines, ...older.lines]) assert.doesNotMatch(line.text, /vibeswitcher switch|install-node/);
});

test('a newer commit not yet installable is named with each workflow\'s state, beside the offer or up to date', () => {
  const newest = 'c'.repeat(40);
  const pending = { commit: newest, aheadBy: 5, workflows: [{ name: 'v2 linux', state: 'success', run: 3 }, { name: 'v2 macos', state: 'in_progress', run: 4 }] };
  const offered = updateFacts({ checkedAt: '2026-12-03T08:00:00.000Z', commit, aheadBy: 3, install: 'vibeswitcher update', problem: null, pending });
  assert.match(offered.state, /aaaaaaa \(3 commits ahead\)\. Newer, not installable yet: ccccccc \(5 commits ahead\): v2 linux success, v2 macos in_progress$/);
  assert.deepEqual(offered.lines.map((line) => line.text), [updateLine, checkNowLine]);
  // Nothing installable ahead: up to date, and what it waits for.
  const waiting = updateFacts({ checkedAt: '2026-12-03T08:00:00.000Z', commit: null, aheadBy: null, install: null, problem: null, pending });
  assert.equal(waiting.tone, 'done');
  assert.match(waiting.state, /^Up to date.*Newer, not installable yet: ccccccc .*v2 macos in_progress$/);
  assert.deepEqual(waiting.lines.map((line) => line.text), [checkNowLine]);
  // Check now's words say it too.
  assert.match(checkedWords({ commit, aheadBy: 3, pending }), /aaaaaaa \(3 commits ahead\) Newer, not installable yet: ccccccc/);
  assert.match(checkedWords({ checkedAt: '2026-12-03T08:00:00.000Z', pending }), /newest build\. Newer, not installable yet: ccccccc/);
});

test('a failed look says why, and a scratch node shows nothing', () => {
  const failed = updateFacts({ checkedAt: null, commit: null, aheadBy: null, install: null, problem: 'gh has no token' });
  assert.equal(failed.tone, 'unknown');
  assert.equal(failed.problem, 'gh has no token');
  assert.match(failed.state, /last try failed/);
  // Up to date once, then a failed look: still up to date as of then, the problem said.
  const stale = updateFacts({ checkedAt: '2026-11-22T08:00:00.000Z', commit: null, aheadBy: null, install: null, problem: 'offline' });
  assert.equal(stale.tone, 'done');
  assert.equal(stale.problem, 'offline');
  assert.equal(updateFacts(undefined), null);
  assert.equal(updateFacts(null), null);
});

// The pending switch (2026-12-05: `vibeswitcher update` and `switch --when-quiet`, the server's PendingSwitches.Shown):
// a newer build available, then installed and switching when quiet (what it waits on), then switched.
test('a pending switch says where the newer build is: available, installed and switching when quiet, switched', async () => {
  const { switchFacts } = await import('../js/updates.js');
  const expires = '2026-12-05T18:00:00.000Z';
  const available = updateFacts({ checkedAt: '2026-12-05T08:00:00.000Z', commit, aheadBy: 1, install: 'vibeswitcher update', problem: null });
  assert.equal(available.tone, 'needs-you');
  assert.match(available.state, /^A newer build on v2 that you pushed: aaaaaaa/);
  assert.deepEqual(available.lines.map((line) => line.text), [updateLine, checkNowLine]);
  // Approved, installing: no second install offered.
  const approved = updateFacts({ checkedAt: '2026-12-05T08:00:00.000Z', commit, aheadBy: 1, install: null, problem: null }, { state: 'approved', commit, expires, line: 'x' });
  assert.equal(approved.tone, 'working');
  assert.match(approved.state, /^Approved: build aaaaaaa is installing; the node switches to it by itself at the first quiet moment, until \d\d:\d\d$/);
  assert.deepEqual(approved.lines.map((line) => line.text), [checkNowLine]);
  // Installed, switching when quiet, with what it waits on.
  const waitingOn = ['ttys004 (Worker: fix-login)', 'ttys005 (Verifier: fix-login)'];
  const installed = updateFacts({ checkedAt: '2026-12-05T08:00:00.000Z', commit, aheadBy: 1, install: null, problem: null }, { state: 'installed', commit, expires, line: 'x', waitingOn });
  assert.equal(installed.tone, 'working');
  assert.match(installed.state, /^Installed, switching when quiet: build aaaaaaa, .* \(waiting on 2 sessions\)$/);
  assert.deepEqual(installed.waitingOn, waitingOn);
  assert.deepEqual(installed.lines.map((line) => line.text), [checkNowLine]);
  // Switched: done, even before the new build's first look.
  const switched = updateFacts(null, { state: 'switched', commit, line: 'x' });
  assert.equal(switched.tone, 'done');
  assert.equal(switched.state, 'Switched to build aaaaaaa');
  // Expired: the offer again, and why.
  const expired = updateFacts({ checkedAt: '2026-12-05T08:00:00.000Z', commit, aheadBy: 1, install: null, problem: null }, { state: 'expired', commit, line: 'x' });
  assert.equal(expired.tone, 'needs-you');
  assert.match(expired.state, /aaaaaaa \(1 commit ahead\)\. The approval to switch to build aaaaaaa expired/);
  assert.deepEqual(expired.lines.map((line) => line.text), [updateLine, checkNowLine]);
  // Nothing pending, nothing kept: no section.
  assert.equal(updateFacts(null, null), null);
  assert.equal(switchFacts({ state: 'nonsense', commit }), null);
});
