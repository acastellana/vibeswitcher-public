# Retiring v1: every project on the node, the app off for good

From today (the app leads every project, the node runs beside it) to v1 retired: every project led by the node, the
app quit and not opened again. It replaces the move-over runbook (branch `v2-move-over`, written for the app kept
beside the node; never joined). Decisions: 2026-12-01 18:25:59 (v2 completely) and 18:51:08 (the four choices).

## How to read it

- **You**: one paste into a Terminal.app window of your own (never a session's window). Each paste is whole: it stops
  at the first failure and can be pasted again, skipping what's done. Approve a Touch ID dialog only when it starts
  with the word the terminal just printed.
- **Lead**: the lead runs it itself and tells you the result; at most you press Run on its shell card. Its commands are
  in [For the lead](#for-the-lead).
- `<PROJECT>`, `<COMMIT>` and the like: the lead gives you each paste with them filled in. `<PROJECT>` is always a
  full path (`/Users/…`), never `~/…`: inside the quotes the shell wouldn't expand `~`.
- Every paste names the installed build's command line, `$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher`, as
  `V`: a bare `vibeswitcher` may be v1's (decision 2026-12-02 11:18:59).

## Contents

- [1. Before the first project](#1-before-the-first-project)
- [2. Move one project](#2-move-one-project)
- [3. VibeSwitcher itself, last](#3-vibeswitcher-itself-last)
- [4. The hooks rule](#4-the-hooks-rule)
- [5. Codex workers and keep-awake](#5-codex-workers-and-keep-awake)
- [6. What you lose on day one](#6-what-you-lose-on-day-one)
- [7. Quit the app for good](#7-quit-the-app-for-good)
- [The trial's owed checks](#the-trials-owed-checks)
- [Backing up the node's record: your decision](#backing-up-the-nodes-record-your-decision)
- [For the lead](#for-the-lead)
- [Checked against the code](#checked-against-the-code)

## 1. Before the first project

**1.1 Lead: the build.** One build on GitHub's `v2` with every item of the minimum (decision 2026-12-01 18:51:08):
main's last merge, keep-awake, Codex workers on the Mac, plus `lead --end` and stop on a holding host. CI green on that
commit (the installer refuses it otherwise). Checks: [Before anything moves](#before-anything-moves).

**1.2 You: install it and run the owed checks.** Three pastes, in order: [4.2's Deny](#42-the-keychain-deny),
[4.6's interrupted switch](#46-the-interrupted-switch), [Part 5's stop](#part-5-the-stop-checks). About 15 minutes.

**1.3 Lead: the record is whole.** The node runs the new build and its record carries its attribute.

**1.4 You: your policy and limits to the node.** The app's working policy and Mac limits, copied once:

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; { [ ! -f "$HOME/.vibeswitcher/policy.md" ] || /usr/bin/install -m 600 "$HOME/.vibeswitcher/policy.md" "$HOME/.vibeswitcher/v2/node/policy.md"; } && "$V" set node_heavy_slots <SLOTS> && "$V" set node_max_sessions <SESSIONS> && "$V" settings --find policy
```

Copies the policy file, sets the two limits (two Touch IDs); ends by printing the node's policy, which should be yours.
(The policy is a file copy because `set policy` can't take a policy longer than the dialog's 200 characters.)

**1.5 You: the pinned tab.** Your notifications from now on (decision 18:51:08, choice 3):

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; "$V" web --localhost
```

Prints an address: open it in your browser, confirm the phrase in the terminal, turn the page's notifications on, then
pin the tab (right-click › Pin). If the page later asks to pair again, paste this again.

## 2. Move one project

About 10 minutes per project, one project at a time. A small one of yours first, a day of real work, then the rest.

**2.1 Lead: before.** Its snapshot of the project's board, branches and worktrees ([Before each project](#before-each-project)).

**2.2 You, in the app: end the app's lead.** In the lead's chat: "finish what is merging, start nothing new". When the
board is quiet, **End Session…** on the project's lead, then on each of its workers and verifiers still running.
Expect: the app lists no session of the project.

**2.3 You: the node's first-run accepts and the lead, one paste.**

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; P="<PROJECT>"; vs_config() { h=$("$V" config held "$1") && printf '%s\n' "$h" && k=$(printf '%s\n' "$h" | /usr/bin/sed -n 's/^accept it with: vibeswitcher config accept //p') && { [ -z "$k" ] || "$V" config accept "$k"; }; }; vs_config "$HOME" && vs_config "$P" && h=$("$V" base show "$P") && printf '%s\n' "$h" && k=$(printf '%s\n' "$h" | /usr/bin/sed -n 's/^accept it with: vibeswitcher base accept //p') && { [ -z "$k" ] || "$V" base accept "$k"; } && "$V" lead "$P" --goal "Carry on from the app lead: read the board first."
```

Accepts your home folder's card if one is held, the project's config, its base branch, then starts the lead: up to
four Touch IDs. Expect, last: `the lead started (session …)`.

- Before you approve the base: the branch `base show` printed is the one this project merges into. If not, Cancel and
  tell the lead.
- `the VibeSwitcher app (or another VibeSwitcher) leads <project> on this Mac: … (pid N)`: a session of the app's team
  still runs. End it in the app, then paste again.
- `can't tell whether the VibeSwitcher app leads …`: paste again.

**2.4 You: the new lead's rules, when it asks.** In its first minutes the lead usually sets its test command and other
rules; that's a held card only a terminal accepts. When the lead or the page says so:

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; P="<PROJECT>"; h=$("$V" config held "$P" --long) && printf '%s\n' "$h" && k=$(printf '%s\n' "$h" | /usr/bin/sed -n 's/^accept it with: vibeswitcher config accept //p') && { [ -z "$k" ] || "$V" config accept "$k"; }
```

Prints every rule it changes, then one Touch ID. Cancel if a rule looks wrong, and tell the lead.

**2.5 Lead: after.** The same board, branches and worktrees, the lead running ([After each project](#after-each-project)).

**What carries over**: the board (`.vibeswitcher/board.json`), the lead's records (`docs/lead/`), `workflow.md`,
every branch and worktree: they are the repository's, read as they are.

**What doesn't**: what the app accepted for the project (redone in 2.3); its open cards, questions and push requests
(ask the new lead to raise again what's still needed); the lead's own chat (the project page's conversation spans
leads); tasks a worker was running when you ended it (the new lead restarts them from the board).

**Back to the app, for one project.** For as long as the app is still there:

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; P="<PROJECT>"; "$V" lead --end "$P" && "$V" status --long
```

Ends this project's lead and its team; the node and other leads run on. Expect `ended: the lead (session …) and N
team sessions of …`. Then start the lead in the app as before. If it asks "`<branch>` moved since the lead last left
it", choose **I Moved It: Take `<branch>` As It Is** when the new commits are the node lead's merges.

## 3. VibeSwitcher itself, last

Its lead runs the v2 work, so it moves after every other project, with 2.1 to 2.5 as any project. Before:

- 1.4 is done (its policy and limits).
- Every v2 task of its board is merged or set aside: a clone's task can't carry over half done.
- Expect one rules card with many rules at 2.4 (its `workflow.md` sets most guard rails).

After: updating the node is yours, one command per new build (the lead names `<COMMIT>`, or leave it out for the newest):

```sh
vibeswitcher update <COMMIT>
```

It names what macOS asks for (your password once for `sudo`, Touch ID for the one approval, Touch ID for the record key,
**Allow** for gh's token), installs the build, records the install as the node's own (no held card), and switches by
itself at the first moment no worker or verifier runs; the leads are told before and after. The lead checks the build
after.

## 4. The hooks rule

**Never press Settings › Agents › Hooks › Uninstall in the app, and never run the app with `--uninstall-hooks`.**
The node's sessions report through the app's installed hook (`~/.vibeswitcher/bin/vibeswitcher-hook`, decision
2026-11-28 11:42:57), and the node refuses to install its own on the Mac. Without it, the node's sessions would show
no state. Quitting or moving the app leaves the hook working. If Claude Code ever drops VibeSwitcher's entries from
`~/.claude/settings.json`, opening the app once puts them back (see 7).

## 5. Codex workers and keep-awake

Both are on by themselves in the build of 1.1. Nothing to paste.

- **Codex workers**: a lead's `agent: codex` task starts a Codex worker on the Mac, as the app's did. The lead confirms
  they're on before the first project: `vibeswitcher status` says `codex workers: on`
  ([Before anything moves](#before-anything-moves)). Off would read `codex workers: off (…)`, and a Codex task's start
  `Codex workers are switched off (VIBESWITCHER_CODEX_WORKERS=0 in the lead's tool server's environment).`
- **Keep-awake**: while a team works, the node keeps the Mac from idle sleep (on power; on battery it lets it sleep).
  The lead confirms it: `status --long` says `keep awake: holding for <project> (…)` while a team works.

## 6. What you lose on day one

Chosen by you on 2026-12-01 (decision 18:51:08):

- **The phone reads and drafts only.** Answering, replying and pressing keys from the phone come back in phase 2.
- **No notification unless a VibeSwitcher tab is open.** Keep the pinned tab (1.5). Push comes in phase 2.
- **No Wallet Manager or Passage requests.** Ported as a node plugin in phase 2.

Also gone with the app: the menu bar, the app's dictation, and sessions you start in your own Terminal don't show on
the page.

## 7. Quit the app for good

After the last project moved and the app lists no lead:

1. **In the app**: Settings › General: turn **Open at login** off.
2. **In the app**: **End Session…** on every session still listed.
3. **Quit VibeSwitcher** (⌘Q). Not Settings › Agents › Uninstall (4).
4. **You**: one paste, which moves the app out of `/Applications` (kept, not deleted) and shows the node runs:

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; /bin/mkdir -p "$HOME/Retired" && /bin/mv /Applications/VibeSwitcher.app "$HOME/Retired/" && "$V" status
```

Then remove VibeSwitcher from the Dock if it's there. After each restart of the Mac, one paste brings the node back:
`"$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher" start`, and approve.

**If the app is opened again** (on purpose or not): it starts its own host and reinstalls the hooks (harmless). Don't
start any lead in it; the app refuses a project the node leads anyway (it can't take the lead's claim). Quit it again
(⌘Q). To go back to v1 for real: move it back to `/Applications`, open it, turn Open at login on, and for each project
"Back to the app" (2).

## The trial's owed checks

Run on the next build installed (1.2), before any real project moves: Part 5 stops the whole node.

### 4.2 The Keychain Deny

Installs the build and switches to it when the node is quiet, so the Keychain asks for the new build's command line for
the first time:

```sh
vibeswitcher update <COMMIT>
```

Your password for `sudo`, **Allow** for gh's token, Touch ID for the approval. Then the switch's Mac step: Touch ID,
then a Keychain dialog for the new build's `vibeswitcher`: click **Deny**. Pass: `the record was not unlocked`, nothing
switches, the node ends the approval (This node › Updates: the switch didn't complete; every lead told to start workers
again), and `vibeswitcher status` still names the old build with the same host pid. A start with two Touch IDs and no Keychain dialog: tell the lead.

### 4.6 The interrupted switch

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; "$V" start; "$V" status
```

Touch ID, the Keychain dialog (**Always Allow**, then your login password if it asks), then the switch's Touch ID:
approve it and **press Ctrl-C at once**, before the result line. Then paste the same line again: one Touch ID unlocks
the held host. Pass: its last line says the node runs the new build with the same host pid as before, every session
still there. If the second paste says `the node runs already` with no dialog, the Ctrl-C came too late: tell the lead.

### Part 5: the stop checks

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; "$V" approve --long && "$V" stop && { /bin/launchctl print "gui/$(/usr/bin/id -u)/dev.vibeswitcher.node" >/dev/null 2>&1 && echo "FAIL: the node's job is still loaded" || echo "PASS: stopped"; } && "$V" start
```

Accepts the switch's held plist change (read it; one Touch ID), stops the whole node (Touch ID), checks its job is
gone, starts it again (Touch ID). Pass: `PASS: stopped`, then the node runs. The lead reads the hooks and the login
setting itself.

## Backing up the node's record: your decision

The record is `~/.vibeswitcher/v2/node/lead/vault.sealed`, with an extended attribute it can't be opened without, and
its key in your login Keychain. This Mac has no backup (decision 2026-12-02 14:54:55). Losing it costs the node's
accepts: each project's 2.3 again and new leads; boards, records and branches are in the repositories.

- **(a) Time Machine to a disk or a network share (linuxhost).** Hourly, keeps the attribute and your Keychain, backs up
  the rest of the Mac too, and is the tool the trial's 4.8 restore checks. Setup: System Settings › General › Time
  Machine. **Recommended.**
- **(b) A copy job of the record alone.** Copies the file and its attribute elsewhere (`ditto`). Not the Keychain, and a
  copy taken mid-write may not open: weaker than (a), for more work.
- **(c) No backup.** If the record is lost, redo each project's accepts (about 5 minutes each).

If you pick (a): after its first backup, the lead hands you the trial's 4.8 and 4.8b to run once.

## For the lead

Each line is the lead's, whole, in its own Bash. Its role's guard refuses `git -C`, `git worktree` and a program named
by a variable; it runs the node's installed command line's reads (`status`, `settings`, …) by its full path, alone on
its line, the home written out (`RefusedNodeCLI.swift`): `"$HOME/…"` is a variable and stays refused. `<HOME>`: the
account's home in full (`/Users/…`); `<PROJECT>`: the project's full path; `<NAME>`: a short name for the lead's
scratch files.

### Before anything moves

```sh
cd "$HOME/dev/vibeswitcher" && gh run list --branch v2 --limit 6 --json name,conclusion,headSha   # green on the commit
/usr/bin/readlink "$HOME/.vibeswitcher/v2/builds/current"   # the build the user installed
<HOME>/.vibeswitcher/v2/builds/current/bin/vibeswitcher status   # the node runs: build <that commit>; codex workers: on
/usr/bin/xattr -l "$HOME/.vibeswitcher/v2/node/lead/vault.sealed"   # one dev.vibeswitcher.record.extent line
c=$(/usr/bin/plutil -extract VSSourceCommit raw /Applications/VibeSwitcher.app/Contents/Info.plist) && cd "$HOME/dev/vibeswitcher" && git merge-base --is-ancestor abdb80b0 "$c" && echo "the app takes the lead's claim"   # else 7's "refuses anyway" doesn't hold
/usr/bin/plutil -p "$HOME/Library/LaunchAgents/dev.vibeswitcher.node.plist" | /usr/bin/grep -i RunAtLoad   # Part 5: false
/usr/bin/grep -c 'vibeswitcher' "$HOME/.claude/settings.json"   # Part 5: the same count as before the trial
/usr/bin/grep -ls 'VibeSwitcher.app' "$HOME/.zshrc" "$HOME/.zprofile" "$HOME/.claude/settings.json" "$HOME/.codex/config.toml"   # 7: nothing names the app's bundle
<HOME>/.vibeswitcher/v2/builds/current/bin/vibeswitcher settings --find keep_awake   # onPower (or always)
<HOME>/.vibeswitcher/v2/builds/current/bin/vibeswitcher settings --find node_heavy_slots   # 1.4: the app's value (~/.vibeswitcher/mac-limits.json, heavySlots)
```

### Before each project

```sh
P="<PROJECT>"; N="<NAME>"; cd "$P" && git branch --list > "$TMPDIR/$N-branches" && { /bin/ls "$P/.vibeswitcher/worktrees" 2>/dev/null || true; } > "$TMPDIR/$N-worktrees" && /usr/bin/python3 -c "import json,sys; print(*sorted(t['id']+' '+t['status'] for t in json.load(open(sys.argv[1]))['tasks']), sep='\n')" "$P/.vibeswitcher/board.json" > "$TMPDIR/$N-board"
P="<PROJECT>"; /bin/ps -axo pid,command | /usr/bin/grep -F -- "--root $P"   # the app's team: nothing left after 2.2
```

The board is quiet: no task running, merging or under review, no open push request.

### After each project

```sh
<HOME>/.vibeswitcher/v2/builds/current/bin/vibeswitcher status --long   # the project's lead runs on the node
P="<PROJECT>"; N="<NAME>"; cd "$P" && git branch --list | /usr/bin/diff "$TMPDIR/$N-branches" -; /bin/ls "$P/.vibeswitcher/worktrees" 2>/dev/null | /usr/bin/diff "$TMPDIR/$N-worktrees" -; /usr/bin/python3 -c "import json,sys; print(*sorted(t['id']+' '+t['status'] for t in json.load(open(sys.argv[1]))['tasks']), sep='\n')" "$P/.vibeswitcher/board.json" | /usr/bin/diff "$TMPDIR/$N-board" -
<HOME>/.vibeswitcher/v2/builds/current/bin/vibeswitcher status --long   # while its team works: keep awake: holding for <project>
/usr/bin/pmset -g assertions | /usr/bin/grep 'VibeSwitcher node: team working on'   # the same, from macOS
```

- No difference, or only what the new lead did since (its branches, its tasks).
- Codex: the lead's first `agent: codex` task starts its worker (`status --long` lists it). The refusal `Codex workers
  are switched off` means the build lacks the Mac's Codex: stop moving projects.
- A project with a difference no task explains: stop, tell the user, before the next project.

## Checked against the code

The joined tree, `v2-phase1-join` at `fb00ebef` (paths under `Sources/`). No node command was run for this runbook;
`RetireRunbookTests` pins each `vibeswitcher` line's words to the command line's usage and each quoted line to the
code that prints it.

| Step | Where it's decided |
| --- | --- |
| `config held`, `config accept`, the accept line the pastes read | `vibeswitcher-cli/ConfigCommand.swift:12,41,117,120` |
| `base show`, `base accept` | `vibeswitcher-cli/BaseCommand.swift:10,61,66` |
| `lead FOLDER --goal`, `lead --end FOLDER` | `vibeswitcher-cli/Lead.swift:27,138,178`; terminal only `VibeNode/Server/KindSpec.swift:187-189` |
| the app's team refused, can't tell | `VibeCore/V2/LeadBeside.swift:201,205` |
| a dialog's 200 characters (why 1.4 copies the policy) | `VibeNode/Server/ApprovalCard.swift:51-52,73-77`; `VibeNode/Server/ApprovalVoice.swift:219` |
| the node's policy file, read at each lead start | `VibeNode/Settings/NodeSettings.swift:294`; `VibeNode/Engine/LeadStart.swift:397` |
| `set`, `settings --find` | `vibeswitcher-cli/Settings.swift:11,136` |
| `web --localhost` | `vibeswitcher-cli/Web.swift:16` |
| hooks refused on the Mac | `vibeswitcher-cli/Hooks.swift:31`; `VibeCore/V2/LeadBeside.swift:35` |
| Codex workers on the Mac | `VibePlatform/Tools.swift:377-383`; `VibeNode/Engine/LeadStart.swift:579-583`; `VibeCore/LeadLaunch.swift:897` |
| keep-awake | `VibeNode/Engine/KeepAwake.swift:48-49,72`; `VibeNode/Engine/SettingsWatch.swift:82` |
| `start`, `stop`, the held switch, the Deny | `VibeNode/Start/StartSequence.swift:38`; `VibeNode/Start/MacAgent.swift:192,368,411`; `vibeswitcher-cli/MacAgentCommand.swift:94` |
| the record and its attribute | `vibeswitcher-cli/MacAgentCommand.swift:99`; `VibePlatform/RecordExtent.swift:8` |
| the lead's own Bash: no `git -C`, `git worktree`, program by variable; the node's reads by full path | `VibeCore/RefusedGit.swift`; `VibeCore/RefusedNodeCLI.swift`; `VibeCore/ReadOnlyCommand.swift` |
| `codex workers: on` in `status` | `VibeNode/Engine/LeadStart.swift:603` |
| the app's claim, labels (the join's copy of the app) | `VibeCore/AppLeadClaims.swift`; `VibeSwitcher/SettingsWindow.swift:422`, `SettingsCatalog.swift:111`, `MainWindow/MainMenu.swift:57,65`, `MainWindow/Lead/LeadController.swift:2387` |
