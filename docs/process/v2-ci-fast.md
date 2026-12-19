# A full v2 run in about 15 minutes instead of 50

Status: built 2026-11-30 on the join after its round twelve (3582341c), as eleven commits; taken onto the join as ten
cherry-picks (adaa4f37..21299471), its first, ec57fc9e, being in already by the race-fix merge 70d132a4. Measured here
where a Mac can measure it. The rest is estimated and says how, and the lead's GitHub runs will replace the estimates.

## Where the 50 minutes went

From the green runs 46276936376 (`v2 linux`, 51.5 min) and 46267344514 (`v2 macos`, 31.7 min). Every job builds
everything (`scripts/test.sh` runs `swift build`, then `swift test` builds the test targets), so each job paid the whole
build:

| job | setup | build (products + tests) | Swift tests | web tests |
|---|---|---|---|---|
| linux core | 0.8 min | 3.5 + 8.6 min | 37.4 min | 1 min |
| linux host | 1 min | 3.9 + 9.0 min | 3.6 min | 1 min |
| linux platform | 1 min | 6.6 + 14.3 min | 2.8 min | 1 min |
| linux pages | 1 min | 3.7 + 9.2 min | 0.4 min | 1 min |
| macos core | 0.5 min | 2.7 + 7.3 min | 19.6 min | 1 min |

Linux core's 37.4 test minutes were 17.7 minutes of tests and then 19.5 minutes of one test.
`MacSleepLimitsTests.aWaitForASlotPastItsLimitInAwakeTimeIsBusy` raced its stand-in clock and waited 30 real minutes
(commit 1, below).

## The five changes

1. **A wait reads its start before anyone can see it waiting** (ec57fc9e, taken ahead by the join).
   - What: `TestLock.acquire`, `Shell.run` and vs-heavy now read their start before the event a test watches for (the
     ticket, the spawned command, the fork).
   - The proof, with no time waited for: three forced-order tests, red without the fix and green with it.
   - The guard: a 10-minute limit per test on the two fake-clock suites, counted from the test's own start, with their
     waits cancelled at the limit.
   - Effect: **measured from the log**. Linux core's tests drop from 37.4 to about 17.7 min, the moment every other test
     had ended.
2. **Concurrency.**
   - What: on any branch but v2, a newer run cancels the older one. On v2, every run, a push or by hand, has a group of
     its own: none is cancelled, and none is left pending.
   - Effect: **estimated**. A superseded branch run stops within a minute of the next push instead of holding a runner
     for 30 to 50 minutes. The macOS runner held for an hour on 2026-11-29 is that case.
