import Foundation
import Testing
import VibeCore
@testable import VibeHost

/// The review of 2026-11-21 (its first HIGH): on the Mac a server child's connections are the app's, so `--server` is
/// refused for the user's host and for any host on the account's own locks (the app's and the node root's, by path or
/// by file), until the Mac's node start is checked (a checked start, `HostImages.isCheckedMacNode` on); a scratch host on a lock
/// of its own may run one. The flag alone makes no host a node host. Linux: never refused here (its child is checked as
/// `HostImages.load` says). Both systems.
struct MacServerRefusalTests {
    let scratch = Scratch()

    @Test func onlyAScratchHostOnTheMacRunsAServerChild() throws {
        let home = scratch.url("mac-server-home")
        let appRoot = home.appendingPathComponent(".vibeswitcher")
        try FileManager.default.createDirectory(at: appRoot, withIntermediateDirectories: true)
        let appLock = appRoot.appendingPathComponent("host.lock").path
        FileManager.default.createFile(atPath: appLock, contents: nil)
        let nodeLock = (Platform.Service.nodeRoot(accountHome: home.path) as NSString).appendingPathComponent("host.lock")
        let own = home.appendingPathComponent("scratch-host.lock").path
        FileManager.default.createFile(atPath: own, contents: nil)
        // Another name for the app's lock: a link to it.
        let linked = home.appendingPathComponent("linked.lock").path
        try FileManager.default.createSymbolicLink(atPath: linked, withDestinationPath: appLock)
        // With the flag off and on (injected through `checkedMacNode:`), and as compiled: a host with no checked start is
        // refused the same either way (the switch-on review's first blocker); only a checked start lifts it
        // (`AccountHostServerChildTests`, `CheckedServerChildTests`).
        for flag in [false, true, HostImages.isCheckedMacNode] {
            let refusal = { (lock: String, owns: Bool) in
                HostImages.macServerRefusal(lockPath: lock, ownsLaunchers: owns, accountHome: home.path, checkedMacNode: flag)
            }
            guard Platform.CodeIdentity.isAvailable else {
                for lock in [appLock, nodeLock, own, linked] { #expect(refusal(lock, true) == nil && refusal(lock, false) == nil, "\(flag) \(lock)") }
                continue
            }
            #expect(refusal(own, true)?.contains("user's host") == true, "\(flag)")
            for lock in [appLock, nodeLock, linked, appRoot.path + "/./host.lock"] {
                #expect(refusal(lock, false)?.contains("the account's own") == true, "\(flag) \(lock)")
            }
            #expect(refusal(own, false) == nil, "\(flag)")
            #expect(HostImages.macServerRefusal(lockPath: own, ownsLaunchers: false, accountHome: nil, checkedMacNode: flag) != nil, "\(flag)")
        }
    }
}
