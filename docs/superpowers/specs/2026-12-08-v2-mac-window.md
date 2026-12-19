# The Mac window: the owner's voice, with the node's page beside it

2026-12-08, on build 10 (`d08b55dc`); revised the same day after the lead's design change. A new app target and the node
endpoints it needs. The owner: "i like on mac having a standalone interface, maybe we can have the app be a wrapper that
shows the v2 website? i dont like doing it from the browser!!!" On 2026-12-08 the browser page was "Not paired" and could not
act; every approval needed Terminal.app, because a shell inside the old app carries a session's mark; and the owner prefers
the fingerprint to typed letters.

## What it is for

**The web shows, the app approves.** The window is the owner's voice, not a browser replacement: the one place on any of their
machines an agent cannot imitate. A terminal, a browser tab and a page can all be driven by a session or an extension; a
fingerprint cannot. Its job is to show what needs the owner across every node, and to give their yes.

**Vibe Node.app**: bundle id `dev.vibeswitcher.node-window`, executable `vibe-node-window`, installed in `~/Applications/Vibe
Node.app` (the user's own folder: no administrator step). A separate bundle from the old VibeSwitcher.app
(`com.vibeswitcher.app`): another id, name, defaults domain, Dock icon, signing record and folder. It never reads or writes
`/Applications/VibeSwitcher.app`, its defaults, its v1 files or its sessions, and never starts or restarts them. **The node is never
launched by the app and never launches the app**: "not running" shows the command, nothing runs it. One window with one
`WKWebView` of the node's page (`WebApp/`, served by the node: no second UI to maintain; the page gets one three-line hook,
below), and, over it when the owner needs to decide, a **native sheet**. Open at login is the owner's choice (a menu item,
`SMAppService.mainApp`, off by default).

## Finding the node, and the three states

The app never guesses a port. It reads the node's own answers.

1. The socket: `~/.vibeswitcher/v2/node/v2/server.sock` (the Mac node's root, `NodeFolders.nodeRoot`; `VIBESWITCHER_HOME` names a
   scratch node's, for tests and shots).
2. `status` (an `.anyone` read, no voice): the hello says the build (`server.commit`), the host's start and the connection's `epoch`;
   its `web` value says `state` and `port`. The page is `http://127.0.0.1:<web.port>/`, built from that answer each time. On
   the user's node the port must also be the node's one web port (`NodeWeb.port`): a process of the user's that answered
   `status` with another is no node's page.

| State | When | What the window shows |
| --- | --- | --- |
| **Not running** | no socket, connection refused, no hello in time | "The node isn't running." and `vibeswitcher start` with a Copy button |
| **Waiting** | running, `web.state` off | "The node is up. Opening its page…" (the node keeps its web up while it keeps the owner's key; 8 s with none: the pairing screen) |
| **Page** | running and listening | the page |

It looks every 2 s (5 s while down). A restart (a new host start or epoch) or a switch (`server.commit` changed: the page's files
changed with it) drops the web view and loads the page again; the window and the app stay.

## What the web view may load, and what it shows of other nodes

Only the node's own origin, exactly: scheme `http`, host `127.0.0.1`, the located port. The navigation delegate decides every
navigation of every frame (`WindowNavigation.decide`): the node's origin loads; any other `http(s)` URL and `mailto` open in the
default browser and are cancelled here; every other scheme (`file`, `javascript`, `data`, `blob`, `about` but `about:blank`,
custom) is cancelled and opens nowhere; credentials in a URL cancel it. `window.open` and `target=_blank` never make a second view.
The view's data store is non-persistent. The injected script and the bridge answer only the main frame of the node's origin.

**This does not limit which nodes or leads the window shows; verified from the code (2026-12-08).**

1. *How the page reaches another node's data:* only through the local node. The page's CSP is `default-src 'none'; connect-src
   'self' ws://<host>:<port>` (`WebSecurityHeaders`), and its one socket (`WebApp/js/socket.js:246`) is the local node's. The pinned
   peers' cards (`network.peer`, `WebApp/js/network.js`: sessions, waiting questions, projects, leads, load) are what the peer
   sent the local node, relayed. No view fetches or loads from another node's origin. The only other-origin thing is a link,
   "Open <node>'s page" (`network.js`: `<a target=_blank href=https://<tailnet name>:<port>/>`, `peerHref`): in the window it opens
   in the default browser, as a click on a link should. **No allowance is needed**, so nothing to ask.
2. *Approving a card that belongs to another node:* today the page cannot: a peer's cards are read-only ("Read only: what it sent
   this node… Nothing there is opened or steered from here", `nwPinnedReadOnly`), and nothing in the page acts on another node. In
   the window it stays so, said plainly: such a card carries "Approve on <node>" with that node's own command (its page, or
   `vibeswitcher approve …` there). This Mac's key is paired with this node only (Rule 5): a node holds the owner's public key only
   after its own terminal pairs it.
3. *This Mac used as a node by another machine's lead:* that work is this node's sessions, leads and cards, which the page shows from
   the local node; the window shows what the page shows. A card for work running here is this node's card: approvable here.

## The design: Rules 1 to 5

### Rule 1: the web shows, the app approves

The web view is **untrusted content**: it renders text written by leads and workers. No approval is ever drawn, summarised or
triggered with content from the page. A click on a card in the page tells the app one thing, "card ID on node N" (the shim's
`approve` message: `{card}` only, and only from the node's page's main frame). The app asks **the node itself** (its socket, not
the page) for that card's canonical structured description (`approval.describe`), and shows a **native sheet**:

- *what happens*, in the node's plain words (its `phrase` and decisive part: `KindSpec` and `approvalCard`, as today's Touch ID
  dialog says them);
