# v2's lead on a Linux node: the handover

Written 2026-12-03 for a fresh lead started on the v2 node on the third machine (Linux, its own account, a checkout of
the join branch). Read this first; it is meant to be enough without the Mac's records. Code is cited as `path:line` in
the join at round 35 (`v2-phase1-join` 870c4541); a commit not in the join says where it was checked. Decisions are
cited by their stamp in the Mac lead's record (`docs/lead/decisions.md` on main); your own record is
docs/lead-v2/ (its last entries are of 2026-11-25, from v2's November lead on this same machine).
Machines are named by role: **the Mac**, **the hub** (the user's Linux server), **the third machine** (a Windows PC,
Ubuntu under WSL2, where you run).

## 1. What v2 is, and its two phases

- VibeSwitcher 2 ([design](../superpowers/specs/2026-11-12-vibeswitcher-2-design.md)): one node, the same on Linux
  and on the Mac, the page as its client, no terminal day to day (decided 2026-11-27 21:19:29).
- **Phase 1:** daily use with the protections v1 has today, never weaker than v1, each limit written down (decided
  2026-11-27 21:16:26). Its bar is v1's usability and speed, measured; its guard: no check, gate or refusal is removed
  from code to get there; every phase-2 gate stays in place behind its own switch (2026-11-27 21:19:29).
- **Phase 2:** device keys, the root-owned Keeper, the journal, defences against a program of the user's own account.
- Pulled ahead of phase 2's rest: **seamless** reads over Tailscale (2026-12-01 18:02:31) and the nodes as one
  distributed system that reconnects with nothing typed (2026-12-01 20:12:58), built small: hand-pinned keys, a
  read-only link (2026-12-01 21:36:37); now three machines, the hub as hub (2026-12-03 09:20:13).
- No more work on v1 (2026-11-27 22:44:31); once v2 is ready the user moves every project to it and v1's app is
  retired (2026-12-01 18:25:59).

## 2. The lines

| Line | Where it stands (2026-12-03) |
| --- | --- |
| **The join**, `v2-phase1-join` | Round 35, tip 870c4541 (14:25). Round 34 ended at e85ac42e; round 35 merged T3b's relay (bf2b3bab), the Linux TLS client (1a48113f) and the Mac login sitting's scripts (cba19444), then its fallout (37021ef3, d1470e4c, e0d3bdd0, 37b5a5ba, c0c92f6b, 870c4541). Its audit was not yet recorded when this was written. |
| **GitHub's `v2`** | a00cbf54, the third promotion: eb88b839 (round 33's tip fd358f7e merged into the second promotion 96395d2a) plus one test-only commit. CI green; one macOS core shard passed on rerun, on `MacLoadTests.mergeRefusesWhenTheLoadStaysAboveTheThreshold`, which round 35 made event-based (37b5a5ba). Earlier promotions: 2341fd3d (round 26), 96395d2a (round 30). These four shas are on the promotion line, not in the join: checked in the promotion clone and against GitHub's branch on 2026-12-03. |
| **GitHub's `v2-phase1-join`** | Stale: 8c393895, round 23 (read on GitHub 2026-12-03). See §8 for who pushes it. |

So **rounds 34 and 35 are not on GitHub's `v2`**: the node on the third machine runs a00cbf54, round 33's code.

**A promotion** (decided 2026-12-02 16:38:07): GitHub's `v2` and the join diverge, so it is a true merge, never a push
of the join. In a clone, branch `v2-promote` = GitHub's `v2` merged with the join's tip, fast-forwardable onto `v2`,
with **the switch-on constants as `v2` has them**: the Mac's two are true on `v2` and false in the join (a00cbf54
has `isCheckedMacNode = true` and `approvalMeasured = true`; the join has them false at
`Sources/VibeCore/V2/MacRecordKey.swift:4` and `Sources/VibeNode/Start/NodeSystem.swift:36`). It gets an independent security audit, the full Mac suite, and the
full Linux core and host groups on the merged tip whatever the conflicts touched (2026-12-02 23:13:26). Then **the
user** pushes `v2-promote:v2`. The installer takes only a commit that push left as `v2`'s tip, pushed by the
owner, with no failed full CI run (`voucher_rule` in `scripts/install-node.sh`, 2026-12-05); CI is started by hand later.

## 3. What is joined, by area, and its switch

