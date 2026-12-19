import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The server's judge of the host that handed it its connector (the Mac spec's "Phase 1's steps 10 and 11", "The
/// server's check of its host"), as rules: the handout's sender (its audit trailer's pid) must be this server's parent,
/// and for a node server the kernel's record of it this server's own row's host, hardened. The record is injected and
/// the code as the kernel would report it; the real tokens and records are `ServerChildProofTests`' (VibeHostTests).
struct ServerHandoutTests {
    let mine = NodePins.Build(commit: "c0ffee0", host: Data(repeating: 0x11, count: 20), server: Data(repeating: 0x12, count: 20), cli: Data(repeating: 0x13, count: 20))
    let theirs = NodePins.Build(commit: "deadbee", host: Data(repeating: 0x21, count: 20), server: Data(repeating: 0x22, count: 20), cli: Data(repeating: 0x23, count: 20))
    /// Valid, hardened (xnu's flags: valid and the runtime).
    let hardened: UInt32 = 0x0001_0001

    func record(_ builds: [NodePins.Build]) -> Result<NodePins, NodePins.Refused> { .success(NodePins(uid: getuid(), builds: builds)) }

    @Test func theServerTakesItsRowsHostAsItsParent() {
        #expect(NodeCheck.macHandoutRefusal(sender: 40, code: .init(cdhash: mine.host, status: hardened), parent: 40, node: true,
                                            own: mine.server, pins: record([mine, theirs])) == nil)
    }

    /// Another row's host, a host no row pins, one that isn't hardened, one that exec'd since its send (no record), and
    /// a record that can't be read: each refused. Red before: the server judged its connector pair's token alone.
    @Test func theServerRefusesAHostThatIsntItsRows() {
        let pins = record([mine, theirs])
        let cases: [(Platform.ChildProof.Code?, Result<NodePins, NodePins.Refused>, String)] = [
            (.init(cdhash: theirs.host, status: hardened), pins, "doesn't run the host the node's record pins for build c0ffee0"),
            (.init(cdhash: Data(repeating: 0x99, count: 20), status: hardened), pins, "doesn't run the host the node's record pins"),
            (.init(cdhash: mine.host, status: 0x0000_0001), pins, "doesn't run with the Hardened Runtime"),
            (.init(cdhash: mine.host, status: hardened | 0x0000_0004), pins, "doesn't run with the Hardened Runtime"),
            (nil, pins, "no longer runs the code that sent it"),
            (.init(cdhash: mine.host, status: hardened), .failure(NodePins.Refused("the record is missing")), "the record is missing"),
        ]
        for (code, pins, words) in cases {
            let why = NodeCheck.macHandoutRefusal(sender: 40, code: code, parent: 40, node: true, own: mine.server, pins: pins)
            #expect(why?.contains(words) == true, "\(String(describing: why)) for \(words)")
        }
        // A server no row pins takes no host at all.
        #expect(NodeCheck.macHandoutRefusal(sender: 40, code: .init(cdhash: mine.host, status: hardened), parent: 40, node: true,
                                            own: Data(repeating: 0x77, count: 20), pins: pins) != nil)
    }

    @Test func theServerRefusesAHandoutFromAProcessThatIsntItsParent() {
        let why = NodeCheck.macHandoutRefusal(sender: 41, code: .init(cdhash: mine.host, status: hardened), parent: 40, node: true,
                                              own: mine.server, pins: record([mine]))
        #expect(why?.contains("not this server's parent") == true)
        // A scratch server asks its parent alone, and still that.
        #expect(NodeCheck.macHandoutRefusal(sender: 41, code: nil, parent: 40, node: false, own: nil, pins: nil) != nil)
        #expect(NodeCheck.macHandoutRefusal(sender: 40, code: nil, parent: 40, node: false, own: nil, pins: nil) == nil)
    }

    /// A node server on the Mac takes only the connector a handout it judged gave it; anything else (an inherited
    /// connector), refused. Elsewhere (Linux; a scratch server) as before.
    @Test func aNodeServerTakesNoInheritedConnector() {
        #expect(ServerHandout.inheritedRefusal(node: true, mac: true, connector: 5, proven: nil) != nil)
        #expect(ServerHandout.inheritedRefusal(node: true, mac: true, connector: 5, proven: 6) != nil)
        #expect(ServerHandout.inheritedRefusal(node: true, mac: true, connector: 5, proven: 5) == nil)
        #expect(ServerHandout.inheritedRefusal(node: true, mac: false, connector: 5, proven: nil) == nil)
        #expect(ServerHandout.inheritedRefusal(node: false, mac: true, connector: 5, proven: nil) == nil)
    }

    @Test func theProofModesArgumentsAndEnvironmentAreItsOwn() {
        #expect(ServerHandout.argumentsRefusal(["s", "--host-proof", "--host-socket", "/x", "--root", "/y"]) == nil)
        #expect(ServerHandout.argumentsRefusal(["s", "--host-proof", "--test-stall=5"]) != nil)
        #expect(ServerHandout.argumentsRefusal(["s", "--host-proof", "--host-connector", "3"]) != nil)
        #expect(ServerHandout.environmentRefusal(["PATH", "HOME", "TMPDIR"]) == nil)
        #expect(ServerHandout.environmentRefusal(["PATH", "DYLD_INSERT_LIBRARIES"])?.contains("DYLD_INSERT_LIBRARIES") == true)
        #expect(ServerHandout.entriesRefusal(["PATH=/usr/bin", "HOME=/h"]) == nil)
        #expect(ServerHandout.entriesRefusal(["PATH=/usr/bin", "PATH=/opt/other"])?.contains("gives PATH twice") == true)
        #expect(ServerHandout.entriesRefusal(["PATH"]) != nil)
        #expect(ServerHandout.entriesRefusal(["=x"]) != nil)
        // Without the flag nothing is read or changed.
        #expect(ServerHandout.takeIfAsked(["s", "--host-connector", "3", "--root", "/y"]) == ["s", "--host-connector", "3", "--root", "/y"])
    }
}