- *on which machine and project*, from the node's own facts;
- *what it covers*, as a list; anything that **loosens a rule** (a floor lowered, a hook installed, a base moved, a config accepted, a
  plugin on, a push) in amber with the rule named;
- agent-written text (a lead's question, a card's reason) under **"the lead says"**, quoted and visually apart, never merged with the
  node's own sentences. Control and invisible characters are made inert (`ConfigSeal.inert`) before anything is shown.

A card whose text is longer than the sheet shows is **summarised by the node, never by the page or the app**, and the sheet says
"summarised by the node"; the full structured description is one click away in the sheet.

### Rule 2: what you see is what you sign

The owner's fingerprint signs exactly the structure the sheet rendered. **The signed description** (canonical JSON, keys sorted,
UTF-8, then SHA-256 over `vibeswitcher-approval-v1\n` and it):

`{ node: <node id>, action: <kind>, params: <SHA-256 of the canonical arguments>, description: <SHA-256 of the sheet's structured
description>, nonce: <the node's, 128 bits>, expires: <epoch ms, 90 s> , items: [...] }`

The flow: the app sends `approval.begin {card}` (a socket read); the node builds the description from **its own** state for that
card and the arguments it would run with, keeps `(nonce, digests, expiry)` and answers description and nonce; the sheet shows
it; the owner presses Approve; the Enclave asks for presence (Rule 3); the app signs; `approval.give {nonce, signature}`. **The node
that acts verifies the signature against the owner's public key it holds and that the signed digests equal the ones it recomputes
from the action it is about to take**; a different node id, kind, parameters, description, a used or expired nonce, or another key is
refused, and nothing acts. So a relay, a page, an extension or a session that alters the text gets a signature the acting node
rejects, and one that does not alter it only carries what the owner saw. Signed once, a nonce is used once.

### Rule 3: the key is the fingerprint