3. **The build cache** (`scripts/ci/build-cache.sh`, GitHub's own `actions/cache` restore and save, pinned).
   - Measured here, a fresh checkout simulated on a restored build: 7 s and nothing compiled with
     `-enable-incremental-file-hashing`, against 408 s and everything without it. A cold build took 516 s, and one changed
     file recompiled alone in 6 s.
   - Effect: **estimated**. Each job's 10 to 21 min of build becomes the restore plus what changed: about 1 to 3 min
     warm. A push that changes `Package.resolved` or the toolchain builds cold, as before.
4. **Core in four shards** (`scripts/ci/shard.sh`, `core-shard.sh`, weights in `suite-times.txt`).
   - Effect: **estimated** from the weights (see "The shards' balance", below). Core's tests of about 17.7 min on Linux
     and 19.6 on macOS become about a quarter each, plus each shard's own restore and web tests.
5. **The join's recorded selection base** (`scripts/ci/selection-base.txt`, `select-tests.sh base`).
   - Effect: **estimated**. A selected run on a join push tests what changed since the last green full pair, instead of
     since the merge base with v2.

**Together, estimated:**
- Linux warm: about 11 to 12 min wall. A core shard is about 4 to 5 min of setup, restore and build, about 5 of tests and
  1 of web tests. Host is about 9.5 and platform about 8.5.
- Linux cold (a new toolchain or `Package.resolved`): about 21 min.
- macOS warm: about 10 to 11 min.

## The shards' balance

`scripts/ci/suite-times.txt` was measured on 2026-11-30, one test at a time on a 12-core Mac:
- **macOS:** 2478 s over 605 suites.
- **Linux:** estimated. macOS's seconds for the suites both run, plus 1.8 s a test for the 985 tests macOS skips. That
  rate is what remains of the Linux runner's 4 × 17.7 core test minutes once the shared suites are taken out.
- **The split** (`scripts/ci/shard.sh show OS 4`) is 976 s a shard on Linux and 619 s on macOS, even to 0.1 s.
- **Estimate per shard, on four cores:** about a quarter of each, at best 4 min (Linux) and 2.6 min (macOS) of tests. Real
  shards will run longer, because the measured seconds are one test at a time, and a shard's longest serialized suite sets
  its floor. The longest one-at-a-time suites are under 3.1 min (`LeadAdvanceTests` 184 s, `LeadToolsetTests` 154 s).
- **Measured end to end on this Mac** (each shard through `scripts/test.sh` with the unsharded run's options plus its
  skip, four tests at a time):
  - shard 1: 3444 tests in 195 s
  - shard 2: 909 in 84 s
  - shard 3: 816 in 99 s
  - shard 4: 833 in 129 s

  6002 tests together: the unsharded run's 5990 plus the 12 lint tests added since, each run exactly once. Shard 1 runs
  longest: it holds the 477 small suites, and their per-test overhead isn't in the one-at-a-time seconds. The slowest
  shard sets the time: 195 s here, against about 127 s for an even split.
- **Refreshing a column:** `scripts/ci/suite-times.sh OS EVENTS`, from a run one test at a time. Measure in pieces of under
  15 minutes, one `--filter` each, so a heavy slot isn't held long.

## "passed after N seconds" is time in line, not slowness

The 30 longest "passed after" tests and suites on each runner are 900 to 2242 s each. Linux core's are scheduled at the
run's start and end at minute 15 to 18, and so are macOS core's. Each of those figures is the moment the test ended,
because Swift Testing starts every test's clock when it schedules it, all at once (docs/process/v2-server-ci.md, "Reading
a run's test times"). They aren't starvation: the width cap already holds a run to a test a core (probed). The only real
outlier was the race in commit 1. No cap on process-spawning tests was built, because no measurement showed contention
(the lead's call). The real cost of each suite, one test at a time, is in `scripts/ci/suite-times.txt`.

## The cache: what it can and can't do

- It holds only `.build`. The scripts, workflows, test lists and judging come from the commit's checkout, made before the
  restore, and every test runs.
- A stale build can't stand in for a changed file: the checkout gives every file a new time, and the driver recompiles
  any file whose bytes differ (measured above).
- A tampered build could pass a run wrongly, so who can write one matters:
  - The workflows run only on a push or by hand, never on `pull_request`, so a fork's code never runs in this repository.
    A fork's own runs write the fork's caches.
  - GitHub scopes caches by branch: a run reads its own branch's caches and the default branch's (`main`), never a sibling
    branch's. So writing a cache that v2 reads takes push access to v2, or to `main` with workflow code naming v2's key.
  - The key's REF part adds that a v2 run restores only keys naming v2.
- The nightly builds from nothing: a daily build no cache touched.

## What a GitHub run must still show

The lead dispatches these after the push:
- A warm run's restore time and size on each runner. The Linux `.build` size is unmeasured, and the 6000 MB bound may need
  raising.
- That GitHub really scopes and evicts as above. The repository's 10 GB cache quota is the user's setting, unchanged.
- Each shard's minutes, against the estimates.
- The concurrency groups cancelling a superseded branch run and leaving v2's runs alone.
- The API check of the recorded base from a runner (it runs unauthenticated, at 60 requests an hour per address).
