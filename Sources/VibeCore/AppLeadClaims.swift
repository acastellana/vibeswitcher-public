import Foundation

/// The exclusive claim the app's lead holds on its project, the same one v2's node takes (its `LeadClaims`): a
/// non-waiting `flock` (`LOCK_EX | LOCK_NB`) on `<folder>/<LeadVault.key(project)>.lock`, the folder private, the file
/// opened `O_NOFOLLOW | O_CLOEXEC` 0600. Taken before a lead is prepared and held while that project's lead runs, so the
/// app and the node never both lead one project; the kernel drops it with this process. It fails closed: a file that
/// can't be opened or locked refuses the start too. The app holds it (`LeadController`); safe from any thread.
public final class AppLeadClaims: @unchecked Sendable {
    public let folder: URL
    private let lock = NSLock()
    private var held: [String: Int32] = [:]
    /// For tests: called on the caller's thread before each take or release touches the disk.
    public var touching: () -> Void = {}

    public init(folder: URL) { self.folder = folder }

    deinit { held.values.forEach { _ = close($0) } }

    /// The folder the node uses, `<accountHome>/.vibeswitcher/lead-claims`, byte for byte.
    public static func standardFolder(accountHome: String) -> URL {
        URL(fileURLWithPath: accountHome, isDirectory: true).appendingPathComponent(".vibeswitcher/lead-claims", isDirectory: true)
    }

    /// The app's folder: the node's when the app runs on the account's own `~/.vibeswitcher`, else one under the scratch
    /// root it was given (a test, the sandbox), which never touches the user's.
    public static var appFolder: URL {
        VibePaths.isAccountRoot(VibePaths.root, accountHome: VibePaths.accountHome)
            ? standardFolder(accountHome: VibePaths.accountHome) : VibePaths.root.appendingPathComponent("lead-claims", isDirectory: true)
    }

    public func file(_ project: String) -> URL { folder.appendingPathComponent("\(LeadVault.key(project)).lock") }

    /// Takes `project`'s claim (kept if held already): nil, or why it can't be, in words for the refusal.
    public func take(_ project: String) -> String? {
        touching()
        lock.lock()
        defer { lock.unlock() }
        if held[project] != nil { return nil }
        let path = file(project).path, name = LeadMail.project(of: project)
        func failed(_ why: String) -> String { "The lead's claim on \(name) couldn't be taken (\(path): \(why)), so no lead starts there." }
        do { try VibePaths.ensurePrivate(folder) } catch { return failed("\(error)") }
        let descriptor = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return failed(String(cString: strerror(errno))) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            _ = close(descriptor)
            guard code == EWOULDBLOCK else { return failed(String(cString: strerror(code))) }
            return "Another VibeSwitcher (v2's node) leads \(name) on this Mac (it holds the lead's claim, \(path)). "
                + "A project is led by one VibeSwitcher at a time: end that lead first."
        }
        held[project] = descriptor
        return nil
    }

    /// Lets `project`'s claim go (nothing when it isn't held).
    public func release(_ project: String) {
        touching()
        lock.lock()
        defer { lock.unlock() }
        if let descriptor = held.removeValue(forKey: project) { _ = close(descriptor) }
    }

    /// The projects whose claims this holds.
    public var projects: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(held.keys)
    }
}
