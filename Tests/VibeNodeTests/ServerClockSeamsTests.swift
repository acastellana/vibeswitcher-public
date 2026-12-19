import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The server's bounds a loaded machine crosses with nothing wrong, each a scratch server's to set
/// (`--test-vault-timeout=`, `--test-end-wait=`, which only a scratch host's `--server-arg` gives): a server with `--node`
/// (the user's) refuses both and keeps the product's 5 s and 10 s.
struct ServerClockSeamsTests {
    private let base = ["vibeswitcher-server", "--host-connector", "3", "--host-socket", "/x/host.sock"]

    @Test func theUsersNodeRefusesTheClockSeams() throws {
        let flags = [ServerArguments.testVaultTimeoutFlag + "30", ServerArguments.testEndWaitFlag + "60"]
        let node = try ServerArguments.parse(base + ["--node", "--node-root", "/x/b"] + flags).get()
        #expect(node.refused == flags, "\(node.refused)")
        #expect(node.testVaultTimeout == nil && node.testEndWait == nil, "\(node)")
        let scratch = try ServerArguments.parse(base + ["--root", "/x"] + flags).get()
        #expect(scratch.refused.isEmpty && scratch.testVaultTimeout == 30 && scratch.testEndWait == 60, "\(scratch)")
    }

    @Test func aClockSeamIsSecondsOneToSixHundred() {
        for flag in [ServerArguments.testVaultTimeoutFlag, ServerArguments.testEndWaitFlag] {
            for bad in ["0", "0.5", "601", "soon", "", "nan", "-5"] {
                #expect(throws: ServerArguments.Usage.self, "\(flag)\(bad)") { try ServerArguments.parse(base + ["--root", "/x", flag + bad]).get() }
            }
        }
    }

    /// Without a test's: the user's node's bounds, unchanged.
    @Test func theProductsBoundsStandWithoutATests() {
        #expect(Requests.standardEndWait == 10)
    }
}
