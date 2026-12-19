import Foundation
import VibeCore

/// The Mac's root-owned copy of the Tailscale app (the two-node design's T0; `MacNodeSetup` says why it is the whole
/// bundle), as the node checks it **before every use**: a link's `status` and `whois` on a Mac run through this copy
/// or not at all.
///
/// - **Root's alone.** The program, the one library it loads from its bundle (Sparkle) and the bundle's `Info.plist`
///   (its version is read from it) are each a regular file of root's that neither its group nor others can write, in
///   folders that are the same up to `/` (`Platform.Tools.onlyRootCanChange`'s rule).
/// - **It reaches the daemon by root's own port file.** Outside `/Applications` the standalone CLI finds the daemon by
///   `/Library/Tailscale/ipnport` (a link whose target is the port) and the token file `sameuserproof-<port>`; without
///   them it asks `lsof` for a process named `IPNExtension`, which any program of the user's can run. So both must be
///   there and root's, in folders of root's alone: missing or not root's, nothing is run
///   (`TailnetPlaceTests.noRootOwnedIpnportNoAnswer`). The token is readable by the `admin` group as Tailscale installs
///   it: the design's stated residual (its threat table), not checked away here.
/// - **Its version is the daemon's.** Tailscale updates itself in `/Applications`, never this copy. A copy whose
///   version isn't the running daemon's (`status --json`'s `Version`) is refused, with the line to run again: no link
///   until then, and never a fall back to the app in `/Applications`.
public struct TailnetMacCopy: Sendable {
    /// The copy's bundle and the daemon's folder (a test's scratch folders).
    public var app: String
    public var daemonFolder: String
    /// `lstat` of a path (a test's own files standing for root's) and a link's target.
    var status: @Sendable (String) -> Platform.Tools.FileStatus?
    var target: @Sendable (String) -> String?

    public init(app: String = MacNodeSetup.tailscaleCopy, daemonFolder: String = "/Library/Tailscale",
                status: @escaping @Sendable (String) -> Platform.Tools.FileStatus? = { Platform.Tools.fileStatus($0) },
                target: @escaping @Sendable (String) -> String? = { try? FileManager.default.destinationOfSymbolicLink(atPath: $0) }) {
        self.app = app
        self.daemonFolder = daemonFolder
        self.status = status
        self.target = target
    }

    public var program: String { app + "/Contents/MacOS/Tailscale" }
    var library: String { app + "/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle" }
    var plist: String { app + "/Contents/Info.plist" }

    /// What to do about any refusal: the one line, again.
    public static let again = "Run this line in a terminal (it asks for your password), then try again:\n\(MacNodeSetup.tailscaleCopyLine)"

    /// Whether there is a copy at all (anything at its place).
    public var isThere: Bool { status(app) != nil }

    /// A regular file of root's that neither group nor others can write, every folder above it the same.
    private func rootsAlone(_ path: String) -> Bool {
        let names = path.split(separator: "/").map(String.init)
        guard path.hasPrefix("/"), !names.isEmpty, !names.contains("."), !names.contains("..") else { return false }
        var folder = ""
        let folders = ["/"] + names.dropLast().map { name -> String in folder += "/" + name; return folder }
        func roots(_ found: Platform.Tools.FileStatus?) -> Bool { found.map { $0.owner == 0 && $0.mode & (S_IWGRP | S_IWOTH) == 0 } ?? false }
        return folders.allSatisfy { roots(status($0)) && status($0).map { $0.mode & S_IFMT == S_IFDIR } == true }
            && roots(status(path)) && status(path).map { $0.isFile && $0.mode & S_IFMT == S_IFREG } == true
    }

