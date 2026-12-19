import Foundation
import VibeCore

/// The machine a node runs on, as the page names the node (2026-11-29: "when creating a project how do i tell in which
/// device?"): its host name and its system, the `node` value's `machine`. The name is the node's own host name
/// (`gethostname`) with a trailing `.local` (a Mac's Bonjour suffix) and a trailing dot dropped, made inert as the
/// node's other shown strings are (`ConfigSeal.inert`: a control or format character shown as a mark) and cut at
/// `nameLimit` characters. Read once a process: a host name that changes shows at the server's next start.
public enum NodeMachine {
    /// The systems a node says it runs on.
    public static let systems = ["linux", "macos"]
    /// The longest name sent, in characters (a longer one is cut, with an ellipsis).
    public static let nameLimit = 64

    /// This process's machine, or nil when its host name can't be read or is empty.
    public static let current: WireKinds.Status.Machine? = value(hostName: hostName(), system: system)

    /// This build's system.
    public static let system = Platform.systemName

    /// The machine's value for `hostName` on `system`; nil when the name is empty once trimmed.
    public static func value(hostName: String?, system: String) -> WireKinds.Status.Machine? {
        guard let name = shownName(hostName) else { return nil }
        return .init(name: name, system: systems.contains(system) ? system : "linux")
    }

    /// The name as shown: trimmed, without a trailing dot or `.local`, inert, cut at `nameLimit`; nil when empty.
    public static func shownName(_ raw: String?) -> String? {
        var name = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasSuffix(".") { name.removeLast() }
        if name.lowercased().hasSuffix(".local") { name.removeLast(".local".count) }
        guard !name.isEmpty else { return nil }
        return ConfigSeal.inert(name, limit: nameLimit)
    }

    /// The host name as the system gives it (`gethostname`), nil when it can't be read.
    static func hostName() -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count - 1) == 0 else { return nil }
        return String(cString: buffer)
    }
}
