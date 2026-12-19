# The Mac login's keyboard sitting: one runbook

The live measurements the [Mac login design](../superpowers/specs/2026-12-03-v2-mac-login.md#measured-at-the-keyboard-before-building)
and its security review leave open (K-LA-8 to K-LA-18), and the three the lead added on 2026-12-03: a same-named
Keychain item earlier in the search list (K-LA-19) and a bootstrap port that isn't launchd's (K-LA-20), both on the Mac
switch-on list, and the budget item's compare-and-swap (K-LA-21), from the budget slice's audit. One sitting with you
at the keyboard, **about 40 minutes**, in **three pastes**: one in this login, one after a log out and in, one after a
restart. Nothing here has been run for real: an agent may only dry-run these scripts (below).

**Where.** A **Terminal.app** window, in the clone that holds branch `v2-mac-login-measure` (the lead gives its path:
`cd` there first). Each script is `scripts/mac-measure/t4-*.sh`, on `scripts/mac-measure/lib.sh`.

**How each script goes.**

- It refuses to run without a terminal, or from an agent's process.
- It first prints **YOU WILL SEE [name]: …** for every dialog, prompt, lock, sleep or logout it will cause, then waits
  for you to type **`go`** and Return; anything else stops it, nothing done. It raises nothing it didn't name.
- Later steps wait for Return, or ask a question: type one line (never a password there).
- It ends with one line, **`RESULT K-LA-n: PASS|FAIL|RECORDED …`** (or `STOPPED …`), appended to
  `.build/mac-measure-records/t4-sitting.txt`; its full record is `.build/mac-measure-records/<script>.txt`. Most
  FAILs are branches the design already answers (polling instead of a notice, a fresh child for the proving read, …):
  recorded, and the paste goes on. A **FAIL of K-LA-13 or K-LA-17**, or any `STOPPED`, ends the script with status 1
  and the paste stops there (F4: the build stops): **tell the lead**.
- **Once paste 1's two installs have run, a stop anywhere still ends with the two removes** (else a login-worded
  dialog comes at every later login): `bash scripts/mac-measure/t4-login.sh remove; bash scripts/mac-measure/t4-identity.sh remove`.
- It cleans up: its jobs booted out (a job that asks only once its dialog has ended: never killed inside one), its
  scratch keychains deleted. Two scripts leave agents for the logout and the restart on purpose (`install`), removed
  in paste 3.

