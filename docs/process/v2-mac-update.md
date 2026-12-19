# The Mac's update: one command, one approval, a switch when quiet (2026-12-05)

What changed, and the security argument for each relaxation. The user's words that set the priority: "we need to speed
up and improve the user experience for the vibeswitcher, from the installation to the usage". The three machines are
the user's, and openness is preferred for now; the switch still changes the code that holds the vault, so the one
approval stays real.

## What happened on 2026-12-05

Build e57d93a64 on top of 64903bd1a, on the Mac node:

1. `vibeswitcher update` refused: "on the Mac, run scripts/install-node-mac.sh for the new build". The user needed a
   600-character paste (install, accept the builds folder with the old build's command line, start, approve).
2. The install moved `builds/current` to the new build while the node still ran the old one, so the user's everyday
   `vibeswitcher` (the new build's) was refused by the running node: "voice: not the user's voice: it isn't the
   installed command line (its code isn't the build's)". Every command needed the old build's full path.
3. The install's change of `~/.vibeswitcher/v2/builds` raised a held-config card, which held the project's workers;
   accepted only from Terminal, twice (the builds folder's card, then the project's).
4. `start`/`switch` refused "no switch of builds while a worker or verifier runs" on a node that always has workers,
   with no way to say "switch when quiet".

## Now

```sh
vibeswitcher update            # the newest installable build, or: vibeswitcher update COMMIT [--within HOURS]
```

It names what macOS will ask for, once, before anything is asked (`MacInstall.asks`): your administrator password
(sudo, the install's one administrator step), Touch ID for the one approval, Touch ID again on the switch's Mac step
(the node's record key, read from your login keychain for the new build), and gh's token in your login keychain. Then:

1. `current`'s folder checked against root's list of what its install laid out (`BuildFiles`, below), then its
   checks before the build (`install-node-mac.sh --check-only`).
2. **The one approval** (`build.pending`, the Mac's dialog): switch the node to exactly COMMIT at its first quiet moment,
   within a window (6 h by default, `--within HOURS`, 24 h at most). Every lead is told now, to hold off starting new
   workers.
3. The install, in this terminal (`current`'s install-node-mac.sh under `env -i`, `--no-checkout`). Its one
   administrator step (sudo) writes the node's record of the build's code and, beside it, root's list of the build's
   files (`node-<uid>.files/<COMMIT>`: each file the install laid out, with its sha256).
4. **The install recorded as the node's own act** (`build.installed`, bound to the approval): when the build's folder is
   exactly root's list, the builds folder's change is sealed in your home's record and in each project's, so no card is
   held and no project's workers stop. Anything else (no list, a file added, missing or changed) holds it as before.
5. The new build's own command line takes over (only it can hand its image the node's record key): it holds the record
   key's offer (Touch ID) and waits for a moment no worker or verifier runs, then switches (`build.switch`, bound to the
   approval: no second dialog), and accepts the node's unit (`build.seal`, bound too). Closing the window doesn't end
   the wait, nor does the node not answering for up to a minute (its server restarting); the page shows where it is.
   Nothing else switches, so the node keeps the approving command line's process (pid and start) with the approval:
   once it is gone before the handover (the install failed, Deny at the record key's dialog, Ctrl-C, a logout or a
   reboot), the node ends the approval as failed, shows so and tells every lead to start workers again, at its next
   look (each housekeeping, each status).
   Run `vibeswitcher update` again to switch: with the build installed already it asks only the switch.
6. Every lead is told when it switches now, and the new build's server tells them it switched; the page's Updates shows
   "a newer build", "installed, switching when quiet" (with what it waits on), "switched".

`vibeswitcher switch --when-quiet COMMIT [--within HOURS]` is the same approval and wait for a build already installed.

The first update **to** this build is from a build without it (its command line refuses `update` on the Mac, and its
install-node-mac.sh has no `--no-checkout`): that one hop goes the old way once, with the paste the lead hands over
for it (its last copy: `git show e57d93a64:docs/process/v2-retire-v1.md`, section 3); every update after is the one command.
That hop's build has no root list of its files (its installer wrote none), so the first `vibeswitcher update` from it
runs its install-node-mac.sh on the trust that build had before this change: the builds folder must be the one you last
accepted (any change to it since, a file swapped in place included, changes its listing's change times, which no
process can set back, and is held). That lasts one hop forward: the build it installs has its list. It applies to every update attempt from that listless
build, and again whenever it is `current` once more (a rollback to it), until `--keep` drops its row from the record.

## The choices, and why

**Between install and switch** (failure 2): the running node takes the command line of any build the node's root-owned
record pins (`NodePins`, written by the install's administrator step), for every kind, as it takes its own; a switch
from another build's command line is still only to that build's own commit. The other choice, `current` moving only at
the switch, was rejected: install-node-mac.sh's chain of trust runs the next install only as
`<builds>/current/Resources/install-node-mac.sh`, checked against the commit `current` names, and the install's record
(`SwitchSealCheck`) checks that `current` names the commit installed; on the Mac the switch must be run by the target's
own command line anyway (the record key). Moving `current` at the switch would break the first and need a second path
for the second.

## What a session on the Mac could and couldn't do with each relaxation

A session here is an agent's process on the Mac, under the user's uid, able to write the user's files (the builds
folder included) and, by the voice's own record (`ApprovalVoice`, K-ESC-1 to 3), able to escape into Terminal; what it
can't do is write root's files, pass macOS's Touch ID dialog, or read the login keychain without the user's dialog.

### (b) Another pinned build's command line, for every kind

- **Could**: run a pinned build's `vibeswitcher` (the new one before the switch, or an older one still in the record)
  and send what the current build's command line could send. The voice's other lines all still run for it (uid, Hardened
  Runtime, ancestry, terminal, coalition), and every state change still goes to the Touch ID dialog with its card.
- **Couldn't**: add a build to the record (root's file, written by sudo); be taken with a command line the record doesn't
  pin; switch to any commit but the pinned build's own; skip the dialog for a state change.
- **Why it is safe**: every pinned build is one the user installed, by sudo, from a commit the installer verified. A session
  gained nothing it lacked: it could always run the current build's command line under the same lines. The server checks
  each request's arguments by its own table, so an older command line can only send what this server takes.

### (c) The node's own install recorded, not held

- **Could**: with the pending approval's id (readable in the root's `pending-switch.json` and in the waiting command
  line's starting environment, so no secret) and an escape into Terminal, send `build.installed` for the approved
  commit before the user's command line does.
- **Couldn't**: seal anything but `~/.vibeswitcher/v2/builds`; seal it without an open approval (asked at the Touch ID
  dialog) or after its window; seal a folder whose state before the install isn't the one the user last accepted; seal
  a change at the builds folder's top level beyond the approved commit's folder, its `installs` line, `current`, and the
  LaunchAgent the install writes beside them (`dev.vibeswitcher.node.plist`, taken only when it is byte for byte what
  `vibeswitcher agent-plist` makes for that commit: an edited one holds); seal a commit's folder that isn't exactly root's
  list of what its install laid out (`BuildFiles`: every file, `bin/`, `build-info` and `Resources/**`, with its sha256,
  written by the install's administrator step as root from the hashes the install computed before the password was
  asked, never by listing the folder; a file swapped while the password was asked, added, or missing, and nothing is
  sealed). The review of 2026-12-05 (I2) found the seal had covered whatever was inside the commit's folder, so the next
  install's script swapped there would have been sealed with no card; now it can't be. And a folder sealed so still can't
  run as the node: the host hands over only to an image whose code the root-owned record pins, and the record key goes only
  to that image (`MacRecordKey`); `vibeswitcher update` runs `current`'s install-node-mac.sh only when `current`'s folder is
  exactly root's list (or, for the one build installed before lists, the builds folder is the one the user accepted).
- **What it doesn't cover**: what the install hands root is what a process of the user's computed (the build's scratch
  and checkout are the user's; review P1, from before this change): root's list closes the window from the password's
  prompt on, not a race during the build itself. And `update` reads `current`'s script after its check: a session that
  swaps it in that moment changes the builds folder's listing, which the next check holds, but the one run has gone.
- **Why it is safe**: the card it replaces was a rubber stamp of the same change (the user accepted "the builds folder
  changed" right after running the install); the checks above are what the user would have had to check, done by code
  against root's own record of the build. The install is recorded (the server's journal, the `build.installed` row), not hidden.

### (d) A switch approved once, made later

- **Could**: with the approval's id and an escape into Terminal, run the target's command line and make the approved switch
  at a quiet moment, before the waiting command line does.
- **Couldn't**: forge an approval: the record the next server reads (`<root>/pending-switch.json`) is the user's file,
  so a session can write one, but a record read from it binds nothing, shows nothing and tells no lead until the
  vault's record of the user's requests vouches for it (`build.pending` under its action id, the digest of exactly its
  commit and window, the window counted from the vault's own time); one it doesn't vouch for is dropped with its file.
  Nor reopen an approval that ended: each end (the user's cancel, its replacement by another approval, the switch it
  made, a handover that failed, its window's end) is recorded in the vault under its action id, the cancel and the
  replacement before their reply (not recorded, not done), and a record read from the file takes its phase from there,
  whatever the file says (the review's I1: before, a cancelled or used approval rewritten to `installed` and the server
  restarted was open again within its window). The approval's id is no secret (it is in that file too): what binds is
  the vault's record, not the id.
  Nor keep one open by hiding its record (the re-review of round 2: the file moved aside and the server child killed
  before the end, so no server held it when the user cancelled or approved another): what is open is the vault's to
  say. The user's cancel and every new approval end each approval the vault holds open, whether or not a server holds
  its record; a server's start ends each one the vault holds open that its own vouched record doesn't name (and tells
  the leads); and a handover's use is recorded in the vault before the handover is asked (not recorded, none asked), so
  the approval switches nothing again, whatever the file says after (a used one reads back as switching: its switch is
  refused, the new build's start or the file's switched or failed says how it went).
  Nor slip a step in between a check and its act (the re-review of round 3's N1: a cancel answered "cancelled" while a
  switch under the approval was in flight, its check passed, and the switch then handed over): every step under an
  approval is judged by the vault at the instant it acts, against what the vault holds then, never by a check the
  server made earlier (`LeadVaultV2.Pending`). The handover's use is one compare-and-set there: the approval open (its
  record's arguments, not refused, no end, no use, inside its window by the vault's clock), then recorded as used, in
  one act under the vault's lock; refused or not answered, no handover is asked. The install's record and the seal
  after the switch are judged there too (open; used and ended by nothing but its switch). An end is refused once the
  use is recorded, except the two a use may have (switched, failed). So a cancel or a replacement and a use are one
  order, the first recorded wins: a cancel first, and the switch in flight is refused at its use; the use first, and
  the cancel is refused saying the switch was asked already ("if it doesn't complete, nothing switches again under
  it"), as is a new approval, so the user never hears "cancelled" of a switch that goes on. An approval switches once:
  a handover asked and not completed ends it as failed, and every lead is told. The vault's record of an approval's
  end and use is written only through those checked requests: a plain record of either kind is refused.
  Nor switch to another commit (the approval is bound to exactly one; another needs its own, at the dialog);
  switch after the window (24 h at most, set at the approval and shown on its card) or after the user cancelled it;
  switch while a worker or verifier runs (the server and the host both refuse it); hand the new image the record key (the
  target build's own command line holds the offer, published to the pinned image only); approve anything else under it.
- **Why it is safe**: the user approved that switch, of that build, in that window, at the Mac's own dialog; what a
  session can do is make it happen as approved. The leads are told before (to pause their starts) and after; a handover
  that doesn't complete (the node back on the build before, or no new start by the window's end and the handover's
  longest wait after it) ends the pending switch and tells them to start workers again, as does the approving command
  line's end before a handover. That process is only a liveness hint, never a vouch: a session that rewrites it in the
  file (to a process of its own) can only keep a switch shown, and the leads holding off, until the window ends, as
  before; it can't open, extend or move an approval.
- **What it costs**: on the Mac the waiting command line holds the record key's offer (read at its Touch ID, before the
  wait) for up to the window, in a process of the user's that no other process can steer (Hardened Runtime) and that
  publishes the key to the pinned image's handover alone; meanwhile another command that needs the handover's route
  is told it is in use. Taking the offer only at the quiet moment would ask Touch ID then, when the user may be away,
  which is what "switches by itself" removes; the window bounds how long it is held.

## Root's list of a build's files: the first real run (at the user's keyboard)

No test here runs the real `sudo` write (the tests run the administrator's program as the user, in a scratch folder).
The first `vibeswitcher update` from a build that has this change, at the keyboard:

1. Before the password, the step prints `will write /Library/Application Support/VibeSwitcher/node-<uid>.files/<COMMIT>
   (root:wheel 0644), the list of its N files, before the record:` and the list (N is 18 at this commit: 5 programs, build-info,
   the 2 scripts, 3 libraries, 7 `vs-*` wrappers).
2. After the password it prints `node-pins-mac: written …/node-<uid>.files/<COMMIT>`, then `written …/node-<uid>.pins`.
3. Compare `ls -le "/Library/Application Support/VibeSwitcher/node-$(id -u).files"` (root wheel, `drwxr-xr-x`, the file
   `-rw-r--r--`, no `+`) and the list's lines with `shasum -a 256` of the same paths under `~/.vibeswitcher/v2/builds/<COMMIT>`.
4. The update prints no `the build isn't what its install laid out: …` line (with `--long` it says `accepted with this
   code: ~/.vibeswitcher/v2/builds`) and no held card appears on the page; if it does print one, that line names the
   file, and the builds folder's card shows once as before.
5. The next `vibeswitcher update` prints no "installed before root kept a list" line: `current` is checked against its list.
