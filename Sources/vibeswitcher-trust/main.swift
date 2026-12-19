import Foundation
import VibeNode

// `vibeswitcher-trust`: the Mac's root helper, the one program that changes this Mac's trust file (the two-node design,
// "The root helper"; `MacTrustHelper` is all of it). Published root-owned by the install's administrator step
// (scripts/node-pins-mac.sh --helper), run by the user through the one line `vibeswitcher nodes show` prints:
//
//     sudo -k '/Library/Application Support/VibeSwitcher/vibeswitcher-trust' --add '<node line>' --from N
//
// Its input is its arguments and sudo's SUDO_UID; it prints one line after the write and ends.

signal(SIGPIPE, SIG_IGN)

exit(MacTrustHelper.main(Array(CommandLine.arguments.dropFirst())))