| Area | Where | Switch, and state |
| --- | --- | --- |
| Seamless: the durable reader grant (T3a) | `Sources/VibeNode/Endpoint/EndpointAdmission.swift:183-194`; merge c7b47441 | `SeamlessReads.usersNode` **false** (`Sources/VibeCore/V2/SeamlessReads.swift:10`), read at `Sources/VibeNode/Endpoint/NodeEndpoint.swift:30` |
| Seamless: the relay (T3b) | `Sources/VibeNode/Endpoint/RelayedReaders.swift:19`, `relay.sock` (`EndpointControl.swift:10-14`); merge bf2b3bab | the same, and `NodeLinks.usersNode` **false** (`Sources/VibeCore/V2/Nodes/NodeLinks.swift:10`; read at `NodeEndpoint.swift:26`) |
| Seamless: the endpoint serving its page (T3c) | `Sources/VibeNode/Endpoint/EndpointPage.swift:13`; merge 27063153 | both, false |
| Seamless: the readers panel and `vibeswitcher readers` | `Sources/vibeswitcher-cli/ReadersCommand.swift:11`, `Sources/VibeNode/Server/ReadersSource.swift:89`; merge 006aa51c | `SeamlessReads.usersNode`, false |
| Seamless: the reads-on runbook | RUNBOOK-two-nodes-live.md sitting 4 (`:173`), [v2-reads-on-live.md](v2-reads-on-live.md); merge d7ccd4e5 | a sitting; flips the two switches above |
| The two-node link (T1, T2a summary) | `Sources/VibeNode/Endpoint/`; merges 3a107273, 30c1e213 | `NodeLinks.usersNode`, false |
| Linux dials with TLS (L2) | `Sources/VibePlatform/TLS+Linux.swift:4-12` (OpenSSL 3 through a C shim, decided 2026-12-03 10:17:40); merge 1a48113f | none of its own; nothing dials while `NodeLinks.usersNode` is false |
| Mac login: the logic (T4a-1, T4c-1, T4d-1) | `Sources/VibeCore/V2/MacLoginAsk.swift`, `Sources/VibeCore/V2/MacLoginGrant.swift`, `Sources/VibeCore/V2/MacLoginBudget.swift`; merges e7d75df8, b0a20917, 4a328722; not wired | `MacLoginAsk.isOn` **false** (`Sources/VibeCore/V2/MacLoginAsk.swift:5`) |
| Mac login: design and measurement scripts | [the design](../superpowers/specs/2026-12-03-v2-mac-login.md) (8d0ac9e0); `scripts/mac-measure/t4-*.sh`, [the sitting](v2-mac-login-sitting.md) (cba19444); dry-run only | the user's keyboard sitting |
| Retire-v1's runbook | [v2-retire-v1.md](v2-retire-v1.md); merge 352120e1 | none: steps for the user and the lead |
| The guard's node reads, **Mac** | `NodeCLI` at `Sources/VibeCore/RefusedNodeCLI.swift:27`, used by `Sources/VibeCore/RefusedGit.swift:189`; merge 48090cd6 | none |
| The guard's node reads, **Linux** | **Not joined.** Branch `v2-linux-node-reads` e100aaeb (`vs-node READ`), audited clean, kept for round 36 | none |
| Codex status | `Sources/vibeswitcher-cli/Status.swift:146`, `:189`; `LeadEngine.codexWorkersLine` at `Sources/VibeNode/Engine/LeadStart.swift:601`; merge e5dd23ef | none: it reports the launcher's switch |

The task that asked for this document listed the Linux half of the guard's node reads as joined; the join says it is
not (`git merge-base --is-ancestor e100aaeb 870c4541` fails). It comes with round 36 (§4).

Other gates still off in the join: `ErrandGate.reviewed` false (`Sources/VibeCore/ErrandGate.swift:17`).

## 4. In flight on the Mac: don't redo these

Started on the Mac at 14:36 on 2026-12-03, each in its own clone, each to be audited there:

| Task | What | Study contract |
| --- | --- | --- |
| `v2-three-nodes-m1` | the hub's endpoint takes several pinned peers, each with its own link, state and summary | M1 |
| `v2-endpoint-a-control` | a control connection that stops reading can't stall the endpoint: bounded, non-blocking writes on `control.sock` | — |
| `v2-the-test-script` | the test script holds on a plain Linux account: raises its open-file limit (1024 there failed the suite), and vs-heavy's perl ignores a locale that isn't generated | — |
| `v2-two-nodes-t2b` | readers see the peer: `network.peer` on the reader allowlist | seamless study's G |