**While a dialog is up, answer the dialog, not Terminal.** Every LocalAuthentication dialog ends by itself within 60 s.
The Keychain ones (t4-keychain, t4-cas, t4-searchlist, t4-allow, t4-two) **ignore Ctrl-C** (and a closed window's hangup): no keychain call is ever
interrupted, timed out or killed (a killed probe crashed securityd on 2026-11-26); each call ends by itself. Every
keychain they touch is a scratch keychain file of their own run (`scripts/lib/scratch-keychain.sh`: never locks, its
own scratch HOME, deleted at the end); none touches your login keychain's items, and none makes an access-list call.

## The measurements

| K-LA | What it decides in the design | Script | What you see and do | Time | Part |
| --- | --- | --- | --- | --- | --- |
| **K-LA-21** the budget's compare-and-swap | whether T4d's real key store spends the budget by `SecItemUpdate` matched on the old value (data or the generic attribute), atomic and no-UI | `t4-cas.sh` | nothing on screen | 1 min | A |
| **K-LA-19** a same-named item earlier in the search list | switch-on: whether `nodeRecord` must name the login keychain (a read with no keychain named takes the list's first match; a program reorders the list with no prompt) | `t4-searchlist.sh` | nothing on screen (your search list is only read) | 1 min | A |
| **K-LA-20** a bootstrap port not launchd's | switch-on: whether the pinned CLI's lookups (the dialog's answer, the Keychain) go to whoever spawned it | `t4-bootstrap.sh` | nothing on screen | 15 s | A |
| **K-LA-17** the budget item | T4d's budget: its stated limit (what program B can read, change, delete; whether a file rollback works); gates the build (F4). Step (c), the access-list call, is **not run**: taken as possible (N4 (b)). Step (d), a scratch keychain file put back under securityd, is its **last** step, the one like 2026-11-26's | `t4-keychain.sh` | nothing on screen; if anything appears, Cancel and say so; before (d), what to do if your login keychain locks | 1 min | A |
| **K-LA-18** provisioning's proof | T4d's wiring: whether the proving no-UI read after a one-time "Allow" can run in the typed start's own process, or must run in a fresh child | `t4-allow.sh` | one Keychain prompt: type the scratch keychain's throwaway password it prints, click **Allow** (not Always Allow) | 1 min | A |
| **K-LA-8** the words | T4e: the login and unlock reasons' final words (`MacLoginWordsTests`), from what you saw; the title recorded, never relied on (N3) | `t4-words.sh` | two dialogs from programs named `vibeswitcher`: screenshot each (⌘⇧4, Space, click), type the words, Cancel | 3 min | A |
| **K-LA-15** a real Escape | switch-on (T4f): Escape reads as declined | `t4-escape.sh` | one dialog: press **Escape** | 1 min | A |
| **K-LA-16** the password route | switch-on (T4f): K-LA-3's route recorded; U3 stands | `t4-route.sh` | a question (password, finger, unknown); a dialog only if you work with the lid closed | 1–2 min | A |
| **K-LA-14** two dialogs | switch-on (T4f): what the words or the notice tell you that you may see | `t4-two.sh` | two dialogs at once, then a Keychain prompt with a dialog over it: Cancel the dialogs, **Deny** the prompt | 4 min | A |
| **K-LA-11** while locked | T4a: the notice's text only (no grant while locked either way) | `t4-locked.sh` | **lock** the screen (⌃⌘Q), wait 20 s, unlock with Touch ID; Cancel any dialog | 2 min | A |
| **K-LA-12** the unlock signal | T4b: notification or polling; the grace-period rule; whether Q3 can be met at all | `t4-unlock.sh` | **lock** and unlock; dismiss the screen saver within your grace period; the Watch if you have one; wait | 4 min | A |
| **K-LA-13** the login identity | T4a/T4d: the login window's identity (boot session, asid, utmpx); a FAIL stops the build and comes back to you (F4) | `t4-identity.sh install`, then `record` twice, then `remove` | part A: **sleep** the Mac and wake it; move the clock an hour and back (System Settings may ask your password there); then the logout and the restart | 5 min + B + C | A, B, C |
| **K-LA-9** at a real login | T4a: whether a kickstarted second agent is the shape; the grant's 30 s and the login window (U4: five minutes, set from these times plus margin) | `t4-login.sh install`, then `record` | install: nothing; after the **log out and in**: a dialog by itself, touch Touch ID | 1 min + B | A, B |
| **K-LA-10** after a restart | as K-LA-9, with the FileVault unlock as the login | `t4-login.sh record` (it tells K-LA-10 by the boot session) | after the **restart**: the same dialog, touch Touch ID | C | C |

K-LA-8 to K-LA-13, K-LA-17, K-LA-18 and K-LA-21 gate the build; K-LA-14 to K-LA-16, K-LA-19 and K-LA-20 gate the
switch-on. The one logout and the one restart carry K-LA-9, K-LA-10 and K-LA-13's parts B and C together.

## Paste 1: in this login (about 27 minutes)

The quiet ones first (t4-keychain last of them: its step (d) is the one like 2026-11-26's), then the dialogs, then the
locks, then the sleep and the clock, then the two installs. Each asks for `go` before it does anything.

**If your login keychain locks** at any point (a password prompt from the system, or Keychain Access showing "login"
locked): unlock it in Keychain Access (File › Unlock Keychain "login") with your login password. Nothing of the node
is running. Don't press Ctrl-C or close the window while a keychain script runs: nothing is killed or timed out.

```
bash scripts/mac-measure/t4-cas.sh && bash scripts/mac-measure/t4-searchlist.sh && bash scripts/mac-measure/t4-bootstrap.sh && bash scripts/mac-measure/t4-keychain.sh && bash scripts/mac-measure/t4-allow.sh && bash scripts/mac-measure/t4-words.sh && bash scripts/mac-measure/t4-escape.sh && bash scripts/mac-measure/t4-route.sh && bash scripts/mac-measure/t4-two.sh && bash scripts/mac-measure/t4-locked.sh && bash scripts/mac-measure/t4-unlock.sh && bash scripts/mac-measure/t4-identity.sh install && bash scripts/mac-measure/t4-login.sh install
```

Then Apple menu › **Log Out**, and log in.

## Paste 2: after the log out and in (about 5 minutes)

A dialog comes by itself within a few seconds of the desktop: **touch Touch ID**. Then, in Terminal.app, in the clone:

```
bash scripts/mac-measure/t4-login.sh record && bash scripts/mac-measure/t4-identity.sh record
```

Then Apple menu › **Restart**; unlock FileVault and log in.

## Paste 3: after the restart (about 8 minutes)

The same dialog: **touch Touch ID**. Then, in Terminal.app, in the clone (the removes run whatever the records say):

```
bash scripts/mac-measure/t4-login.sh record && bash scripts/mac-measure/t4-identity.sh record; bash scripts/mac-measure/t4-login.sh remove; bash scripts/mac-measure/t4-identity.sh remove; cat .build/mac-measure-records/t4-sitting.txt
```

Hand the lead `.build/mac-measure-records/` (the sitting's lines and each script's record; your account's name and home
are taken out). Results go to `docs/process/v2-mac-measurements.md`.

## What each runs on your Mac

Every script first builds its probes from this clone into its scratch folder (`swiftc`, `clang`; ad hoc signed by the
linker, nothing installed); t4-identity and t4-login build into `.build/mac-measure-t4/` of the clone instead, since
their agents run after the logout. Each scratch keychain is made by `security create-keychain -p <random>` and
`set-keychain-settings` on a scratch HOME, unlocked by its password before each `security` call, and deleted by
`security delete-keychain` at the end (`scripts/lib/scratch-keychain.sh`).

| Script | Live commands, beyond the build | Prompts you see |
| --- | --- | --- |
| `t4-keychain.sh` | 2 scratch keychains; the probe (programs A and B), all no-UI: A `add`, `read`, `update`; B `read`, `update`, `delete`; A `add` in each keychain; A `read` of each by explicit list; then, last, (d): what to do if the login keychain locks, a Return, A `delete`, `add`; `cp -p` of the keychain file aside; A `update`; the copy put back by `cp -p` beside the file and `mv -f` over it; A `read` | none expected |
| `t4-cas.sh` | 1 scratch keychain; per match (data, generic): A `delete`, `add`, `cas` with a stale value; 10 rounds of 4 racers (`kc-a race`, released by a file) then A `read` | none expected |
| `t4-searchlist.sh` | `security list-keychains -d user` (yours, read only); 2 scratch keychains, A `add` in each; on the first's scratch HOME only (HOME and CFFIXED_USER_HOME): `security list-keychains -d user`, checked to name only scratch files, then `security list-keychains -d user -s <second> <first>` (the one line KeychainCallLint allows to set a search list), then read back and checked again; A `read-list` on that HOME; A `read` by explicit list | none expected |
| `t4-bootstrap.sh` | `bport control`, `bport parent 5` (a child spawned with the parent's port as its bootstrap port; it looks up `com.apple.SecurityServer` once) | none |
| `t4-allow.sh` | 1 scratch keychain; B `add`; A `ask` (the one read with the UI allowed, then a no-UI read in the same process); A `read` (a fresh process) | one Keychain prompt for the scratch keychain: its throwaway password (a scratch file's, never your Mac's), **Allow** |
| `t4-words.sh` | `launchctl bootstrap gui/<uid>` and `kickstart` of 2 scratch jobs (`dev.vibeswitcher.measure.t4-words.<pid>`, `….t4-look.<pid>`), each `vibeswitcher ask "<login words>" 60`; `launchctl bootout` of each once its ask ended | 2 LocalAuthentication dialogs |
| `t4-escape.sh` | 1 scratch job, `vibeswitcher ask "<login words>" 60`; bootout after | 1 dialog |
| `t4-route.sh` | only if you say lid closed: 1 scratch job asking; bootout after | 1 dialog, or none |
| `t4-two.sh` | 1 scratch keychain, B `add`; 2 scratch jobs asking; A `ask` (UI allowed) in the background; a third scratch job asking; waits for the A `ask` to end (never killed; on a stop too, before the keychain is deleted) | 3 dialogs, 1 Keychain prompt (Deny) |
| `t4-locked.sh` | scratch job `lockwatch watch`; once it reads locked, a scratch job asking; bootout of both after | possibly 1 dialog (over the lock screen or after) |
| `t4-unlock.sh` | scratch job `lockwatch watch`; `open -a ScreenSaverEngine` (skipped when your screen saver asks for the password immediately); `lockwatch post` (one fake `com.apple.screenIsUnlocked`); bootout after | the screen saver |
| `t4-identity.sh install` | writes `~/Library/LaunchAgents/dev.vibeswitcher.measure.t4-identity.plist` (RunAtLoad, `idfacts agent`); `launchctl bootstrap` it; `kickstart` it 3 times (after a restart of the job, the sleep, the clock change) | macOS's "background item added" notice, perhaps |
| `t4-identity.sh record` | reads its log | none |
| `t4-identity.sh remove` | `launchctl bootout gui/<uid>/dev.vibeswitcher.measure.t4-identity`; deletes that plist | none |
| `t4-login.sh install` | writes `~/Library/LaunchAgents/dev.vibeswitcher.measure.t4-host.plist` (RunAtLoad, `host.sh`: `idfacts host`, then `launchctl kickstart` of the ask job, every 2 s up to 15 times) and `….t4-ask.plist` (no RunAtLoad, `ask.sh`: `vibeswitcher ask "<login words>" 60`); loads nothing now | the notice, perhaps; at the next login and after the restart, 1 dialog |
| `t4-login.sh record` | reads its log | none |
| `t4-login.sh remove` | `launchctl bootout` of both (the ask job only once its ask ended); deletes the two plists | none |

## If something stops

A stopped script says why and prints `RESULT K-LA-n: STOPPED …`; its scratch folder, jobs and keychains are cleaned up
as on a normal end. A job left loaded is named with its `launchctl bootout gui/<uid>/<label>` line. The agents of
t4-identity and t4-login stay until their `remove`: `bash scripts/mac-measure/t4-login.sh remove`,
`bash scripts/mac-measure/t4-identity.sh remove`.

## Checked before it was handed over (by an agent, nothing shown)

`MacLoginMeasureScriptTests` (Tests/Tools/test-t4-measure.sh) runs every script in its dry-run mode on a scratch HOME:
each refuses without a terminal and without the typed `go`, a real run refuses from an agent's process or with no
terminal, every dialog is named before the step that raises it, each prints exactly one result line (also in the
sitting's record), the Keychain ones name only their scratch keychain files and ignore Ctrl-C before a keychain call,
no t4 file kills, times out or touches an access list, and the probes build. No script has been run for real.