    /// Why this copy isn't run, or nil: the copy's files and the daemon's port files, looked at now.
    public func refusal() -> String? {
        guard isThere else {
            return "There is no root-owned copy of Tailscale at \(app) yet: a link's Tailscale reads run through that copy only."
        }
        guard Platform.Tools.onlyRootCanChange(program, status: status) else {
            return "\(program) is a link, or a process of yours could change it: only a copy that is root's alone is run."
        }
        for file in [library, plist] where !rootsAlone(file) {
            return "\(file) is missing, or a process of yours could change it: only a copy that is root's alone is run."
        }
        // The daemon's port, by root's own files: the folder chain, the link, the token.
        let port = daemonFolder + "/ipnport"
        func folderOfRoots(_ path: String) -> Bool {
            status(path).map { $0.owner == 0 && $0.mode & (S_IWGRP | S_IWOTH) == 0 && $0.mode & S_IFMT == S_IFDIR } ?? false
        }
        var walked = ""
        let folders = ["/"] + daemonFolder.split(separator: "/").map { name -> String in walked += "/" + name; return walked }
        guard daemonFolder.hasPrefix("/"), folders.allSatisfy(folderOfRoots) else {
            return "\(daemonFolder) isn't a folder of root's alone: Tailscale's daemon can't be found by a file only root writes (is the standalone Tailscale running?)."
        }
        guard let link = status(port), link.owner == 0, link.mode & S_IFMT == S_IFLNK, let number = target(port),
              (1...5).contains(number.utf8.count), number.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(number), (1...65535).contains(value),
              String(value) == number else {
            return "\(port) is missing or not root's: Tailscale's daemon can't be found by a file only root writes (is the standalone Tailscale running?)."
        }
        let token = daemonFolder + "/sameuserproof-" + number
        guard let proof = status(token), proof.owner == 0, proof.isFile, proof.mode & S_IFMT == S_IFREG, proof.mode & (S_IWGRP | S_IWOTH) == 0 else {
            return "\(token) is missing or not root's: Tailscale's daemon can't be reached by a file only root writes."
        }
        return nil
    }

    /// The copy's version (`CFBundleShortVersionString`), read from the root-owned `Info.plist`.
    public func version() -> String? {
        guard let data = FileManager.default.contents(atPath: plist), data.count <= 1 << 20,
              let fields = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let version = fields["CFBundleShortVersionString"] as? String, (1...32).contains(version.utf8.count),
              version.utf8.allSatisfy({ (48...57).contains($0) || $0 == UInt8(ascii: ".") }) else { return nil }
        return version
    }

    /// Why this copy's version isn't the running daemon's, or nil: `status --json`'s `Version` is the copy's, or the
    /// copy's followed by `-` and the build's own suffix (`1.104.7-t…-g…`).
    public func skew(status answer: NodeWire.Value?) -> String? {
        guard let mine = version() else { return "The root-owned copy of Tailscale at \(app) names no version." }
        guard let theirs = answer?["Version"]?.string, !theirs.isEmpty else {
            return "Tailscale's status names no version, so the root-owned copy can't be matched with the running Tailscale."
        }
        guard theirs == mine || theirs.hasPrefix(mine + "-") else {
            let shown = String(theirs.unicodeScalars.prefix(32).filter { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "." || $0 == "-") })
            return "Tailscale was updated: the running one is \(shown), the root-owned copy is \(mine). No link until the copy is made again."
        }
        return nil
    }
}

extension Tailnet {
    /// What a Mac's link reads of Tailscale run through: the root-owned copy, checked now. Never another place.
    public static func macProgram(_ copy: TailnetMacCopy = TailnetMacCopy()) -> Result<String, WebTokens.Refusal> {
        if let why = copy.refusal() { return .failure(.init(why + "\n" + TailnetMacCopy.again)) }
        return .success(copy.program)
    }

    /// `status --json` for a Mac's link: by the root-owned copy, and only when that copy's version is the running
    /// daemon's. `run`: the program's answer (a test's fixture).
    public static func macStatus(_ copy: TailnetMacCopy = TailnetMacCopy()) -> Result<NodeWire.Value, WebTokens.Refusal> {
        macStatus(copy) { answer($0, $1, timeout: patience) }
    }

    static func macStatus(_ copy: TailnetMacCopy, run: (String, [String]) -> NodeWire.Value?) -> Result<NodeWire.Value, WebTokens.Refusal> {
        let program: String
        switch macProgram(copy) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let found): program = found
        }
        guard let status = run(program, ["status", "--json"]) else {
            return .failure(.init("`\(program) status --json` didn't answer: is Tailscale running and signed in? If it was just updated, the root-owned copy may no longer reach it.\n" + TailnetMacCopy.again))
        }
        if let why = copy.skew(status: status) { return .failure(.init(why + "\n" + TailnetMacCopy.again)) }
        return .success(status)
    }

    /// `whois --json <endpoint>` for a Mac's link, by the root-owned copy.
    public static func macWhois(_ endpoint: String, _ copy: TailnetMacCopy = TailnetMacCopy()) -> NodeWire.Value? {
        macWhois(endpoint, copy) { answer($0, $1, timeout: patience) }
    }

    static func macWhois(_ endpoint: String, _ copy: TailnetMacCopy, run: (String, [String]) -> NodeWire.Value?) -> NodeWire.Value? {
        guard case .success(let program) = macProgram(copy) else { return nil }
        return run(program, ["whois", "--json", endpoint])
    }
}