Also kept for round 36: `v2-linux-node-reads` e100aaeb (above), and this document's branch, `v2-lead-handover`.
**The overlap rule** (decided by the Mac lead 2026-12-03 14:39:51): round 36, with these, is the last join round made on the Mac. A task
not done in time reaches you as a bundle (§8). Until round 36 is on GitHub's join, make no join round of your own.

## 5. What's next, in order

1. **The three-node work**, from the three-node study's ready contracts (`REPORT-three-nodes.md`, branch
   `agent/v2-three-nodes-a`, the Mac's v2-three-nodes-a task, 2026-12-03): **L1** the endpoint's dial mode for a spoke
   (after M1; L2 is joined), **L4** the spoke's setup line and updater (after L1), **M2** `network.peer` lists every
   pinned peer and the page draws each (after M1), **R1** the hub's readers see every pinned node (after M2, L4 and
   T3's relay, joined). Each gets a security review except M2 (a normal one). The study's **W0** (measure this machine, its clock
   under a 20-minute load run) and **C1** (server-check over more than one host) can run beside them. **No second
   `--add` on the hub until M1 is installed there** (the study's B5).
2. **The Mac login's wiring**, after the user's keyboard sitting ([its runbook](v2-mac-login-sitting.md), K-LA-8 to
   21): T4a's, T4c's and T4d's wiring, T4b, then T4e last; then K-LA-14 to 16 and T4f
   ([design](../superpowers/specs/2026-12-03-v2-mac-login.md), "The order", `:614-616`). Darwin-only: built on the Mac.
3. **The two-node live sittings** (runbook: sitting 1 on the Mac `:30`, sitting 2 on
   the hub `:57`, the flip `:99`, sitting 3 on both `:125`, sitting 4 reads on `:173`). Before real use of the link:
   the Docker gate on the hub (the user's account out of the `docker` group, decided 2026-12-02 07:35:31;
   `NodeLinks.swift:6`), not recorded as done when this was written.
4. **The fourth promotion** (§2's steps).
5. **Retiring v1** ([runbook](v2-retire-v1.md)): its 1.1 needs one build on GitHub's `v2` with the minimum of
   2026-12-01 18:51:08.

**Where this order and the code disagree:** the sittings install builds, and the installer takes only a commit on
GitHub's `v2` with green CI (§2). T3, the readers and the reads-on runbook are in rounds 34 and 35, not on `v2`. So
the fourth promotion has to come **before** sittings 2 to 4 (and before the third node's B-steps), not after them.

## 6. What only the user does, and the standing decisions that bind you

**The user's alone:** every `sudo` line, on any machine; typed codes and Touch ID; a login or a token anywhere; pushes
to GitHub's `v2` (and `main`); the sittings (two-node 1 to 4, the Mac login's keyboard sitting, the third node's
steps); Tailscale's admin console. The Keychain is probed only in a keyboard session with the user. What still goes
to the user: direction and product choices, anything irreversible or that loses data, anything outward-facing, their
private data, effects on their home they'd notice; each question with a recommendation and what happens if they don't
answer; everything else you decide and say in a line (decided 2026-12-02 17:05:53). The user's gates stay: the click
that pushes `v2`, the installer's CI check, the install's password, the switch's Touch ID (2026-12-02 17:04:28).

When a user step exists, give the full copy-paste commands in that message, in order, one line on what each does
(2026-12-02 08:24:48); chain voice steps into one paste that stops at the first failure (2026-12-02 11:23:23); never
end on "say next" (2026-12-02 14:55:37).

**Standing decisions:**

- **Nothing of v2 merges into `main`.** When v2 is finished (the user's call: at least v1 retired and every project on
  the node), `v2` takes main's last commits and `main` fast-forwards to it, by the user's push (decided 2026-12-02
  17:21:03). v2 tasks are created with auto_advance off and set kept when done (2026-12-01 10:55:50).
- **Every gate constant stays false until its sitting**, flipped by one commit after it, never by removing a check
  (2026-11-27 21:19:29): `SeamlessReads.usersNode`, `NodeLinks.usersNode`, `MacLoginAsk.isOn` (§3).
- **Security work gets an independent audit**, by a reviewer of a different model family from the builder (2026-11-29
  11:01:31); a design that drew findings gets one fix round, then slices, each audited by finding name (2026-11-29
  12:25:47, applied 2026-12-03 09:45:19).
- **Fail closed**: when the code can't tell, it refuses and keeps what it has (the Mac login's "Fail closed" section,
  `docs/superpowers/specs/2026-12-03-v2-mac-login.md:329`; decided 2026-12-03 09:45:19).
- **The Mac-only area stays on the Mac**: the Mac's node, the Keeper, the Mac login's wiring (decided 2026-12-03
  10:17:40: the Mac keeps VibeSwitcher 1's leads and the Darwin-only v2 tasks).
- The next raise of the page budget (`WebAssets.maxTotalBytes`, 1.75 MiB) goes to the user (2026-12-02 22:33:07).
- Workers run only focused Linux checks on the hub's check lanes; full core and host runs once per join round
  (2026-12-01 20:12:26).

## 7. The three machines and what each may hold

Decided by the user 2026-12-03 10:17:40 ("all a") and 10:49:41:

| Machine | Its role | What it may hold |
| --- | --- | --- |
| **The Mac** | VibeSwitcher 1's leads; v2's Darwin-only tasks; its switched-on v2 node | the user's Keychain and everything of other projects; the only machine that builds Mac-only code |
| **The hub** | hub of the three nodes, the link's endpoint (its own no-login service account, 2026-12-01 22:24:14), the check lanes and the CI runner (2026-11-29 17:39:05) | the endpoint's node key and pins, in root-owned files; nothing of yours writes there |
| **The third machine** | v2's own lead and workers, in **this** Linux account, not the user's existing one | its own Claude login, a GitHub token limited to this repository, its own Swift toolchain, a clone of this repository; nothing of other projects, nothing of the Mac's Keychain |

On the third machine: Windows interop and automount are to be off (decided; check `/etc/wsl.conf` rather than
assume); any Windows program of the user's can reach this account (Windows is root over WSL; accepted 2026-12-03
10:17:40). It links to the hub only and gets the hub's own summary; both its Tailscale devices are to be blocked as
readers on the hub. Tailscale runs inside WSL; WSL kept alive by a Task Scheduler task at log on, no auto-logon.
Lending workers across nodes is not built now. The Mac lead reaches this machine read-only over Tailscale SSH;
anything with `sudo`, a login or a token here is the user's paste (2026-12-03 10:49:41). **The records disagree on
one point:** the Mac lead's rule of 2026-12-03 14:39:51 (§8) has it copy bundles over ssh into this account's
`~/v2-inbox/`, which is a write. Read that as the one write allowed, into that folder only. If the Mac's access here
is still read-only when the first bundle is due, the user decides (their login on this machine, so their paste);
until then the bundles wait on the Mac.

**This machine's runs:** one full test run at a time until its clock is re-measured under load (2026-12-03
10:17:40; in November its clock fell about 5 s a minute behind under load, decisions of
2026-11-20 12:20:11). Today's facts the records don't hold yet: build a00cbf54 runs here; the clock held over two
full runs of 6 to 7 minutes at load 15; the suite failed on the account's open-file limit (1024) and an ungenerated
locale until worked around, which `v2-the-test-script` fixes (§4). Two short runs are not the study's 20-minute W0,
so the one-run rule stands until W0 is recorded.

## 8. How work moves between the Mac and you

Decided by the Mac lead on 2026-12-03 14:39:51, within the user's standing yes of 2026-11-29 17:39:05 (the lead may push
`v2-phase1-join`; never `v2` or `main`, never a force push):

1. The Mac lead pushes the join to GitHub's `v2-phase1-join` (round 35 once audited, then round 36), fast-forward.
2. From your first join round you are **the join's single writer**: you push `v2-phase1-join` fast-forward only,
   never forced, never `v2` or `main`. The Mac never writes the join again; it only fetches it.
3. Darwin-only work and anything left in flight on the Mac is built there on branches cut from the fetched join, and
   reaches you **only as verified git bundles**: the Mac lead copies each over ssh into this account's
   `~/v2-inbox/`, with its audit verdict's text beside it. You unbundle it as an `import/<name>` branch, check the
   bundle's head against the sha in the verdict, and merge it in your next join round.
4. **No task branch of any other name is pushed to GitHub by either lead.** A push of any other branch needs the
   user's new yes.
5. Promotions stay as in §2: the join merged into `v2` in a clone, audited, pushed by the user.
