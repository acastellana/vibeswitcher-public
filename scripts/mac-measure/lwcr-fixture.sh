#!/bin/bash
# PrintFixtures.usersNodeJobAfterLogin20261210's lines, made from a capture of `launchctl print
# gui/<uid>/dev.vibeswitcher.node` (read only; the node's job as start bootstrapped it, running, `start --at-login`'s
# plist): the account's home becomes {HOME}, the launchd socket's name XXXXXXXXXX, and the two things a job launchd
# loaded at a login adds (the node's job wasn't in that state when captured): the `LWCR = { … }` block right before
# `domain` (line 33 in the user's refusal, 2026-12-10) and `managed LWCR | has LWCR` after the job's own flags. Both
# in the shape launchd printed for three other agents it loaded at a login (2026-12-10, macOS 27.2; shape only, none of
# their values): `reqs` holding the signing identifier and validation category (an ad-hoc signed program has no team
# identifier), then `vers`, `comp`, `ccat`. The node's own values: its host's signing identifier (`codesign -d`, build
# af00cf5c); the numbers are placeholders.
#
#   bash scripts/mac-measure/lwcr-fixture.sh CAPTURE HOME   prints the Swift literal's lines (8 spaces in, tabs as \t)
set -euo pipefail
capture=${1:?usage: lwcr-fixture.sh CAPTURE HOME}
home=${2:?usage: lwcr-fixture.sh CAPTURE HOME}
# awk -v takes no newline: the block's lines go as escapes (\t, \n), which -v expands.
block='\tLWCR = {\n\t\t"reqs" => {\n\t\t\t"signing-identifier" => "vibeswitcher-host-55554944f8b3ce1b7566303d8392fa1a13beab4b"\n\t\t\t"validation-category" => 0\n\t\t}\n\t\t"vers" => 1\n\t\t"comp" => 1\n\t\t"ccat" => 0\n\t}\n'
awk -v home="$home" -v block="$block" '
    { gsub(home, "{HOME}") }
    /^\t\tSSH_AUTH_SOCK => / { sub(/launchd\.[A-Za-z0-9]+\//, "launchd.XXXXXXXXXX/") }
    /^\tdomain = / { printf "%s\n", block }
    /^\tproperties = / { $0 = $0 " | managed LWCR | has LWCR" }
    { print }
' "$capture" | sed -e 's/\t/\\t/g' -e 's/^/        /' -e 's/^ *$/        /'
