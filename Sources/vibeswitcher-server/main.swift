// The node's server: the session host's server child (the engine plan's E1; the security architecture document's S2
// and S3). The host starts it from a sealed copy of its `--server` file, non-dumpable from its exec, with the app's
// connector; it serves the command line on `<root>/v2/server.sock` and reaches the host only through the connector.
import Foundation
import VibeCore
import VibeNode

// Its first statement, in every mode, before argv or the environment is read: every exception mask of its task and
// main thread cleared (the Mac; nothing on Linux), a failure ending it at once (the Mac spec's "Phase 1's steps 10 and
// 11", "The server child's first statement"; the keeper design's "The first statement"). Then, in the proof mode a
// checked node host starts it in (`--host-proof`): its registered ports taken and cleared, its environment and
// arguments checked, its proof sent and its host judged by the handout's own message (`ServerHandout`), which gives it
// its connector.
// A failed clear exits 71 (EX_OSERR), never 70, which the host reads as a stuck server (`ServerChild.stuckExit`).
// SIGPIPE settled before the proof mode, which may write its refusal.
if !Platform.ChildProof.clearExceptionPorts() { _exit(71) }
signal(SIGPIPE, SIG_IGN)
let arguments = ServerHandout.takeIfAsked(CommandLine.arguments)
// Then its first statements as before, in order, canonical (stage 2's S2-D1 and the bootstrap path cite this list):
// the image it was started from closed; hardened (non-dumpable from its exec already; kept for a build run from a
// readable file); a traced server exits 75 writing nothing (the host logs the exit); the connector, which arrives kept
// and so inheritable, marked close-on-exec (SIGPIPE settled above). None of them writes.
Platform.ProcessSelf.closeInheritedImage()
_ = Platform.ProcessSelf.harden()
if ServerStart.isTraced { _exit(75) }
ServerStart.markConnector(arguments)
ServerStart.run(arguments)
