import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// A host with no checked start runs nothing of the checked node's proofs (the Mac spec's "Phase 1's steps 10 and 11"),
/// with `HostImages.isCheckedMacNode` on or off: only `main`'s checked start (`HostImages.startAsNode`, behind the flag)
/// makes a checked node, so a host's switch to a build takes the form it took on the base (no key asked, no keeper but a
/// scratch test's) and a host's server child is started as before (the scratch hosts' own tests, `MacServerChildTests`,
/// pin its form). With the flag off a node start is refused as before; on, it is checked, and refused here for its
/// command line (both injected through `startAsNode(arguments:checked:)`). The app's host end to end:
/// `MacKeeperHandoverTests.theAppsHostStillHandsOverByPathAtAnAppUpdate`.
@Suite(.serialized, hostTestLimit)
struct CheckedProofOffTests {
    @Test func withNoCheckedStartNothingChangesForm() throws {
        let bare = ["vibeswitcher-host", HostImages.nodeFlag]
        if Platform.CodeIdentity.isAvailable {
            // Off: refused before anything is read. On: checked, its command line first (no `--node-root`: refused before
            // the environment or a descriptor is touched).
            #expect(HostImages.startAsNode(arguments: bare, checked: false) == HostImages.macNodeRefusal)
            let checked = HostImages.startAsNode(arguments: bare, checked: true)
            #expect(checked != nil && checked != HostImages.macNodeRefusal && checked?.contains("--node-root") == true, "\(String(describing: checked))")
            #expect(HostImages.startAsNode(arguments: bare) == (HostImages.isCheckedMacNode ? checked : HostImages.macNodeRefusal))
        } else {
            // Linux: `--node` alone needs its root and server, the flag never read.
            #expect(HostImages.startAsNode(arguments: bare, checked: false) == HostImages.startAsNode(arguments: bare, checked: true))
        }
        let host = try TestHost()
        #expect(host.server.config.checkedNode == nil)
        #expect(host.server.queue.sync { host.server.isMacNodeHost } == false)
        #expect(host.server.handoverKey == nil)
        // No keeper, no key: the by-path form (and Linux's), whatever the target.
        #expect(host.server.keeperTarget("/nonexistent/bin/vibeswitcher-host", pins: .failure(NodePins.Refused("not read")), cdhashOf: { _ in nil }) == nil)
        #expect(Platform.Spawn(executable: "/usr/bin/true", arguments: ["true"]).registeredPort == nil)
    }
}
