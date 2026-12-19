# v2 clones from a warm build

Measured 2026-11-29 on this Mac (12 cores, 460 GB APFS volume at 93% full) with the v2 join at `cb3490b6`. Builds
and tests ran under `vs-heavy`, whose slot gave 4 to 7 cores (`VS_HEAVY_CORES`, in the raw lines below). Each row
gives the 1-minute load as the step started. A timing row was taken at a load of 3.4 to 8. A row at a higher load is
named as such, and those are the correctness checks, not timings. A build is test.sh's `heavy_swift build`. A
focused test is the tree's own `bash scripts/test.sh --filter FuzzyMatchTests`, which builds the tests, runs them,
then runs test.sh's fixed steps (the injection audit and the web tests): about 90 to 115 s even when nothing
compiles. "Rebuilt" counts the `.o` files written by the step out of all `.o` files in the build folder. "Disk" is
what `df` lost, which on APFS is the honest figure: a `du` counts hard-linked and cloned blocks again. "Peak" is the
largest summed RSS of the processes whose command line named the tree, sampled each second.

## The table

| Approach | Build, s | Focused test, s | Disk | Rebuilt | Peak RSS | Load | What goes wrong |
|---|---|---|---|---|---|---|---|
| Today: fresh `git clone` in the worktree, built there (`E0`) | 161 (4 cores) | 369 | 3.7 GB per clone (`du` 3.25 GB) | 901/901, then 974 more | 2.5 GB / 3.7 GB | 8.0 / 15.5 | Every task pays all of it. 5 or 6 at once filled the disk and kept memory at "warning". |
| (1) `cp -c -R` of a warm `.build` into the new clone (`E1`) | fails after 73 | not run: the build fails | 23 MB | 0 | 0.3 GB | 3.6 | The SDK's precompiled modules record their ModuleCache path: `precompiled file … was compiled with module cache path '…/tiny/.build/…', but the path is currently '…/tiny2/.build/…'`. |
| (1b) the same without its ModuleCache (`E1b`) | 125 | not run: no warmer than `E0`'s 369 | 1.4 GB | 901/901 | 2.6 GB | 3.4 | Everything rebuilds: SwiftPM and llbuild key every product on absolute paths, so the copy saves nothing. |
| (2) a fixed scratch path shared by a fresh checkout (`E2`) | 99 | 273 | ≈0 | 0, then 952 | 2.5 GB / 6.0 GB | 5.1 / 4.6 | A new checkout gives every file a new mtime, so the test build recompiles almost all of it. Two builds on one scratch path at once serialize on SwiftPM's lock ("Another instance of SwiftPM is already running using '…/shared-scratch', waiting"), and two trees sharing one scratch path recompile each other's changes back and forth. |
| (3) the SDK module cache shared, cold build otherwise (`E4`) | 133 | not run: no warmer than `E0`'s 369 | 1.4 GB | 901/901 | 2.7 GB | 4.6 | A 17% cut, nothing more. The dependency checkouts are 89 MB, and SwiftPM's own cache already shares them. |
| (4) a fixed-path slot reused in place: `git checkout` of the new commit (`E3a`–`E3c`, `E3p`) | 19 (0 files differ) to 84 (148 files) | 91 (0 files) to 281 (169 files) | ≈0 | 0 to 24, then 0 to 943 | 1.9–2.7 GB / 2.5–5.3 GB | 4.7–6.9 | Fast only while the slot already holds something close. Its first test build after a far commit is nearly cold. |
| **(4) as built: edit in the worktree's clone, build in a slot through `--run`** | | | | | | | |
| — `scripts/v2-clone.sh NAME`, clone and claim (`R0`) | 1.2 | — | 154 MB (`du` 549 MB: objects are hard links) | — | — | 5.2 | — |
| — sync with nothing changed, or a 405-file branch switch (`R1`, `R4`) | 0.5 / 0.45 | — | ≈0 | — | — | 5.2 / 6.2 | — |
| — first run, slot at the same commit (`R2`, `R3`) | 18 | 117 | 10 MB / 73 MB | 0 | 1.0 GB / 2.5 GB | 4.8 / 5.8 | — |
| — a 405-file branch away from the slot (`R5`, `R6`) | 77 | 241 | ≈0 | 606 / 808 | 3.6 GB / 4.1 GB | 6.2 / 6.4 | — |
| — one source file edited, not committed (`P1`; a correctness check, at a high load) | — | 114, red | 66 MB | 1 | 2.3 GB | 22.5 | — |

