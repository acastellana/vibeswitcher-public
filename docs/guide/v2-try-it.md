# VibeSwitcher 2 on Linux: try it

A walk through everything on v2 as it is today (2026-11-23), for a first real try. Each step says what to run and what
you should see. If something surprises you, report what you ran, what you expected and what happened.

`vibeswitcher` is `~/.vibeswitcher/v2/builds/current/bin/vibeswitcher`: an alias you write yourself (the guide's chapter 2),
never a `vibeswitcher` found on PATH. Anything that acts in your name (starting, sending, answering, setting) shows what it will do and asks you to
type a short code: nothing else on the machine can answer it for you. Reads ask nothing. If the server restarts while
it acts, the command asks again and says whether it was done, or that its outcome isn't known; it never does it twice.

## 1. The node

```sh
vibeswitcher status        # build, host, sessions, leads, open cards, account usage, boost, notices
vibeswitcher doctor        # what the node needs, each missing piece with the exact command for you to run
vibeswitcher brief         # what happened lately and what is asked of you, in a few sentences
vibeswitcher status --health   # freezes, slow refreshes, restarts, refused connections, watches the system couldn't give
vibeswitcher logs --lines 50   # the server's and host's log; --sessions: each session started and how it ended
```

`brief` is written by Claude Haiku while AI summaries are on, otherwise from the boards and logs. It says how many
things wait on you. If the node isn't running: `vibeswitcher start --interop-is-on`.

## 2. Your own sessions

```sh
vibeswitcher new ~/projects/app                   # Claude there (--model haiku picks one)
vibeswitcher new ~/projects/app --agent codex     # your Codex (needs its link, below); --agent shell for a shell
vibeswitcher presets ~/projects/app               # the launch presets; vibeswitcher new FOLDER --preset NAME starts one
vibeswitcher status                               # each session: its terminal (ttypts4), its id, your name for it
```

Name a session by its short id, by the terminal `status` prints (`ttypts4`), or by the name you gave it:

```sh
vibeswitcher send ttypts4 "explain this repository in five lines"    # typed in as you
vibeswitcher send ttypts4 "use the new parser" --now                 # steers it mid-turn, at its next step
vibeswitcher send ttypts4 "what's wrong here?" --image ~/shot.png
vibeswitcher reply ttypts4 1                      # answers the question on its screen (a permission, a choice)
vibeswitcher rename ttypts4 "Release notes" ; vibeswitcher pause "Release notes" --hours 2 ; vibeswitcher end "Release notes"
vibeswitcher resume                               # sessions that ended lately; vibeswitcher resume SESSION reopens one in its conversation
```

Right after `end`, `resume` says the session ended N s ago and is listed in M s (the node waits 30 s first).

Codex runs through a link you make once: `ln -s ~/.bun/bin/codex ~/.local/bin/codex`. Without it, `new --agent codex`
says so and names the link.

## 3. The page

```sh
vibeswitcher web                  # prints an address with #pair=…: open it within two minutes, in a browser here
```

What to look at (the page was redesigned around the lead on 2026-11-23; it opens on the project that most waits on
you):

- **Left**: your projects, each with a ring of its tasks and one line (`2 need you`, `4 in motion`, `quiet`); New
  project; Your own sessions, This node, Settings. The line at the bottom says what needs you; click it for *Brief
  me* (with *Speak*).
- **Centre, Lead**: only what passes between you and the lead: its questions with your answers, its results, and
  with the dial at *Everything* its decisions. Click a line for its whole text in a side sheet. What waits on you is
  at the bottom: pick an option or write your own words; that leaves a **draft** and shows the one line to run in a
  terminal (a page never acts for you yet). The box under it drafts a note for the lead as a `vibeswitcher tell` line.
- **Centre, Roadmap**: the tasks in motion, the blocked ones and whom they wait on, the queue as one band. No dates
  yet: they come with the workers' estimates.
- **Right**: *Team* (each task with five steps; click one to open it in place, with a link to its worker's chat),
  *Stats* (the scorecard), *Files* (the lead's files and the project's place).
- **Your own sessions**: the sessions outside any project, each opening the session view: its live chat, its
  terminal (watching only), the composer, and the inspector (Overview with the **dev servers**, Activity). Starting
  a session and the ones that ended lately are there too.
- **This node**: host, server, build, account usage, Boost (a bolt by the name while it's on), **health**, plugins,
  notifications, **dictation**. Statistics and Between leads are linked from it and from ⌘K.
- **Settings**: a search box; every setting with the line that sets it; *Terminal Look* (this browser's own).
- **Dictation**: turn it on in This node. Then hold the mic beside a box and speak; it fills the box only. Chrome sends
  your voice to Google to recognise it. Firefox has no speech recognition, so the mic isn't there.
- The page's own words follow your browser's language (English or Spanish); the address says what is on screen, so a
  link opens the same view and back and forward walk it.

`vibeswitcher web --revoke` closes every page.

### On your phone, over Tailscale

```sh
vibeswitcher web --tailnet        # Tailscale up here and on the phone, same tailnet, MagicDNS on
```

It prints `http://<machine>.<tailnet>.ts.net:47830/#pair=…`: open it on the phone within two minutes. The phone reads
and drafts for 8 hours. No terminal, notifications or dictation there: browsers don't count plain HTTP inside
Tailscale's encryption as a secure page. If Tailscale isn't ready, it says what's missing and changes nothing.

This way (way A: plain http with a code) is **retired** on a Linux node once its endpoint publishes its https entry
(below): from then on `vibeswitcher web --tailnet` says so and is refused, and your devices read the endpoint's address with
nothing typed.

### Reading from your other devices (a Linux node): the endpoint

On a Linux node (the hub), a small service under its own account, **the endpoint**, serves your other devices a
read-only page at `https://<the node's MagicDNS name>:<port>/`, with nothing typed on them: no code, no tunnel, no
`vibeswitcher web`. The port is a fresh origin, never served before on that machine: 47832 unless its recorded Serve history
held it (the setup prints the one it chose, and `tailscale serve status` lists it). The endpoint holds every
browser's connection and serves the page's code from root-owned files; your node sends it only the data, over a
relay stream. Root installs and updates it from bytes you compared with the Mac's, and its trust file, which only
root's helper changes, says whether reads are on.

Who reads: the devices of your own Tailscale login, untagged and unexpired, that aren't this machine and aren't
blocked. Everyone else is refused: a tagged device, another login, a blocked device, the node's own machine, and a
page of another website (its Origin). A reader never answers, holds, starts, stops or types anything.

**Setting it up** is the two-node runbook's job (RUNBOOK-two-nodes-live.md): the endpoint's setup line, printed on
the Mac by `vibeswitcher nodes setup-line hub <checkout>` (sitting 2), the pins (sitting 3), then reads on (sitting 4).
Reads go on with root's one line, run yourself on the node (sudo asks for your password; the helper shows the new
trust file and writes it only on `yes`). `vibeswitcher serve-setup` prints the same line, byte for byte, with the trust file's
generation filled in (the number `vibeswitcher nodes reload` prints as `trust: generation <n>`), and never runs it:

<!-- serve-setup -->
```sh
sudo -k /usr/local/libexec/vibeswitcher-trust --reads on --from <generation>
```

Then `vibeswitcher nodes reload` (the endpoint also reads the file every 30 s).

What holds once it's on:

1. The grant is durable: `reads on` is in the root-owned trust file, so after a restart of the node, the endpoint or
   the machine, your devices read again with nothing typed (the node itself must be running for the page to have
   data; until it is, the page says it isn't).
2. **Turn off** and **Stop reading from this device** (This node › Reading from your devices, on the node's own page,
   or its command line) close at once: the open tab's stream ends, new reads are refused, and no later summary
   arrives. They hold across restarts. What a browser already has (a page left open, bytes delivered) keeps showing
   what it had and gets nothing new: the stated limit.
3. Turning reads back on, and unblocking a device, is root's: the page shows the line (*Read again*, *Unblock*) and
   can't run it.
4. Tailscale must have no operator (an account that could change what Tailscale serves) and serve exactly the
   endpoint's one entry; otherwise nothing is read through it, and the page says why with the line that fixes it.

Seamless 5's line (a socket unit holding `127.0.0.1:47831` and serve's entry for https port 47830, the line this
section published before) is **replaced**: the endpoint's setup takes that entry and those units off where they
exist, and `vibeswitcher serve-setup` no longer prints it.

To turn reads off as root (Turn off does the same at once, without a password):

<!-- serve-setup --remove -->
```sh
sudo -k /usr/local/libexec/vibeswitcher-trust --reads off --from <generation>
```

It ends every open tab's stream and admits no new reads; it can't recall what a page already showed.

## 4. A project lead

```sh
vibeswitcher lead ~/projects/app --goal "a small real task"
vibeswitcher board ~/projects/app                  # tasks, waits, decisions, the last batch's summary and cost
vibeswitcher questions --wait                      # blocks until something needs you
vibeswitcher answer CARD "your answer"             # or draft it on the page, then: vibeswitcher answer CARD
vibeswitcher hold CARD                             # stops a question's timer
vibeswitcher tell ~/projects/app "a note for the lead, not an answer"
vibeswitcher push ~/projects/app                   # when the lead asks to push (or: vibeswitcher decline-push ~/projects/app)
vibeswitcher mail                                  # what the leads told each other
vibeswitcher stats week
```

The lead plans tasks, starts workers, has their work audited, and merges through the tests. A change to sensitive
files asks you to approve the exact commit first.

Your open cards outlive a server restart: the server keeps them in a file the vault vouches for. When it can't take them
back (the log says `cards: … not taken back`), they are gone, and the lead is told only that: it asks again, from its own
conversation, what it still needs. VibeSwitcher never names a question for it to ask again, since the questions on its
board are in a file any session can write. If you're waiting on a question that `vibeswitcher questions` no longer
lists, tell the lead (`vibeswitcher tell ~/projects/app "ask me again: …"`); a question on the board with no card isn't
one you can answer, and may not be the lead's.

## 5. Settings

```sh
vibeswitcher settings                              # this node's; vibeswitcher settings ~/projects/app adds the project's
vibeswitcher settings --find "team sessions"
vibeswitcher set node_max_sessions 8               # mac_max_sessions works too
vibeswitcher set ai_summaries off
vibeswitcher set ~/projects/app lead_rotation never
```

## 6. Switching builds

```sh
vibeswitcher status --check-updates   # asks now (else every 6 h): the newer green build on v2 and its install line
vibeswitcher switch COMMIT        # parks workers idle since their report (named first); refuses at once while one is mid-turn
vibeswitcher rollback
```

## 7. After a reboot

```sh
vibeswitcher start --interop-is-on                 # two codes the first time: what plain mode doesn't promise
vibeswitcher approve                               # every held config, moved base and hooks update shown whole, one code
vibeswitcher lead FOLDER --resume                  # the lead comes back in its own conversation
vibeswitcher reopen                                # your own sessions the restart ended
```

`vibeswitcher approve` lists what a plain accept settles (your home's and each project's held config, each moved base, the hooks
when a build changed them), each as `vibeswitcher config held` and `vibeswitcher base show` show it, asks one code and does them in order,
stopping at the first refusal; `--only config,base,hooks` narrows it. What needs your own decision it lists first with
its command, never in the batch: questions, merge approvals and pushes, a project's first accept or changed guard rails
(`vibeswitcher config held FOLDER`), a base it can't vouch for (`vibeswitcher base show FOLDER`), the hooks beside a config accept.
The seal holds every team until you accept what changed. When Claude Code has updated itself, the card says "this looks
like Claude Code's own update to X". VibeSwitcher can't tell it from a file a session put there, so it asks you.
`DISABLE_AUTOUPDATER=1` in Claude Code's settings stops those holds.

## 8. Plugins: the wallet

Optional features are plugins: `vibeswitcher plugin list` shows each, on or off, what it adds and why one can't run;
`vibeswitcher plugin off NAME` and `on NAME` take a code. Shell requests are built in and on. The wallet is an external
plugin in a repository of its own, `vibeswitcher-wallet` (a local repository at `~/projects/vibeswitcher-wallet`; its
README is the full guide). Build it, add it, turn it on, and name your chains (none is built in):

```sh
cd ~/projects/vibeswitcher-wallet && bash scripts/build.sh
vibeswitcher plugin add ~/projects/vibeswitcher-wallet     # check the program's SHA-256 against the build's, type the code
vibeswitcher plugin on wallet
vibeswitcher set wallet_chains "42424242, GenLayer, https://scan.chain.genlayer.com, GEN, https://rpc.chain.genlayer.com; 4221, GenLayer Testnet, https://scan.testnet-chain.genlayer.com, GEN, https://rpc.testnet-chain.genlayer.com"
```

An agent then asks with `vs-wallet request --from 0x… --chain 4221 --to 0x… --amount … --reason "…"`. Its card shows the
chain and the decoded call as the wallet plugin's words, and the transaction whole. `vibeswitcher answer CARD sign` prints a
one-time page address in your terminal (nothing opens a browser): open it in the browser that has your wallet, and
confirm or reject in the wallet's popup. `vibeswitcher answer CARD decline` declines. A rebuild changes the program's SHA-256, so
the node holds the plugin until you `vibeswitcher plugin remove wallet` and add it again.

## Known limits, honestly

- **Sessions aren't sandboxed yet.** The sandbox is built, but nothing launches a session in a box (its last slice is
  still to come). Workers run with your rights, under the seal and the voice rule.
- **Approvals on a Mac with Touch ID** aren't on: the Mac node isn't built yet.
- **A page can't act for you.** Typing into a terminal, one-click answers and replies from the phone wait on the web
  listener moving into the host (H1). They also wait on two of your decisions: which sessions a page may type into,
  and what right a page needs (`docs/process/v2-h1-plan.md`). H1 is built, and you answered both on 2026-11-25
  (every session, with a key each device makes at pairing, checked on each message); that isn't built yet.
- **Phone push** waits on your decision (`docs/process/v2-push-decision.md`). You answered it on 2026-11-25 (push
  over HTTPS through `tailscale serve`); it isn't built yet. **Wallet requests** are the external
  wallet plugin (section 8): signed in your browser wallet only; the Mac's Wallet Manager path isn't on Linux.
- **Codex** needs its link (above). Codex *workers* stay off until Codex's sandbox is measured.
- **Briefings** are in English and spoken by the browser's own voice (no ElevenLabs on the node).
- Windows interop is on, so the security document's S11 list applies (`vibeswitcher start` prints it once).
