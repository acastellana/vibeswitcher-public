# When something refuses

Part of [the user's guide](v2-user-guide.md). When the command line won't do something, it prints one line on standard
error that starts with `vibeswitcher: refused:` and exits with code 77. A refusal never leaves anything half done: it
says so when something was done. Find yours below by its words; `<…>` stands for what your screen shows there.

Every refusal the command line makes itself is here (a test counts them against the code). The node's server checks
each request again, and its refusals print as `vibeswitcher: <code>: <why>`: with the code `refused` that looks like
the command line's own, but its words aren't in this list (only the commonest, at the end), and each says what to do.

- [The typed code](#the-typed-code)
- [Start, stop, switch and update](#start-stop-switch-and-update)
- [The page](#the-page)
- [Leads, pushes and new projects](#leads-pushes-and-new-projects)
- [Sessions](#sessions)
- [Settings, questions and errands](#settings-questions-and-errands)
- [Plugins, hooks and the rest](#plugins-hooks-and-the-rest)
- [From the node's server](#from-the-nodes-server)

## The typed code

Every command that acts as you asks for a code (the guide's chapter 8). These three are what it says when the code
wasn't typed:

<!-- site: Approve.swift: said.refusal -->
<!-- site: CloseShells.swift: said.refusal -->
<!-- site: Errands.swift: said.refusal -->
<!-- site: Hooks.swift: said.refusal -->
<!-- site: Lead.swift: said.refusal -->
<!-- site: Push.swift: said.refusal -->
<!-- site: Questions.swift: said.refusal -->
<!-- site: ReadersCommand.swift: typedWord.refusal -->
<!-- site: Reopen.swift: said.refusal -->
<!-- site: Sessions.swift: said.refusal -->
<!-- site: Settings.swift: said.refusal -->
<!-- site: Status.swift: said.refusal -->
<!-- site: Status.swift: TypedWord.refusal(outcome) -->
<!-- site: Switch.swift: said.refusal -->
<!-- site: WhenQuiet.swift: said.refusal -->
<!-- site: Tell.swift: said.refusal -->
<!-- site: Update.swift: said.refusal -->
<!-- site: Web.swift: said.refusal -->

- `` refused: the code typed isn't the one shown: nothing was done `` — you typed something other than the four
  letters shown (a typo, or Enter alone). **Next:** run the command again and type the code it shows now: each request
  has a new one.
- `` refused: this needs a code typed on a terminal (this process has no controlling terminal: /dev/tty can't be opened): nothing was done ``
  — it was run from a script, a pipe or an agent's tool, which has no terminal to ask on. **Next:** run it yourself in
  a terminal window you opened.
- `` refused: what was typed before the prompt couldn't be set aside on this terminal, so it would have been read as the answer: nothing was done ``
  — this terminal couldn't drop what was typed ahead. **Next:** run it again in a plain terminal window (not through
  a multiplexer or a remote tool that buffers input).

## Start, stop, switch and update

The node's start, stop and install checks say what failed in their own words, each naming what to run:

<!-- site: Start.swift: refused.text -->
<!-- site: Stop.swift: refused.text -->
<!-- site: Update.swift: refused.text -->
<!-- site: MacUpdate.swift: refused.text -->
<!-- site: Switch.swift: refused.text -->
<!-- site: MacAgentCommand.swift: why.text -->

- `` refused: <what start, stop or the install found> `` — the node's own check stopped: a folder or file it trusts
  isn't as it should be, the unit is in a state it can't act on, a build isn't whole. **Next:** do what the line says;
  `vibeswitcher doctor` lists what the node needs, and `vibeswitcher status` what runs. One you will meet when a held
  config waits:

  <!-- from: Sources/VibeNode/Server/UpdateRequest.swift -->
  ```text
  update: the builds folder has a change you haven't accepted (`vibeswitcher config held ~ --only <builds folder>` shows it alone): nothing was asked or run, as its install script may not be the one you accepted
  ```

  **Next:** the update shows that change under the refusal with its `vibeswitcher config accept` line: read it, accept it,
  then update again.
- `` refused: update: <why> `` — the update couldn't tell which build this command line runs from, or `update --wait`
  stopped waiting (a full CI run failed on the newer tip, two hours passed, or nothing newer was pushed). **Next:** for the first, run the
  installed one, `~/.vibeswitcher/v2/builds/current/bin/vibeswitcher update`; for the second, the line says why and what
  is installable now.
- `` refused: update can't run now: <the workers and verifiers running>. Nothing was asked, installed or switched. ``
  — a build never switches under a working team. **Next:** wait until they end (a worker idle since its last report
  is parked by the switch), then update.
<!-- site: Switch.swift: why -->
- `` refused: <switch or rollback can't run now: the workers and verifiers running; nothing was asked or switched> ``
  — the same for `switch` and `rollback`; a switch's line ends "`vibeswitcher switch --when-quiet COMMIT` approves it
  now, and the node switches at its first quiet moment". **Next:** wait, or (a switch) approve it now with
  `--when-quiet` and let the node switch by itself when no worker or verifier runs.
- `` refused: <switch or rollback>: no quiet moment came before <time>: nothing was switched; run `vibeswitcher switch --when-quiet <commit>` again ``
  — a pending switch's window ended while workers kept running; its approval ended with it, and every lead was told.
  **Next:** the line it gives, with a longer `--within HOURS` if the node is rarely quiet.
- `` refused: <switch or rollback>: a switch to <commit> is pending already (<its line>): its command line waits for the quiet moment, so nothing was asked; to start over, `vibeswitcher switch <commit> --cancel-pending`, then this again ``
  — `switch --when-quiet` (or `update` for a build installed already) while a switch to that build waits already, in a
  window you may have closed. **Next:** nothing: it switches at the quiet moment; or cancel it and ask again.
- `` refused: <switch or rollback>: the wait for a quiet moment ended: <why>; nothing was switched (the node ends the approval and tells every lead); to switch, run `vibeswitcher update` again ``
  — the pending switch was cancelled, replaced, expired, or the node stopped answering for a minute while it waited;
  the node sees its waiting command line gone, ends the approval and tells every lead to start workers again.
  **Next:** `vibeswitcher update` again (with the build installed already it only asks the switch), or
  `vibeswitcher switch --when-quiet COMMIT`.
- `` refused: update: no newer build is installable: nothing was asked or run<, and what waits for the one in CI> `` — the
  look it made just now found no newer tip you pushed to `v2` that no full CI run failed on. **Next:** nothing to do;
  when it names a newer tip a failed full run holds back, fix it and push a new tip, or start that workflow on it again
  by hand (a run that passes clears it); when it names one still in CI, `vibeswitcher update --wait`.
- `` refused: update: the look named no commit to install `` — GitHub's answer held no commit. **Next:** run
  `vibeswitcher update` again.
- `` refused: update: the node switched builds while this waited: nothing was asked or run; run `vibeswitcher update` again ``
  — another switch went through during `--wait`. **Next:** what it says.
- `` refused: update: <commit> can't be installed now (its checks before the build, exit <code>): nothing was asked, installed or switched ``
  — the installer's checks, which run before your code, found something missing; the lines above it say what.
  **Next:** do what they say, then update again.
- `` refused: update: the host's notes name no build it runs: `vibeswitcher status` says what runs `` — the host
  is from a build too old to say. **Next:** `vibeswitcher status`; switch to an installed build with `vibeswitcher
  switch COMMIT`.
- `` refused: update: the install runs only in a scope of its own, and <why>: nothing was asked or run; install by hand (install-node.sh COMMIT, then vibeswitcher switch COMMIT) ``
  — your systemd user manager can't run the install. **Next:** install by hand (the guide's chapter 2), then
  `vibeswitcher switch COMMIT`.
- `` refused: update: the server couldn't say which changes wait for your accept: nothing was asked or run ``
  — **Next:** `vibeswitcher status`; if the server isn't answering, `vibeswitcher start`.
- `` refused: update: a scratch node's update on the Mac takes the Linux path's test flags `` — a scratch node on a Mac
  is updated by the tests' own flags. **Next:** the test's flags (`--test-installer`, `--test-build`).
- `` refused: update: `current` doesn't name the build this command line runs from (<commit>), and install-node-mac.sh runs only as current's: run `<path> update` ``
  — on the Mac the install runs only as the installed build's own script, so `update` is run by `current`'s command
  line. **Next:** the line it gives.
- `` refused: update: <why current's folder isn't root's list of it>: nothing was asked or run `` — on the Mac, the build
  `current` names isn't exactly what its install laid out (root's list of its files, written by the install's
  administrator step: a file changed, added or missing, or the list can't be read). Nothing of it runs. **Next:** the
  file it names changed after the install; if you didn't change it, treat the build as tampered with and don't run its
  scripts by hand.
- `` refused: update: the build the node's host runs can't be verified, so nothing was asked: <why> `` — on the Mac.
  **Next:** restart the node from a build you installed: `vibeswitcher stop`, then `vibeswitcher start`.
- `` refused: update: no newer build is installable: nothing was asked or run `` — on the Mac, a look found nothing newer
  to install. **Next:** nothing to do.
- `` refused: update: <commit> can't be installed now (its checks before the build): <why> `` — on the Mac, the
  installer's checks before the build refused (its lines above say which). **Next:** what they say.
- `` refused: update: <commit> is installed and approved, but its command line couldn't be started (<why>): run `<path> switch <commit> --when-quiet` ``
  — on the Mac the install passed and the switch is approved; the wait for a quiet moment didn't start. **Next:** the
  line it gives, in Terminal.
- `` refused: update: the server names no install root `` — the server is from an older build. **Next:** switch by hand:
  `vibeswitcher switch COMMIT`.
- `` refused: <switch or rollback>: <why> `` — the switch's own check stopped (a build not installed, a folder that
  changed). **Next:** do what the line says; `vibeswitcher status` shows the builds.
- `` refused: <switch or rollback>: the build the node's host runs can't be verified, so nothing was asked or switched: <why> ``
  — **Next:** restart the node from a build you installed: `vibeswitcher stop`, then `vibeswitcher start`.
- `` refused: <switch or rollback>: the server's status names host pid <pid>, but the node's host by token and code is pid <pid>: nothing was asked or switched ``
  — two hosts disagree about which is the node's. **Next:** `vibeswitcher status`; `vibeswitcher stop` then `start`.
- `` refused: <switch or rollback> to <commit> is run by that build's own command line, in Terminal: <the line> ``
  — **Next:** run the line it prints, in Terminal.
- `` refused: run the pinned target build's vibeswitcher switch in Terminal while the node's host is running ``
  — **Next:** start the node, then run that build's `switch` in Terminal.
- `` refused: no build to roll back to: <record> names no other commit installed before <commit> `` — only one
  build was ever installed. **Next:** nothing to undo; install another to switch to.
- `` refused: --test-server-wait is a scratch node's test flag `` — a test's flag, refused on your node.
  **Next:** leave it out.
- `` refused: update: --test-installer, --test-build, --test-scope, --test-hold and --test-wait-* are a scratch node's test flags ``
  — **Next:** leave them out.
- `` refused: update: a scratch node's --test-build needs --test-scope (a test never asks the user's manager) `` —
  a test's. **Next:** in a test, add `--test-scope`.
- `` refused: update: a scratch node's update needs --test-installer or --test-build `` — a test's. **Next:** in a
  test, name one.

## The page

<!-- site: Web.swift: said + " " + revoke -->

- `` refused: <why the three words weren't taken, and what to do> `` — the words you typed
  didn't come (an empty line too often, or Ctrl-C). **Next:** run `vibeswitcher web` again; if your browser said it
  wasn't admitted, run `vibeswitcher web --revoke` first.
- `` refused: This address was used by another page too: not confirmed. <what to do> `` — two pages opened the same
  address: nothing is confirmed. **Next:** if your browser said it wasn't admitted, another process took the address:
  run `vibeswitcher web --revoke`, then `vibeswitcher web`.
- `` refused: The page that opened the address closed before it was confirmed: run `vibeswitcher web` again. `` —
  **Next:** what it says, and keep the tab open until the terminal says `Paired`.
- `` refused: the server's reply holds no address of this node's page `` — the server answered with something that
  isn't the page's address, so nothing is printed. **Next:** `vibeswitcher status`; restart the node if it persists.
- `` refused: No page named: nothing was asked. `` — `web --passkey` needs the three words of the page to add a passkey
  on. **Next:** run it again and type the words that page shows.
- `` refused: The node asked no page. `` — no confirmed page shows those words. **Next:** confirm the page first
  (`vibeswitcher web`), then `web --passkey`.
- `` refused: The registration ran out: run `vibeswitcher web --passkey` again. `` — **Next:** what it says.
- `` refused: Not kept: <why>. If that wasn't you, run `vibeswitcher web --revoke`. `` — another page answered the
  passkey request. **Next:** what it says.
- `` refused: The page registered no passkey in time. `` — **Next:** run `vibeswitcher web --passkey` again and press
  "Add a passkey" on the page right away.
- `` refused: No id typed: nothing was kept. `` — **Next:** run it again and type the first characters of the new
  passkey's id as your page shows them.

## Leads, pushes and new projects

<!-- site: Lead.swift: (result.notes ?? []).map { ConfigSeal.inert($0, limit: .max) }.joined(separator: "; ") -->
<!-- site: Lead.swift: why.message -->
<!-- site: Lead.swift: words -->
<!-- site: NewProject.swift: problem.message -->
<!-- site: NewProject.swift: ConfigSeal.inert(why, limit: .max) + " Nothing was made." -->

- `` refused: <what the start needs first> `` — the folder isn't a git repository yet, or isn't on the project
  allow-list. The line names the one command that does both and starts the lead:

  <!-- from: Sources/VibeNode/Server/Requests+Lifecycle.swift -->
  ```text
  <folder> isn't a git repository yet: a lead needs one; sessions start only in folders on the project allow-list (<list>). In a terminal, `vibeswitcher lead <folder> --init --allow` makes its first commit, adds it to the allow-list and starts the lead
  ```

  **Next:** run the command it names.
- `` refused: <why --init can't make the first commit here> `` — `--init` is only for a folder in no repository, and
  commits only what it can show you whole. The commonest:

  <!-- from: Sources/VibeNode/Start/LeadInit.swift -->
  ```text
  <folder> has a .git already: --init is only for a folder in no repository. With commits, start the lead without --init; with none, make the first commit yourself (git add, git commit) or remove the empty .git
  the first commit needs your name and email in your global git config: `git config --global user.name NAME` and `git config --global user.email EMAIL`
  ```

  **Next:** what the line says; for a big or unusual folder, make the first commit yourself and start without `--init`.
- `` refused: the Mac's dialog can't show this whole (<n> characters, at most <n>): <what to shorten>. Nothing was made ``
  — on a Mac, `--init`'s dialog names the folder and the goal whole, and they don't fit it. **Next:** a shorter `--goal`,
  or none (give it after with `vibeswitcher tell`); for a path too long, make the first commit yourself.
- `` refused: no claude for the lead (<what is missing>): nothing was made `` — the node can't find Claude Code.
  **Next:** `vibeswitcher doctor` says what to link or install.
- `` refused: the first commit wasn't made, nothing was left: <why> `` — the folder changed while you typed the code,
  or git failed. **Next:** run the same command again.
- `` refused: the node won't add it to the project allow-list: <why> `` — that folder can't be a project (your home,
  the node's own folders). **Next:** use a folder of its own, such as `~/projects/shop`.
- `` refused: no lead of the node runs in <folder>: nothing to end `` — **Next:** `vibeswitcher status` lists the
  leads and their folders.
- `` refused: no lead on this node holds <folder> `` — `push` or `decline-push` named a folder with no lead.
  **Next:** name the lead's folder as `vibeswitcher status` shows it.
- `` refused: the lead of <folder> has no push request open: nothing to <push or decline> `` — **Next:** nothing to do
  until the lead asks to push.
- `` refused: <why the project can't be made> `` — `new-project` found the place taken or not writable.
  **Next:** pick another name or `--in` location.

## Sessions

<!-- site: Reopen.swift: why.description -->
<!-- site: Reopen.swift: ResumeText.endingLines(ending, now: Date()).joined(separator: "\n") -->
<!-- site: PresetEdit.swift: why.message -->

- `` refused: <session> asks nothing now (no question is open on its screen) `` — `reply` answers only a question on
  the session's screen. **Next:** `vibeswitcher send` to type to it instead.
- `` refused: the usage-limit menu changed since the page showed it: read its choices again `` — the copied reply
  belongs to an earlier menu. Pick a choice on the current card to get its command.
- `` refused: its question has <n> options, not <n> `` — **Next:** pick a number the question shows.
- `` refused: <the session is still ending> `` — `resume` right after `end`: the node waits a little before it lists
  an ended session. **Next:** run it again after the time it says.
- `` refused: no session host restart left sessions of yours to reopen `` — **Next:** nothing to reopen;
  `vibeswitcher resume` lists sessions that ended lately.
- `` refused: preset <name> can't start here: <why> `` — **Next:** `vibeswitcher presets FOLDER` lists the presets
  and why one can't start.
- `` refused: <why the preset can't be changed> `` — a built-in preset, or a name that isn't there.
  **Next:** `vibeswitcher presets FOLDER`.

## Settings, questions and errands

<!-- site: Settings.swift: refusal.description -->

- `` refused: no setting <key>: `vibeswitcher settings [FOLDER]` lists them `` — **Next:** what it says.
- `` refused: <key> is a project's: `vibeswitcher set FOLDER <key> VALUE` `` — **Next:** name the project's folder.
- `` refused: <key> is this node's, for every project: `vibeswitcher set <key> VALUE`, no folder `` — **Next:** leave
  the folder out.
- `` refused: <why that value can't be set> `` — the value isn't one the setting takes, or the page may only lower it.
  **Next:** `vibeswitcher settings --find KEY` shows what it takes.
- `` refused: standard input isn't text `` — `set KEY -` reads the value from standard input. **Next:** pipe text.
- `` refused: the server's card has no id `` — **Next:** `vibeswitcher questions` again; restart the node if it
  persists.
- `` refused: no open errand card <id> (`vibeswitcher errands` lists them; its whole id) `` — **Next:** what it says.
- `` refused: errand card <id> has no draft: pipe your reply on standard input `` — **Next:** what it says.
- `` refused: errand card <id>'s draft has no revision: read it again `` — **Next:** `vibeswitcher errands`, then
  answer again.
- `` refused: the server's errand card has no id `` — **Next:** `vibeswitcher errands` again.

## Plugins, hooks and the rest

<!-- site: Hooks.swift: HooksRequest.besideAppRefusal -->
<!-- site: Status.swift: why -->

- `` refused: no plugin <name> in this build: `vibeswitcher plugin list` lists them `` — **Next:** what it says.
- `` refused: <on this Mac the app installs the hooks> `` — on a Mac the VibeSwitcher app installs the hooks.
  **Next:** use the app's Settings.
- `` refused: this node's server keeps no health digest (an older build) `` — **Next:** update the node.
- `` refused: <why the acknowledgment can't be recorded> `` — `status --ack` found no journal to write to.
  **Next:** nothing to do: `status` shows the list again next time.
- `` refused: serve-setup: --test-root is a scratch node's test flag, with a full path `` — **Next:** leave it out.
- `` refused: <file> can't be read `` — `kinds-doc` (a developer's command). **Next:** name the doc's path.
- `` refused: <file> can't be written `` — `kinds-doc`. **Next:** check the file's permissions.
- `` refused: <file> has no kinds table's markers `` — `kinds-doc`. **Next:** name docs/guide/v2-architecture.md.
- `` refused: <file> wasn't written: <why> `` — `kinds-doc`. **Next:** what the line says.

## From the node's server

The server checks every request again. Its refusals print as `vibeswitcher: <code>: <why>`, exit 77 for `voice`,
`refused` and `stopping`:

<!-- from: Sources/VibeNode/Server/Requests.swift Sources/VibeNode/Server/Voice.swift Sources/VibeNode/Server/PeerFacts.swift -->
```text
not the user's voice: its environment carries VIBESWITCHER_SESSION, as a VibeSwitcher session's process does: run the command line from a terminal window you opened yourself, or use the page
not the user's voice: its terminal <terminal> is a live session's
```

(each after `vibeswitcher: voice: `)

The command came from inside a session (its terminal, an agent's shell, or a terminal started from one). **Next:** open
a new terminal window yourself and run it there.

<!-- from: Sources/VibeNode/Server/Voice.swift -->
```text
under the weaker rule (no systemd to tell by) <kind> needs the controlling terminal its typed code is asked on, and this process has none
```

On a computer without systemd the node can tell your voice only by the terminal. **Next:** run it in a terminal window.

<!-- from: Sources/VibeNode/Start/NodeSystem.swift -->
```text
closed: no rule tells the user's voice on this system yet (no cgroups; the Mac's rule isn't built), so no request is taken as the user's voice
```

On a system the node can't yet tell you from a session (the Mac's node in this build), nothing acts as you.
**Next:** use a Linux node.

- `` refused: errand answer: standard input exceeds 1 MiB `` — the piped answer exceeds the 1 MiB cap (`Errands.swift`). **Next:** shorten the piped input to at most 1 MiB and run the command again.
