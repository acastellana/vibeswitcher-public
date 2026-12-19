# Moving one project to a Linux node

One project, from the Mac (the app's lead, or the Mac's node) to a Linux node, for a week of real work, and back if
the week says so. It is the readiness report's A4 (stage A: one real project on a Linux node). The Mac's runbook is
[v2-retire-v1.md](v2-retire-v1.md): its pastes ask Touch ID and name launchd; here every change asks a typed code in the
terminal instead, and the node's vault lives in memory, so a reboot means a terminal (section 5).

Which project and which machine is the user's decision (the report's A0): this runbook works for any, and names none.
Every line in it is checked against the command line's usage by `LinuxMoveRunbookTests`, as `RetireRunbookTests` checks
the Mac's.

## How to read it

- **You**: a terminal on the Linux node, your own (never a session's). Each paste stops at the first failure and can be
  pasted again, skipping what's done. A change shows what it will do and asks you to type the short code it prints:
  nothing else on the machine can type it for you.
- `<PROJECT>`, `<REMOTE>`, `<COMMIT>`: filled in by the lead. `<PROJECT>` is the project's full path on the node,
  never `~/…` (inside the quotes the shell wouldn't expand `~`); `<REMOTE>` its git remote; `<COMMIT>` a build.
- Every paste names the installed build's command line, `$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher`, as
  `V`: never a `vibeswitcher` found on PATH.

**The written limits for the week** (the report's stage A, the user's yes at its start):

- Codex workers are off on Linux (decision D15, 2026-11-13) until Codex's sandbox is measured there.
- No notification unless the loopback page is open: the browser grants them to a secure page only.
- A reboot of the node means a terminal: the accepts, the pairing and `web_acts` are the vault's, which is in memory.
- Don't leave a phone paired to this node: the tailnet page doesn't mask secrets yet (the report's P4, gap B4).

## 1. The node

**1.1 Lead: the build.** A commit the owner pushed to GitHub's `v2` as a push's tip, with no failed full CI run (the installer refuses any other; since 2026-12-05 no CI run is needed).

**1.2 You: install it, or update to it.** A node already running takes it in one step:

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; "$V" status --check-updates && "$V" update <COMMIT>
```

A machine with no node yet: in your checkout of VibeSwitcher's `v2`, `bash scripts/install-node.sh <COMMIT>` (40 hex
digits), then:

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; "$V" start && "$V" doctor && "$V" status --long
```

`doctor` names each missing piece with the command for you to run. Under WSL with its interop on, `start` refuses and
says so: `"$V" start --interop-is-on` starts it anyway, and `status` and `stop` print the start line this machine
needs. `"$V" start --at-login` also starts the node when you log in; its vault still starts empty (section 5).

## 2. The project, off the Mac

**2.1 You, on the Mac: end its lead there.** In the app: tell the lead "finish what is merging, start nothing new"; when
the board is quiet, **End Session…** on the lead and on each of its workers. On the Mac's node:

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; P="<PROJECT>"; "$V" lead --end "$P" && "$V" status --long
```

Expect `ended: the lead (session …) and N team sessions of …`. Two leads on one project on two machines see nothing of
each other: the lead claims that refuse a second lead are one machine's. So this step comes first, always.

**2.2 You, on the Mac: push what the node needs.** In the project: `git push <REMOTE> --all`, so the base branch and
the task branches worth keeping are on the remote. The board (`.vibeswitcher/board.json`), the lead's records
(`docs/lead/`) and `workflow.md` travel with the repository's commits; the app's accepts, open cards and push requests
don't (the node's are made again in section 3).

**2.3 You, on the node: the repository.**

```sh
P="<PROJECT>"; git clone "<REMOTE>" "$P" && cd "$P" && git branch -a
```

## 3. The accepts and the lead, one paste

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; P="<PROJECT>"; vs_config() { h=$("$V" config held "$1") && printf '%s\n' "$h" && k=$(printf '%s\n' "$h" | sed -n 's/^accept it with: vibeswitcher config accept //p') && { [ -z "$k" ] || "$V" config accept "$k"; }; }; vs_config "$HOME" && vs_config "$P" && h=$("$V" base show "$P") && printf '%s\n' "$h" && k=$(printf '%s\n' "$h" | sed -n 's/^accept it with: vibeswitcher base accept //p') && { [ -z "$k" ] || "$V" base accept "$k"; } && "$V" lead "$P" --goal "Carry on from the Mac's lead: read the board first."
```

Your home folder's held config (a fresh vault holds its first look), the project's, its base branch, then the lead: up
to four typed codes. Expect, last: `the lead started (session …)`. Before you type the base's code: the branch
`base show` printed is the one this project merges into; if not, Ctrl-C and tell the lead.

When the new lead sets its test command and other rules (a held card only a terminal accepts):

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; P="<PROJECT>"; h=$("$V" config held "$P" --long) && printf '%s\n' "$h" && k=$(printf '%s\n' "$h" | sed -n 's/^accept it with: vibeswitcher config accept //p') && { [ -z "$k" ] || "$V" config accept "$k"; }
```

## 4. The page, acting

Only a page on the node's own loopback acts (a phone or another machine's browser reads and drafts). In a browser on
the node itself:

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; "$V" web && "$V" set web_acts trust && "$V" settings --find "Act from the page"
```

`web` prints an address that works once, within 120 s: open it; at `Type the three words your page shows`, type them,
then the code. Expect `Paired: the page showing “…” watches the terminals`. `set web_acts trust` lets each click
act as you (`confirm` asks your passkey each time; `off` reads and drafts); it is raised from a terminal only. Then turn
the page's notifications on and pin the tab.

- A reload of the page drops its acting (the pairing is the tab's memory): paste this again.
- A Windows browser reaching a WSL node at `localhost` is not measured yet (the report's A1): until it is, act from a
  browser on the node, or the page drafts and the terminal sends.

## 5. After each reboot

The vault is in memory: a host restart drops every accept, the page's pairing and `web_acts`. One paste brings them back:

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; P="<PROJECT>"; "$V" start && "$V" approve && "$V" lead "$P" --resume && "$V" reopen
```

(`start --interop-is-on` where `start` says WSL's interop is on, as in 1.2.)

`approve` shows every held config, moved base and hooks update whole and takes one code; what needs your own decision
it lists first, with its command. `reopen` lists your own sessions the restart ended (`"$V" reopen all` opens them
again). Then section 4 again for the page.

## 6. Going back

On the node:

```sh
V="$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher"; P="<PROJECT>"; "$V" lead --end "$P" && "$V" status --long
```

Expect `ended: the lead (session …) and N team sessions of …; the node and the other leads run on`. Then, in the
project, `git push <REMOTE> --all`, and on the Mac fetch it and start the lead there as before. If the app asks whether
the base moved, choose **I Moved It: Take `<branch>` As It Is** when the new commits are the node lead's merges.

## Checked against the code

`LinuxMoveRunbookTests` (Tests/VibeNodeTests/LinuxMoveRunbookTests.swift):

- every `vibeswitcher` line here is a form its usage line allows (`RetireRunbookTests`' reader of the usage lines);
- the lines a paste reads (its `sed` lines) are printed by `config held` and `base show`;
- the lines quoted as what you see are the code's own words, the install script's usage takes `COMMIT`, `start` takes
  `--interop-is-on` and `--at-login`, `web`'s address works 120 s;
- `web_acts` is the host vault's (lost at a reboot), raised from a terminal only, and takes `trust`;
- no real machine, account or home path is named.
