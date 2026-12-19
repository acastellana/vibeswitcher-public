# A finished task's folder doesn't outlive its work

2026-11-29. For v2's lead (the tool server's `cleanup`, `status` and `auto_advance`; `Sources/VibeCore`).

## The problem

Only a merge into the base leads to cleanup. A task that ends another way (kept, report-only, delivered as a branch
of a nested clone) keeps its worktree, its build folders and its nested clones for good: `cleanup` refuses a kept
task without `force`, and `force` drops everything. On 2026-11-28 this project's worktrees folder held 52 GB in 118
folders and the disk fell to 7 GB; the lead bundled 70 clones and removed 75 folders by hand.

## What a task's folder holds

- **Its repositories**: the worktree itself (a checkout of the project's repository on `agent/<slug>`), and every
  repository nested in it (a folder with a `.git`, at any depth: a v2 task's clone under `.vibeswitcher/`). Not the
  ones inside a folder named `.build` or `node_modules`: those are a build's dependency checkouts.
- **Its commits**: per nested repository, every ref it has (`git for-each-ref`, whole: branches, tags, the stash,
  notes, its remotes' branches, a tool's own namespace) and a detached HEAD. For the worktree only `agent/<slug>`
  and its HEAD (the project's other branches, tags and stash aren't the task's, and stay).
- **Its uncommitted files**: per repository, what `git status` lists with untracked files (modified, staged,
  untracked), and what git ignores there outside the build folders (a `.env`, a local settings file, a log beside a
  clone).

Not counted, so never saved: build folders (`.build`, `node_modules`), commits only a reflog reaches, a clone's own
config, remotes and hooks, and the index where it only repeats a file (a restored staged file comes back modified,
not staged).

## What it refuses (round 2, after the independent review)

The rule: **the feature refuses what it doesn't fully understand.** A folder holding any of these is neither archived
nor judged "all in a target": `cleanup` refuses naming it, `auto_advance` leaves it, nothing is touched.

- In a nested repository: linked worktrees of its own (`.git/worktrees` not empty: their HEADs and indexes are
  theirs); Git LFS objects of its own (`.git/lfs/objects` not empty: no bundle carries them); more than one stash
  entry (only the newest is a ref); a merge, rebase, cherry-pick, revert or bisect under way; a ref named
  `refs/head` (the name a detached HEAD is bundled under).
- In the worktree: a ref git keeps per worktree (`refs/bisect/*`, `refs/worktree/*`, `refs/rewritten/*`: it goes
  with the folder); the same operations under way.
- In either: a file marked skip-worktree or assume-unchanged (`git ls-files -v`: git doesn't say whether it was
  edited); a file staged and changed or deleted since, or unmerged (the staged version is in no commit and no
  file; **refused, not saved**: the index isn't archived); a `.git` that is a file (a submodule, a worktree of a
  repository elsewhere); an untracked repository the walk didn't take (inside a build folder); a tracked file or
  link whose place a repository took.

## Where the archive lives

`<project>/.vibeswitcher/task-archive/<slug>/<yyyyMMdd-HHmmss>/` (`.vibeswitcher/` is already git-ignored), one
folder per archiving, none ever removed by the product:

- `branches.bundle`: one self-contained git bundle of every commit above (it needs no other repository to
  restore), each ref under its repository's number: `refs/r<n>/heads/<branch>`, `refs/r<n>/tags/<tag>`,
  `refs/r<n>/head` (a detached HEAD), `refs/r<n>/stash`. `r0` is the worktree.
- `uncommitted.tar.gz`: the uncommitted files, by their path from the worktree's top.
- `manifest.json`: the task, the date, and per repository its path in the worktree, each ref with its commit, the
  branch HEAD was on, and each uncommitted file with its status (deletions too).

## What triggers it

A task marked **kept**, whose folder is still there:

- `cleanup(task)`, by the lead: every step below. For a kept task `force` is no longer needed and never skips the
  archive (to drop a kept task's work for good it is first marked abandoned, as before).
- `auto_advance`, by itself, once per pass: **only step 1's lossless case** (a clean tree, every commit in a
  target), with no live session in the folder, nothing working from it (below), and the task not opted out
  (`auto_advance: false`, or `keep_folder`). A kept task whose work is not contained is never archived and removed
  by itself: kept sometimes means the user works from that folder (a runbook clone, an app run side by side).
  Status's disk line names it, and the lead decides.

In this order:

1. **Contained?** With no uncommitted or ignored file anywhere (outside build folders), and every commit above an ancestor of a target branch of the
   project's repository (the base, `archive_targets:` in workflow.md, and `cleanup`'s `target:`; never a task's own
   `agent/…` or `archive/…` branch, which a cleanup deletes), nothing needs an
   archive: the folder and `agent/<slug>` are removed, and the reply names the target holding each tip.
2. **Otherwise archive everything** (all of the task's refs, contained or not, so a restore is whole): the refs are
   fetched into a scratch repository and bundled from it; the files are packed.
3. **Verify, before anything is removed**: `git bundle verify`; the bundle is cloned into a second scratch
   repository and every ref must be there at its commit; the tar is unpacked and each file compared, byte for byte,
   with the one in the folder. Any failure: nothing is removed, the reply says what failed, and the partial archive
   folder is left marked `failed`.
4. **Look again**: the refs and the uncommitted files (path, size, modified time) are read once more and must be
   what was archived; a change since refuses the removal.
5. **Move aside, under the board's lock**: the task is read again (still kept, no `keep_folder` set meanwhile: a
   hold set during the archive wins, and one set after the move is refused, saying the folder is going), nobody
   works from the folder, and one `rename` moves it to `<project>/.vibeswitcher/task-holding/<slug>-<stamp>` (the
   same volume, the same depth), its worktree locked in git first so that no `git worktree prune` elsewhere takes
   its HEAD and index while it is away (a worktree someone locked already is refused). A board that can't be
   written after the move (a full disk) puts it back. From here nothing reaches it by its path: there is no window between the last
   look and the removal.
6. **Read it there**: the folder in the holding place must be exactly what step 2 archived (the manifest's
   snapshot), or still all in a target, with no process in it (one that was inside came with it). Anything else
   puts it back by the same rename; when its place was taken meanwhile, it stays whole in the holding place with
   `<slug>-<stamp>.failed.txt` beside it saying where it is. Nothing is half-deleted at the task's path.
7. **Delete**: git is told where the worktree is (`git worktree repair`) and removes it; `agent/<slug>` is deleted
   only while it is at the commit that was read (`git update-ref -d <ref> <commit>`): a branch that moved stays,
   and the reply says so. The task stays `kept`, with where its archive is. The reply says what was archived: the
   bundle (its refs, its size), the files, and the restore command.

## Restoring

`restore_task(task)`: one command. From the latest archive it puts `agent/<slug>` back at its commit, adds the
worktree, makes each nested repository again (`git init`, its branches fetched from the bundle, HEAD on the branch
it was on; its stash stored the way git stores one, so `git stash list` shows it), unpacks the uncommitted files
over them and removes the files that were deleted. Nothing is made or written through a link: each component of a
nested repository's path, and of each file's folder, must be a folder in the new worktree (a link there refuses
the rest, with the worktree and its branch back). Refused, nothing
changed, when the worktree's folder is there or `agent/<slug>` exists at another commit. Without the product:
`git fetch <bundle> 'refs/*:refs/restored/*'` in any clone, and `tar -xzf`; the manifest says so.

## What is never removed

- **A held folder**: `update_task(task, keep_folder: true, reason: …)` holds a task's folder, whatever its state;
  both the automatic removal and `cleanup` refuse it, naming the reason, until `keep_folder: false` clears it.
  Status marks such tasks.
- **A running task**: `auto_advance` never ends a session to remove a folder; with a live session in it, it waits.
  `cleanup` ends the task's own sessions first, as it always has, and removes nothing if one won't end.
- **A folder someone is working from**, refused naming what was found, never ended (plain cleanup of a merged task
  ends such processes; this one doesn't, since the task isn't merged):
  - a process whose working folder is inside it (the user's shell, a session of theirs), after the task's own
    sessions are ended (`SessionStrays.inside`, the kernel's record of each process's working folder);
  - a process whose program is inside it, whatever its working folder (an app opened from its build folder):
    `SessionStrays.runFrom`, the kernel's name for each process's executable (`proc_pidpath` on the Mac,
    `/proc/<pid>/exe` on Linux), read from the process table like the working folders: no task port, no open-file
    inspection. `auto_advance`'s lossless removal checks both too;
  - anything modified in the last five minutes: each repository's folder, its git folder's HEAD, index and
    logs/HEAD, and each uncommitted file, by modification time alone. No other process's open files are looked
    at, so a file held open for writing is seen by its last write, not by the descriptor.
- **A task that isn't kept or finished**: nothing changes for planned, running, review, blocked or failed tasks.
- **Something that isn't the task's worktree** at its path (`Worktrees.strayFolder`): as before.
- **A commit or file not in a verified archive or a target** (steps 3 and 4).
- **A team task's members**: a kept task with member worktrees is refused for now, nothing touched (said in the
  reply); archiving members is left for later.
- A repository git can't be run in safely (`GitGuard` refuses it), or an untracked nested repository the walk
  didn't take: refused, nothing touched.

## Status

- One line, always (sizes are measured in the background, at most every ten minutes, so status never waits on
  them): `Task folders: 52 GB in 118; finished tasks hold 41 GB (largest: a 1.2 GB, b 900 MB, c 700 MB).`
  Finished here: merged, folded, abandoned, reverted, or kept with no live session.
  A kept task's folder is said as kept (`cleanup archives it first`), a held one as held with its reason.
- A warning when finished tasks hold more than `finished_folders_gb:` (workflow.md, default 5): what cleanup would
  free, and that a kept task is archived first.

## Safety of the tests

Every test runs in a `Scratch` repository; the code takes the project root from the toolset, never from the
environment, and removes only what it itself moved from `Worktrees.path(root:slug:)` of that root into that root's
holding place.
