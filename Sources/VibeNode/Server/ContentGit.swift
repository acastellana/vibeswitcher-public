import Foundation
import VibeCore

/// Reads a commit's tree and a range's commits from a git repository, for `ContentDigest`: `ls-tree` for the listing and one
/// `cat-file --batch` for the blobs' bytes, each SHA-256ed as it streams (never held whole). Read-only commands only (`ls-tree`,
/// `cat-file`, `rev-list`), no filters or textconv, no config of the user's or the system's, no transport, no prompt; every
/// commit id given is checked to be 40 hex before it reaches an argument.
enum ContentGit {
    static let isCommit = { (text: String) in text.utf8.count == 40 && text.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) } }
    /// At most this many blob bytes are read for one digest: past it nothing is bound (and nothing is asked).
    static let byteLimit = 4 << 30
    static let wait: TimeInterval = 20

    private static func process(_ repo: String, _ args: [String]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Platform.Tools.git)
        process.arguments = ["--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "protocol.allow=never", "-C", repo] + args
        process.environment = ["GIT_TERMINAL_PROMPT": "0", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "PATH": "/usr/bin:/bin",
                               "HOME": "/var/empty", "LC_ALL": "C", "GIT_NO_REPLACE_OBJECTS": "1"]
        return process
    }

    /// `args`' whole stdout, or nil when git failed or ran past `wait`.
    static func output(_ repo: String, _ args: [String]) -> Data? {
        let run = process(repo, args)
        let out = Pipe()
        run.standardOutput = out
        run.standardError = FileHandle.nullDevice
        run.standardInput = FileHandle.nullDevice
        guard (try? run.run()) != nil else { return nil }
        let timer = DispatchWorkItem { if run.isRunning { run.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + wait, execute: timer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        run.waitUntilExit()
        timer.cancel()
        return run.terminationStatus == 0 ? data : nil
    }

    static func entries(of commit: String, in repo: String) -> [ContentDigest.TreeEntry]? {
        guard isCommit(commit), let data = output(repo, ["ls-tree", "-r", "-z", "--full-tree", commit]) else { return nil }
        var found: [ContentDigest.TreeEntry] = []
        for record in data.split(separator: 0, omittingEmptySubsequences: true) {
            // `<mode> SP <type> SP <object> TAB <path>`
            guard let tab = record.firstIndex(of: 9) else { return nil }
            let head = String(decoding: record[record.startIndex..<tab], as: UTF8.self).split(separator: " ")
            guard head.count == 3 else { return nil }
            found.append(.init(mode: String(head[0]), type: String(head[1]), object: String(head[2]), path: Data(record[record.index(after: tab)...])))
        }
        return found
    }

    /// The SHA-256 of each blob in `objects`, by one `cat-file --batch`; nil when any can't be read whole.
    static func blobDigests(_ objects: [String], in repo: String) -> [String: String]? {
        guard !objects.isEmpty else { return [:] }
        guard objects.allSatisfy({ $0.utf8.count == 40 && $0.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) } }) else { return nil }
        let run = process(repo, ["cat-file", "--batch"])
        let (input, out) = (Pipe(), Pipe())
        run.standardInput = input
        run.standardOutput = out
        run.standardError = FileHandle.nullDevice
        guard (try? run.run()) != nil else { return nil }
        let writer = Thread {
            input.fileHandleForWriting.write(Data((objects.joined(separator: "\n") + "\n").utf8))
            try? input.fileHandleForWriting.close()
        }
        writer.start()
        let timer = DispatchWorkItem { if run.isRunning { run.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + wait, execute: timer)
        defer { timer.cancel() }
        let reader = out.fileHandleForReading
        var buffer = Data(), found: [String: String] = [:], total = 0
        func line() -> String? {
            while true {
                if let end = buffer.firstIndex(of: 10) {
                    defer { buffer.removeSubrange(buffer.startIndex...end) }
                    return String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
                }
                let more = reader.availableData
                if more.isEmpty { return nil }
                buffer += more
            }
        }
        for object in objects {
            guard let header = line() else { return nil }
            let fields = header.split(separator: " ")
            guard fields.count == 3, fields[0] == object, fields[1] == "blob", let size = Int(fields[2]), size >= 0 else { return nil }
            total += size
            guard total <= byteLimit else { run.terminate(); return nil }
            var hasher = SHA256()
            var left = size
            while left > 0 {
                if buffer.isEmpty {
                    let more = reader.availableData
                    if more.isEmpty { return nil }
                    buffer = more
                }
                let take = min(left, buffer.count)
                hasher.update(data: buffer.prefix(take))
                buffer.removeFirst(take)
                left -= take
            }
            guard line() == "" else { return nil }
            found[object] = ContentDigest.hex(Data(hasher.finalize()))
        }
        run.waitUntilExit()
        return found
    }

    /// `commit`'s tree digest (`ContentDigest.tree`), or nil.
    static func tree(_ commit: String, in repo: String, cache: inout [String: String]) -> String? {
        guard let listed = entries(of: commit, in: repo) else { return nil }
        let wanted = Array(Set(listed.filter { $0.type == "blob" && cache[$0.object] == nil }.map(\.object))).sorted()
        guard let fresh = blobDigests(wanted, in: repo) else { return nil }
        cache.merge(fresh) { $1 }
        return ContentDigest.tree(listed) { cache[$0] }
    }

    static func tree(_ commit: String, in repo: String) -> String? {
        var cache: [String: String] = [:]
        return tree(commit, in: repo, cache: &cache)
    }

    /// The range `base..tip` as a digest (`ContentDigest.range`); `base` nil for a branch with no remote tip (every commit up to `tip`).
    static func range(base: String?, tip: String, in repo: String, most: Int = 500) -> ContentDigest.Range? {
        guard isCommit(tip), base.map(isCommit) ?? true else { return nil }
        let spec = base.map { "\($0)..\(tip)" } ?? tip
        guard let listed = output(repo, ["rev-list", "--reverse", "--topo-order", "--end-of-options", spec]) else { return nil }
        let ids = String(decoding: listed, as: UTF8.self).split(separator: "\n").map(String.init)
        guard !ids.isEmpty, ids.count <= most, ids.allSatisfy(isCommit) else { return nil }
        var cache: [String: String] = [:], commits: [(id: String, tree: String)] = []
        for id in ids {
            guard let digest = tree(id, in: repo, cache: &cache) else { return nil }
            commits.append((id, digest))
        }
        return .init(sha256: ContentDigest.range(base: base, commits: commits), count: ids.count)
    }
}

extension ContentDigest {
    public struct Range: Equatable, Sendable {
        public var sha256: String
        public var count: Int
    }
}
