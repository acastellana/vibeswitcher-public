# v2 seamless over Tailscale: one https address per node, reads with no code, one network page

Status: **design, reviewed** (2026-12-01, branch `v2-seamless-design` on `v2-phase1-join` `8c393895`). The
independent review (`REVIEW-seamless.md` in the `independent-security-7` worktree, of `020d5b34`) said **build with
these changes**; this revision folds in its findings I1 to I7 and its slice decisions ([Findings](#the-reviews-findings-and-what-this-revision-does)).
It is the last design round before building. Nothing here is built; code is quoted as it is at `8c393895`.

It turns the user's choice of 2026-12-01 (answer CE851EA4: https via `tailscale serve`, reading by Tailscale login
with no codes, acting by passkey, one network page across nodes) into slices. It builds on
[device keys](2026-11-26-v2-device-keys-design.md)' C3, C4, C13, T4 and slices 17 and 18
([The phone's path](2026-11-26-v2-device-keys-design.md#the-phones-path)); S3's login binding as built
(`Tailnet.login`, `WebAccess.bindsLogin`); the Network page (`WebApp/js/network.js`, `WebApp/js/views/network.js`);
and the HTTPS note (`docs/process/v2-tailnet-https.md`, branch `v2-tailnet-https` at `98c5a45c`: `ts.net` isn't
HSTS-preloaded, the user's Chrome holds a dynamic entry for linuxhost's name, linuxhost serves https on 443, serve
chosen).

Facts about Tailscale are **verified** with their page ([Serve](https://tailscale.com/kb/1312/serve),
[the serve command](https://tailscale.com/kb/1242/tailscale-serve), [the CLI](https://tailscale.com/kb/1080/cli)),
or **to be measured** in slice 1, with what happens if the answer goes the other way.

## In one page

**What ships first** (slices 1 to 7): linuxhost's node readable at `https://linuxhost.<tailnet>.ts.net:47830/` from the
user's own devices, with no code, no tunnel and no HSTS trouble, and a Network page listing each of the user's
devices with a link to open its node. Port 47830 rather than 443, which linuxhost already uses.

**What the user does:** one `sudo` line on linuxhost, once. Then `vibeswitcher web --tailnet` in a terminal after each
start of linuxhost's node, confirming the devices it will admit (reads start closed at every host start, I5).

**What the user accepts (the one thing weaker than phase 1),** as the review put it: on an enabled node, every program
under any local account on another untagged device signed in to the user's Tailscale login can read the node's
approved, masked page data (sessions, projects, transcript text, cards, pending questions) while that device stays
eligible. A non-browser program on such a device can ask for the whole read view. Another local account on linuxhost
can't read linuxhost's node this way, but it can read every other enabled node. Tagged, shared-in, other-login, expired
or blocked peers, other websites and the public get nothing. No reusable credential exists.

**What a reader never gets:** a terminal screen or input, pairing material, a key, an image or other opaque content,
an approval, an enrolment, a settings change, a draft written to the node, or any change to who may read (I1, I6).

**Not in the first ship:** Mac nodes over serve (off, I2); network summaries of other nodes in one page (links only
until trusted origins exist, I2); any acting over serve and the four project acts (terminal-only, I7).

## 1. HTTPS through `tailscale serve`

**The address.** `tailscale serve` terminates TLS with the machine's `ts.net` certificate (T4) and proxies to the
node's backend, a new host place `serve`. Host exactly `<name>:47830`, Origin exactly `https://<name>:47830`, CSP
`connect-src 'self' wss://<name>:47830` (exact, no wildcard: the review's note on slice 6). Way A's plain listener on
the Tailscale address (the `tailnet` place) can't share 47830 with serve; the host refuses it while serve is on (C4).

**The origin starts fresh** (I2). `https://<name>:47830` has never served anything (phase 1's tailnet page was
`http:`, linuxhost's https is on 443), and slice 1 measures on another port, so no service worker or cached page from
an untrusted period can exist there. The node registers no service worker on the serve origin and answers any
`Service-Worker: script` request there with 404. If the origin ever served something not the node's (the watch below
finds a foreign route), it is **retired for good**: the node can't verify that every browser that visited it has lost
the foreign page's service worker and tabs, so reads never reopen on it. The page says so and shows the setup line
with a new, never-used port (`--port N`); the new origin starts fresh.

**The backend is held before it is published, and never let go while serve names it** (I4, C3). The backend is
`127.0.0.1:47831`, held by a **root-owned system socket unit** of fixed text that the setup line installs **before**
it sets the serve entry. The unit holds the port across host stops, restarts, failed binds and revoke, so no other
account can take it while the entry exists. How the held socket reaches the user's host (a system unit handing an
fd to a user service) is device keys' slice-18 spike, done in slice 1. **If it can't be done, Linux reads over serve
don't ship**: a host that held the port itself would leave it free at every host stop, under a live https name.
Revoke and Turn off close admissions at once and keep the reservation; only the setup line's `--remove` form frees
the port, removing the entry first and the unit after.

**The setup line, Linux** (linuxhost), run once by the user. It is **one self-contained `sudo sh -c '…'` of fixed
text**, published in the user guide at the release's commit (the authority) and shown by the page with a Copy button
and a link to the guide's copy to compare. No file of the uid's is ever run as root: the line runs only root-owned
programs by absolute path (`/usr/bin/systemctl`, `/usr/bin/tailscale`, `/usr/bin/install`) with literal arguments, and
writes the unit's text from literals in the line itself. In this order it:

1. stops, changing nothing, if `tailscale debug prefs` names an operator, printing who (the user then clears it
   knowingly with `sudo /usr/bin/tailscale set --operator=` and runs the line again: an operator another tool relies
   on is never cleared silently);
2. writes the socket unit `/etc/systemd/system/vibeswitcher-serve-<uid>.socket` (`ListenStream=127.0.0.1:47831`, and
   what the spike needs to hand the socket to the user's host) and starts it;
3. sets the node's one serve entry for the mode slice 1 chose: `tailscale serve --bg --https=47830
   http://127.0.0.1:47831` (HTTPS proxy) or `tailscale serve --bg --tls-terminated-tcp=47830 --proxy-protocol=2
   tcp://127.0.0.1:47831` (TCP with PROXY; spelling as measured).

**What it writes:** the unit file; tailscaled's serve configuration in tailscaled's own state (root's). Nothing in the
user's home. `--bg` keeps the entry across reboots (**verified**, kb/1242). The `--remove` form turns the node's
entry off by its own flags (never `serve reset`, which would drop whatever else linuxhost serves) and then removes the
unit. The line's exact text is slice 5's, after slice 1's measurements and spike.

**The setup line, Mac: not offered** (I2). On a Mac the uid can change serve through the LocalAPI (the device keys
review, Tailscale 1.104.7) and can replace a backend socket in its own folders, so a valid name wouldn't authenticate
the page at it. The page says "Reading from your other devices isn't available on a Mac node yet." Mac nodes are
revisited only with evidence that the uid can change neither serve nor the endpoint nor the page, across restarts
too.

**How the node knows the peer is root's tailscaled, on this exact connection** (I3). At accept, the node takes the
accepted socket's four addresses (`getpeername`, `getsockname`) and requires **exactly one** `ESTABLISHED` row of
`/proc/net/tcp` whose local address and port are the peer's and whose remote address and port are the backend's,
with uid 0. No row, two rows, or another uid: closed. That serve connects as uid 0 is measured in slice 1.

**Exactly one route to the backend** (I3). The serve configuration (`tailscale serve status --json`, by the root-only
`tailscale`) must hold the node's one entry, exactly as the setup line sets it for the chosen mode (a private HTTPS
mapping on 47830 to `http://127.0.0.1:47831`, or a private TLS-terminated TCP mapping on 47830 with PROXY to
`tcp://127.0.0.1:47831`), and **no other route to the backend in any spelling** (`127.0.0.1:47831`,
`localhost:47831`, `[::1]:47831`, `http://`, `https+insecure://`, `tcp://`, on any port and of any kind: `--https`,
`--tcp`, `--tls-terminated-tcp`, a path handler) and **no public ingress** (Funnel) on it. An entry of the mode not
chosen, the node's port included, is a foreign route. Read at each admission and every 30 s; unknown, unreadable or unparsable state is "not exact". Not exact: the
gate closes, every serve connection closes, the origin is retired (above), and the loopback page shows why.

**The C13 refusal.** The gate opens nothing while **any** account is Tailscale's operator (`tailscale debug prefs`'
`OperatorUser` non-empty, unreadable, or absent before slice 1 shows absent means unset): an operator could add a
route to the backend. Words: "Reading from your other devices is off: an account on this computer can change what
Tailscale serves (Tailscale's operator: NAME). Clear it with `sudo /usr/bin/tailscale set --operator=` if nothing
else needs it."

## 2. Reading with no code from the user's own devices

**Which identity, by proxy mode** (I3). Slice 1 measures both modes; the gate is built for the one that passes and
refuses the other. Either way the result is the same three facts: the peer's login equal, byte for byte, to this
machine's owner's, then bound to the owner's numeric id (S3, `Tailnet.swift` lines 85 to 117); the peer untagged and
eligible (not expired, not blocked); the peer **not this machine**, by stable node id.

| | HTTPS proxy (`--https`) | TLS-terminated TCP with PROXY (`--tls-terminated-tcp --proxy-protocol`) |
| --- | --- | --- |
| The login | `Tailscale-User-Login`, which serve sets and strips from the client (**verified**, kb/1312); used only if slice 1 shows serve overwrites a client's copy, sends exactly one, and sends none for a tagged peer. Missing or duplicated: refused | every identity header **ignored** (the client controls HTTP here); the login from the root-only `tailscale whois --json` of the PROXY address |
| The peer device | `X-Forwarded-For`, used only if slice 1 shows serve replaces any client copy and sends exactly one address; then `whois` of it (stable id, tags, login, which must match the header). Two headers, a list, or a passed-through copy: refused | the daemon-generated PROXY line on the exclusive mapping; `whois` of its address |

Ambiguous, missing or unmeasured provenance is refused. This machine's own login and id come from the root-only
`tailscale status --json` (`Tailnet.own`).

**What a read covers** (I1). No bearer token: each WebSocket is admitted on the facts above at its upgrade; the
admission lives in the server's memory for that connection only, and a new connection proves them again. A serve
connection is a new principal, `serve.reader`, with **an explicit allowlist of read operations**, deny by default:
the reads and subscriptions it may ask for, and the initial and pushed events it may be sent, each through an
outbound projection. It gets no draft kind (drafts stay in that browser's memory), no show dismissal, no errand or show
events unless allowlisted, no terminal kind (absent from `hello` and refused before dispatch, as today), and no kind
that changes access. It is not `WebAccess.rights`' read-and-draft. The allowlist, from `KindSpec`'s kinds at
`8c393895` (every other kind, those marked `.user`, `.acts` or `.terminalOnly` included, is refused before dispatch):

| Kind | In or out | Why |
| --- | --- | --- |
| `status`, `questions`, `board`, `board.task`, `stats`, `session.usage`, `chat.page` | **in** | the page's read view: sessions, cards, questions, boards, transcripts |
| `subscribe`, `unsubscribe` | **in** | only for the streams the kinds above read; each pushed event through the projection |
| `seen` | out | marked `.read` but writes the user's seen marks |
| `brief` | out | can call the summaries' model: a reader could spend model calls |
| `chat.image`, `board.image` | out | opaque content (I6) |
| `session.complete`, `session.presets` | out | the composer's: drafts stay local |
| `session.ports` | out | names the machine's local ports |
| `settings`, `mail`, `logs`, `recent` | out | sensitive reads not part of the accepted view; each needs its own decision |
| `errand.file`, `errand.cancel`, `errand.status`, `errand.cards`, `show.file`, `show.list`, `plugin.file`, `plugin.list` | out | open to any sender or acting on files; errands and shows wait for their own designs |
| `act.challenge`, `passkey.ask`, `passkey.registered` | out | acting |

Pushed events: only the session, chat, card, question, board, status and usage events of the streams above; errand,
show, pairing and notice events that carry a code or a command are dropped by the projection.

**Masked before framing** (I6). Every text a reader is sent (initial snapshots, replies, events, errors and summaries
alike) passes both masks before it is framed: `Redaction.secrets(in:)` and the live pairing codes' exact-value mask
(`PagePairing`'s registry, the one the loopback page's codes are in). Secret and capability fields are dropped by the
projection, not masked. **Binary and opaque content is excluded**: board images (base64 parts today,
`CardRequests.swift`), chat images and any attachment, until a safe representation is approved. Stated residue: a
secret typed into free text in a shape `Redaction` doesn't know is shown.

**How it's revoked** (I5). The gate **starts closed at every host start** and opens only by `vibeswitcher web
--tailnet` in the terminal (the user's voice, its typed code), bound to the owner's numeric id: an account switch
needs a new grant. The grant and the block list live in the server's memory for the host's life, never in a file the
uid can write. So **a block lasts while the host runs**, and the enable makes up for it: `web --tailnet` lists
**every device it will admit** (each eligible peer's name and OS, from the root-only `tailscale status`) and admits
only those the user leaves ticked before typing the code; a device left out stays blocked for this host's life. To
keep a lost device out for good, remove it from the tailnet (Tailscale's admin console), which the 30 s look
enforces. The page says both. A serialised **policy generation** is bumped by every change; an
admission records the one it started under and is checked again before its first reply; an older status answer
arriving late never undoes a block or reopens anything.

| What happens | Closes | Seen |
| --- | --- | --- |
| The machine's login changes, logs out or is tagged | every serve connection, and the grant | at each admission and on the 30 s look (`WebAccess.see`, in the order `TailnetWeb` keeps observations) |
| A peer is removed, expires, is tagged or changes login | that peer's connections | on the 30 s look, by stable id: on observation, not at once |
| **Stop reading from this device** | that device's connections; refused until undone or the host ends (then the enable lists it again for the user) | from the loopback page or the terminal only, never from a serve reader |
| **Turn off** (loopback page) or `vibeswitcher web --revoke` | every serve connection, admissions still pending included; the gate closed until the terminal enables it | at once; the backend stays reserved |
| The serve configuration isn't exact, or any account is operator | everything; the origin retired | at each admission and on the 30 s look |
| The host ends | everything; closed at the next start | |

## 3. One network page across nodes

**How a page learns the user's other nodes.** Its own node reads the root-only `tailscale status --json` and sends a
new read, `network.peers`: each peer whose `UserID` is the machine's own, untagged, with a MagicDNS name
`Tailnet.name` accepts, with its OS and online flag; no login name, no address. Refreshed with the 30 s look.

**What it shows per node, and where it reads from** (I2). In the first ship, **links**: a card per peer with its name,
system and online flag (from the page's own node's Tailscale reading) and **Open**, a link to `https://<name>:47830/`.
The page's own node's card is drawn from its own data, as today. Every other node's facts are read only by opening
that node, on its own origin, through its own gate. A device without a node shows whatever it serves there, or
nothing: the card says "if this device runs a VibeSwitcher node". No socket crosses origins, so no node admits
another's Origin and the CSP stays exact.

**Later, summaries in one page** (slice 9, its own design and review): a node may admit a cross-origin summary socket
only from an explicitly trusted node origin with a protected serving path (C3 and C13 holding there), from a trust
list outside the uid's write authority, on a fresh or verified-clean origin; ending that trust closes its open
connections; the summary has its own dispatch and outbound projection (name, system, build, aggregate workload).

## Acting by passkey, stated honestly

**What failed.** Passkey-confirmed settings (class (b)) were parked on 2026-11-30 (decision 02:56:55) after four
independent reviews said no, in the `independent-security-4` worktree: `REVIEW-settings-passkey.md` (findings 1 to 5:
first-floor expansion, changing project identity, overlapping authorisations), `REVIEW-settings-transition-code.md`
(1 to 3: wrong-team writes, an old plain card undoing a guarded change, an incomplete seal preview),
`REVIEW-settings-transition-round3.md` (1, 3, 4, 6: a seal-only write recording rules, uncertain durability,
ambiguous display) and `REVIEW-settings-transition-round4.md` (2 to 5: a committed accept reported refused, partial
home acceptance, replaceable-lock ordering, indistinguishable paths). Round 4 also refused the plain accept's
compare-and-set on its own. The signature always verified what the page sent; what failed is what the node did with
it. On Linux the vault is in the host's memory, so after a restart a project is unknown to it.

**What is needed** (I7). A plain accept must become a **seal-only host operation that can't write a rail**: both seal
scopes, the expected baseline, a stable project key and the exact sealed bytes in one durable conditional transaction,
with an immutable receipt bound to the invocation and its outcome kept across retries. Guarded settings need the same
of the vault for their transitions, and on Linux a vault that survives a restart. Over https, on top of that: device
keys' slices 4, 6, 7, 9, 14, 16 to 19 and 25, a passkey for the `ts.net` relying party enrolled from the terminal
with user presence, and C13 and C15 holding (Linux only). A new relying party and a fresh touch close none of the
class (b) cases by themselves, so **no narrower first act is proposed**.

**Acting meanwhile:** today's confirmed-page `web_acts`, on the loopback page only (the machine's own browser;
linuxhost's through the ssh tunnel), as in phase 1. Every serve connection only reads. Remote plain accepts, batches
included, stay deferred.

## Moving a project to the node

Decision 2026-11-29 12:40 let a trusted page take a project's first look and base branch at the node's defaults and
add it to the allow-list; 12:43 a working rule's change. **None is built**: a first config accept is refused from the
page (`ConfigHoldStore.pageNotSame`: "no accept recorded yet"), a first head too (`PageRequests.pageMayAcceptBase`), an
allow-list line is the terminal's `lead --allow` only (`NodeAllowList`'s "Not yet"), and a changed rail is refused
(`PageVoicedTests.aPageAcceptsAHeldConfigOnlyWhenItsRailsAreTheSame`). `base_branch` is terminal-only (12:43).
Handing a project to the node takes, in the terminal: `vibeswitcher lead --allow FOLDER` (Linux only; a Mac node has
no allow-list), `vibeswitcher config held` and its accept (first, and each time the lead sets a rule), then `base
show` and `base accept CARD`.

**Tailscale identity moves none of them; all four stay terminal-only** (I7) until the vault primitive above exists and
each writer has had its own review. What each would need, from the review:

| Act | What it needs before it could leave the terminal |
| --- | --- |
| Add a Linux allow-list entry | the host authorises and installs the exact append against the old hash under stable serialisation; the approved repository identity rechecked at spawn and the pinned directory used for the spawn and any worktree; today's parser, repository-top and protected-folder refusals kept |
| First config accept | the node's defaults derived and enforced at the host; every project and shared-home seal, initial rail and floor bound to the signed display and committed atomically; on any failed precondition every prior seal and hold kept |
| First look and first head | compare-and-set on empty under a durable stable project key; the exact default branch and shown target commit bound to the assertion; a fresh memory vault after a restart never counts as absence |
| Working-rule change | a release-specific host allowlist naming exactly which command keys 12:43 covers and their effect (`test_command` is a guarded key the lead executes); byte-unambiguous old and new display; one all-or-nothing compare-and-set for the whole set; workflow-file installation and recovery bound to the same transition |

**Handing one project back to v1** today means stopping the whole node. Slice 10 adds `vibeswitcher lead --end
FOLDER`, terminal-only, its typed confirmation bound to that host's project and lead instance.

## Every protection the page has today, and what happens to it

| # | Protection today | What happens |
| --- | --- | --- |
| 1 | Loopback page: Host, Origin, `Sec-Fetch-Site` exact, the `localhost` alias (`NodeWebListener`) | **kept**; serve has its own policy |
| 2 | Fragment code, one use, 120 s; three words confirmed in the terminal | **kept** for the loopback page; remote read admission **replaced** by part 2's facts |
| 3 | Page tokens only when the vault knows them | **kept** for loopback; no token on serve |
| 4 | `web_acts`; only the loopback gate acts or watches | **kept**; the serve allowlist (I1) enforced on every serve request |
| 5 | Passkey `confirm`, rpId `localhost`, exact origin, presence and verification | **kept**; not extended to `ts.net` (I7) |
| 6 | Tailnet listener on the Tailscale address only | **replaced by** serve with the 4-tuple proof, one exact route and the reserved backend (I3, I4); way A retired at slice 7 |
| 7 | One MagicDNS name, never the address | **kept**, with the browser's certificate check (T4) and a fresh origin (I2) |
| 8 | Only a root-only `tailscale`, fixed environment, 5 s | **kept** for status, whois, serve status and debug prefs |
| 9 | S3's login binding: byte comparison, untagged, numeric id, an account switch closes | **kept** in both proxy modes (I3), at admission and revocation; self refused by stable id |
| 10 | Tailnet tokens: 8 h, at most 4, own file | **replaced by** per-connection identity: the accepted read access; never resumed from browser state |
| 11 | No terminal on the tailnet | **kept**, refused before dispatch |
| 12 | Read and draft, never the user's voice | **narrowed**: `serve.reader` reads only; drafts stay in the browser (I1) |
| 13 | Revoke closes connections and releases the socket | **kept** for loopback; on serve it closes live and pending admissions and **keeps the backend reserved** (I4, I5) |
| 14 | Live pairing codes masked | **kept and extended** to every serve frame (I6) |
| 15 | CSP `connect-src` exact | **kept** exact: `'self' wss://<name>:47830` |
| 16 | Listener limits (32 connections, 8 KiB and 5 s head, 64 KiB messages, 4 MiB queue) | **kept**; pending proxy proofs counted and their work bounded |
| 17 | Off by default; on only by `web --tailnet` | **kept, stricter**: closed at every host start, the grant in memory and bound to the owner (I5) |
| 18 | Tagged devices refused | **kept**: own and peer untagged in both modes; a missing identity header closes HTTPS-proxy admission |
| + | Credentials on remote pages | **added**: both masks before framing, opaque content excluded (I6) |

## Slices

Each one worker, about 1 to 3 hours, in order. Until slice 7 everything is behind `SeamlessReads.usersNode` (VibeCore,
beside `DeviceGates`), false on the user's node, with a byte-identical-when-off test. **sudo**: needs the user's
`sudo` on linuxhost at the keyboard. **live**: needs a real Tailscale measurement on linuxhost. **Security**: an
independent review before it joins.

**First ship: slices 1 to 7**, in this order: 1; then 2 and 5 side by side (both need 1's results); 3 after 2; then 4
and 6 side by side (both build on 3's `serve.reader` and enable); 7 last.

| # | Slice | Where | sudo / live | Review | Acceptance checks |
| --- | --- | --- | --- | --- | --- |
| 1 | **Measure and spike**, a note, no product code. First it records, read-only, linuxhost's current `OperatorUser` and its whole `tailscale serve status --json` (what serves 443), and restores both at the end. On a **scratch** endpoint reserved first (a holder on `127.0.0.1:47898` before a scratch entry `--https=47899`; never 47830, which stays fresh): overwritten, duplicate and absent `Tailscale-User-Login` and `X-Forwarded-For`; PROXY provenance under `--tls-terminated-tcp`; Host passed through; WebSocket upgrades; the `/proc/net/tcp` 4-tuple row's uid; `serve status --json` and `debug prefs` readable by the uid; `OperatorUser` set, unset and cleared by `--operator=`; `Sec-Fetch-Site` between two `ts.net` names. The spike: a root system socket unit handing its socket to the user's host service | linuxhost | **sudo, live** | none (the review of 3 reads it) | `docs/process/v2-serve-measured.md`: each question with its command, output and the mode chosen; the scratch entry and unit removed (output shown); a failing mode named off |
| 2 | **Tailscale reads**, after 1: `Tailnet.peers` (own login, untagged, unexpired; stable ids), `Tailnet.serveExact` (the chosen mode's one private mapping, no other route in any spelling, no Funnel), `Tailnet.anyOperator`; unknown or unreadable fails closed | Mac (fixtures, a fake root-only `tailscale`) | none | with 3 | `ServeExactTests.theChosenModesEntryIsExact`, `.theOtherModesEntryIsForeign`, `.anotherSpellingOfTheBackendIsARoute`, `.aTcpForwardToTheBackendIsARoute`, `.funnelOnTheEntryIsNotExact`, `.linuxhosts443IsLeftAlone`, `.unparsableIsNotExact`; `TailnetPeersTests.onlyOwnUntaggedUnexpiredPeers`; `OperatorTests.anyOperatorOrUnreadableIsAnOperator` |
| 3 | **The serve gate, Linux**: the 4-tuple proof; the chosen proxy mode's identity (the other refused); self by stable id; `serve.reader` and its allowlist with outbound projections; the policy generation; closed at host start, enabled by `web --tailnet`, bound to the owner; blocks from loopback or terminal only; C4 | Mac in-process (injected rows and peers); linuxhost for the real row | **sudo** (a scratch entry set and removed again by the user, the operator cleared), live | **security** | `ServeGateTests.aRowMatchingOnlyTheSourcePortIsNotProof`, `.twoMatchingRowsClose`, `.aNonRootRowCloses`, `.anotherLoginIsRefused`, `.aMissingOrDuplicatedLoginHeaderIsRefused`, `.inTcpModeIdentityHeadersAreIgnored`, `.thisMachineIsRefusedByStableId`, `.aTaggedPeerIsRefused`, `.aDraftKindIsRefused`, `.aBlockKindFromAReaderIsRefused`, `.anEventOutsideTheProjectionIsNeverSent`, `.theGateIsClosedAfterAHostStart`, `.restartAfterTurnOffStaysClosed`, `.theEnableAdmitsOnlyTheDevicesTheUserKept`, `.aBlockedDeviceIsListedAgainAfterARestart`, `.aPendingAdmissionAcrossRevokeIsClosed`, `.anAccountSwitchNeedsANewGrant`, `.aLateStatusAnswerNeverReopens`, `.everyKindOffTheAllowlistIsRefused`, `.seenAndBriefAreRefused`; `HostWebListenTests.theTailnetPlaceIsRefusedOnceServeIsOn` |
| 4 | **Masking**: both masks before framing on every serve frame; opaque reads excluded; secret and capability fields dropped by projection | Mac | none | **security** | `ServeMaskTests.aSecretInAPushedUpdateIsMasked`, `.aSecretInADirectReadIsMasked`, `.aLivePairingCodeIsMasked`, `.anErrorIsMasked`, `.aBoardImageReadIsRefused`, `.aChatImageIsNotSent` |
| 5 | **The reserved backend and the setup line**: the line's fixed text in the user guide (operator check first, unit before entry; `--remove` entry before unit; no file of the uid's run as root); the host taking the unit's socket (slice 1's spike); revoke and failed binds keeping the reservation | linuxhost | **sudo** (a scratch uid's unit first), live | **security** | `ServeSetupTests.theUnitIsWrittenBeforeTheEntry`, `.removeTakesTheEntryBeforeTheUnit`, `.anOperatorStopsTheLineChangingNothing`, `.theLineRunsOnlyRootOwnedProgramsWithLiterals`, `.thePagesLineIsTheGuidesByteForByte`; `HostWebListenTests.revokeKeepsTheServeBackendReserved`, `.aKilledHostLeavesThePortHeld` (on linuxhost); the script's text in the user guide |
| 6 | **The https page and the network links**: exact CSP; no service worker on the serve origin (404 to `Service-Worker: script`); the origin retired for good on a foreign route, with the new-port setup line; This node › Reading from your devices (state, the setup line, readers, Stop reading, Turn off; on a Mac "not available yet"); `web --tailnet` printing `https://<name>:47830/` with no code; `network.peers` and link cards | Mac (sandbox shots) | none | with 3 | `WebSecurityHeadersTests.theServeOriginsCSPIsExact`; `ServeAssetsTests.aWorkerScriptRequestIs404`; `ServeGateTests.aRetiredOriginNeverReopens`; `network.test.js` `a peer card links to its own node`, `reachOf names the serve way`; `WebTailnetCommandTests.theEnablePrintsTheHttpsAddressWithNoCode`; sandbox shots light and dark |
| 7 | **Switch on, linuxhost**: `SeamlessReads.usersNode` true on Linux; way A retired; the user runs `serve-setup` and `web --tailnet` | linuxhost | **sudo, live** | the lead, after 3, 4 and 5 passed theirs | from the Mac's Chrome and a phone of the login, linuxhost's page reads with no code or tunnel; refused, each seen: linuxhost itself as the peer, a tagged device, a blocked device, another login, another website's Origin; a host restart closes reads until `web --tailnet`; Turn off closes them |
| 8 | **Mac over serve**: off; revisited only with I2's evidence | — | — | — | none until then |
| 9 | **Summaries across nodes** (part 3's "later"): its own design first | linuxhost and another Linux peer | live | **security** | the design's own |
| 10 | **End one project's lead** (`lead --end FOLDER`, terminal, a typed confirmation bound to the host's project and lead instance): stops only its sessions, suppresses resume, releases its claim once they end | Mac in-process; linuxhost | none | normal | `LeadEndTests.onlyThatProjectsSessionsEnd`, `.anotherProjectsLeadKeepsRunning`, `.theClaimIsReleasedAndNoResumeIsOffered`, `.aDelayedEndForAPreviousLeadLeavesItsSuccessorRunning`, `.aPageCantEndALead` |

## The review's findings, and what this revision does

| Finding | Done in the doc |
| --- | --- |
| I1: the read principal changed node state | Done: `serve.reader` with an explicit allowlist, every kind named in or out with a reason, and outbound projections; drafts stay in the browser; no access change from a reader ([part 2](#2-reading-with-no-code-from-the-users-own-devices), slice 3) |
| I2: a valid name doesn't authenticate the page; Mac reads off | Done: Mac over serve off (part 1, slice 8); the network page is links only, summaries need trusted origins (part 3, slice 9); a fresh origin with no service worker; an origin that ever served something foreign is retired for good and the setup moves to a new port (part 1, slice 6) |
| I3: exact socket proof and proxy mode | Done: one `ESTABLISHED` 4-tuple row with uid 0; one exact route, no other spelling and no Funnel; identity by the measured mode, headers ignored in TCP mode, ambiguity refused (parts 1 and 2, slices 1 to 3) |
| I4: no unheld backend | Done: the root socket unit written before the entry and held across stops, revoke and failed binds, by a self-contained setup line that runs no file of the uid's; measurement on a reserved scratch endpoint; no ship if the spike fails (part 1, slices 1 and 5) |
| I5: off switch and block list across restart | Done: closed at every host start; the terminal enable, bound to the owner, lists every device it will admit for the user to confirm (re-granted, so a block lost with the host comes back only by the user's choice); a policy generation; late answers never reopen (part 2, slice 3) |
| I6: masks and opaque content | Done: both masks before framing on every frame kind; images and attachments excluded; fields dropped structurally; residue stated (part 2, slice 4) |
| I7: acting and the four project acts | Done: no narrower act proposed; what a seal-only plain accept needs; the four acts terminal-only with the review's requirements ([Acting](#acting-by-passkey-stated-honestly), [Moving a project](#moving-a-project-to-the-node)) |
| The slice table | Done: each slice decision folded into the slices above; slice 10 gains the successor test |