Every row started from a fresh clone. The `E` rows came from scratch clones in the worker's worktree. The `R` and
`P` rows came from a fresh `m1` clone, through `--run` into `<main>/.vibeswitcher/v2-slots/slot-1`.

The focused tests for (1), (1b) and (3) weren't run. (1) fails at its build. (1b) and (3) had already recompiled
901/901 objects, so their test builds can be no warmer than `E0`'s cold 369 s. Each run would also have left about
3 GB behind, with 26 GB free against the 20 GB floor. Two peak figures in the raw lines are sampler misses, not
real figures: `S1` (18 MB) and `P3b` (38 MB). The raw lines are in the appendix.

## The planted change: no stale product can make a test pass

The slot runs exactly the clone's working tree. `--run` records that tree as a commit without touching the clone's
branch or index: a private index, `git add -A`, `write-tree`, `commit-tree`. The slot fetches that commit and checks
it out with `--force`. git writes every changed file anew, with a new mtime and inode, so llbuild sees each one as
changed. Files that aren't in the tree go away: git removes the files the last tree had, `git clean -ffd` removes
untracked files, and `git clean -ffdx -- Sources Tests Keeper` removes ignored files SwiftPM would compile. Through
the script, with the edit left uncommitted in the clone:

| Step | Result | Rebuilt |
|---|---|---|
| `P1`: `FuzzyMatch.score` returns 1 for an empty needle | **red**: `Expectation failed: FuzzyMatch.score("", "project-c") == 0` | 1 |
| `P2`: the edit taken back | green | 1 |
| `P3`: a new, untracked test file expecting the planted value | **red**: `FuzzyMatchPlantedTests … Expectation failed` | 0 (compiled by the step before) |
| `P4`: that file deleted | green, and the suite is gone from the run | 367 (SwiftPM recompiles a module whose file list changes) |

The first design (a link to the slot, `P1`/`P2a`/`P2b`) showed the same: red, green, red, each with 1 file rebuilt.

## Editing in a slot: the permission finding

The first design made `.vibeswitcher/NAME` a link to a slot outside the worktree. An Edit through it stopped on
Claude Code's permission prompt ("Allow: Edit FuzzyMatch.swift", naming the path through the link), which only the
user can answer, so the lead stopped the session. A worker can't edit files outside its worktree, through a link or
by the real path, without a permission the user hasn't given.

What a worker can do there without a prompt is run Bash commands. Builds, tests, `git status` and `du` in slot-1
went through without one, both run directly and through the script. So the design keeps every edit in the worktree:

- **(a) Edit in the worktree, build in the slot (built: `scripts/v2-clone.sh`).** The worker's source of truth is a
  normal `git clone` inside its worktree, as before but with no `.build` (154 MB). `--run` syncs the working tree
  into the slot by commit, with uncommitted edits, new files and deletions included (ignored files aren't, and it
  says so), and streams the command's output back with the slot's paths rewritten to the clone's. The sync's
  overhead is 0.5 s. The lead fetches the worker's commits from the clone as before.

  What breaks:

  - A worker that runs `swift build` or test.sh in the clone itself makes a cold `.build` there. The contract says
    not to.
  - SourceKit in the clone has no build to index.
  - A file added or removed recompiles its whole module (SwiftPM, any tree).
  - With every slot busy, the clone builds itself, cold, as today.
- **(b) Edit in the slot directly.** This needs the user to make the slots folder a working directory for the
  project's sessions: `"permissions": { "additionalDirectories": ["/Users/user/dev/vibeswitcher/.vibeswitcher/v2-slots"] }`
  in the project's `.claude/settings.local.json`. `.claude/settings.json` works too, once the workspace trust dialog
  is accepted. `--add-dir` does the same for one session (https://code.claude.com/docs/en/permissions.md, "Working
  directories". The key is confirmed there; that its value is a list of paths is from memory of the settings
  reference, not checked here). Even then, edits follow the session's permission mode, and a write through a link
  counts only if the target's folder is listed. That is the user's decision to make, not the worker's or the lead's.
- **(c) Recommended: (a).** It needs no new permission, its overhead is half a second, and it keeps the warm build.

## How to use it

In the task's worktree, in place of the `git clone` line:

```sh
bash scripts/v2-clone.sh NAME [BRANCH]                                  # clone; edit and commit in .vibeswitcher/NAME
bash scripts/v2-clone.sh --run NAME -- bash scripts/test.sh --filter X  # every build and test: never in NAME itself
bash scripts/v2-clone.sh --release NAME                                 # when done (removing NAME does the same)
```

