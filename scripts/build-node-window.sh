#!/bin/bash
# Builds build/Vibe Node.app, the node's page in its own window (docs/superpowers/specs/2026-12-08-v2-mac-window.md), signed with
# the project's local identity (scripts/setup-signing.sh) when it exists, else ad hoc. A bundle of its own: id
# dev.vibeswitcher.node-window, name Vibe Node. It shares nothing with the old VibeSwitcher app in /Applications, which this script
# never reads or writes.
#
#   scripts/build-node-window.sh              build only
#   (either way it ends by printing the one `vibeswitcher set window_app CDHASH` command that lets the node pair this build)
#   scripts/build-node-window.sh --install    also copy it to ~/Applications/Vibe Node.app (the owner's own folder: no administrator
#                                             step). It never launches the app: open it yourself (Finder, Spotlight, the Dock).
#
# The signing keychain is locked again the moment the last codesign is done (its key is usable by any process that runs
# /usr/bin/codesign while it is unlocked), so each build asks for its password: macOS asks at the first codesign. The keychain
# search list is handled as build-app.sh handles it (the block is read from there, so there is one copy).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib/scratch.sh
source scripts/lib/swift-jobs.sh
# The keychain search list block, the one copy, build-app.sh's (read_search_list, restore_search_list, ...).
# Evaluated rather than `source <(...)`: macOS's /bin/bash 3.2 reads nothing from a process substitution.
keychain_lib="$(sed -n '/^# --- The keychain search list/,/^# --- end of the keychain search list ---/p' scripts/build-app.sh)"
[[ -n "$keychain_lib" ]] || { echo "Couldn't read the keychain search list helpers from scripts/build-app.sh." >&2; exit 1; }
eval "$keychain_lib"
declare -F read_search_list > /dev/null || { echo "scripts/build-app.sh didn't define read_search_list." >&2; exit 1; }

INSTALL=0
[[ "${1:-}" == "--install" ]] && INSTALL=1

SIGNING_DIR="$HOME/.vibeswitcher/signing"
if [[ -f "$SIGNING_DIR/password" ]]; then
    echo "The signing keychain's password is saved in $SIGNING_DIR/password: run ./scripts/setup-signing.sh in Terminal to replace it." >&2
    exit 1
fi

scratch_tmpdir vs-build-node-window
Resources/bin/vs-heavy --as scripts/build-node-window.sh bash -c 'heavy_swift build -c release --product vibe-node-window'
BIN="$(swift build $(swiftpm_options) -c release --show-bin-path | tail -n 1)"
APP="build/Vibe Node.app"

[[ -n "$APP" && "$APP" == build/*.app ]] || { echo "Refusing to clear unexpected APP path: $APP" >&2; exit 1; }
rm -rf -- "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/vibe-node-window" "$APP/Contents/MacOS/vibe-node-window"
cp Resources/NodeWindow-Info.plist "$APP/Contents/Info.plist"
COMMIT="$(git rev-parse --verify --quiet 'HEAD^{commit}' || true)"
[[ -z "$COMMIT" ]] || /usr/libexec/PlistBuddy -c "Add :VSSourceCommit string $COMMIT" "$APP/Contents/Info.plist"

if [[ -f "$SIGNING_DIR/vibeswitcher.keychain-db" ]]; then
    KEYCHAIN="$SIGNING_DIR/vibeswitcher.keychain-db"
    HASH="$(security find-identity -p codesigning "$KEYCHAIN" | awk '/VibeSwitcher Local Signing/ {print $2; exit}')"
    if [[ -z "$HASH" || ! "$HASH" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo "No 'VibeSwitcher Local Signing' identity found in $KEYCHAIN: run ./scripts/setup-signing.sh in Terminal." >&2
        exit 1
    fi
    IDENTITY=(--sign "$HASH" --keychain "$KEYCHAIN")
    echo "Signing with the local identity: macOS asks for the signing keychain's password if it is locked."
else
    IDENTITY=(--sign -)
    echo "No local signing identity (scripts/setup-signing.sh): signing ad hoc, so a rebuilt app's keychain items ask you again."
fi
sign() {
    codesign --force --options runtime "${IDENTITY[@]}" "$APP"
}
# The keychain locks itself 60 s after its last use, whatever becomes of this script: SIGSTOP and SIGKILL run no exit hook, so a build stopped
# between its unlock and its lock would otherwise leave the signing key usable by any process running /usr/bin/codesign. setup-signing.sh
# makes the keychain so and nothing here removes it; one made before that is set right after the signing (which unlocked it: reading
# or setting a locked keychain's settings asks for its password, so not before; and sign() stays alone for Tests/SecurityAudit). A keychain unlocked ahead of a long compile may relock
# before the codesign: the build then asks again, as the message below says.
set_short_autolock() {
    [[ -n "${KEYCHAIN:-}" ]] || return 0
    security show-keychain-info "$KEYCHAIN" 2>&1 | grep -E 'timeout=60s$' >/dev/null || security set-keychain-settings -l -t 60 "$KEYCHAIN"
}
# Locked on every way out (error, Ctrl-C included), not only after the last codesign: an unlocked signing keychain lets a session sign as this app.
lock_signing_keychain_on_exit() {
    [[ -z "${KEYCHAIN:-}" ]] || security lock-keychain "$KEYCHAIN" >/dev/null 2>&1 || true
}
if [[ -n "${KEYCHAIN:-}" ]]; then
    read_search_list
    on_exit restore_search_list_on_exit
    on_exit lock_signing_keychain_on_exit
    search_list_to_restore
    SEARCH_LIST_CHANGED=1
    security list-keychains -d user -s "${RESTORE_LIST[@]}" "$KEYCHAIN"
    sign
    set_short_autolock
    restore_search_list
else
    sign
fi
# Locked again, whatever the signing keychain's state was: while it is unlocked a session can sign its own binary as this app.
if [[ -n "${KEYCHAIN:-}" ]]; then
    if security lock-keychain "$KEYCHAIN"; then
        echo "The signing keychain is locked again; the next build asks for its password."
    else
        echo "Couldn't lock the signing keychain ($KEYCHAIN): lock it with security lock-keychain before anything else runs." >&2
    fi
fi
codesign --verify --strict "$APP"
echo "Built $APP"
# The node pairs only the app whose code hash its owner named: this build's, which changes at every build. The command is the owner's to
# run (it asks Touch ID like any change of a rule); until it is run, or after a rebuild, the node refuses to pair this app.
CDHASH="$(codesign -dvvv "$APP" 2>&1 | sed -n 's/^CDHash=//p' | head -n 1)"
[[ "$CDHASH" =~ ^[0-9a-f]{40}$ ]] || { echo "Couldn't read the app's code hash from its signature." >&2; exit 1; }

if [[ "$INSTALL" == 1 ]]; then
    mkdir -p "$HOME/Applications"
    # Replaces the previous copy of this app alone (never the old VibeSwitcher app), by moving it aside first.
    [[ ! -e "$HOME/Applications/Vibe Node.app" ]] || mv "$HOME/Applications/Vibe Node.app" "$tool_scratch/previous-Vibe-Node.app"
    cp -R "$APP" "$HOME/Applications/Vibe Node.app"
    echo "Installed ~/Applications/Vibe Node.app. Open it from there; if it was already open, quit it first."
fi
echo
echo "To let this build pair with your node, run this once in a terminal (it asks your fingerprint); every rebuild needs it again:"
echo
echo "    vibeswitcher set window_app $CDHASH"
