# v2 reads on, live: the checks at the sitting

The seamless design's slice 7 on linuxhost's endpoint, and the two-node design's "Reads with no terminal"
([seamless](../superpowers/specs/2026-12-01-v2-seamless-tailnet.md), [two nodes](../superpowers/specs/2026-12-01-v2-two-nodes.md)).
Filled in at the sitting, from the user's own devices, after the runbook's sitting 4
steps 1 to 4 (reads on). Each row's paste and what to expect are in the runbook's step 5, whole; the table says it in
short and holds what was seen.

**The sitting:** date ____ · `<the reads-on commit>` ____ · linuxhost's address `https://____:____/` ·
trust generation before ____ and after reads on ____.

The address is `https://<linuxhost's name>:<port>/`: the name is the last field of linuxhost's `node` line
(`vibeswitcher nodes show`), the port the one sitting 2's setup published (47832 unless linuxhost's Serve history held it).

## Reads with nothing typed

| # | Check | From | How | Expected | Seen (what the screen or terminal showed) | Pass |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | The Mac's Chrome reads | the Mac | open the address in Chrome | linuxhost's page with its sessions, live; a valid https padlock; nothing asks for a code, a login or a passkey | | |
| 2 | A phone of the login reads | your phone, Tailscale on | open the address in its browser | the same, nothing typed | | |

## Refused, each seen

| # | Check | From | How | Expected | Seen | Pass |
| --- | --- | --- | --- | --- | --- | --- |
| 3 | Linuxhost itself as the peer | linuxhost | the runbook's `curl … 'https://<linuxhost's name>:<port>/'` | a refusal: the endpoint closes it with no status, so `curl` shows Serve's own answer (write it here; not `200`; `000` is no connection and checks nothing): its own machine refused by its stable id | | |
| 4 | A tagged device | a device carrying an ACL tag | the same `curl`, or the address in its browser | refused | | |
| 5 | A blocked device | your phone, after `vibeswitcher readers close <its stable id>` on linuxhost | its open tab, then a reload | the tab stops at once; the reload is refused. After the `--unblock` line: reads again, nothing typed | | |
| 6 | Another login | a device of another Tailscale account (linuxhost shared to it) | the address in its browser | refused | | |
| 7 | Another website's Origin | the Mac | the runbook's WebSocket `curl` with `Origin: https://example.com` | a refusal, Serve's own answer (not `101`); with linuxhost's own Origin, `101` (only the Origin differs) | | |

## Holds across a reboot

| # | Check | From | How | Expected | Seen | Pass |
| --- | --- | --- | --- | --- | --- | --- |
| 8 | After a reboot of linuxhost, the phone reads again | your phone | `sudo systemctl reboot` on linuxhost; once it is back and its node runs, reload the phone's tab | it reads, nothing typed on the phone (before the node runs: the page says linuxhost's node isn't running) | | |

## Turn off, and reopening

Each Turn off row with the address open in the Mac's Chrome, watching a session whose line changes; each followed by
row 12 before the next.

| # | Check | From | How | Expected | Seen | Pass |
| --- | --- | --- | --- | --- | --- | --- |
| 9 | Turn off from a terminal closes an open tab's stream at once | the Mac | `ssh -t linuxhost '~/.vibeswitcher/v2/builds/current/bin/vibeswitcher readers off'` | the tab stops at once (reads off, or the stream closed); a reload is refused | | |
| 10 | Turn off from linuxhost's own page (the panel's button, once) | the Mac, through `ssh -L 47830:127.0.0.1:47830` | This node › Reading from your devices › Turn off, clicked twice | the other tab stops at once | | |
| 11 | Root's `--reads off` closes it | linuxhost | `sudo -k /usr/local/libexec/vibeswitcher-trust --reads off --from <generation> && vibeswitcher nodes reload` | the proposal shows `reads off` and the revocation's words; the tab stops once the reload lands | | |
| 12 | `--reads on` after it reopens | linuxhost | step 4's line with the generation `nodes reload` prints | after row 9's or 10's Turn off the proposal folds it (`<k>: reads off (turned off)`), after row 11's there is nothing to fold; the new file has `reads on`; the Mac and the phone read again, nothing typed | | |

## What was left as it was, and anything odd

(Undone after the checks: a tag put on a spare device, linuxhost's share to another account. Anything that didn't match
the expected column, with what it showed.)
