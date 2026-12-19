import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The reads a role may run with the node's installed command line (`RefusedGit.NodeCLI.reads`, VibeCore's guard) are
/// one table checked against the node's own: every kind one sends is a kind the node answers any process of the uid
/// without the user's voice (`KindSpec`'s sender, routed by `Principal.process`), and no kind the node voice-gates can
/// be on it. A kind moved into the voice-gated set fails here until it leaves the guard's table.
struct RefusedNodeCLIKindsTests {
    typealias NodeCLI = RefusedGit.NodeCLI

    static let process = Principal.process(PeerFacts(pid: 1, uid: getuid(), cgroup: nil, ancestry: nil, terminal: .none, sessionMarker: nil,
                                                     underRunner: nil))

    /// The kinds the node takes only in the user's voice on its socket (a state change, a user's read, a private
    /// record's read), or doesn't take from a process at all: what `Principal.process` routes anywhere but `.read`/`.hub`.
    static var gated: Set<String> {
        Set(KindSpec.all.map(\.name).filter { kind in
            let route = process.route(kind)
            return route != .read && route != .hub
        })
    }

    /// The offending (read, kind) pairs of `reads` against a voice-gated set and the kinds table: a kind gated, unknown
    /// to the node, or one that changes state.
    static func offending(_ reads: [NodeCLI.Read], gated: Set<String>) -> [String] {
        reads.flatMap { read in
            read.kinds.compactMap { kind -> String? in
                let named = read.command.joined(separator: " ") + " → " + kind
                guard let spec = KindSpec.spec(kind) else { return named + " (no such kind)" }
                if gated.contains(kind) { return named + " (voice-gated)" }
                if spec.sender != .anyone || spec.effect != .read { return named + " (not an anyone's read)" }
                return nil
            }
        }
    }

    @Test func everyKindTheGuardsReadsSendIsOneTheNodeDoesntVoiceGate() {
        #expect(Self.offending(NodeCLI.reads, gated: Self.gated) == [])
        for read in NodeCLI.reads {
            for kind in read.kinds {
                let route = Self.process.route(kind)
                #expect(route == .read || route == .hub, "\(read.command) → \(kind): \(route)")
            }
        }
    }

    /// A kind added to the voice-gated set can't be on the allow list: the check names it.
    @Test func aKindAddedToTheVoiceGatedSetIsCaught() {
        for read in NodeCLI.reads {
            for kind in read.kinds {
                #expect(Self.offending(NodeCLI.reads, gated: Self.gated.union([kind])).contains { $0.hasSuffix("→ \(kind) (voice-gated)") }, "\(kind)")
            }
        }
        // And the node's known gated reads are gated now, so none of them could be listed: `config held` (refused from a
        // session on the Mac node, status 77), the readers' state and `nodes show`'s peer read, the user's acknowledgment
        // and update check, and the `logs` kind (the command line's `logs` reads local files and sends none).
        for kind in ["config.held", "readers.state", "network.peer", "network.peers", "journal.ack", "update.check", "logs", "approve", "set",
                     "build.switch", "stop", "start", "lead"] {
            // `network.peer` is the node links' kind (`NetworkPeerKind`), outside `KindSpec.all` when links are off:
            // its route then is `unknown`, gated all the same.
            let route = Self.process.route(kind)
            #expect(route != .read && route != .hub, "\(kind): \(route)")
        }
        let listed = Set(NodeCLI.reads.flatMap(\.kinds))
        #expect(listed.isDisjoint(with: Self.gated))
    }

    /// The guard's builds folder and program are the node's own (`NodeFolders`).
    @Test func theGuardsBuildsFolderIsTheNodes() {
        let home = "/Users/someone"
        #expect(NodeFolders.defaultPrefix(accountHome: home) == home + "/" + NodeCLI.buildsFolder)
        #expect(NodeFolders.installedCLI == NodeCLI.program)
    }
}