*First answer, from the toolchain and signing, not measured: no.* The identity this app is signed with is the project's local
self-signed certificate ("VibeSwitcher Local Signing", `scripts/setup-signing.sh`, `scripts/build-app.sh`), else ad hoc; its
entitlements are hardened-runtime ones (`Resources/VibeSwitcher.entitlements`: apple-events, audio input). A Secure Enclave key
created through the Security framework (`SecKeyCreateRandomKey` with `kSecAttrTokenIDSecureEnclave`) lives in the data-protection
keychain, which on the Mac needs an `application-identifier` / `keychain-access-groups` entitlement that only an Apple-issued
provisioning profile (a Developer ID or development **team**) authorises; a self-signed identity has no team ID and cannot carry
a profile (AMFI kills a process that claims a restricted entitlement without one: `errSecMissingEntitlement`, -34018, is the
gentle form). **Missing: an Apple Developer team (Developer ID certificate) and a provisioning profile for
`dev.vibeswitcher.node-window`.** With them, the key is `SecAccessControl` flags `[.privateKeyUsage, .userPresence]` (biometry or the
Mac's password, enforced by the Enclave at each signature) and **any node, Linux ones included, verifies presence from the signature
alone**; that is the design's target and the code is written for it (`WindowKeyStore` takes the access control as a parameter).

*Unmeasured, worth a ten-line probe at the keyboard:* CryptoKit's `SecureEnclave.P256.Signing.PrivateKey(accessControl:)` stores no
keychain item (it returns an opaque blob the app keeps in its own file), and Apple documents no team requirement for it; whether
macOS grants it to a self-signed identity isn't stated and I haven't run it (a Keychain call is the owner's, at the keyboard). The
probe is a small Swift file under `scripts/mac-measure/probes/` that makes the key, asks for no UI, and prints OK or the error;
a second step signs once (one Touch ID). If it works, Rule 3 is met with today's signing.

*The strongest alternative buildable now, if neither works:* an **app-held software key whose use the app gates with
`LAContext`** (`.deviceOwnerAuthentication`: Touch ID, else the Mac's password, never a typed code in the window), the key a
login-keychain item of this app's own (this-device-only, not synchronised, every call no-UI) so another process's read raises the
Keychain's own dialog; **plus the node's own Touch ID at the acting node as today** (it asks, once, with the node-built text). What
it loses: presence is the app's and the node's word, not the Enclave's, so a node other than the one that asks Touch ID itself
can't verify it from the signature (Linux nodes would have to trust "the app's key signed"); a process that gets the key (the
owner's approval of a Keychain dialog) signs without a fingerprint. A **root-published trust helper that raises Touch ID and signs**
doesn't fix it: LocalAuthentication needs the user's GUI session and a root daemon has none, so the helper could only verify "the
app asked", which is the same word.

**Measured (the owner at the keyboard, 2026-12-08, `scripts/mac-measure/probes/se-probe.swift`, Run 2: an ad hoc / linker-signed binary, team none,
flags 0x20002).** CryptoKit only, no keychain call of any kind, the blob in memory and dropped at exit. Output, as printed:
`SecureEnclave.isAvailable: true` · `made: a Secure Enclave key (blob 427 bytes, held in memory only)` · `silent use refused, as it must be:
com.apple.LocalAuthentication -1004 User interaction required.` · `signed after 8.3 s and verified` · `OK enclave key, user presence enforced`.
**So the Enclave route works with no Developer ID: it is the design.** (The earlier paragraph's "needs a team" holds for a keychain-stored
`SecKey` Enclave key, not for CryptoKit's blob form.) What the result does not change: the blob's custody (below) and the signing finding.
The real signer is `EnclaveApprovalSigner` (`[.privateKeyUsage, .userPresence]`); `SoftwareApprovalSigner` is only the fallback when
`SecureEnclave.isAvailable` is false, labelled in About and `status` "presence is checked by the node's own Touch ID, not by the Enclave".

**Two keys, because the page's proof is silent and the owner's approval is not.** The *proof key* signs the page's `LastingPairing` proof
at every load (a Secure Enclave key with no presence requirement, else a software key; silent: a reload must not ask for a finger). The
*approval key* is the Enclave key whose every signature needs presence. `window.pair` pairs both (the approval key as `approvalKey`,
`store: secure-enclave`); the node keeps the pair in the vault as one lasting key marked `window`.

**One fingerprint or two: decided.** The node asks no second Touch ID when, and only when, the approval signature verifies against an
`approvalKey` it kept with `store: secure-enclave` (the pairing's own Touch ID dialog said so in words); then the Enclave's finger for that
digest is the fingerprint. For a window with no Enclave key (`store: keychain`) the signature proves nothing of presence, and the node asks its
own Touch ID after it, whatever the window signed. Why one is enough for the Enclave case: (1) the Enclave's presence is enforced by the
hardware per signature, measured above; (2) a session reaches the blob only through the keychain's own dialog (it is not in a plain file,
and the item has no access-list change from us); (3) a session can meet the app's code requirement only while the signing keychain is
unlocked, and `build-app.sh` and `build-node-window.sh` now lock it again the moment the last `codesign` is done (a lint,
`WindowLintTests`, pairs every signing script with a later lock; `setup-signing.sh` already locks what it makes), so that window is a build
the owner is running at the keyboard; (4) even a session that got the blob could only raise an Enclave dialog with its own reason text for its
own digest, and the node accepts a signature only over **its own** held description, which that session did not get the owner to look at in a
sheet. **The residual, in one line:** a session that races the owner's own build (the seconds the signing keychain is unlocked) can sign as the
app; until the app is signed with a Developer ID, the window's approvals are as strong as the node's own Touch ID dialog would be against a session
that is also on the keychain at that moment, and no stronger.

**If OK: a CryptoKit Enclave key is only as private as its blob.** Any process that holds the blob can ask the Enclave to sign, raising its
own dialog with its own reason text, which breaks "what you see is what you sign" if a session can read the blob. So:

1. *The blob is never in a plain file.* It is kept in a login-keychain generic-password item of this app's own (this-device-only, not
   synchronised; no-UI on every call from the app; no access-list call: the item's default ACL names the creating app by its code
   requirement), so any other process asking for it gets the Keychain's own password dialog, which a session cannot answer. **What
   that is worth with today's identity, plainly:** a self-signed identity's designated requirement is `identifier "dev.vibeswitcher.node-window"
   and certificate leaf = H"<the local certificate's hash>"`: anyone who can sign with the "VibeSwitcher Local Signing" key satisfies it. That key
   lives in its own keychain file (`~/.vibeswitcher/signing/vibeswitcher.keychain-db`), not exportable, **usable only by `/usr/bin/codesign`**,
   and locked until the owner unlocks it (`scripts/setup-signing.sh`); but the file says it **stays unlocked until the Mac sleeps or the owner
   logs out** after the first build. **While it is unlocked, a session can run `/usr/bin/codesign --sign` on its own binary with that identity
   and so be "the app" to the Keychain and to any code-requirement check: a session can sign as the app.** That is the finding that decides
   it: with a self-signed identity the item's protection is the signing keychain being locked, not a cryptographic bar; **a Developer ID
   (an Apple-anchored requirement with the team ID, which no local certificate satisfies) is needed to make the blob and the node's caller
   check unforgeable by a session.** Until then the install should lock the signing keychain after a build (`security lock-keychain`, the
   owner's call in `build-node-window.sh`'s printed next step) and the report says so.
2. *The acting local node keeps its caller check on its own approval socket* (hardened, validly signed, not under a session, no marker:
   `callerRefusal`), so on this Mac **two things must fail** for a session to approve: the check at the node and the Enclave's presence for
   that digest. A session that signs as the app (above) passes the first only from outside its own ancestry and terminal (it cannot: it
   is the session's descendant), and never the second.
3. *The residual for remote nodes, in one paragraph.* A signature proves that **the Enclave saw the owner's finger (or password) for that
   digest**; it does not prove **which window** asked, nor that the owner read what the sheet said. A remote node that holds the
   owner's public key therefore trusts: the Enclave (only the person can answer it), the signed description (nothing was altered on the
   way), and the owner's reading (what the sheet showed, built by the node that will act, from its own state). It does not trust the Mac's
   OS, the page, the window or the relay. A session on the Mac that obtains the blob (needs the signing identity above) can raise its
   own dialog with its own reason text; the owner then sees the reason of the Enclave's dialog, not the sheet's, which is why the
   sheet and the dialog say the same words (the digest's phrase) and why a mismatch is the owner's sign to cancel.

### Rule 4: tiers

(a) **No fingerprint:** viewing; talking to a lead and answering its question; the owner's own session's housekeeping. Kinds: `tell`,
`tell.retract`, `send`, `answer`, `answer.replace`, `session.reply`, `session.new`, `session.end`, `session.rename`, `session.pause`,
`session.resume`, `session.reopen`, `session.close-shells`, `hold`, `stop`, `project.new` (only inside the owner's listed project folders with default rules: otherwise (b)), `push.decline`, `errand.decline`, `errand.mute`,
`web.revoke` (it lowers access), `readers.close`, `prompt-audit`, `journal.ack`.

(b) **Fingerprint, native sheet:** anything that installs or runs new code, loosens a rule, accepts a changed config or hooks, moves a
base, or pushes. Kinds: `config.accept`, `base.accept`, `base.keep`, `hooks.install`, `hooks.remove`, `push`, `approve` (its items
by their own kinds), `set` (every setting: the page already may not raise `policy`, `floor_*` or `web_acts`), `lead` (starts a lead or changes its standing instructions), `presets.edit` (launch commands), `project.new` (a folder outside the listed ones, or a lead with non-default rules), `plugin.add`, `plugin.on`, `plugin.off`, `plugin.remove`, `errand.answer`
(it gives data to a worker), `update`, `build.pending`, `build.switch`, `build.seal`, `build.installed`, `claude.autoupdate`,
`web.open`, `web.confirm`, `web.passkey.add`, `web.passkey.forget`, `web.typing.on`.

(c) **One fingerprint for several (b) items** the owner selected together in one sheet: the signature covers the list (`items`), the
node checks each item against its own. A sheet never mixes nodes' items under a node that can't check them: each acting node checks
its own item.

Today's `KindSpec` already marks which kinds change state and which a page may send (`page: .acts` / `.terminalOnly`); the table
above is the app's, kept as one list beside it and checked against it in a test (a kind in neither tier fails).

### Rule 5: format first for all nodes, build for the local node

This delivery approves **local-node cards only**; a card from another node shows "Approve on <node>" and its command. But the signed
format and the node-side verifier are written so a Linux node can take the same signature once it holds the owner's public key:
the verifier is a pure function of (public key, description, nonce, expiry, the action's recomputed digests), in portable code
(`VibeNode`), with test vectors (`Tests/Fixtures/approval-vectors.json`) both systems check. **Pairing a node with the key**, once
per node, at that node's terminal: `vibeswitcher owner add` prints a one-time code and waits; the window's "Pair this node" shows the
public key's fingerprint words and the code field; the owner types the code the terminal printed into the window (never the other way:
a typed code is the node's own bootstrap, as `web --confirm` is today) and presses the Enclave's fingerprint; the node keeps the key
in its vault. Designed here, built later; this delivery pairs the local node with the same ceremony's first half (below).

### Content: a signature binds a SHA-256 of what is installed, run, accepted or pushed

Decision (the owner, 2026-12-08): an approval binds to the SHA-256 of **content**, never to a git commit id alone (a commit id is SHA-1 of a
description of content; this is SHA-256 of the content itself). `ApprovalItem.content` (`ApprovalContent {kind, sha256, commit?, base?}`, absent
for every act that takes no such content) is part of the signed description, shown on the sheet shortened (first and last 8 hex, as
`ContentDigest.short`; the Enclave's dialog repeats it under the act's line), and **computed by the acting node itself** (`Requests.windowContent`, never from
an argument): once when it builds the description and again from the act it holds when the signature arrives (`approvalGive` compares the
recomputed description with the held one before it verifies anything), so content that moved between the sheet and the act, or a signature over any
other digest, is refused. An act in `ApprovalTiers.bound` whose content this node can't read whole is **not described**, so nothing is asked.

| Act | `kind` | What is hashed, and where the node gets it |
| --- | --- | --- |
| `build.switch`, `build.pending` (not a cancel), `build.installed`, `build.seal`, `update --rollback` (installed builds) | `files` | **Root's list of the build's files** (`BuildFiles`, `node-<uid>.files/<commit>`): every file the install laid out with its SHA-256 as the install computed it before the password was asked. `files` = SHA-256 of `vibeswitcher-files-v1\n` then each `name NUL sha256 LF`, names sorted by their UTF-8 bytes. Why this and not a tree: the list is root's, a session can't write it, and it is what is actually on disk to run; it exists for every installed build. |
| `update` (not installed yet) | `tree` | **The commit's whole tree**, read from a copy of the commit the node holds (`Requests.contentRepository`): `tree` = SHA-256 of `vibeswitcher-tree-v1\n` then each entry as `mode SP type SP digest TAB path LF` in path-byte order, where `digest` is the SHA-256 of the blob's content (a symlink's blob is its target's text; a submodule's `commit` entry keeps its pinned id). Why a tree: nothing of the build is on disk before the install, and a tree is computable from the commit alone. The built programs are then checked against `build-info` as the install always did (the tree proves the source, `build-info` the products). |
| `config.accept` | `files` | **The hashes its accept would seal**: the held items' and guard rails' hashes the card shows (each a SHA-256 the vault took of the held bytes), the base branch, the floor and the rails' values (each canonical JSON, hashed). |
| `push` | `range` | **Each commit of remote-tip..pushed-commit**, oldest first, and its tree digest: SHA-256 of `vibeswitcher-range-v1\n`, `base ID LF`, then `id SP treeDigest LF` per commit. Every commit's whole content is in it; at most 500 commits, or nothing is bound. |
| `hooks.install` | `files` (planned) | The programs' bytes it would write, by `build-info`. **Not bound in this delivery**: a page may not send it (`terminalOnly`) so no window sheet shows it, and the node refuses to describe it rather than describe it unbound. |

Known limits, said plainly: `update`, `build.*` and `hooks.install` are `terminalOnly` for pages today, so this delivery's window holds only `config.accept`
and `push` of these (the window can't send the others; the format, the node's computation and the vectors exist so they bind the day the page may); `update`
has no source of a copy to read yet (`contentRepository` is empty by default, so an update is refused as undescribable: who fetches the commit by hash before
the sheet, the node or `update --check-only`, is the lead's call). The tree and range reads run on the node's queue, bounded (20 s per git run, 4 GiB of blobs).
Vectors: `Tests/Fixtures/content-vectors.json` (files, tree, range and a description carrying content, made by an independent python program), checked by
`ContentDigestTests`.

### Browser pages are view-only once the app is paired

Decision (the owner, 2026-12-08): once this app exists, a browser page of the node is **view-only**. Built behind one switch, **the Vibe Node window's key**: the
first successful `window.pair` (a key marked `window` in the vault, with `web_pairing lasting`) turns it on, and `status` shows it (`web.acts.viewOnly: true`,
absent otherwise, so a node with no window paired reports and behaves exactly as before). While it is on, a page that is not this window's (not proven by a
window key) reads everything it read, and every acting request from it (`tell`, `send`, `answer`, approvals, `web.confirm`, passkeys: the page-voiced and
page-paired routes) is refused with one line: **"acting from a browser is off on this node: use the Vibe Node app or a terminal"**, at the web screen
(`WebAccess`) and again where the request is handled (`pageVoiced`). The page shows the same line in place of its acting line, and its buttons are the
terminal's lines it shows for a page that doesn't act (`store.acts()` is false for a browser while `node.web.acts.viewOnly`, and true for the window's own page,
which has the bridge's hook). Drafts (an answer typed on a card, which acts on nothing until the terminal confirms it) are left as they were.
Tier (a) acts (talking to a lead, answering its question) therefore happen in the app's window with no fingerprint, and nowhere else but a terminal.

Turning it off again: it is **derived from the vault's record of the window's key**, not a file a session could write, so it goes only when that key goes: `vibeswitcher web --revoke`
or `set web_pairing off` in a terminal (the user's voice, as every revoke), or the app forgetting its key. A separate on/off value would need its own vault field
(`NodeSettings.Home.acting`'s kind of setting) and is not built here: if the owner wants "view-only off while the app stays paired", that is the next change
(a tier (b) set in the app, a terminal `set`). Until the app is paired, nothing changes for browser pages.

## The pairing, the window's key, and the node's side (this delivery)

- **The keys** are the proof key (`AppWindowKeyStore`) and the approval key (`EnclaveApprovalSigner`) above, each a blob or raw bytes in a login-keychain
  item of the app's own (`WindowKeychain.swift`, the one file that calls SecItem, no-UI). About shows the key's id, where it is kept and what enforces
  presence; `status --long` shows the node's side (the key's id and `store`, from what `window.pair` told it).
- **`window.pair {publicKey, holder}`** (user's voice on the Mac: caller checked as the command line is except that the installed
  command line's code is replaced by "hardened, validly signed code"; then the node asks Touch ID itself, once, "pair this Mac's Vibe
  Node window (key 3fa9…)"): the key is kept in the vault as a lasting key marked `window`. Refused before any dialog when the node
  can't keep it (`web_pairing` off: `vibeswitcher set web_pairing lasting` once). Per-key quiet time: after a declined or timed-out
  dialog none is raised for that key for 30 s, doubling to 10 min; a second pairing request while a dialog is up is refused, never
  queued (the node's one-dialog rule).
- **Acts the page makes** (a page the window's key proved at load, `WebAccess.admitLasting`), by tier (`ApprovalTiers`, one table beside `KindSpec`, checked
  in a test: every user state-change kind is in exactly one tier, and a kind in neither is signed): tier (a) goes on at the node's `web_acts` level with
  nothing asked; tier (b) is **held** by the node with the description it built (`approval.pending`, read by the window over its own socket), shown in
  the native sheet, and goes on only with the owner's signature over that description (`approval.give`: the node recomputes the description from the
  act it holds and refuses a signature over anything else, a used nonce, an expired one (90 s), or another key; five wrong signatures drop the
  approval; at most four held per key, sixteen in all). Not built in this delivery: a description for several selected acts (the signature format
  carries `items`; the sheet shows each), the `agentText` fill (the field and its separate "The lead says" box exist; the node fills none yet), the conditional
  tier (a) of `project.new` (it is always signed), and approving another node's card (it shows "Approve on that node" in the page).
- **The page's hook**: `WebApp/js/lasting.js` takes `globalThis.__vibeWindowLasting` when the app supplies it; the app's shim answers
  `load`/`proof`/`forget` from the app, which signs the node's `LastingPairing.message` for its own key and the located origin, with its
  own nonce and clock: the page's words for them are never read.

## What a compromised session on the same Mac can and cannot do

A session's process runs as the owner's uid, not under the app, and can read the node's socket and the loopback port.

| It tries | Result |
| --- | --- |
| Reach the page with a browser's own credentials | as today: reads and drafts; no pairing without the terminal's confirmation |
| Send an act as the window (no key) | refused before any dialog: needs a page the window key's proof paired |
| Read the device key | Enclave: not extractable. Software key: another process's read raises the Keychain's dialog on the owner's screen |
| Ask the node to pair its own key (`window.pair`) | refused unless the caller **runs the very code whose cdhash the owner named** (`vibeswitcher set window_app CDHASH`, a Touch ID act of the owner's, kept in the host's vault), hardened, outside every session's ancestry, terminal, coalition and marker; with no pin nobody can pair, and a rebuilt app (new cdhash) is refused until the owner names it again. Then a dialog it can raise and not answer. A same-user program that asks the Mac to sign a copy of itself ad hoc has a cdhash the owner never named. A key's claim to live in the Enclave is only a claim: the node asks its own Touch ID for every signed act (see "Round 2") |
| Alter a card's text on the way (page, relay, extension) | the sheet is built from the node's own description, and the signature covers it: a changed text is a signature the node rejects |
| Replay a signature | one nonce, 90 s, one node, one description |
| Run its own copy of the app | another code identity and key: it can only pair its own, which is a dialog |
| Feed the view a page | only the node's origin loads; a proof is signed for the located origin only |

**Accessibility-driven clicks (for the security reviewer first).** A session that can script the window (synthetic clicks,
AppleScript, an Accessibility grant the owner made to some app) can open the sheet and press its buttons, and can raise the
node's dialogs; it can **not** answer the Enclave's or the node's fingerprint prompt, which the system draws and which only the
person's finger or password answers. So a driven click never approves; and the only thing the owner can rely on is the **text of the
sheet and of the dialog**, built by the node from its own state, which they read before touching. Prompt fatigue (approving what was not
read) is the residual: the rate limits above and the rarity of tier (b) are its bound.

What it does not stop: a person who approves an unexpected sheet.

## The menu bar and notifications

A menu-bar item with the **count of things that need the owner** (`status`'s waiting cards and questions, read with the same look,
`board`/`questions`): the count, a list of titles (the node's text, made inert), and clicking one opens its sheet. A macOS notification
(`UNUserNotificationCenter`) per **new** one, clicking it opens its sheet; a card already notified is not notified again, and the app
asks for notification permission once, at the first one. When Touch ID is unavailable (lid closed) the Enclave's **password path** is the
fallback (`.userPresence` includes it), never a typed code in the window.

## Install, and what the owner clicks the first time

`bash scripts/build-node-window.sh` builds `Vibe Node.app` (hardened runtime, the project's local identity as `build-app.sh` does, else
ad hoc); `--install` copies it to `~/Applications`: the owner's call. First run: open it; if the node runs, "Pair this window with the
node"; click it; the Mac asks for a fingerprint; done. If the node isn't running it shows `vibeswitcher start`. The owner's live first
pairing, step by step, is in the delivery report (it is theirs, at the keyboard: no test and no CI step touches the login keychain).

What the owner clicks the first time, in order: (1) at the keyboard in a terminal, `bash scripts/build-node-window.sh --install` (with a local signing identity, macOS asks for its keychain's password once and the script locks it again; it never launches the app). It ends by printing the one command of step (1b), with this build's code hash written out; (1b) run that command, `vibeswitcher set window_app CDHASH` (Touch ID like any change of a rule): without it, or after any rebuild, the node refuses to pair the app and says which command to run;
(2) `vibeswitcher set web_pairing lasting` (the node asks Touch ID as for any set), once, so the node may keep the window's key; (3) open Vibe Node from `~/Applications`; (4) "Pair this window", then one fingerprint for the node's own dialog ("pair this Mac's Vibe Node window");
macOS may also ask once to let Vibe Node use its keychain items (Always Allow is right: they are this app's own); (5) the window shows the page. From then on, browser pages of this node are view-only (see above) and every approval is the sheet and two fingerprints (the sheet's own, then the node's). "Open at Login" is in the app's menu (the app registers itself with
`SMAppService`; it is off until chosen). To undo everything: `vibeswitcher web --revoke` (the window asks to pair again; browsers act again), then quit and delete `~/Applications/Vibe Node.app`.

### Known limits found in review (2026-12-08)

- **An approval that comes to nothing drops the key's other held approvals** (a page may have queued up to four): a sheet declined or run out, and the node's own Touch ID declined or not shown, all alike (`windowCameToNothing`), so the owner's no is not followed by the next sheet. Quiet time then holds new ones, and a signed give for a key in its quiet time is refused before any dialog.
- **A session can decline or run out the window's approvals** (`approval.pending` and `approval.give` are socket reads any process of the owner's may call; an unsigned give declines). It is denial, never authority: no approval is made or changed by it, a decline is only ever a refusal, and the same process could end the node or the app. The terminal and `web --revoke` stay. Not built: signing a decline (it would ask a fingerprint to say no).
- **A held config card changed in the one asynchronous hop** between the node's last digest check (`approval.give`) and the engine's own read of the card (`config.accept`, `approve`): the same hop every page act has between its `seen` check and the act. The engine's accept still compares the file on disk with the card it seals. Not closed here; closing it means carrying the signed digest into the engine's accept.
- **A rebuilt app under another signature** may be refused its keychain items (no-UI calls never ask): pairing then says so, and the way out is `web --revoke`, deleting the "Vibe Node" items in Keychain Access, pairing again. The local signing identity keeps the signature, so a rebuild with it keeps them.
- **The node's content reads** (git, 20 s per run, on the node's queue) can delay `status`; the app waits 30 s for `approval.give` and shows the node's own answer.

## Round 2: the security review's findings (2026-12-08, Opus standing in for the top model)

- **I1, who may pair, and the Enclave claim.** `window.pair` is judged by `ApprovalVoice.callerRefusal(window: true)`, which now also requires the peer to **run the code whose cdhash the owner named**
  (`vibeswitcher set window_app CDHASH`: setting `window_app`, kept in the host's vault beside the pairing mode, terminal-only on the page, an owner's act that asks Touch ID; `runs`, the kernel's running cdhash by audit
  token, as the command line's own pin). No pin: nobody pairs. A rebuilt app has a new cdhash: refused with one line naming the command; `scripts/build-node-window.sh` ends by printing it, written out. The first design
  pinned the node's own signing certificate instead; it was dropped because installed node products are signed ad hoc (no certificate to name) and because a certificate read from a file on disk can be replaced by a
  same-user session. A cdhash is read from running code, not from a file. What remains is the owner's own act: a hostile program cannot make the owner type a hash that is not their build's. The node no longer believes a key's claim of its store: `enclaveAttested`
  is false (nothing attests where a key lives, and there is no Apple-issued identity to ask), so **the node's own Touch ID follows every signed act** whatever the key says, and
  no dialog states "in the Secure Enclave" as fact (the pairing dialog says "an approval key it says the Secure Enclave keeps ... this node can't check where the key lives").
  So an approval in the window is **two fingerprints**: the sheet's (the app's Enclave signature over the exact description) and the node's own dialog. This supersedes
  the "one fingerprint" paragraphs above until a key can be attested; `Requests.enclaveAttested` is the one switch. Residual: any older build the owner once named still passes while its pin stands (setting a new pin replaces it).
- **I2, typing.** Typing is acting: `ActingPages.typesNow` refuses a page the view-only rule refuses (a browser) once a window is paired, and a window's key no longer turns typing
  on by itself (`keepsLastingBrowser`): pairing the window changes nothing about typing; a terminal's `web --typing on` lets the **window's** page type, and no browser's.
  The pairing dialog says so ("its page can't type into sessions unless typing is on").
- **I3, quiet time.** A decline, a sheet nobody answered (it ran out) and a declined Touch ID each start the key's quiet time (30 s, doubling to 600 s); while it lasts no new
  sheet is held and the act is refused with the wait. The app tells the node no when the Enclave's dialog is cancelled; Return is no button's default.
- **I4, the whole act or nothing.** The description is built through the same gate as the Touch ID card (`approvalGate`: arguments the kind doesn't take refused; the decisive part must
  fit whole in the dialog's room, else nothing is asked); only the context may be cut, and the sheet says so ("what the act does is shown whole"). The project line is the repository the node resolves.
- **I5, who serves the page.** Before one word is sent and before each proof, the app reads the socket's peer (`LOCAL_PEERTOKEN`) and requires it to **run the `server` code of a build the node's root-owned record names**
  (`NodePins.read`, the same record and parser the node's own checks use; `Platform.CodeIdentity.runs`) and hardened (`NodePeerRule.installed`), and that the process that **listens on the page's port is that same pid**
  (`Platform.TCP.listens`, libproc, no task port). A program that took the port or the socket is "not the node": nothing is loaded and no proof is signed. No certificate and no file the owner's processes can write is
  trusted. Without the record (a node not installed with `scripts/install-node-mac.sh`) the window says so and loads nothing. `VIBESWITCHER_HOME` is honoured in debug builds only.
- **I6, the signing keychain.** A short auto-lock is never removed (`security set-keychain-settings -l -t 60`): `setup-signing.sh` makes the keychain so, and the build scripts set it for an older keychain **right after the signing** (reading
  or setting a locked keychain's settings asks its password, so not before; the signing itself unlocks it), so a build stopped (SIGSTOP) or killed (SIGKILL: no exit hook) leaves the key usable for 60 s at most; the explicit lock
  after the last signing and the exit-hook lock stay. A compile longer than 60 s between an unlock and the signing can relock the keychain: the build then asks again.
- **Nits.** N1: the signature is verified against the held description first, so only the window's key can make the node read content again (the recompute can run git, still on the node's queue, 20 s per run);
  N2: `approval.pending` names the key id that asked each description and the app shows only its own; the sheet is not yet presented on the click (no `approval.describe`);
  N3: the sheet's project is the repository the node resolves; N5: git reads run with `GIT_NO_REPLACE_OBJECTS=1`; N6: the window's tier (a) acts do **not** honour `web_acts confirm` (a passkey per request): the window is the paired device, its tier (a) acts are as free as the terminal's; N7: `approval.give` stays a read (it settles a held act, not state of its own); N8: `kSecAttrAccessible` has no effect on a legacy login-keychain item, so "this device only" is not enforced for the software fallback key.
  N4 has no case here: `push` names a folder alone, no request id.
