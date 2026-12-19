#if canImport(Darwin)
import Darwin
import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost
@testable import VibePlatform

/// A checked node's lock is the node root's own, and never the account host's in its place (the join's review,
/// "Checked node lock"). `HostRole` gives the account's own host its folder's resolved lock when the folder it's given
/// resolves to the account's `.vibeswitcher`: a node root that is a link to that folder would have the checked start
/// open its record and serve holding the account host's lock, the node's own free, and every later check (the record's
/// cold start, its retries while it waits for the terminal's handout, the server's) compare against that path. Scratch
/// folders only: the account's home is a Scratch folder; nothing is started, nothing read from the Keychain.
struct CheckedNodeLockTests {
    let temp = Scratch()
    /// The account's home, as the user database would give it, resolved as the host compares folders.
    let account: String
    let accountRoot: String
    let nodeRoot: String
    var nodeLock: String { nodeRoot + "/host.lock" }

    init() throws {
        let made = temp.url("checked-lock")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        let real = try #require(realpath(made.path, nil))
        defer { free(real) }
        account = String(cString: real)
        accountRoot = account + "/.vibeswitcher"
        nodeRoot = Platform.Service.nodeRoot(accountHome: account)
        try FileManager.default.createDirectory(atPath: accountRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: (nodeRoot as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    }

    /// The host's role as `main` asks it for a node start: its root the node's (`VIBESWITCHER_HOME`, as the node's reset
    /// sets it), no `--lock` (or `lock`).
    func role(lock: String? = nil) -> HostRole {
        HostRole(environment: ["VIBESWITCHER_HOME": nodeRoot, "HOME": account], fallbackHome: account, lockArgument: lock,
                 accountHome: account)
    }

    func aliasNodeRootToTheAccountFolder() throws {
        try FileManager.default.createSymbolicLink(atPath: nodeRoot, withDestinationPath: accountRoot)
    }

    @Test func aNodeRootThatIsTheAccountFolderRefusesTheCheckedStart() throws {
        try aliasNodeRootToTheAccountFolder()
        let aliased = role()
        // What the review found: the role takes it for the account's own host, on the account's lock.
        #expect(aliased.isAccountHost && aliased.lockPath == accountRoot + "/host.lock")
        let started = HostImages.startLock(checked: true, role: aliased, accountHome: account)
        #expect((try? started.get()) == nil, "a checked start on \(started) holds the account host's lock in the node's place")
        // The account's own host, not checked, keeps its folder's lock (J1's `HostRole`).
        #expect(try HostImages.startLock(checked: false, role: aliased, accountHome: account).get() == accountRoot + "/host.lock")
    }

    @Test func aCheckedStartTakesTheNodeRootsOwnLockAndNoOther() throws {
        try FileManager.default.createDirectory(atPath: nodeRoot, withIntermediateDirectories: true)
        #expect(try HostImages.startLock(checked: true, role: role(), accountHome: account).get() == nodeLock)
        #expect((try? HostImages.startLock(checked: true, role: role(lock: account + "/other.lock"), accountHome: account).get()) == nil)
        #expect((try? HostImages.startLock(checked: true, role: role(), accountHome: nil).get()) == nil)
    }

    /// The review's regression check: the folder changed while the cold start waits for the terminal's handout. The lock
    /// it holds, taken on the path `startLock` gave, is refused by the check each retry makes before the record opens.
    @Test func aNodeRootChangedDuringTheHandoutWaitIsRefusedBeforeTheRecordOpens() throws {
        try FileManager.default.createDirectory(atPath: nodeRoot, withIntermediateDirectories: true)
        let path = try HostImages.startLock(checked: true, role: role(), accountHome: account).get()
        let held = try MacRecordStorage.coldLock(path)
        #expect(HostImages.nodeLockRefusal(held.fileDescriptor, path) == nil)
        // Moved aside and replaced by a link to the account's folder: the path no longer names the lock held.
        try FileManager.default.moveItem(atPath: nodeRoot, toPath: nodeRoot + ".aside")
        try aliasNodeRootToTheAccountFolder()
        #expect(HostImages.nodeLockRefusal(held.fileDescriptor, path) != nil)
    }
}
#endif