After a merge into the join, the lead runs `bash scripts/v2-clone.sh --refresh` (in its own worktree). That checks
the join out in a free slot and builds it, so the next task starts at the join with 0 files to compile.
`--status` lists the slots.

The pool holds 4 slots by default (`--pool N`), each about 3.3 GB that stays put, 13 GB in all, against 3.7 GB per
task today. A task's slot is the free one whose last build is closest to its branch.

## Appendix: the raw lines

Each measured step, as the harness wrote it. The `E`, `W`, `S` and the first design's `P` lines come from a run of
`scripts/v2-clone.sh`'s first design, and the `R` and `P` lines with `cloneDuMB` from the design as built. `secs` is
the wall time, `writtenMB` the bytes of build files written, `duMB` the build folder's size, `dfDeltaMB` what `df` lost,
and `load1` the 1-minute load at the start. `P3` ran with a filter that left out its planted suite, so it proves nothing.
`P3b` is the same step with a filter that runs the suite.

```text
E0-cold	build	status=0	secs=161	o_rebuilt=901/901	writtenMB=1362	duMB=1452	dfDeltaMB=1960	peakRSS_MB=2540	load1=8.02	VS_HEAVY_CORES 4
E0-cold	test	status=0	secs=369	o_rebuilt=974/1875	writtenMB=1786	duMB=3247	dfDeltaMB=1733	peakRSS_MB=3706	load1=15.51	VS_HEAVY_CORES 4
W2-width2	build	status=0	secs=15	o_rebuilt=0/1875	writtenMB=779	duMB=3250	dfDeltaMB=6	peakRSS_MB=972	load1=4.84	VS_HEAVY_CORES 6
E1-cpc-elsewhere	build	status=1	secs=73	o_rebuilt=0/1869	writtenMB=27	duMB=3795	dfDeltaMB=23	peakRSS_MB=265	load1=3.58	VS_HEAVY_CORES 6
E1b-cpc-elsewhere-noMC	build	status=0	secs=125	o_rebuilt=901/1875	writtenMB=1265	duMB=3754	dfDeltaMB=1423	peakRSS_MB=2639	load1=3.35	VS_HEAVY_CORES 6
E2-samepath-freshclone	build	status=0	secs=99	o_rebuilt=0/1875	writtenMB=819	duMB=3251	dfDeltaMB=-90	peakRSS_MB=2501	load1=5.08	VS_HEAVY_CORES 6
E2-samepath-freshclone	test	status=0	secs=273	o_rebuilt=952/1875	writtenMB=2332	duMB=3262	dfDeltaMB=17	peakRSS_MB=5960	load1=4.64	VS_HEAVY_CORES 7
E3a-slot-tip-to-tip10-169files	build	status=0	secs=60	o_rebuilt=24/1875	writtenMB=856	duMB=3261	dfDeltaMB=7	peakRSS_MB=2297	load1=5.10	VS_HEAVY_CORES 6
E3a-slot-tip-to-tip10-169files	test	status=0	secs=281	o_rebuilt=943/1875	writtenMB=2406	duMB=3268	dfDeltaMB=83	peakRSS_MB=5321	load1=5.44	VS_HEAVY_CORES 6
E3p-slot-tip10-to-tip5-148files	build	status=0	secs=84	o_rebuilt=24/1875	writtenMB=851	duMB=3269	dfDeltaMB=0	peakRSS_MB=2696	load1=4.88	VS_HEAVY_CORES 6
E3p-slot-tip10-to-tip5-148files	test	status=0	secs=270	o_rebuilt=838/1875	writtenMB=2362	duMB=3272	dfDeltaMB=268	peakRSS_MB=5029	load1=4.72	VS_HEAVY_CORES 6
E3b-slot-tip5-to-tip-29files	build	status=0	secs=41	o_rebuilt=0/1875	writtenMB=780	duMB=3272	dfDeltaMB=111	peakRSS_MB=1905	load1=6.85	VS_HEAVY_CORES 6
E3b-slot-tip5-to-tip-29files	test	status=0	secs=133	o_rebuilt=29/1875	writtenMB=1771	duMB=3273	dfDeltaMB=229	peakRSS_MB=4760	load1=6.45	VS_HEAVY_CORES 6
E3c-slot-at-tip-0files	build	status=0	secs=19	o_rebuilt=0/1875	writtenMB=780	duMB=3273	dfDeltaMB=4	peakRSS_MB=1904	load1=6.25	VS_HEAVY_CORES 4
E3c-slot-at-tip-0files	test	status=0	secs=91	o_rebuilt=0/1875	writtenMB=959	duMB=3273	dfDeltaMB=-9	peakRSS_MB=2506	load1=5.95	VS_HEAVY_CORES 4
P1-planted-edit-red	test	status=1	secs=100	o_rebuilt=1/1875	writtenMB=1694	duMB=3274	dfDeltaMB=84	peakRSS_MB=2387	load1=4.34	VS_HEAVY_CORES 4
P2a-checkout-tip-green	test	status=0	secs=100	o_rebuilt=1/1875	writtenMB=1693	duMB=3273	dfDeltaMB=-17	peakRSS_MB=2366	load1=4.38	VS_HEAVY_CORES 4
P2b-checkout-planted-branch-red	test	status=1	secs=100	o_rebuilt=1/1875	writtenMB=1693	duMB=3273	dfDeltaMB=128	peakRSS_MB=2396	load1=4.28	VS_HEAVY_CORES 4
E4-cold-sharedSDKcache	build	status=0	secs=133	o_rebuilt=901/901	writtenMB=1206	duMB=1293	dfDeltaMB=1414	peakRSS_MB=2731	load1=4.55	VS_HEAVY_CORES 4
S1-newslot-via-link-cold	build	status=0	secs=123	o_rebuilt=901/901	writtenMB=1355	duMB=1440	dfDeltaMB=1807	peakRSS_MB=18	load1=3.96	VS_HEAVY_CORES 4
S1-newslot-via-link-cold	test	status=0	secs=347	o_rebuilt=974/1875	writtenMB=1777	duMB=3228	dfDeltaMB=1774	peakRSS_MB=19	load1=4.48	VS_HEAVY_CORES 4
S2-same-slot-via-realpath	build	status=0	secs=8	o_rebuilt=0/1875	writtenMB=23	duMB=3228	dfDeltaMB=13	peakRSS_MB=50	load1=3.68	VS_HEAVY_CORES 4
R0-fresh-clone	clone	status=0	secs=1.22	o_rebuilt=0/1875	cloneDuMB=548	dfDeltaMB=154	peakRSS_MB=26	load1=5.20	
R1-sync-0files	noop	status=0	secs=.50	o_rebuilt=0/1875	cloneDuMB=549	dfDeltaMB=0	peakRSS_MB=14	load1=5.20	
R2-run-0files	build	status=0	secs=18.47	o_rebuilt=0/1875	cloneDuMB=549	dfDeltaMB=10	peakRSS_MB=1005	load1=4.80	VS_HEAVY_CORES 7
R3-run-0files	test	status=0	secs=116.53	o_rebuilt=0/1875	cloneDuMB=549	dfDeltaMB=73	peakRSS_MB=2486	load1=5.78	VS_HEAVY_CORES 6
P1-uncommitted-edit-red	test	status=1	secs=113.51	o_rebuilt=1/1875	cloneDuMB=549	dfDeltaMB=66	peakRSS_MB=2321	load1=22.47	VS_HEAVY_CORES 4
P2-reverted-green	test	status=0	secs=112.91	o_rebuilt=1/1875	cloneDuMB=549	dfDeltaMB=-5	peakRSS_MB=2514	load1=22.13	VS_HEAVY_CORES 6
P3-untracked-test-red	test	status=0	secs=246.16	o_rebuilt=1/1876	cloneDuMB=549	dfDeltaMB=149	peakRSS_MB=2347	load1=25.07	VS_HEAVY_CORES 6
P3b-untracked-test-red	test	status=1	secs=78.11	o_rebuilt=0/1876	cloneDuMB=549	dfDeltaMB=384	peakRSS_MB=38	load1=12.44	VS_HEAVY_CORES 6
P4-deleted-test-green	test	status=0	secs=202.55	o_rebuilt=367/1876	cloneDuMB=549	dfDeltaMB=6	peakRSS_MB=2964	load1=8.07	VS_HEAVY_CORES 6
R4-sync-405files	noop	status=0	secs=.45	o_rebuilt=0/1876	cloneDuMB=533	dfDeltaMB=-13	peakRSS_MB=14	load1=6.22	
R5-run-405files	build	status=0	secs=77.12	o_rebuilt=606/1876	cloneDuMB=533	dfDeltaMB=29	peakRSS_MB=3645	load1=6.22	VS_HEAVY_CORES 6
R6-back-405files	test	status=0	secs=241.17	o_rebuilt=808/1876	cloneDuMB=549	dfDeltaMB=-170	peakRSS_MB=4091	load1=6.38	VS_HEAVY_CORES 6
```
