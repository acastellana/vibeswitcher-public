# VibeSwitcher 2: the user's guide

For a developer who has never seen VibeSwitcher. Each task is told the same way: **what you want**, the **one command**
(or the page's button), **what you will see**, **what it asks you to approve and why**, and **if it refuses**, the
likeliest refusals and what to do. Every command and every quoted output here is checked against the code by a test
(`DocLinksLintTests+UserGuide`), so what you read is what the build you install says.

Placeholders: `server` is your Linux computer, `laptop` your Mac, `~/projects/shop` a project folder, `<id>`, `<CODE>`
and the like stand for what your screen shows. Every refusal the command line makes itself is in
[When something refuses](v2-refusals.md).

1. [What a node is, and what the page is](#1-what-a-node-is-and-what-the-page-is)
2. [Install](#2-install)
3. [Start and stop](#3-start-and-stop)
4. [Open the page and confirm it](#4-open-the-page-and-confirm-it)
5. [A project's lead](#5-a-projects-lead)
6. [Sessions without a lead](#6-sessions-without-a-lead)
7. [Settings that matter](#7-settings-that-matter)
8. [The approvals: the typed code and the Touch ID word](#8-the-approvals-the-typed-code-and-the-touch-id-word)
9. [Held config and base cards](#9-held-config-and-base-cards)
10. [Updating](#10-updating)
11. [A second computer, and reading from your devices](#11-a-second-computer-and-reading-from-your-devices)
12. [When something refuses](v2-refusals.md)
13. [Glossary](#glossary)

## 1. What a node is, and what the page is

A **node** is VibeSwitcher running on one computer: a small **host** that keeps your Claude Code (and Codex) sessions
alive while nothing watches them, and a **server** beside it that the command line and the page talk to. One node per
computer. Your sessions, your project leads and their teams all live in the node of the computer they run on.

The **page** is the node's web page, opened from the node with `vibeswitcher web`. It shows your projects, their leads
and boards, your sessions and the node's health. Until you confirm it (chapter 4) it only reads and leaves drafts.

The **terminal** is for setup and for approvals: anything that acts in your name (starting, sending, answering,
setting, updating) shows what it will do and asks you to type a short code there. That code is the line between you and
the agents: an agent can't type it, because it has no terminal of its own, and a command run from inside a session is
refused as "not the user's voice". So run `vibeswitcher` from a terminal window you opened yourself, never from a
session's terminal or an agent's shell.

## 2. Install

### On Linux: the first install

**You want** the node's build on `server`. You need a checkout of the VibeSwitcher repository, a root-owned Swift
toolchain (`/opt/swift-6.4.2` by default), `gh` logged in to GitHub, and the commit to install: the newest commit you pushed
to the `v2` branch (the tip of your push; a full CI run that failed on it refuses it, none is needed). On Linux this
prints it, reading GitHub as the installer does and changing nothing (on a Mac it isn't offered: take the newest commit
you pushed to `v2`):

```sh
scripts/first-install.sh --newest
```

**Run**, in your checkout, with the commit it printed:

```sh
scripts/first-install.sh COMMIT
```

It runs the installer in the clean environment the installer's own rule asks for (nothing of your shell's runs before
it): `/usr/bin/env -i HOME=<your home> PATH=/usr/bin:/bin /bin/bash <checkout>/scripts/install-node.sh COMMIT`. Run it as
shown, not through `bash`: started any other way, or with anything but a commit, it refuses and runs nothing.

**You will see** each step as it goes (the build often takes ten minutes or more), then:

<!-- from: scripts/install-node.sh -->
```text
installed <commit> in <folder>; current names it (`vibeswitcher switch <commit>` runs it on a running node)
```

**It asks** nothing: it fetches that commit by its hash, checks that you pushed it to `v2` as a push's tip and that
no full CI run failed on it, builds it and lays it out under
`~/.vibeswitcher/v2/builds`, with `current` naming it.

Then make the command line yours. The node's command line is `~/.vibeswitcher/v2/builds/current/bin/vibeswitcher`;
write the alias yourself in your shell's startup file, never trust a `vibeswitcher` some other program put on your
`PATH`. Every command the messages name is `vibeswitcher …`:

```sh
alias vibeswitcher=~/.vibeswitcher/v2/builds/current/bin/vibeswitcher
vibeswitcher doctor
```

`doctor` lists what the node still needs, each missing piece with the exact command for you to run.

**If it refuses**: each refusal of the install is one line naming what failed. The three you are likeliest to meet:
your checkout isn't clean (exit 65: commit or stash, then run it again), the commit isn't one you pushed to `v2` as a tip,
or a full CI run failed on it (exit 67: the line says which, and names the next step), the toolchain isn't root's (exit 68: install it as root where the script expects it).

### On a Mac: the first install

On a Mac the node runs beside the Mac app (VibeSwitcher 1), which is unchanged and keeps working. In your checkout:

```sh
scripts/first-install.sh COMMIT
```

On a Mac it runs `scripts/install-node-mac.sh` the same way (`/bin/bash -p`). It ends with the line that starts the node,
to run in Terminal:

<!-- from: scripts/install-node-mac.sh -->
```text
installed <commit> in <folder>; current names it
the LaunchAgent is in <file>.
This build starts the checked Mac node: run this in Terminal after installing or updating:
```

and that line: the new build's own `vibeswitcher start`.

### Then: updating

After the first install, you update with one command and one approval, on Linux and on a Mac: chapter 10.

## 3. Start and stop

### Start the node

**You want** the node running on `server`. **Run**:

```sh
vibeswitcher start
```

**You will see** what it will start, then the code to type:

<!-- from: Sources/VibeNode/Start/NodeTexts.swift Sources/vibeswitcher-cli/TypedWord.swift -->
```text
This starts the node as your systemd unit <unit>, from the build of commit <commit>:
  Restart=no: a host that ends stays down until you run start again
Type <CODE> and Enter to go on (anything else stops; what you typed before this line is ignored):
```

The first time, it also shows what plain mode doesn't promise (the node's sessions aren't sandboxed yet) and asks a
second code to record that you read it:

<!-- from: Sources/VibeNode/Facts/NotPromised.swift Sources/VibeNode/Start/StartSequence.swift -->
```text
What plain mode doesn't promise on Linux (the security architecture document's S11), until the sandbox:
This records that you read the list above (a journal entry).
recorded: you read what plain mode doesn't promise
```

Then:

<!-- from: Sources/VibeNode/Start/StartSequence.swift -->
```text
the node started from <commit>; its server answers
```

**It asks** one code (two the first time) because starting the node starts the programs that will act for you.

Add `--at-login` to have it start when you log in.

**On a Mac, after a restart.** `vibeswitcher start --at-login`, run once, makes the node come back by itself: the
node's LaunchAgent gets `RunAtLoad`, so launchd starts the node's host when you log in. The host can't open the node's
record by itself (its key is in your login keychain, and only `vibeswitcher start` reads it, after your Touch ID). So
about two minutes after login, when no `start` has opened the record, the host opens one Terminal window that runs this
build's `vibeswitcher start`. Approve its Touch ID dialog, which names the record and the build, and the node runs.
Restart each lead with `vibeswitcher lead <folder> --resume`, as after any restart. The window opens once per login. If
the record still waits five minutes later (you closed the window, say), or Terminal can't be opened, a notification
says "VibeSwitcher's node waits for your Touch ID" and gives the line to run. With the setting off (the default), a host found waiting posts the same notification and never opens
Terminal. A plain `vibeswitcher start` keeps the setting as it is. `vibeswitcher start --no-at-login` turns it off;
the node no longer starts at login. What this trades: a Terminal window opens on its own at each login, from a command
file the node's host writes itself (in `~/.vibeswitcher/v2/node/login`, your folder alone) and checks just before. A
program of yours that rewrote that file in the instant between the check and Terminal's read would run in that window
as you, which it could already do. The record's key still comes only after your Touch ID: approving the dialog stays
your click, every login.

**A newer build's start over an older one's agent file.** When the agent file
(`~/Library/LaunchAgents/dev.vibeswitcher.node.plist`) is exactly the node's own for another build, the installed
build's `start` replaces it and says so. "Exactly the node's own" means its label, its program under
`~/.vibeswitcher/v2/builds`, and nothing else in it. An older build's `start` refuses instead and names the installed
build's line, so an old command line can't undo a switch. A file that isn't the node's own is refused and left as it is.

Under WSL with Windows interop on, start says so and asks for
`--interop-is-on`. Check it any time with `vibeswitcher status` (build, host, sessions, leads, what waits on you) and
`vibeswitcher brief` (the same in a few sentences).

**If it refuses**: the node runs already (nothing to do: `vibeswitcher status`); the code typed wasn't the one shown
(run it again and type the four letters it shows); no controlling terminal (you ran it from a script or an agent:
run it in a terminal window yourself).

### Stop the node

```sh
vibeswitcher stop
```

<!-- from: Sources/VibeNode/Start/NodeTexts.swift Sources/vibeswitcher-cli/Stop.swift -->
```text
This ends <n sessions> in all projects (the leads first), then stops its host.
<n> sessions ended; the host accepted to shut down
```

**It asks** a code: every session on the node ends. On a Mac, if the node's server can't record anything in the
session host's vault (it says so in one sentence), `stop` asks Touch ID ("stop the node by unloading it: its N
sessions end"), unloads the node's LaunchAgent itself and says what ended. That is one ask when `status` already says
the server can't record; otherwise (a server of an earlier build, or one that failed only just now) the server's own
stop is asked first and refused, then the unload is asked. You don't need to run
`launchctl bootout` by hand. A server whose calls to the host's vault all fail for 30 seconds exits, and the host starts a
fresh one, so that state doesn't last. After a failed call the server keeps checking the vault every 10 seconds
until it answers, so this holds on a quiet node too. After a stop or a reboot, bring things back with `vibeswitcher
start`, then `vibeswitcher lead ~/projects/shop --resume` for a lead and `vibeswitcher reopen` for your own sessions.

## 4. Open the page and confirm it

**You want** the page in your browser on the same computer. **Run**:

```sh
vibeswitcher web
```

**You will see** what it does, the code to type, then the address:

<!-- from: Sources/vibeswitcher-cli/Web.swift -->
```text
This opens the node's web page on this machine's loopback (127.0.0.1) for one browser: the address printed works once, within 120 s, and gives that browser a token that reads the node and leaves draft answers for 24 hours.
Open this address in a browser within <seconds> s; it works once:
http://127.0.0.1:<port>/#pair=<code>
Waiting for your browser to open it, to confirm it here (Ctrl-C leaves it reading and drafting only)…
```

Open the address. The page shows three words. Back in the terminal:

<!-- from: Sources/vibeswitcher-cli/Web.swift -->
```text
A page opened the address. Type the three words YOUR page shows, then Enter (Ctrl-C stops; what you typed before this line is ignored):
This confirms the page showing “<three words>” as yours: it watches this node's terminals, and acts as you as `web_acts` allows (`vibeswitcher settings` says the level), until it is reloaded or 12 hours pass.
Paired: the page showing “<three words>” watches the terminals; it acts only when web_acts is above off
```

**It asks** two things: the three words, typed from **your** page (the terminal never shows them first, so a page that
took the address before yours can't be confirmed), and then the code. The words prove the page is yours; the code
proves it's you at the keyboard (on a Mac node its dialog asks in place of the code, and names the same words; chapter 8). Stop it with Ctrl-C before the confirmation and it says what you are left with:

<!-- from: Sources/vibeswitcher-cli/Web.swift -->
```text
Stopped before the page was confirmed: the page that opened the address reads and drafts only (it shows everything, and an answer drafted there is sent from a terminal with the line it shows). To confirm a page, run `vibeswitcher web` again and type the words of the page it opens.
```

**What the page can do.** Before it is confirmed (or if you press Ctrl-C), the page **reads and drafts**: it shows
everything and lets you draft an answer, which you then send from the terminal with the one line the page shows.
Confirmed, it also **watches the terminals**. It **acts** as you only as far as the setting `web_acts` allows: `off`
(the default: it reads and drafts), `confirm` (each act asks for your passkey: `vibeswitcher web --passkey` adds one)
or `trust` (each click acts). `web_acts` is raised only from a terminal (chapter 7). A reload of the page ends its
confirmation, and the page says so ("This tab is no longer confirmed", with the line `vibeswitcher web`): run it again.

`vibeswitcher web --revoke` closes every page at once.

**If it refuses**: the address timed out (no page opened it within the time: run `vibeswitcher web` again); the page
closed before you confirmed it (run it again); the address was used by another page too (not confirmed: if your browser
said it wasn't admitted, another process took the address; run `vibeswitcher web --revoke`). See the
[refusal index](v2-refusals.md#the-page).

## 5. A project's lead

A **lead** is a Claude session that runs one project for you: it plans tasks, starts **workers** (one per task, each in
its own git worktree), has their work checked by **verifiers**, merges what passes the tests, and asks you when it needs
a decision. A lead needs a folder that is a git repository with at least one commit, on the node's project allow-list.

### Start a lead in a project that has commits

```sh
vibeswitcher lead ~/projects/shop --goal "add a checkout page" --allow
```

`--allow` adds the folder to the project allow-list the first time (sessions start only in folders on it); later starts
don't need it. **You will see** what it starts and the program it runs, then the code:

<!-- from: Sources/vibeswitcher-cli/Lead.swift -->
```text
This starts the project lead for <folder> (or shows the one running), adding the line <line> to the project allow-list (~/.vibeswitcher/v2/projects) where it isn't on it.
The lead runs <program>.
Its goal: <goal>
the lead started (session <id>), running <program>
```

When one runs already you see `the lead runs already (session <id>): nothing was started`.

### Start a lead in a folder with no commits yet: `--init`

`--init` is only for a folder in **no** repository: it makes the repository and its first commit for you, then starts
the lead. A folder that has a `.git` already (even an empty one) isn't for `--init`: with commits, start without it;
with none, make the first commit yourself (`git add`, `git commit`).

```sh
vibeswitcher lead ~/projects/shop --init --allow
```

Before the code it shows every file it will commit, and what it leaves out because it looks like a secret:

<!-- from: Sources/VibeNode/Start/LeadInit.swift Sources/vibeswitcher-cli/Lead.swift -->
```text
First, a git repository in <folder> on branch <branch>, and a first commit of its <n files> (with a .gitignore for secrets and build output), as <your name> <<your email>>. It stays on this node: nothing is pushed.
Left out, as they look like secrets:
Nothing of the folder's runs (no hooks, no filters); anything changed in the folder before the code is typed refuses it.
made: a git repository with a first commit <commit> in <folder> (<n> files)
```

The commit is made as you, from your global git config.

Where the Mac asks its approval (chapter 8), the terminal shows the same list and a plan's number, and the node makes the
commit after you approve the dialog that names it:

<!-- from: Sources/VibeNode/Start/LeadInitApproval.swift Sources/vibeswitcher-cli/Lead.swift -->
```text
Plan <number> (the Mac's dialog names it): the node makes this commit once you approve, and refuses it if anything in the folder was added, changed or removed since this list.
made by the node: a git repository with a first commit <commit> in <folder> (<n> files)
```

**If it refuses**: the folder isn't a git repository yet and you didn't ask `--init`, or it isn't on the allow-list and
you didn't ask `--allow` (said before the code is asked, with the whole line for that folder: run it); the folder has a `.git` already (drop `--init`, or make the first commit yourself); your global
git config has no name and email (`git config --global user.name NAME` and `git config --global user.email EMAIL`).

### Talk to the lead

```sh
vibeswitcher tell ~/projects/shop "the payment form can wait until next week"
```

<!-- from: Sources/vibeswitcher-cli/Tell.swift -->
```text
This tells the lead of <folder>, as you (not an answer to a card): <your words>
told: the lead (session <id>): <how it went>
```

How it went is what the node saw within 15 seconds: typed in, in the lead's inbox for its next step, or not delivered yet
and why (a question open on the lead's screen comes with the `vibeswitcher reply` line that answers it). One not
delivered yet waits, and goes in once the lead can take it.

A note is not an answer: when the lead asks you something, answer its card.

### Answer its questions

The lead's questions are **cards**. See what waits on you, answer one, or hold its timer while you think:

```sh
vibeswitcher questions
vibeswitcher questions --wait
vibeswitcher answer CARD "go with the second option"
vibeswitcher hold CARD
```

`questions --wait` stays until something needs you. `answer CARD` with no words sends the answer you drafted on the
page. You will see `answered: the lead is told`; a hold says `held: the lead waits for your answer`. When nothing
waits, `questions` says `no open cards`.

Some cards are not questions but decisions only you make: a push the lead asks for (`vibeswitcher push
~/projects/shop` or `vibeswitcher decline-push ~/projects/shop`), a merge of a change to sensitive files, held config
and base cards (chapter 9). `vibeswitcher approve` lists all of them with their commands.

### The board

```sh
vibeswitcher board ~/projects/shop
```

The board is the project's tasks: in motion, blocked and on whom, waiting, and the lead's decisions and costs. With no
lead on the node it says `no lead on this node: `vibeswitcher lead FOLDER` starts one`. The page shows the same as
the project's Lead, Roadmap and Team views.

### End a lead

```sh
vibeswitcher lead --end ~/projects/shop
```

It ends the lead and its team; the board, branches and worktrees stay, and `vibeswitcher lead ~/projects/shop` starts
a lead there again.

## 6. Sessions without a lead

Your own sessions are Claude Code (or Codex, or a shell) running in the node's host, outside any project's team.

```sh
vibeswitcher new ~/projects/shop
vibeswitcher new ~/projects/shop --agent shell
vibeswitcher status
vibeswitcher send SESSION "explain this repository in five lines"
vibeswitcher send SESSION "use the new parser" --now
vibeswitcher reply SESSION 1
vibeswitcher end SESSION
```

Name a session by its short id, by the terminal `status` prints, or by the name you gave it (`vibeswitcher rename
SESSION NAME`). What you see:

<!-- from: Sources/vibeswitcher-cli/Sessions.swift -->
```text
started: session <id> on <terminal> (`vibeswitcher send <id> TEXT` types into it; `vibeswitcher end <id>` ends it)
sent: <n> characters typed into session <id>; it was working, so it takes them after its turn (`--now` steers it mid-turn)
answered: option <n> (<option>) typed into session <id>
ended: session <id>
```

`send` types your words in as you; `--now` steers it at its next step instead of after its turn. `reply` answers the
question on the session's screen (a permission, a choice) by its option's number. Each asks a code. `vibeswitcher
resume` lists the sessions that ended lately and reopens one in its same conversation.

**If it refuses**: the session asks nothing now (`reply` only answers a question open on its screen); the question has
fewer options than the number you gave; a session name matches more than one session (use its short id).

## 7. Settings that matter

```sh
vibeswitcher settings
vibeswitcher settings --find "act from the page"
vibeswitcher set node_max_sessions 4
vibeswitcher set web_acts confirm
```

Each `set` shows the setting, its place and the new value, and asks a code. `vibeswitcher settings ~/projects/shop`
adds that project's own settings; `vibeswitcher set ~/projects/shop KEY VALUE` sets one of them. `default` puts a value
back.

The ones that matter first:

- `web_acts` (Act from the page): `off`, `confirm` or `trust`; how far a confirmed page acts as you (chapter 4). The page
  can only lower it.
- `node_max_sessions`: how many workers and verifiers run at once across every project.
- `node_heavy_slots` and `load_threshold`: how many builds and test runs at once, and the load above which merge tests
  wait.
- `ai_summaries`: whether briefs and summaries are written by a model.
- `errands` and `show`: whether a session may ask you a question or show you text.
- `policy`: the working policy every lead follows.

**If it refuses**: no such setting (`vibeswitcher settings` lists them); the setting is a project's and you named no
folder, or the node's and you named one (the refusal shows the right line).

## 8. The approvals: the typed code and the Touch ID word

### The typed code (Linux)

Everything that acts as you prints what it will do, then:

<!-- from: Sources/vibeswitcher-cli/TypedWord.swift -->
```text
Type <CODE> and Enter to go on (anything else stops; what you typed before this line is ignored):
```

The code is four capital letters, new for each request. Type it and Enter; anything else stops, and nothing was done.
What you typed before the prompt appeared is thrown away, so a line pasted early never answers it. It is read from
the terminal itself, never from a pipe: run the command in a terminal window you opened.

**Which terminal**: your own. A command run inside one of the node's sessions (a session's terminal, an agent's shell,
or a terminal started from one) carries the variable `VIBESWITCHER_SESSION`, and the node refuses it:

It prints `vibeswitcher: voice: ` and then:

<!-- from: Sources/VibeNode/Server/Requests.swift Sources/VibeNode/Server/Voice.swift Sources/VibeNode/Server/PeerFacts.swift -->
```text
not the user's voice: its environment carries VIBESWITCHER_SESSION, as a VibeSwitcher session's process does: run the command line from a terminal window you opened yourself, or use the page
```

As it says: open a new terminal window (not from a session) and run it there, or do it from the page.

### The Touch ID word (Mac)

On a Mac node, the Mac asks instead of the code: Touch ID or your login password, for each request.
The command line shows what the request does and the word the dialog starts with:

<!-- from: Sources/vibeswitcher-cli/TypedWord.swift -->
```text
The Mac now asks for Touch ID or your login password. Its dialog starts with <WORD>: approve only a dialog that does and names what is shown above. A dialog with another word isn't this request: cancel it.
```

**How to recognise yours**: the dialog's first word is the word your terminal just printed, and it names what your
terminal just showed. Any other dialog, or one that appears when you ran nothing, isn't yours: cancel it.

## 9. Held config and base cards

Two kinds of card hold the project's teams until you look:

- **Held config**: a file that changes what agents run (Claude Code's settings, hooks, a project's config) changed
  since you last accepted it. The node holds every team until you accept it, because a session could have put it
  there. When Claude Code updated itself, the card says it looks like Claude Code's own update.
- **Base card**: the project's base branch moved outside the lead (someone committed or pulled there). The lead's
  merges stay refused until you accept where it is now, or keep them refused.

One page for both:

```sh
vibeswitcher config held
vibeswitcher config held ~/projects/shop --long
vibeswitcher config accept CARD
vibeswitcher base show ~/projects/shop
vibeswitcher base accept CARD
vibeswitcher base keep CARD
vibeswitcher approve
```

`config held` and `base show` show the change whole and end with the line to accept it:

<!-- from: Sources/vibeswitcher-cli/ConfigCommand.swift Sources/vibeswitcher-cli/BaseCommand.swift -->
```text
accept it with: vibeswitcher config accept <card>
accept it with: vibeswitcher base accept <card>
Nothing is held and nothing waits to be recorded: nothing to accept.
```

`vibeswitcher approve` does every plain accept at once (each held config, each moved base, the hooks when a build
changed them) with one code, in order, stopping at the first refusal; it lists first, with its own command, what needs
your own decision (questions, pushes, a project's first accept):

<!-- from: Sources/VibeNode/Server/ApproveRequest.swift Sources/vibeswitcher-cli/Approve.swift -->
```text
Nothing is waiting on you.
Not in this batch (each your own decision, with its own command):
all <n> done
```

A held config also stops an update (chapter 10): the update would run an install script from a folder you haven't
accepted. Accept it first, then update.

## 10. Updating

**You want** the newest green build on `server`. **Run**:

```sh
vibeswitcher update
vibeswitcher update --wait
```

`update` with no commit asks GitHub now and takes the newest tip you pushed to `v2` that no full CI run failed on (no
run is needed); it also names a newer tip a failed run holds back, with each run's state and what clears it. `--wait`
stops at once on that one with the reason (it waits, two hours at most, only on a run a node's record from before this
rule saw still going; Ctrl-C leaves nothing).
`update COMMIT` takes the one you name. The node also asks every 6 hours by itself, and `vibeswitcher status` says a newer
build. It asks GitHub through `gh`, found at `/usr/bin/gh`, `/opt/homebrew/bin/gh` or `/usr/local/bin/gh`. It runs only
a `gh` that only root can change, in folders only root can change, because that `gh` is given your GitHub token. If
there is none, `status` says "updates: not being checked" and why. A Mac's own Homebrew is usually yours to change, so
there the node doesn't look for a newer build, neither every 6 hours nor for `vibeswitcher update` with no commit.
Name the commit instead: `vibeswitcher update COMMIT`. Before the code, the installer's own checks run (they take seconds and build nothing). **You will see**:

<!-- from: Sources/VibeNode/Facts/UpdateWatch.swift Sources/VibeNode/Start/NodeTexts.swift Sources/vibeswitcher-cli/Update.swift -->
```text
newest installable: <commit><how far ahead>, a tip you pushed to v2 with no failed full CI run
This updates the node from build <old> to <new> (<how far ahead>): it builds <new> (often ten minutes or more), then switches; every session stays (if the build supports it, the node restarts each running lead after the switch; once it is installed, check `vibeswitcher status` for any lead that needs a restart).
This code also accepts the new build and the node's start line, nothing else.
updated to build <commit>
```

**It asks** one code for all of it: the install, the switch and the accept of what the install changed. Sessions keep
running across the switch.

**If it refuses**: a worker or verifier is mid-turn (it says which; wait for them, or end that team); no newer build is
installable (nothing to do; when it names a newer tip a failed full run holds back, fix it and push a new tip, or
start that workflow on it again by hand); the installer's checks found something missing (the lines
above say what); the builds folder has a change you haven't accepted (it is shown alone, with the line that accepts it;
chapter 9, then update).

### On a Mac: one command, switched when quiet

The same command, `vibeswitcher update` (or `vibeswitcher update COMMIT`; `--within HOURS` sets the window, 6 hours
unless you say, 24 at most). Before anything is asked it names what macOS will ask for, each once: your administrator
password (`sudo`, the install's one administrator step), Touch ID for the one approval, Touch ID again on the switch's
Mac step (the node's record key, from your login keychain, for the new build), and gh's token in your login keychain.

**It asks** one approval: switch the node to that build at its first quiet moment (no worker or verifier running), within
the window. Every lead is told at once, so it can hold off starting new workers. Then it installs in this terminal,
records the install as the node's own (no held card, no project's workers stopped), and the new build's command line
waits for the quiet moment and switches: no second approval. You can close the window; the page's This node › Updates
shows "installed, switching when quiet" (and what it waits on), then "switched", and every lead is told. A lead that was
running launches workers the old build's way until it is restarted, which the new build may hold, so the node restarts
it on the new build itself, at its next quiet moment: a fresh session with its handover note and last turns, its board,
questions and cards as they were. Until then the node refuses that lead's worker and verifier launches, saying why. The
project's feed says so in one line ("The node switched to build …: this lead was restarted on it. Nothing is asked of
you."). So does a typed `vibeswitcher switch`, `rollback` or `update`, when the build switched to does this (each build
from this one on: its prompt says "the node restarts each running lead"). A build from before it, often a rollback's
target, doesn't: its prompt asks you to restart each running lead once after, as before. Only a lead the node can't
restart within 30 minutes (no quiet moment: its turn running, its own question open in its terminal; or `lead_rotation:
never` in workflow.md) asks you, as a to-do in Needs you, to restart it once, saying why.

Between the install and the switch your `vibeswitcher` (the new build's) works against the running node as before.

If that command line ends before the switch (the install failed, Ctrl-C, a reboot), the node ends the approval and tells
every lead to start workers again; `vibeswitcher update` again then asks only the switch, the build being installed.
For a build already installed: `vibeswitcher switch --when-quiet COMMIT`. Your no to a pending switch is
`vibeswitcher switch COMMIT --cancel-pending` (Ctrl-C on the waiting command line only stops the wait): it is refused,
and says so, once the switch is being handed over, since an approval switches once. Why each step is safe:
docs/process/v2-mac-update.md.

To go back: `vibeswitcher rollback` returns to the build before.

## 11. A second computer, and reading from your devices

### Linking a second computer

Two nodes (a Mac and a Linux computer) linked so one reads the other's summary is switched off in this build: no node dials another, and `vibeswitcher nodes show` on a Mac says only that node links are off. <!-- off: Sources/VibeCore/V2/Nodes/NodeLinks.swift usersNode -->
What turns it on is a build with node links switched on (`NodeLinks.usersNode`), after their review. On a Mac you'll
see:

<!-- from: Sources/vibeswitcher-cli/NodesCommand.swift -->
```text
Node links are off in this build. This Mac makes its node key, and `nodes show` prints its pin line, once a build with them on is installed.
```

### Reading from your phone and other devices

Reading this node from your other devices with nothing typed on them (an https page served through Tailscale) is switched off in this build. <!-- off: Sources/VibeCore/V2/SeamlessReads.swift usersNode -->
What turns it on is a build with serve reads switched on (`SeamlessReads.usersNode`); it is for a Linux node only. On
a Mac `vibeswitcher readers` says `Reading from your other devices isn't available on a Mac node yet.`

Until then, open the page on your phone over Tailscale, with a code (Tailscale on, on both, in the same tailnet):

```sh
vibeswitcher web --tailnet
```

<!-- from: Sources/vibeswitcher-cli/Web.swift -->
```text
Open this address in the phone's browser, with Tailscale on, within <seconds> s; it works once:
http://<the machine's MagicDNS name>:<port>/#pair=<code>
```

The phone reads and drafts for 8 hours; it never answers, holds, starts or stops anything.

## 12. When something refuses

A refusal prints one line that starts with `vibeswitcher: refused:` (or, from the node's server, `vibeswitcher:` and
its code), says what it refused and, nearly always, what to do. [The refusal index](v2-refusals.md) lists every one the
command line makes itself, with its meaning and next step. A refusal the server sends back carries its own next step
in its words; the index shows the commonest.

## Glossary

- **Node**: VibeSwitcher on one computer: its host and server, and every session in them.
- **Host**: the node's program that keeps the sessions' terminals alive.
- **Server**: the node's program the command line and the page talk to.
- **Page**: the node's web page, opened with `vibeswitcher web`.
- **Confirmed page**: a page whose three words you typed in the terminal; it watches the terminals and acts as far as
  `web_acts` allows.
- **Typed code**: the four letters the terminal asks for before anything acts as you.
- **Voice**: a request counts as yours ("the user's voice") only from your own terminal, not from a session.
- **Lead**: the session that runs one project: plans, starts workers, merges.
- **Worker**: a session doing one task in its own worktree.
- **Verifier**: a session that checks a worker's result before it merges.
- **Card**: something the node or a lead asks of you: a question, a decision, a held config, a moved base.
- **Board**: a project's tasks and their state.
- **Held config**: a changed file that changes what agents run, held until you accept it.
- **Base**: the branch a project's lead merges into.
- **Build**: one installed commit of VibeSwitcher; `current` names the one a start runs.
- **Allow-list**: the folders sessions may start in.

A session's state is always one of these words, on the page as in the app:

- **Needs you**: it asked something and waits for you.
- **Working**: its agent is working.
- **Background**: its agent is done but something it started still runs.
- **Done**: it finished its turn.
- **Idle**: it has been done a while.
- **Paused**: you paused it.
- **Ended**: it is over.
- **Unknown**: the node can't tell.
