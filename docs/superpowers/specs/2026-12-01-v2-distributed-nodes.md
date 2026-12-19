# v2 as one distributed system: nodes that know each other, reconnect by themselves and need no terminal after setup

Status: **the later path, not built.** What is built first is the small version, [two nodes](2026-12-01-v2-two-nodes.md)
(the user's scope change, 2026-12-01 evening). This general design (branch `v2-distributed-design` on `v2-phase1-join`
`8c393895`, code quoted at that commit) was reviewed, "build with these changes"; round 2 folds in that review
(`REVIEW-distributed.md`, ten Important findings, Q1 to Q5 settled as (a)), each finding's place in
[The review's findings](#the-reviews-findings-round-2) at the end.

**The user's goal** (decision 2026-12-01 20:12:58, their words): *"when i say seamless i would like to have the nodes
connected even after a restart (reconnect) identify each other, know what was running where etc - as a distributed
system, without having to log into one or the other and type anything on the terminal"*. The lead's reading of it, in
the same decision: each node has a lasting identity, and the user's nodes know and trust each other; they reconnect by
themselves after a restart; each knows what runs where; after setup nothing needs a terminal (no `web --tailnet` after
a reboot, no typed `start` on the Mac). It replaces the seamless design's "closed at every host start, re-enabled from
the terminal" (its I5 choice) as the target. Durable trust must live where the user's account can't forge it.

**What it builds on, and doesn't redo:**

- [Device keys](2026-11-26-v2-device-keys-design.md): devices, passkeys, the unlock, signed frames, the
  [root-owned pin](2026-11-26-v2-device-keys-design.md#where-the-node-keeps-the-devices) (W13) and its check of
  owner, mode and parent folders, the Mac vault's Keychain epoch (I6), the C-rows, slices 11 onward and the cut-over
  (21). This design adds a **node key** beside the device keys and reuses W13's pin pattern for nodes.
- The seamless design (`docs/superpowers/specs/2026-12-01-v2-seamless-tailnet.md` on branch `v2-seamless-design` at
  `e41ecf04`), its review (`REVIEW-seamless.md`, findings I1 to I7) and slice 1's measurements
  (`docs/process/v2-serve-measured.md` on branch `v2-serve-measure` at `b5f7ec72`): `tailscale serve` in
  **TLS-terminated TCP with PROXY v2** mode (the HTTPS proxy mode pools devices on one backend connection, measured
  §2), identity from the first PROXY header's `src` and `tailscale whois`, the `/proc/net/tcp` 4-tuple row with uid 0,
  the backend held by a root socket unit (the spike worked, §9), `serve.reader` and its allowlist, both masks.
- The Mac start: decision 2026-11-28 02:03 ([B1](2026-11-19-v2-node-on-macos.md#b1-opening-the-mac-nodes-record):
  after a login the host holds until `vibeswitcher start` in a terminal hands it the record key) and
  [K-LA-1](../../process/v2-mac-measurements.md#k-la-1-the-dialog-from-a-launchagent-approved-with-touch-id) (a
  LaunchAgent's process raises LocalAuthentication's dialog and an approval comes back; the words not recorded).

## In one page

**What the user gets.** After a one-time setup per node (one `sudo` line per new peer on each Linux node, which shows
the exact change and its words before it installs; one Touch ID on each Mac per peer it trusts), the user's nodes find
each other over Tailscale after any restart, prove who they are with their own keys and what each side observes of
the other, and each node's page shows every node **it links to directly** (and, on linuxhost's https page, what
linuxhost links to): projects, leads, sessions, cards and load, live, with a node's last state greyed and marked
"unreachable since 14:02" while it is down. Linuxhost's https page reads with no
code after a reboot. The Mac opens its record at login by a Touch ID dialog the node raises itself; no `start` is typed.

**How, in five lines.**

1. **Each node has a key** (P-256): on the Mac inside the Keychain-sealed record, on Linux in the node's own state.
   Two nodes trust each other **once**: a committed enrolment gives both sides the same four words (32 bits, each
   side's randomness fixed before it sees the other's), and the trust is written where the uid can't forge it: a
   **root-owned trust file** on Linux (one `sudo` line running a root-owned helper that shows the exact change and
   recomputes the words before it installs), the **sealed vault and its serialized Keychain epoch** on the Mac (after
   the node's own Touch ID dialog naming the words).
2. **Links**: after any restart each node dials every trusted peer that serves (a Linux node's
   `wss://<name>:47830/node`), through the same serve gate as pages (PROXY v2 + `whois`, never an HTTP header); the
   dialer identifies the acceptor on its own too (its socket's remote address, `whois`, `status`), and both sides prove
   their node keys over that one connection. A Mac only dials; it serves nothing over Tailscale (I2).
3. **What runs where** is **federated by the nodes, not by the browser**: each node publishes one masked snapshot of
   its own state over each link in bounded pages; the receiver re-projects it into a closed typed form under its own
   masks and keeps it apart from its own rows, and its pages show it from their own origin. No page ever opens a socket to
   another node's origin, so the seamless review's I2 (a valid name doesn't authenticate the page at it) never arises
   for summaries, and every CSP stays exact.
4. **No terminal after setup**: on Linux the root-owned trust file also holds the reader grant (on, the owner's
   numeric Tailscale id, the durable blocks), so a host start opens reads by itself; on the Mac a login LaunchAgent
   running the pinned command line raises the record's Touch ID dialog itself, for one host-minted hold and within a
   per-login budget kept in the Keychain.
5. **The browser**: a page reads its node's direct peers from that node; acting stays per node (device keys); one
   device identity across nodes (D6) is parked until each node can verify its own ceremony.

**What the user accepts beyond the seamless trade** ([The trade](#what-the-user-accepts)): what a node publishes (the
masked summary, not transcripts) is readable by every program of the user's account on every directly linked Linux node
and, on linuxhost's https page, by every eligible device of the login; on Linux a program of the user's account can read
that node's key and, from that machine only, pose as that node to its peers; on the Mac a program of the user's can
make a genuine login dialog appear (at most 3 per login), and approving it starts the Mac's sessions and its summary
export at a time the user didn't choose.

## Terms

| Word | Means |
| --- | --- |
| **node key** | a P-256 signing key that names one node for good; its id is `base64url(SHA-256(SPKI))`, its fingerprint the first 16 hex of that hash, its **words** four words (32 bits) from an enrolment transcript, over the same table the device words use |
| **trust file** | Linux: `/etc/vibeswitcher/<uid>/trust`, root `0644`, in root-owned folders; written only by the root trust helper, after the user confirms the exact change at `sudo`; read by the host, never written by it |
| **trusted peer** | a node whose key the trust file (Linux) or the sealed vault (Mac) names, bound to its Tailscale stable node id (the name is a label) |
| **link** | one WebSocket between two trusted nodes over the acceptor's serve gate, both node keys proven on it |
| **summary** | one node's masked snapshot of what runs on it: projects, leads, sessions, cards, load |
| **`node.peer`** | the principal of an admitted link: keyed by the peer's (stable id, key id); it may send summary pages (`node.summary.page`) and `node.ping` and nothing else |

## 1. Node identity

### The key, and where it lives

| | Mac node | Linux node |
| --- | --- | --- |
| **Made** | by the host at the record's first open after this slice lands, `P256.Signing.PrivateKey()` (CryptoKit's P-256 signing key, as the push track's VAPID key already is: `Sources/VibeCore/WebPush.swift:73`; the device keys' verifier checks P-256 public keys, `Sources/VibeCore/V2/WebAuthn.swift:101-110`) | by the host at its first start after this slice lands, same call |
| **Kept** | inside the vault (`LeadVaultV2.Book`, `Sources/VibeCore/V2/LeadVaultV2.swift:265`; a new field `node: NodeKeyRecord`), which `MacRecordStorage` seals under the record key (`Sources/VibeHost/V2/MacRecordStorage.swift:24-42`) that only the root-pinned command line reads from the Keychain and hands to the proven host (`Sources/VibeCore/V2/MacRecordKey.swift:59-75`) | `<root>/v2/node-key` (`0600`, the uid's), the raw 32-byte scalar; never in the hint file, never in the vault's handover (S8) as a copy: the host reads it at start |
| **Who can read the private key** | the checked host, once the record is open; no other process of the uid (the Keychain item's access is the pinned CLI's; the file is AEAD) | **any process of the uid** (a stated limit: S7's "a key file is no secret" holds for every Linux store before strong mode; [why not TPM or root](#why-the-linux-key-isnt-root-owned-or-in-a-tpm)) |
| **Who can replace it** | nobody undetected: a put-back older record is caught by the record epoch ([The Mac's record epoch](#the-macs-record-epoch-under-b1)) | the uid: a denial only, since every peer pins the old public key and refuses the new one |

**The node key is identity, not trust.** What a node trusts is the list of its peers' public keys, and that list
never rests on a file the uid can write ([Durable state](#durable-state-and-who-can-write-it)).

#### Why the Linux key isn't root-owned or in a TPM

A root-owned key must still reach the user's host, which runs as the uid: every hand-off (a credential directory, the
socket unit's passer over `/run/user/<uid>`, as slice 1's spike passed the backend) is readable by every process of the
uid too. A TPM or a root signer signs for whoever asks, and on plain-mode Linux the host and a worker are the same uid.
Either adds only protection against a stolen disk or backup, at the cost of a root step per key. So the Linux key's
honest property is "copyable by the uid", and the design makes that harmless: a node key grants **only** the
`node.peer` read allowlist ([part 3](#3-what-runs-where)), never an act, a device, a pin, a witness or an enrolment, and
it is bound to the node's Tailscale device (below), so a copy works only from that machine. Strong mode (S12 item 5)
or a TPM later can hold it without changing the protocol.

### Who is on the other end: each side observes, neither believes

A link has two ends, and **each end identifies the other from its own observations only**; nothing the other side says
about itself (a stable id, a name, an HTTP header) fills in an identity. The principal of a link is keyed by the
peer's **(Tailscale stable node id, node key id)**; the MagicDNS name is a label read from local `status` now, so a
rename keeps the principal and a name reassigned to another machine never inherits it.

- **The acceptor** (a Linux node's serve gate, as seamless parts 1 and 2 measured): exactly one `ESTABLISHED`
  `/proc/net/tcp` row with uid 0 for the 4-tuple on the reserved exclusive route (`127.0.0.1:47831`), the **first**
  PROXY v2 header's `src`, `tailscale whois --json` of that `src` giving a node that is untagged, of the owner's login
  byte for byte, not this machine by stable id, and present in the acceptor's own current `status` peer list under the
  same stable id. Every HTTP identity header is ignored (`v2-serve-measured.md` §1 to §3). A request on `/node` with an
  `Origin` header is refused (no page opens a link).
- **The dialer** (new code, D1): it doesn't dial a name it resolves; it looks the peer up in its own root-only
  `tailscale status --json` **by stable id** and connects its own socket to the Tailscale address `status` lists for
  exactly that stable id, with TLS SNI the `DNSName` `status` gives it now, the certificate checked by the platform for
  that exact name (device keys T4). After connecting it takes its own socket's remote address (`getpeername` on the
  descriptor it holds: on the Mac and on Linux the dialer created the socket, so no other process's claim is involved),
  requires it in Tailscale's ranges (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`) and listed for **one** peer only, runs
  `whois --json` of it **after** the connect and requires the same stable id, the owner's login byte for byte (the
  join's `Tailnet.login` compares only logins and returns the local numeric id, `Sources/VibeNode/Web/Tailnet.swift:85-95`;
  D1 adds a `Tailnet.peer(endpoint:)` returning the peer's `StableID`, `DNSName`, tags and login through the same
  trusted program and fixed environment, lines 31-36), untagged, and the `DNSName` equal to the SNI it sent. The
  upgrade must answer `101` at once: a redirect, a second answer, a stable id or name that changed between the look-up
  and the `whois` (a stale observation), or two peers on one address refuse the dial. All of it within the 5 s budget
  (seamless row 8).
- **Kept current**: every 30 s and at once on a peer-set change, each side re-checks every live link's peer against
  `status` and `whois` (owner, tags, eligibility, the route, the operator (C13), the trust record); a change closes the
  link under a new policy generation, ordered as the join already orders delayed observations
  (`Sources/VibeNode/Server/TailnetWeb.swift:172-224`: a late answer never reopens).

### Trusting each other once: the node enrolment

Two nodes come to trust each other in one enrolment, started from either node's page (This node › Network › a
Tailscale peer's card › **Trust this node**) or the command line (`vibeswitcher nodes trust <name>`), and finished by
the one approval each side's platform allows. The dialer is the node that asks; the acceptor is a node that serves (a
Linux node). Between a Mac and a Linux node, the Mac always dials.

1. **The dialer connects** to the acceptor's `/node` path, both sides identifying each other as above. It is a
   **pending node** connection: it may send the three enrolment messages and nothing else; at most 4 pending attempts
   per node, each expiring 10 minutes after its first message, gone at a host end.
2. **The committed exchange.** The acceptor speaks first (device keys' "the server speaks first"); the last side to
   reveal its randomness has committed to it before it saw the other's:
   - acceptor → `node.challenge`: `v` 1, `attempt` (32 random bytes, the attempt's id), its SPKI, its expiry, and
     `commit = SHA-256(L("vibeswitcher-node-v1") ‖ L("commit") ‖ L("acceptor") ‖ L(attempt) ‖ L(SPKI_A) ‖ L(N_A))`
     for a fresh 32-byte `N_A` it keeps;
   - dialer → `node.hello`: its SPKI and a fresh 32-byte `N_D` (chosen after the commit, before `N_A` is known);
   - acceptor → `node.reveal`: `N_A`. The dialer checks it against `commit`.
   Then each side builds the **transcript** `T` itself, every field length-prefixed (`L(x)` = 4-byte big-endian length
   then the bytes), in this order: `"vibeswitcher-node-v1"`, the purpose (`"enrol"` here, `"auth"` on reconnect), the
   acceptor's origin `https://<name>:47830`, `attempt`, the expiry, `SPKI_A`, `SPKI_D`, the acceptor's stable id and
   name, the dialer's stable id and name, `commit`, `N_D`, `N_A`. **Each side fills its own stable id and name from its
   own `status`, and the peer's from its own observation above**, never from a message: if the two views differ, the
   signatures below don't verify and the attempt ends.
   - each side signs `L(role) ‖ T` with its node key, role `"dialer"` or `"acceptor"` (`node.enrol` carries the
     signature, dialer first). Each side refuses: a peer SPKI equal to its own (a self key), a signature under its own
     role label (a reflected proof), a second `node.hello` or `node.reveal` on the attempt (a changed attempt), an
     expired attempt.
3. **The words**: four words (32 bits) from `SHA-256(L("vibeswitcher-node-words-v1") ‖ T)`, the first four bytes over
   the join's 256-word table (`PagePairing.words`, `Sources/VibeNode/Web/PagePairing.swift:23-32`). Because `N_A` is fixed
   by the commit before `N_D` is chosen, and `N_D` is fixed before `N_A` is seen, neither a node in the middle nor a
   program posing as a node can choose an outcome: it gets **one guess per attempt** at matching words, 2^-32, and an
   attempt is frozen (one attempt id, one expiry) and shown as such on both sides.
4. **Each side approves on its own platform, for exactly that attempt** (nothing either side says vouches for it at the
   other):
   - **Mac:** the server raises its own dialog (`ApprovalVoice.System`, `Sources/VibeNode/Server/ApprovalVoice.swift:45-48`,
     over `Platform.Approval.ask`, `Sources/VibePlatform/Approval.swift:29-35`): *"trust the node linuxhost (amber
     river kite delta) to see what runs on this Mac"*. Approved before the expiry, the host writes the peer into the
     vault (app-only, as every vault write: `VaultV2Handler`, `Sources/VibeHost/V2/VaultV2Handler.swift:13-18`) through
     the epoch's serialized advance ([below](#the-macs-record-epoch-under-b1)).
   - **Linux:** the pending attempt is kept in the server's memory only and shown on the loopback page with its words
     and expiry. The user runs the **trust line** once per change ([below](#the-root-trust-helper-what-the-user-approves-is-what-gets-installed)).
5. **For good.** Once both records exist, the two nodes trust each other until the user removes the trust on either
   side. Nothing is renewed or re-approved at restarts.

**What a trust record holds:** the peer's node id and SPKI hash, the Tailscale stable node id it enrolled from, the name
then (a label), its words, the date, and whether it serves (a dial target). **The binding to the Tailscale device is
enforced at both ends**: a link is admitted only when the observation above gives the pinned stable id. A node whose
Tailscale device was re-registered (a new stable id) is refused with "linuxhost's Tailscale device changed: trust it
again" until re-pinned. That narrows a copied Linux key to the machine it came from, at the address `status` lists for
it, which only that machine's tailscaled holds.

### The root trust helper: what the user approves is what gets installed

W13's line pipes a uid-made file into `install`; for phones that are already admitted it pins what exists. Here the line
**admits** new nodes, so a uid producer that prints one peer on the terminal and adds another key on stdout would be
installed as is. So the uid side never produces the file; it produces a **change**, and a root-owned helper checks,
shows and applies it:

- **The helper**, `/usr/local/libexec/vibeswitcher-trust`, root `0755`, installed by the serve setup line (seamless
  slice 5, which already installs the root socket unit and creates `/etc/vibeswitcher/<uid>/` root `0755`), its
  SHA-256 printed by the setup line beside the release's. It is the same trust root as the socket unit: the user's
  setup `sudo` trusts what it installs, once.
- **The trust line**, shown by the page with a Copy button, one per change: `vibeswitcher nodes change <id> | sudo
  /usr/local/libexec/vibeswitcher-trust`. The change (at most 8 KiB, read from stdin) is one of: **add** a node (the
  attempt's full transcript `T` and both signatures), **remove** a node (its id), **reads on/off**, **block/unblock** a
  stable id, each naming **the generation it was made from**.
- **What the helper does, as root:** takes an exclusive lock on the trust folder; opens `/etc`, `vibeswitcher`, `<uid>`
  and `trust` one by one with `openat(…, O_NOFOLLOW | O_DIRECTORY)` (the last `O_NOFOLLOW`), `fstat`ing each: root
  owner, no group or other write, a regular file at the end; reads the current file and checks its format; refuses
  when the change's generation isn't the current one ("the trust changed meanwhile: copy the new line"), so two honest
  edits can't install two successors to one generation and lose a removal. For an add it **recomputes everything
  itself from `T`**: both signatures, the SPKI hash it will pin, the dialer's and acceptor's stable ids, and the four
  words. It then writes to the controlling terminal (`/dev/tty`, never the pipe) the exact change: *"add node
  mac.<tailnet>.ts.net, stable id nAbC123CNTRL, fingerprint 9d41…, words amber river kite delta; trust stays: linuxhost
  2, reads on, blocks 1 (unchanged)"* and asks for `yes` typed at that terminal. On `yes` it writes the new file
  (unrelated lines kept byte for byte, `generation` + 1) to a temporary file in the same folder by descriptor, `fsync`s,
  `renameat`s over `trust`, `fsync`s the folder. Anything else changes nothing.
- **What the host does with it:** reads the file at start and every 30 s with the same descriptor-chain checks (W13's
  owner, mode and parents, by descriptor); a **missing** file means no links and no reads, a **malformed** one closes
  every link and read, a **lower generation** than the host has seen while it runs closes them too (a rollback across
  a host end is the stated limit of every Linux pin, as W13's: a root-owned file the uid can't write anyway).

**The trust file's format** (one line each; fail closed on anything else: an unknown line, a second header, trailing
bytes, more than 8 nodes or 64 blocks):

```text
vibeswitcher-trust 1
generation 7
owner 1234567890123456 user@example.com
reads on
republish on
block nZ8kQ2CNTRL
node 3f9c…<node id, base64url> 9d41…<SHA-256 of SPKI, hex> nAbC123CNTRL mac.<tailnet>.ts.net dial-no amber river kite delta
```

The SPKI itself rides in each link's `node.hello` and must hash to the pinned value. `republish` (linuxhost only, Q4)
puts peers' summaries on its https page.

**Removing trust** (This node › Network › a node › **Stop trusting**, or `vibeswitcher nodes untrust <name>`), in the
running host under **one** new policy generation: pending and live links to and from the node close in both
directions, its queued snapshots are dropped, and its cached rows and every page subscription to them are purged (an
untrusted node is **not** kept greyed for 24 hours: it vanishes). A tombstone refuses it until the durable record no
longer names it (device keys I5). Durably:

- **Mac:** the vault write follows, through the epoch's serialized advance; until it lands `status` says "this removal
  isn't kept yet".
- **Linux:** durable only when the root remove runs (the page shows its trust line at once). Until then the page says,
  in the node's card, **"Stop trusting lasts until this node restarts: run this line to make it permanent"**, and the
  untrust is **not** written to any uid file: the close-only hint carries reader closures only (Q1 accepted those), not
  node trust. Q6 asks the user to agree to that window.

### The Mac's record epoch, under B1

The sealed record is a file the uid can write: it can't be forged (AEAD under the record key), but an older copy can
be put back. Device keys I6 answered that with an epoch in a Keychain item the host itself read and raised. Since B1
the host never touches the Keychain: only the pinned CLI reads the record item and hands the key over the Mach
rendezvous (`MacRecordKey.swift:59-75`, `MacAgentCommand.swift:90-93`). The join has no epoch item yet. So, **new
code** (D1):

- **The item.** A second Keychain item, `node-epoch`, beside the record item and with the same access rule (the
  pinned CLI's per-build access, read and written with no UI once provisioned; [part 4](#the-mac-the-record-opens-by-a-touch-id-dialog-the-node-raises)
  says how a build is provisioned): a 64-bit counter.
- **The handout is versioned, key and epoch together, on every route.** Today the grant authenticates a fixed 32-byte
  key (`MacRecordKey.Grant.init` requires `item.bytes.count == 32`, `take` the same, `authorize` the same:
  `MacRecordKey.swift:28`, `55-60`). D1 makes it `version 1 ‖ key (32) ‖ epoch (8)`, checked whole by
  `Grant`, `take` and `authorize`, on every use the grant serves (`.open`, `.create`, `.resume`, and the handover's
  `.probe`, `.confirm`, `.receiver`); a handout of another length or version is refused on every route.
- **The host compares, before it reads a peer:** vault epoch equal to the item's: the peers are trusted; anything else
  (vault lower: an older record put back; vault higher: a seal without its advance; the item missing while the vault
  lists any peer) **holds every peer**: no link dialled or admitted, the page lists each as "held: approve again".
- **The only transition is one serialized compare-and-advance**, `vibeswitcher record-epoch --advance --from N`, which
  the pinned CLI runs only:
  - as the child of the proven host job (it checks its parent is the launchd job's pid and its code is the pinned
    host's, `Platform.ChildProof.code`, as `MacRecordKey.receive` checks the CLI the other way), so no other caller
    advances it;
  - holding the host's node lock (one host per uid already, so advances are serialized across every writer, the
    handover's target included, which takes the lock before it may advance);
  - writing `N + 1` only when the item reads exactly `N` (a mismatch changes nothing and the host holds every peer);
    no caller-chosen value, no `max`, refusal at `2^63 - 1` (overflow fails closed).
- **The order:** tombstone in memory first (an untrusted node is refused at once), then advance `N → N+1`, then seal the
  vault at `N+1`. A crash between the advance and the seal leaves the vault lower: every peer held, never an older
  trust. A failed advance keeps the tombstone and refuses the change's durable half.
- **Recovery from a hold:** the vault's peers stay listed as **held**; reapproving one (the trust dialog with the words
  of a new enrolment) seals a vault in which that peer is trusted and **every peer not reapproved is removed or kept
  persistently marked held** (never trusted), at an epoch advanced from the item's current value. So equality is
  reached again only with the stale entries out of the trusted set: reapproving A never reseals stale B as trusted.
  The same holds after a restart or a handover (the epoch rides the handout).

**The attack it stops:** a program copies the record, the user clicks Stop trusting for a node, the program puts the
old file back and kills the agent. At the next open the item says N+1 and the file N: every peer is held, the removed
node is never re-dialled, gets no summary, and comes back only by a new enrolment.

## 2. Reconnect

**Finding each other.** Each node reads the root-only `tailscale status --json` every 30 s (seamless slice 2's
`Tailnet.peers`: own login, untagged, unexpired, stable ids) and at once when the peer set's online flags change. For
each trusted peer it looks the peer up **by its pinned stable id**, not by name, and dials as [above](#who-is-on-the-other-end-each-side-observes-neither-believes)
(a renamed machine is still found; a name that now belongs to another stable id is never dialled). Dial targets are
peers that serve (Linux nodes). Between two serving nodes, the one with the lower node id dials; the other dials too
after 60 s without a link. Of two links between the same pair the one dialled by the lower id is kept; the replaced
link's **link generation** ends, and nothing it sent after that counts ([part 3](#fresh-consistent-and-while-a-node-is-down)).
Backoff after a failure: 1, 2, 4 … 60 s, jittered, reset when `status` shows the peer come online.

**Proving who they are**, on every link, after every restart, with no user action: both sides' observations, then the
exchange of step 2 with purpose `"auth"`, both nonces fresh and no words (no commit is needed: nothing is compared by a
person). The acceptor admits the link as `node.peer` when the dialer's key hash and its observed stable id are a
trusted record's; the dialer accepts the acceptor when the acceptor's key hash and the stable id **the dialer
observed** are the record it dialled for. No HTTP header is read for identity; the PROXY header is trusted only first,
anything after it is the request.

**Resuming.** Admitted, each side sends its current summary at once ([part 3](#3-what-runs-where)). Nothing is resumed
from either side's earlier state: a link is a new principal each time, as seamless rows 10 and 17 require of serve
connections.

**When the host starts:**

| Node | What it reads | What opens without a user |
| --- | --- | --- |
| Linux | the node key file; the trust file (by descriptor chain, format, generation); the close-only hint (reader closures only) | links to and from trusted peers at once; reads for the user's devices if `reads on` ([part 4](#4-no-terminal-after-setup)) |
| Mac | nothing until the record is open; then the node key and peers from the vault, the vault's epoch against the handout's | links to its trusted Linux peers, as soon as the record opens (after the login dialog, [part 4](#the-mac-the-record-opens-by-a-touch-id-dialog-the-node-raises)) |

The links ride the **same** serve backend and gate seamless builds (one entry on 47830, the held socket on
`127.0.0.1:47831`): a node link is a second path behind the gate, not a second listener, so C13, the reserved backend,
the 4-tuple proof and the listener limits apply, with links in their own share of the slots
([part 3](#bounded-on-both-ends)). Way A (C4) is refused from the moment the serve entry first opens, whether D1 or
seamless 7 opens it first.

## 3. What runs where

### What a node publishes

Over each link a node sends its **whole** current snapshot (no deltas), at the link's start, then whenever it changes,
coalesced to at most one per second, and an empty `node.ping` every 15 s. A snapshot is `seq` (rising on that link)
and its pages ([below](#bounded-on-both-ends)). One writer per node and no forwarding: **a node publishes only its own
state, and a receiver never passes a peer's summary on to another node** (linuxhost's https page shows peers' summaries
to the user's devices, which is not a node: Q4), so there is nothing to reconcile.

| Section | Fields (the closed projection, [below](#on-receive-a-closed-typed-projection-under-the-receivers-own-masks)) | Read from |
| --- | --- | --- |
| node | system, build commit, started at, `reads` state | `NodeWire` status (`status` kind, `Sources/VibeNode/Server/KindSpec.swift:177`) |
| load | load average 1 and 5 min, cores, memory used, sessions running | the host's own counters |
| projects | id (the publisher's), name, folder relative to home, lead running / held / none, team size, open cards | `LeadClaims` (`Sources/VibeCore/V2/LeadClaims.swift`), the lead board |
| sessions | id, project id, title, state (working, waiting, idle, ended), the waiting question's **first line**, last activity time, kind (lead, worker, plain) | the server's sessions and questions (the `status` and `questions` reads) |
| cards | per project: each lead card's title and column | the board read (`board`) |

Gone from round 1, because a receiver would believe them about something other than the sender's own rows: the
sender's **name**, its **peers' names and reachability**, and the **project identity hash**. The receiver names the
node from its own trust record and `status`; reachability is its own link observation.

**Never in a summary:** transcript text, terminal output, images or attachments (seamless I6), URLs, pairing material,
keys, settings, drafts, local ports (`session.ports`), paths outside the user's home. The sender passes every text
through both masks before framing (`Redaction.secrets(in:)`, `Sources/VibeCore/Redaction.swift:19`; its own live codes,
`PairingCodes`, `Sources/VibeNode/Web/PagePairing.swift:61`), as seamless slice 4 builds for serve frames. That is the
honest sender; the receiver doesn't rely on it.

**What a link may send** (`node.peer`, deny by default, refused before dispatch): the summary pages and `node.ping`,
in both directions. No read kind of the page (`status`, `chat.page` …), no subscription, no act, no terminal kind, no
access change, no device proposal. A node never asks its peer for anything; it is told.

### On receive: a closed typed projection under the receiver's own masks

A trusted Linux node's key is copyable by its uid, so a summary is treated as **claims from that peer**, never as
data the receiver's own code produced:

- **Decoded into a closed type** (`NodeSummary`, VibeCore: Codable with unknown keys refused): a page with an unknown
  or opaque field, a field of the wrong type, an id not matching `[A-Za-z0-9_-]{1,64}`, a folder that isn't a
  normalized relative path (no `..`, no leading `/`, no `~`), a text over its cap (title 120, question 200, card 120
  characters), or a control character is **dropped whole**; the previous snapshot stays and the node's card says
  "a summary was refused". The refused bytes are never reflected: not in an error, a log line, or a page.
- **Only the question's first line** is taken (cut at the first newline by the receiver, whatever the sender did).
- **Both masks again, the receiver's own**: `Redaction.secrets(in:)` and the receiver's **live** pairing codes
  (`PairingCodes`, `PagePairing.swift:61`, and `PairingMask`, line 91), whose registry the sender can't see, applied to
  every displayed text when it is stored and again at every emission: `network.nodes` and `network.node` replies,
  their updates and their errors, on loopback and on serve.
- **The limit, disclosed on the page and here**: `Redaction.swift:19-74` recognizes specific secret shapes. An
  arbitrary unlabelled secret, or transcript words a program deliberately puts in a session title, can still travel in
  a permitted field.

### Each peer's rows stay its own

- **Namespaced by the link's peer**: remote rows are stored under the authenticated peer's **(stable id, key id)** in
  their own store (`state.remote`), never in the page's local stores (`state.sessions`, the board, the action and
  routing stores, `WebApp/js/network.js:91-133`'s `sessionRow`/`runsWhere`). A remote session id equal to a local one
  changes nothing local.
- **Labels, destinations and reachability are the receiver's own**: the node's name from the trust record and current
  `status`; **Open** and a session's link are built by the receiver as `https://<name status gives for the pinned
  stable id>:47830/#/s/<encoded id>` for a peer that serves; reachability from the receiver's link. Remote strings are
  rendered as inert text (`textContent`), never as markup or a URL.
- **Overlaps are attributed claims**: when a peer's project has the same name as a local one, the peer's card says
  "linuxhost reports a lead for a project named vibeswitcher"; nothing is added to the local project's card.
- **Only the current link generation counts**: each link gets a local generation number when admitted; a page from a
  closed or replaced link (including the loser of a duplicate-link replacement) is dropped, and within a link a lower or
  equal `seq` is dropped. A new link's first complete snapshot replaces the peer's rows whole (a restart's ended
  sessions vanish). There is no random epoch to compare.

### Bounded on both ends

The join's listener closes any message over 64 KiB, continuation frames included (`NodeWebListener.limits`,
`Sources/VibeNode/Web/NodeWebListener.swift:34-49`; `WebSocketFrames.swift:206-220`), and that cap is kept. So:

- **A snapshot is pages**: `node.summary.page` `{seq, page, of, rows…}`, each one WebSocket message of at most 48 KiB,
  at most 8 pages per snapshot (384 KiB). Counts per snapshot at most 200 sessions, 64 projects, 512 cards. The sender
  drops ended sessions first, then cards, and marks the snapshot cut.
- **The receiver enforces the same**: one incomplete snapshot per link, at most 8 pages, expiring 10 s after its first
  page; a new `seq` discards it; published only when complete, atomically. A snapshot over a count or byte cap after
  every page (even one with nothing left to drop) is refused whole. More than 2 snapshots or 16 pages a second closes
  the link.
- **Page replies are paginated too**: `network.nodes` returns the node cards only (name, system, reachability, counts,
  small); `network.node {node, page}` returns one node's rows in pages of at most 48 KiB, so no reply grows with the
  number of nodes.
- **Admission capacity**: links take at most 8 of the 32 connections (one per trusted node, at most 8 in the trust
  file); page readers keep the other 24. The 8 KiB/5 s head, the 4 MiB queue and the ping limits are unchanged.

### Fresh, consistent, and while a node is down

- **Fresh:** a change on a node reaches its peers' pages within about a second plus the network.
- **Consistent:** per peer, the current link's newest complete snapshot; a page never mixes two snapshots of one node.
- **Down:** no frame for 45 s, or the link closed and not re-dialled: the peer is **unreachable**. Its last snapshot
  stays on the page greyed, headed "unreachable since 14:02 (last seen 14:01)", every session shown as "unknown: node
  unreachable", never as working. After 24 h only the node's card remains ("last seen yesterday 14:01"). Peer
  summaries live in the server's memory only. **An untrusted or held node is purged at once**, never kept greyed
  ([Removing trust](#trusting-each-other-once-the-node-enrolment)).

### How the page shows it, from any node

The page reads peers from **its own node only** (`network.nodes`, `network.node`). So:

- **The Network page** (`WebApp/js/views/network.js`): one card per node; this node's from its own data as today, each
  trusted peer's from its summary with **Open** when the peer serves (seamless slice 6). `knownNodes(state)`
  (`WebApp/js/network.js:186-189`), which already says "the errands link adds its peers here", returns the peers.
  Tailscale peers that aren't trusted stay seamless's link cards with **Trust this node**.
- **Sessions and boards:** an **All nodes** switch groups sessions and cards by node; a peer's rows are read-only.
- **On linuxhost's https page** (the `serve.reader` view, Q4 settled yes): `network.nodes` and `network.node` join the
  reader's allowlist **only on a node whose trust file says `republish on`**, which the setup offers on linuxhost alone
  (the origin Q4 approved; another node needs the user to add it). The page states the audiences of each grant: "the
  Mac's summary is shown to: linuxhost's peers, your devices reading linuxhost".
- **"Every node" means every node this one links to directly.** Two Macs that only dial don't see each other through a
  Linux node (no forwarding); both see each other on linuxhost's https page, which is the separately approved browser
  aggregation.

This **replaces** seamless slice 9 ("summaries across nodes", a cross-origin socket from a trusted node origin). No
socket crosses origins; the CSP stays `connect-src 'self' wss://<name>:47830` (seamless row 15,
`Sources/VibeNode/Web/WebSecurityHeaders.swift:17-23`); a Mac's page, whose origin the uid could replace (I2), is never
trusted by another node's page, because no page trusts another origin at all. The trust that matters is node to node,
by key.

## 4. No terminal after setup

### Linux: the reader grant is root-owned, so a start opens reads by itself

Seamless closes reads at every host start and reopens them by `vibeswitcher web --tailnet` (I5's choice) because the
grant and the blocks had nowhere to live that the uid can't write. The trust file is such a place. Its `owner`,
`reads`, `republish` and `block` lines are the **reader grant**:

- **At host start** the gate opens `serve.reader` admissions when the trust file says `reads on`, its `owner` is the
  numeric Tailscale user id and login `Tailnet.own` reads now (an account switch closes everything until the user pins
  again, I5's "bound to the owner"), C13 holds (no operator, `Tailnet.anyOperator`), the serve configuration is exact
  (`Tailnet.serveExact`), and the origin isn't retired (seamless part 1). Blocked stable ids are refused. A missing,
  malformed or lower-generation trust file keeps them closed. Everything else seamless part 2 says of admission (per
  connection, PROXY + `whois`, the allowlist, the masks, the policy generation, a late answer never reopening) is
  unchanged.
- **The grant is written** by the root trust helper, like the peers: the loopback page's "Read from my devices after a
  restart" (or `vibeswitcher web --tailnet --keep`) shows the `reads on` trust line, and the helper shows, as `web
  --tailnet` does, every eligible device it will admit. Setup is then: the serve setup line (seamless slice 5, which
  also installs the helper and creates `/etc/vibeswitcher/<uid>/` root `0755`), then the `reads on` line. On linuxhost
  today the user's account is Tailscale's operator (measured, §7), so setup also clears it once: `sudo
  /usr/bin/tailscale set --operator=` (seamless C13).

#### The Linux reader grant and turning it off

**Turn off** (loopback page, or `vibeswitcher web --revoke`) and **Stop reading from this device** close at once, as
seamless's table says. To make them last across a restart without `sudo` (Q1 settled (a)), the host writes a
**close-only hint**, `<root>/v2/serve-closed` (`0600`, the uid's), holding **reader closures only**: `off` and/or
blocked device stable ids. **Never node trust**: Stop trusting a node is durable only by the root remove
([Removing trust](#trusting-each-other-once-the-node-enrolment)). At a host start: the hint present and parseable
applies its closings whatever the trust file's generation; present but unreadable or unparseable closes all reads (not
links); absent means the trust file alone. The page offers the root line (`reads off`, `block`) that makes each closing
durable; a closing leaves the hint only when a read trust file holds it.

**What the uid can do to the hint, and what that is** (the residue Q1 accepted, for readers only):

| Done to the hint | Effect at the next start |
| --- | --- |
| deleted | the root grant alone: a Turn off or a block not yet made durable reopens |
| replaced by an older valid hint | the older closings only: a newer block reopens |
| narrowed (lines removed) | those closings reopen |
| widened | more closed (a denial only) |

None of these reach node trust, a durable root `block`, or `reads off` in the trust file, which the uid can't change.
The devices that gain are ones the user had turned off; a lost device should also be removed from the tailnet
(Tailscale's admin console; the 30 s look enforces it). The page says so beside each closing that isn't durable yet.

### The Mac: the record opens by a Touch ID dialog the node raises

**Today** (B1, `Sources/vibeswitcher-cli/MacAgentCommand.swift:76-119`): at login the host takes the node lock and holds
with "The node's record is locked. Run vibeswitcher start in Terminal." (`MacRecordStorage.swift:44-51`); the user's
`vibeswitcher start` opens `/dev/tty`, writes a fresh word to it, raises the LocalAuthentication dialog with that word
first (`confirm`, lines 81-87), and only then reads the Keychain item and offers the key over the Mach rendezvous,
where the host takes it only from the pinned CLI's code (`MacRecordKey.receive`, `MacRecordKey.swift:64-75`;
`authorize` refuses without a terminal, lines 59-62). Creation, missing-file recovery and switching builds go through
B1's separate intent checks in the same command (`MacAgentCommand.swift:76-119`, `MacRecordKey.swift:24-75`).

**The change:**

1. **The host asks, once per hold, with a single-use grant.** When the host holds for the record, it mints a **hold
   grant**: 32 random bytes, the event (`login` at a GUI login's first start, `restart` otherwise), its time, and the
   job's pid, kept in its memory. It then starts the unlock job itself (`launchctl kickstart gui/<uid>/…node.unlock`)
   and, once more, at the next screen unlock it observes (`com.apple.screenIsUnlocked`), so a late-starting host isn't
   missed as a `RunAtLoad`-only job would miss it. The job (`…node.unlock`, no `RunAtLoad`, no `KeepAlive`) runs the
   **installed pinned CLI** as `vibeswitcher start --at-login`.
2. **The CLI takes the grant over the proven rendezvous**: it fetches the grant from the running job (`MacAgent.runningHost`,
   with the host proving its pinned code to the CLI, `Platform.ChildProof`), and the host marks it used on that fetch.
   No outstanding grant (the host doesn't hold, or the grant was taken): no dialog. A grant is good for one dialog and
   the **open of the existing record by that exact proven job** only: `MacRecordKey.authorize` gains `presence:
   .terminal | .hold(grant)`, and `.hold` serves only `Use.open`, never `.create`, `.resume` after a missing file, or the
   handover's uses, which keep B1's terminal path.
3. **The per-login budget survives host and CLI restarts**: the CLI keeps it in a third Keychain item, `node-asks`
   (same per-build access), holding the GUI login's identity (the audit session id and the boot time,
   `kern.boottime`, neither of which a uid program can choose) and the asks used. A new login identity resets it to
   0; **a missing or unreadable item counts as spent** (it is created at provisioning, below). At most **3 dialogs per
   GUI login**: the first at login, then one per hold with at least 10 minutes between, the screen-unlock retry
   included. Spent: the host holds and the page and notice say "Run vibeswitcher start in Terminal". A restart that a
   program provokes can't reset what the item counts.
4. **The dialog** (K-LA-1: a LaunchAgent's process raises it, `ppid=1`, `outcome=approved after=2.7s`): *"open your
   VibeSwitcher node's record after you logged in at 09:14 (build 8c39389)"*, or *"… after the node stopped at 11:02
   and restarted"*. Approved: reads the record and epoch items with no UI and offers the versioned handout exactly as
   `start` does. A decline, a cancel or the 60 s timeout (K-LA-2) leaves the host holding; one retry at the next unlock,
   then Terminal (Q3 settled (a)).
5. **Provisioning, per build, intentionally**: each Keychain item (record, `node-epoch`, `node-asks`) has its own access
   requirement, so on the first login after a build change owner authentication could succeed while the new CLI still
   lacks access to an item. `--at-login` reads every item with no UI (`kSecUseAuthenticationUIFail`) and never raises a
   Keychain consent prompt: on any refusal it holds and says "Run vibeswitcher start in Terminal once for this
   build". The terminal `start` after an install is the intentional step that provisions the new build for all three
   items. **One login dialog is promised only for a provisioned build.**

**What that costs against B1's reason.** B1 says "a terminal, a process parent and a previous Keychain 'Always
Allow' choice cannot establish current user presence"; decision 02:03 adds "no silent reopen at login". The presence
was always the dialog: B1's typed start still ends in `Platform.Approval.ask`. What the terminal added is **intent**:
the user typed a command and could compare the dialog's word with the one their terminal showed, a word no other
program could predict. The cost of dropping it, in full:

- **A program of the user's can make a genuine dialog appear** when the user didn't just log in, by stopping the node
  (`launchctl kill` of the agent) so the host restarts and holds. It could already raise the same dialog by running
  the installed CLI's `start` on a pty of its own; the hold grant and the budget now cap it at 3 per login, where
  today has no cap.
- **Approving an unexpected genuine dialog does more than open the record.** It opens it into the genuine host, which
  then **starts its record-dependent sessions** (the leads and workers the record restores) and **exports the Mac's
  summaries** to its trusted peers and, through linuxhost's https page, to its eligible readers. That is the state a
  login produces, but at a time the user didn't choose.
- **The event and time are predictable**, unlike the terminal's word: "after the node stopped at 11:02" names a time
  and a build any program can know. They tell an honest user what happened; they don't prove the dialog answers the
  user's own act. LocalAuthentication draws the dialog with the asking program's name (`Approval.swift:29-30`), which
  is the pinned CLI's.
- **The login password answers it too**: `.deviceOwnerAuthentication` accepts the login password when Touch ID isn't
  used (`Sources/VibePlatform/Approval+Darwin.swift:21-26`, K-LA-3), so someone who has the password and the unlocked
  screen opens the record, as with B1's typed start.
- **Prompt fatigue**: a user used to approving a dialog at login is likelier to approve a look-alike another program
  raises for its own purpose; an approval gives that program only a yes, no key.

**What answers it**: the key still goes only from the pinned CLI's code to the proven pinned host over the
audit-trailed rendezvous (B5); a hold grant is single use, for one job, for opening only; the budget is kept where the
uid can't reset it; creation, recovery and switching keep B1's terminal; a decline costs only availability. D5 first
measures, with the user, the dialog's exact words from the LaunchAgent (K-LA-1 didn't record them) and the event
cadence (login, restart, unlock), and the text above is fixed only from what the user sees. D5 switches on only after
that measurement.

The Mac's node key and peers are inside the record, so **nothing about the Mac's identity is available before that
Touch ID**: a Mac that holds dials no peer.

## 5. The browser: one identity, every node

**Reading** needs no identity of the browser's own: any of the user's eligible devices opens a Linux node's https page
and reads with no code (seamless part 2); linuxhost's page (`republish on`) also shows its direct peers' summaries
(part 3). On the Mac's own browser the loopback page shows the Mac's direct peers. So a device that opens linuxhost sees
every node linuxhost links to.

**Acting** stays per node, on that node's own origin, and stays where seamless I7 and the device keys cut-over put it:
loopback only until device keys slice 21 and an unparked acting design. **One device identity across nodes (D6) is
parked with I7**, and when it is designed it keeps these rules, which the review set:

- **Each node's own ceremony, at its own origin.** A device is admitted on a node only by that node's own verified
  ceremony: a WebAuthn registration and assertion whose `clientDataJSON.origin` is exactly that node's origin and whose
  challenge that node issued (`WebAuthnAssertion.check`, `Sources/VibeCore/V2/WebAuthn.swift:146-156`), over that
  node's own observed ingress (W4/C3's eligible mobile connection, seen by that node's PROXY `src` and `whois`). A
  passkey may share the rpId `<tailnet>.ts.net` (`ts.net` is on the Public Suffix List, measured §8), so the user picks
  one passkey on each node, but **no single assertion serves several origins** (C11's origin equality stands) and no
  node admits a device from a list another node signed.
- **Relayed removals only when independently authorized and fresh.** A peer may carry a removal only as the unlocked
  device's own signed request (W5), naming the destination node, the device record's add generation there (so it can't
  be replayed after a re-add) and a fresh nonce the destination issued; the destination checks it against its own
  device state before applying it. A node key alone never adds, removes or changes a device: a Linux node key is
  copyable by its uid.
- **Until then, proposals are inert**: nothing device-related rides a link (the `node.peer` allowlist is the summary
  pages and the ping).

The desktop's loopback devices keep rpId `localhost`, per node, as device keys says.

## Every protection, and what happens to it

### The seamless design's 18 rows

| # | Protection (seamless) | Here |
| --- | --- | --- |
| 1 | Loopback page: Host, Origin, `Sec-Fetch-Site` exact, `localhost` alias | **kept** |
| 2 | Fragment code, one use, 120 s; three words in the terminal | **kept** for loopback; remote reads by seamless part 2; node trust by its own committed four words, recomputed by the root helper on Linux (part 1) |
| 3 | Page tokens only when the vault knows them | **kept** for loopback; none on serve or links |
| 4 | `web_acts`; only the loopback gate acts or watches | **kept**; `node.peer` and `serve.reader` never act |
| 5 | Passkey `confirm`, rpId `localhost` | **kept**; device mutations stay parked (D6, part 5) |
| 6 | Tailnet listener on the Tailscale address | **replaced** as seamless says (serve, 4-tuple, one route, reserved backend); links ride the same backend |
| 7 | One MagicDNS name, never the address | **kept** for pages; a link's dialer connects to the address `status` lists for the pinned stable id with the exact name as SNI and certificate, then requires `whois` of its own socket's remote address to give that stable id and name (part 1) |
| 8 | Only a root-owned `tailscale`, fixed environment, 5 s | **kept** for status, whois, serve status, debug prefs (`Tailnet.swift:31-36`); readable by the uid (measured §6), never writable |
| 9 | S3's login binding: byte comparison, untagged, numeric id, account switch closes | **kept** for readers and links, **in both directions** (`Tailnet.swift:85-117`, `WebAccess.swift:57-71`); links also bound to the pinned stable id observed at both ends, re-checked every 30 s (owner, tags, route, operator, trust), a change closing the link under a new generation |
| 10 | Tailnet tokens replaced by per-connection identity | **kept**; a link is admitted per connection, never resumed |
| 11 | No terminal on the tailnet | **kept**; no terminal kind on a link (`WebAccess.swift:436-449`) |
| 12 | Read only for `serve.reader` | **kept**; `node.peer` is narrower: the summary pages and the ping; a peer's rows never enter the receiver's action, state or routing stores (part 3) |
| 13 | Revoke closes live and pending admissions, backend stays reserved | **kept**; Stop trusting, under one generation, closes pending and live links both ways, drops queued snapshots and purges the node's cached rows and subscriptions; durable by the root remove (Linux, Q6) or the epoch's advance (Mac) |
| 14 | Live pairing codes masked | **kept and extended**: the sender masks, and the **receiver** re-projects into a closed type and applies its own live codes and `Redaction` at storage and every emission (part 3) |
| 15 | CSP `connect-src` exact | **kept exact**: federation needs no cross-origin socket (seamless slice 9 dropped) |
| 16 | Listener limits (32 connections, 8 KiB/5 s head, 64 KiB messages, 4 MiB queue) | **kept**; a summary is at most 8 messages of at most 48 KiB, assembled once per link with expiry and published atomically; counts and rates enforced on receipt; page replies paginated; links take at most 8 of the 32 slots (part 3) |
| 17 | Off by default; on only by `web --tailnet`; closed at every host start | **replaced** (the user's goal, 20:12:58): the reader grant in the root-owned trust file, written only by the root helper after the user confirms the exact change, bound to the owner's numeric id; reader Turn off and blocks close at once and across a restart by the close-only hint (Q1 (a), its residue tabled in part 4); node trust never rides the hint. This is the review's own I5 alternative: "keep durable grant and revocation state outside the uid's write authority" |
| 18 | Tagged devices refused | **kept**, for readers and links |
| + | Credentials on remote pages: both masks, opaque content excluded | **kept and extended** to summaries, enforced on receive; the limit (unlabelled secrets in a permitted title) disclosed (part 3) |

### The device keys design's C-rows

| Row | Protection | Here |
| --- | --- | --- |
| C1 | Loopback WebSocket, Host and Origin, signed frames | **kept** |
| C2 | `[::1]:47830` held | **kept** |
| C3 | The serve backend: root unit, tailscaled's uid, the login, not this machine, iOS/Android only for enrolments and witnesses, Host and Origin, signed frames | **kept**, with the measured mode: identity from PROXY `src` + `whois`, `Tailscale-User-Login` never read (TCP mode passes it through, measured §1). **Changed for nodes only:** a computer of the login may open `/node` (a node is a computer), and only for the enrolment messages and, after mutual proof, the summary pages and the ping; a link's frames are authenticated per connection (the signed handshake), not per frame, which is why nothing else rides it. The iOS/Android rule stays for **device** enrolments and witnesses, and a node is never a witness or an enroller of devices (D6 parked). What replaces the rule for nodes: the root helper's confirmed change (words recomputed) on Linux, the Mac's own dialog with words, and the stable id observed at both ends |
| C4 | Way A refused once serve is on | **kept**, from the moment the serve entry first opens, whether D1 or seamless 7 opens it |
| C5 | Terminal binary frames signed | **kept**; never on a link |
| C6 | The command line on the server's socket | **kept**; `nodes trust`, `nodes change`, `nodes untrust` take S3's voice; the root helper is a new privileged writer, which trusts nothing the uid's `nodes change` says without recomputing and showing it |
| C7 | The host's socket | **kept** |
| C8 | A lead's tool server | **kept** |
| C9 | A plugin's page | **kept** |
| C10 | `BroadcastChannel`, non-extractable keys | **kept** |
| C11 | A dev server asking a passkey for rpId `localhost` | **kept**; no assertion serves more than one origin; each node's own ceremony (D6 parked, part 5) |
| C12 | Push | **kept**; a push names only its own node's cards |
| C13 | The serve configuration, refused while the uid can change it | **kept**, on every Linux node, for readers **and links**, re-checked every 30 s; linuxhost's operator cleared once at setup. Mac: no serve (I2), so nothing to hold |
| C14 | v1's Phone Access | **kept off** on a Mac node; v1 is being retired (decision 2026-12-01 18:25) |
| C15 | One service worker, foreign ones unregistered | **kept**; none on the serve origin (seamless); the clean-origin check stays, since a uid process given the backend descriptor could serve that origin ([What the user accepts](#what-the-user-accepts) 6) |

### Durable state, and who can write it

**Durable trust never rests on a file the uid can write.** Every durable thing this design reads:

| State | Where | Who can write it | If the uid changes it |
| --- | --- | --- | --- |
| Trusted peers, reader grant, durable blocks (Linux) | `/etc/vibeswitcher/<uid>/trust` | root, by the root helper after the user confirms the exact change, compare-and-swap on the generation | can't |
| The root trust helper (Linux) | `/usr/local/libexec/vibeswitcher-trust` | root, at setup | can't |
| Trusted peers (Mac) | the vault, sealed under the record key; its epoch in the `node-epoch` Keychain item | the checked host after the Touch ID dialog; the item only by the pinned CLI, as the proven host's child, `N → N+1` from the exact current value | can't forge (AEAD); a put-back older record, or a missing item, holds every peer ([the record epoch](#the-macs-record-epoch-under-b1)) |
| The serve entry, the backend socket unit | tailscaled's state, `/etc/systemd/system/…` | root (C13 refuses while the uid could) | can't |
| The Mac builds that may hold the key | the root-owned pins record (`NodePins`, read at `MacRecordKey.swift:69`) | root, at install | can't |
| Linux node key | `<root>/v2/node-key` | **the uid** | identity, not trust: replacing it is a denial (peers pin the old key); copying it is the stated limit (part 1) |
| Close-only hint (Linux) | `<root>/v2/serve-closed` | **the uid** | reader closures only; deleting, rolling back or narrowing it reopens reader closures not yet made durable (Q1, part 4); never node trust |
| Login ask budget (Mac) | the `node-asks` Keychain item | the pinned CLI | can't reset it; missing counts as spent |
| Peer summaries | the server's memory | nobody durable | nothing to plant |
| The `…node.unlock` LaunchAgent plist (Mac) | `~/Library/LaunchAgents` | **the uid** | not trust: removing it only means no dialog (the terminal start remains); pointing it elsewhere gets no key (only the pinned CLI's code is taken, and only with the host's single-use hold grant) |

## What the user accepts

Beyond the seamless trade (every program on another eligible device of the login can read an enabled Linux node's
masked read view), with this design:

1. **What a node publishes is readable by every program of the user's account on every directly linked Linux node**,
   and by every eligible device of the login through linuxhost's https page (Q2 and Q4 settled (a)), including other
   local accounts' programs on those devices. A summary is masked and holds no transcript, terminal, image or setting;
   it does hold project and session names, states, the first line of a waiting question and card titles, and an
   arbitrary unlabelled secret a program puts in a title travels (the masks know shapes, not intent). The Mac's summary
   becomes readable off the Mac this way, which it isn't today. Eligibility and blocks apply at the serving node:
   blocking a phone on the Mac doesn't withdraw what linuxhost shows it while linuxhost admits it. Republication is on
   linuxhost only (`republish on`); another node needs the user to add it. Stale rows persist greyed during an ordinary
   disconnection (24 h); untrust purges them at once.
2. **On Linux, a program of the user's account can copy the node key** and, from that machine only (the stable id
   observed at both ends), pose as that node to its peers: it receives their summaries (as 1 gives it anyway) and can
   show them false state for that node's own rows only (it can already make the node's host lie: S11 item 3), never
   change the receiver's own rows, labels or links (part 3).
3. **Linux reads reopen after every restart with no command**, as the root grant says; a page Turn off or device
   block lasts across a restart unless a program of the uid deletes, rolls back or narrows the close-only hint before
   the root line makes it durable (Q1 (a), tabled in part 4).
4. **On Linux, Stop trusting a node lasts until the host restarts** unless the root remove line has run (Q6).
5. **On the Mac, a program of the user's can make a genuine login dialog appear** (at most 3 per GUI login) by
   stopping the node; approving it opens the record only into the genuine pinned host, which **starts its
   record-dependent sessions and exports the Mac's summaries** to its peers and linuxhost's readers. The event and time
   the dialog names are predictable; the login password answers it as Touch ID does. Prompt fatigue is the residue.
6. **On plain-mode Linux a uid process can be the host** (S11 item 3): given the backend descriptor (slice 1's spike
   passed it over a same-uid socket, measured §9), it can serve anything under the genuine https origin, independent of
   this design's grants. The reader page holds no credential and acts on nothing; seamless's C15 clean-origin check
   stays, and the summaries a fake host shows are that node's own claims, as 2 says. A refused second bind proves only
   the reservation, not who holds the descriptor.

What none of this gives anyone: an act, a terminal, a device, a pin, a witness, an enrolment of a device, a setting,
or a key of the Mac's.

## Slices

Each one worker unless said; **sudo** = the user's `sudo` once at linuxhost's keyboard; **Touch ID** = the user at
the Mac; **live** = the user's real nodes. **Security** = an independent review before it joins. Every slice before
its switch-on is behind `NodeLinks.usersNode` (VibeCore, beside `DeviceGates` and `SeamlessReads`), false on the
user's nodes, with a byte-identical-when-off test, except where a slice says it switches.

**Order:** D1 first (after seamless 3, 4 and 5 and the Mac switch-on), the first visible result; it now carries
revocation (round 1's D4 core), the receive projection and the bounds, because the review makes them prerequisites of
any live export. Then D2, D3 and D5 side by side (D5 needs nothing of D1 and can start now). D4 is folded into D1.
D6 is parked with seamless I7.

| # | Slice | Platform | User | Review | Acceptance checks |
| --- | --- | --- | --- | --- | --- |
| **D1** | **Two nodes see each other's sessions after a restart.** `NodeIdentity` (VibeCore: the key, id, fingerprint, four words; the Linux key file; the Mac's in `LeadVaultV2.Book`); `Tailnet.peer(endpoint:)` and `Tailnet.own`'s stable id and name; the observation at both ends (acceptor: 4-tuple, PROXY `src`, `whois`, `status`; dialer: dial by `status` address, `getpeername`, `whois` after connect, exact SNI, no redirects); the committed enrolment (`node.challenge`, `node.hello`, `node.reveal`, `node.enrol`) and the `auth` handshake over the length-prefixed transcript; the root trust helper and its trust lines (`nodes change`, add and remove, generation compare-and-swap, descriptor-chain checks, `/dev/tty` confirmation); the trust file parser; the Mac's versioned handout and the serialized `record-epoch --advance`; the `/node` path behind the serve gate; the dialer with backoff; summary pages, **sessions section only**, with the receive projection, both receiver masks, the per-peer store, link generations and the bounds; `network.nodes` and `network.node` on the **loopback** page; the Sessions view's All nodes switch; **Stop trusting** with the one-generation purge and the 30 s revalidation; way A refused when the serve entry opens. Ends with `NodeLinks.usersNode` switched on for linuxhost and the Mac, after its review. About two days: VibeCore (Mac, in-process), the root helper and acceptor on linuxhost, the Mac dialer, the page | VibeCore and the page on the Mac; helper and acceptor on linuxhost; dialer on the Mac | **sudo** (the helper's install with the serve setup line, if seamless 5 hasn't run it; one trust line; the operator clear if seamless 7 hasn't), **Touch ID** (trust linuxhost), **live** | **security** | `NodeIdentityTests.theIdIsTheSpkiHash`, `.wordsAre32Bits`; `NodeEnrolTests.theRevealMustMatchTheCommit`, `.aSecondHelloEndsTheAttempt`, `.aSelfKeyIsRefused`, `.aReflectedSignatureIsRefused`, `.anExpiredAttemptIsRefused`, `.aClaimedStableIdThatDiffersFromTheObservationFailsTheSignature`; `NodeDialTests.theDialerConnectsToTheStatusAddressForThePinnedStableId`, `.whoisAfterConnectMustGiveThePinnedStableId`, `.aRedirectIsRefused`, `.anAddressListedForTwoPeersIsRefused`, `.aNameReassignedBetweenLookupAndWhoisIsRefused`; `TrustHelperTests.theAddShownIsTheAddInstalled`, `.aStaleGenerationIsRefused`, `.twoConcurrentChangesCantLoseARemoval`, `.unrelatedLinesAreKeptByteForByte`, `.aSymlinkInTheChainIsRefused`, `.theWordsAreRecomputedFromTheTranscript`, `.noYesChangesNothing`; `TrustFileTests.aMissingFileClosesEverything`, `.aMalformedFileClosesEverything`, `.aLowerGenerationIsRefusedWhileRunning`; `NodeLinkTests.aRequestWithAnOriginIsRefusedOnTheNodePath`, `.anUntrustedKeyIsRefused`, `.aTrustedKeyFromAnotherStableIdIsRefused`, `.identityHeadersAreIgnored`, `.aPeerMaySendOnlySummaryPagesAndPing`, `.aPageFromAReplacedLinkIsDropped`, `.anOlderSeqIsDropped`, `.silenceMakesThePeerUnreachable`, `.anOwnerOrTagChangeClosesTheLink`, `.linksTakeAtMostEightSlots`; `NodeSummaryTests.anUnknownFieldDropsTheSnapshot`, `.aDotDotFolderDropsTheSnapshot`, `.onlyTheQuestionsFirstLineIsKept`, `.theReceiversLivePairingCodeIsMasked`, `.aSecretInATitleIsMaskedOnReceive`, `.aRefusedPayloadIsNeverReflected`, `.aRemoteSessionIdEqualToALocalOneChangesNothingLocal`, `.thePeersNameComesFromTheTrustRecord`, `.aSnapshotOverTheCapsIsRefusedWhole`, `.anIncompleteSnapshotExpires`, `.networkNodeRepliesArePaged`; `NodeTrustTests.untrustClosesPendingAndLiveLinksBothWays`, `.untrustPurgesCachedRowsAndSubscriptions`, `.aLinuxUntrustIsNeverWrittenToTheHint`, `.aNewStableIdNeedsANewTrust`; `MacPeerTests.trustNeedsTheDialogWithTheWords`, `.theEpochAdvancesOnlyFromTheExactValue`, `.onlyTheProvenHostsChildAdvances`, `.overflowFailsClosed`, `.aCrashBetweenAdvanceAndSealHoldsEveryPeer`, `.aPutBackOlderRecordHoldsEveryPeer`, `.aMissingEpochItemHoldsEveryPeer`, `.reapprovingOneNeverResealsAnotherAsTrusted`, `.theHandoutIsVersionedOnEveryRoute`; `NodeLinksGateTests.offIsByteIdentical`, `.wayAIsRefusedWhenServeOpens`. **Live:** after the trust, the Mac's loopback page lists linuxhost's sessions and linuxhost's loopback page (ssh tunnel) lists the Mac's; `systemctl --user restart` of linuxhost's host: the Mac's page shows "unreachable" then the sessions again within 60 s with nothing typed; the Mac host restarted (and `start` typed, until D5): linuxhost shows the Mac again; a third device of the login posing with its own key is refused; Stop trusting on the Mac: linuxhost's rows vanish from it at once; screenshots light and dark |
| **D2** | **Everything that runs where:** the summary's node, load, projects and cards sections through the same projection; the Network page's node cards (seamless 6's link cards stay for untrusted peers, with Trust this node); overlaps as attributed claims; `network.nodes`/`network.node` on the `serve.reader` allowlist where the trust file says `republish on` (linuxhost), with each grant's audience shown | Mac (page, sandbox shots); linuxhost live | **sudo** (the `republish on` line) | **security** (with D1's reviewer: it widens the reader view) | `NodeSummaryTests.aProjectNameMatchingALocalOneIsAnAttributedClaim`, `.noPathOutsideHomeIsPublished`, `.cardsAndProjectsRespectTheCounts`; `network.test.js` `a trusted peer's card shows its load and leads`, `an unreachable peer is greyed with last seen`, `remote rows render as text`; `ServeGateTests.networkNodesNeedsRepublishOn`, `.networkNodesIsRefusedWithoutIt`; sandbox shots light and dark |
| **D3** | **Linux reads with no terminal after setup:** the reader grant in the trust file through the root helper; the serve gate's start state `.granted(trust)` beside seamless's `.closed`; the close-only hint with reader closures only | linuxhost; Mac in-process | **sudo** (the `reads on` line), **live** | **security** | `ServeGateTests.aGrantedStartOpensWithoutTheTerminal`, `.anotherOwnerIdKeepsItClosed`, `.aMissingOrStaleGrantKeepsItClosed`, `.aBlockedStableIdIsRefusedAfterARestart`, `.turnOffLastsAcrossARestart`, `.aHintOutlivesANewerTrustFileGeneration`, `.theHintCantHoldANodeUntrust`, `.anUnreadableHintClosesReads`, `.anOperatorKeepsItClosedDespiteTheGrant`, `.concurrentGrantChangesDontLoseABlock`; **live:** reboot linuxhost, the phone and the Mac's Chrome read its https page with nothing typed; Turn off, restart, still off |
| **D4** | **Folded into D1** (untrust, the purge, revalidation and the changed-device refusal are prerequisites of D1's switch-on) | | | | |
| **D5** | **The Mac opens its record at login by Touch ID.** First, with the user, the dialog's exact words and the event cadence from a LaunchAgent (K-LA-1's owed words). Then the host's hold grant and its kickstarts (hold, screen unlock), `start --at-login`, `MacRecordKey.authorize`'s `presence: .hold(grant)` for `Use.open` only, the `node-asks` budget, no-UI item reads, provisioning by the terminal `start` after an install, the install script writing the plist; `start` in Terminal kept | Mac | **Touch ID** (the measurement, then a real login), the install script's own `sudo` for the pins | **security** (B1's replacement) | `MacLoginUnlockTests.noGrantNoDialog`, `.aGrantServesOneDialog`, `.aGrantOpensOnlyAndNeverCreatesOrSwitches`, `.theBudgetSurvivesAHostRestart`, `.aMissingBudgetItemCountsAsSpent`, `.aNewLoginResetsTheBudget`, `.atMostThreeAsksPerLogin`, `.anUnprovisionedBuildHoldsWithoutAKeychainPrompt`, `.aLateHostIsKickedAtHold`, `.aDeclineRetriesOnceAtUnlock`, `.theKeyGoesOnlyToThePinnedHost` (B5's proofs unchanged), `.terminalStartStillWorks`; **live:** log out and in, one Touch ID, the node serves and (with D1) dials linuxhost; record of the dialog's words and cadence in `docs/process/v2-mac-measurements.md` before switch-on |
| **D6** | **One device identity across nodes** (part 5) | | **Face ID** | **security**, its own design first | **parked with seamless I7**: needs each node's own verified ceremony at its own origin and ingress, relayed removals only as fresh device-signed requests checked locally; until then nothing device-related rides a link |

### How the seamless slices fit

| Seamless slice | What changes |
| --- | --- |
| 1 measure | done; its answers are this design's facts (TCP + PROXY v2, the spike) |
| 2 Tailscale reads | **unchanged**; D1 uses `Tailnet.peers`' stable ids to find trusted peers, `serveExact` and `anyOperator` for the acceptor |
| 3 the serve gate | **unchanged, plus one seam**: the gate's start state is a value (`.closed`, seamless's, the default; `.granted(trust)` from D3), as the lead's decision 20:12:58 asks ("the gate's start state made pluggable"); and the gate routes `/node` to D1's principals. **"Closed at every host start" stays true for `serve.reader` until D3 switches**; it never applied to links, which rest on the trust file from D1 |
| 4 masking | **unchanged, and a prerequisite of D1**; D1 runs every summary through the same projection and both masks on send, and its own closed projection and the receiver's masks on receive |
| 5 reserved backend, setup line | **plus** `install -d -m 0755 -o root -g root /etc/vibeswitcher/<uid>` and the root trust helper (`/usr/local/libexec/vibeswitcher-trust`, its SHA-256 printed) in the same line; if seamless 5 ships first, D1 adds them to the line |
| 6 the https page, network links | **kept**; D2 turns a trusted peer's link card into a summary card; untrusted peers keep links |
| 7 switch on linuxhost | **unchanged**; `web --tailnet` after a restart until D3. Way A is refused when the serve entry first opens, whichever of 7 and D1 opens it |
| 8 Mac over serve | **still off**; the Mac takes part by dialing out (D1) |
| 9 summaries across nodes | **replaced** by D1 and D2 (federation by the nodes, no cross-origin socket) |
| 10 `lead --end` | unaffected |

## For the user to decide

**Settled** (decision recorded with the review, all (a)): **Q1** Turn off and device blocks last across a restart by
the close-only hint (reader closures only); **Q2** a node shows its peers projects, leads, sessions (title, state, the
first line of a waiting question, masked), card titles and load; **Q3** a declined login dialog asks once more at the
next screen unlock, then Terminal; **Q4** linuxhost's https page shows the other nodes' summaries to the user's devices
(linuxhost only: `republish on`); **Q5** one `sudo` line per new Linux node, now through the root helper that shows the
exact change.

**Q6. On Linux, Stop trusting a node before you run its `sudo` line: how long should it last?**
- **(a) Recommended:** at once and until that node's host restarts; the node's card says "lasts until this node
  restarts: run this line to make it permanent". A program of your account that restarts the host before you run the
  line brings the untrusted node's link back (it sees this node's summary again; nothing more). Untrusting on the
  *other* side too (on the Mac, durable at once in the vault) closes the link from both ends.
- (b) Same, but this node also refuses **every** link after a restart while any untrust is pending, until the line runs
  (no window, but a pending untrust stops all of this node's links; the pending state would itself sit in a uid file,
  so deleting it ends the refusal: it narrows the window, it doesn't close it).
- (c) Stop trusting is offered on Linux only as the `sudo` line (nothing at once).

**Q7. Which nodes may republish peers' summaries on their https page?**
- **(a) Recommended:** linuxhost only, as Q4 named; another Linux node needs your explicit `republish on` line, which
  shows who would then see what.
- (b) Every serving Linux node, by default (any of them shows every peer to your devices; more origins carry the Mac's
  summary).

## The review's findings, round 2

`REVIEW-distributed.md` (independent review of `6f9f9285`, "build with these changes"):

| # | Finding | Done in this doc |
| --- | --- | --- |
| 1 | The dialer must identify the acceptor independently; headers never | [Who is on the other end](#who-is-on-the-other-end-each-side-observes-neither-believes): acceptor 4-tuple, PROXY `src`, `whois`, `status`; dialer dials by the `status` address for the pinned stable id, exact SNI, `getpeername` + `whois` after connect, no redirects, ambiguity and stale observations refused; principal keyed by (stable id, key id); self-descriptions never fill identity (the transcript's ids are each side's own observations). Rows 7, 9; D1 `NodeDialTests` |
| 2 | Complete first transcript; commit before reveal; more than 24 bits | [The enrolment](#trusting-each-other-once-the-node-enrolment) step 2: `node.challenge` carries the acceptor SPKI and a commit, `node.hello` `N_D`, `node.reveal` `N_A`; length-prefixed transcript with protocol, purpose, role labels; self keys, reflections, changed or expired attempts refused; four words (32 bits), one guess per frozen attempt; D1 `NodeEnrolTests` |
| 3 | What the user approves must be what root installs; generations with compare-and-swap | [The root trust helper](#the-root-trust-helper-what-the-user-approves-is-what-gets-installed): the uid sends a change, root recomputes the words and keys from the transcript, shows the exact change on `/dev/tty`, checks the expected generation, keeps unrelated lines, writes atomically by descriptor with no symlinks; missing, malformed or stale closes. D1 `TrustHelperTests` |
| 4 | Untrust must not ride the deletable hint | [Removing trust](#trusting-each-other-once-the-node-enrolment): the hint holds reader closures only (part 4, with its delete/rollback/narrow table); Linux untrust durable only by the root remove, temporary and shown as such until then (Q6); one-generation purge of links both ways, queued snapshots, cached rows and subscriptions; 30 s revalidation; revocation folded into D1 before switch-on |
| 5 | The Mac counter: atomic, serialized, recovery rule, no caller-chosen jumps | [The Mac's record epoch](#the-macs-record-epoch-under-b1): `--advance --from N`, only as the proven host's child under the node lock, `N → N+1` from the exact value, overflow fails closed; any mismatch holds every peer; reapproval removes or persistently holds unreapproved entries; versioned key-and-epoch handout checked on every route |
| 6 | Masking and provenance enforced on receive | [On receive](#on-receive-a-closed-typed-projection-under-the-receivers-own-masks): closed typed projection, unknown fields and bad ids refuse the snapshot, relative paths normalized, first line only, the receiver's own live codes and `Redaction` at storage and every emission, never reflected; the limit disclosed; seamless 4 a prerequisite of D1 |
| 7 | A summary can't affect the receiver's view beyond its own rows | [Each peer's rows stay its own](#each-peers-rows-stay-its-own): rows namespaced by the link's peer, outside local stores; names, links and reachability the receiver's own; no identity hash, no peer-given names; overlaps as attributed claims; only the current link generation counts, no random epoch |
| 8 | Bounded summaries and pagination within the listener limits | [Bounded on both ends](#bounded-on-both-ends): pages of at most 48 KiB, at most 8, one assembly per link with expiry, atomic; counts, bytes and rates enforced on receipt; paged `network.node`; links at most 8 of 32 slots; transport caps unchanged. Row 16 |
| 9 | B1's loss of intent stated fully, with a mitigation | [The Mac](#the-mac-the-record-opens-by-a-touch-id-dialog-the-node-raises): sessions start and summaries export on approval, predictable event text, the password route (K-LA-3), all stated; single-use host-minted hold grant for opening only; per-login budget in the `node-asks` Keychain item (missing = spent); kickstarts at hold and unlock; per-build provisioning, no Keychain prompts at login; measured before switch-on. Accepts 5 |
| 10 | D6 relays only independently authorized, fresh operations checked locally | [Part 5](#5-the-browser-one-identity-every-node): D6 parked with I7; each node's own ceremony at its own origin and ingress, no assertion across origins, removals only as fresh device-signed requests checked against the destination's state with the add generation; nothing device-related rides a link meanwhile |
| — | Access: republication, audiences, descriptor custody, two dial-only Macs | [What the user accepts](#what-the-user-accepts) 1 and 6, `republish on` (linuxhost only, Q7), audiences shown on the page, "every node" scoped to direct links |
