import Foundation
import VibeCore

/// The endpoint's own page (the two-node design's "Readers: trusted page, relayed data, revocation that holds"): the
/// manifest of the reader build's files. `scripts/endpoint-web-build.sh` makes the files and `manifest.json` in
/// `Resources/endpoint-web/`; the endpoint's updater copies them, root-owned, to its web folder; the endpoint reads
/// the manifest once at its start and serves these exact paths and nothing else. `targets` is what admission's step 4
/// classifies a reader's request by (`EndpointAdmission.classify(_:manifest:)`). No endpoint code here: reading, the
/// paths, and whether a folder is what its manifest says.
public enum ServePage {
    public static let manifestName = "manifest.json"
    /// The page itself: served at `/`, and at no other address.
    public static let page = "index.html"
    /// A manifest larger than this isn't read (the build's is about 10 KiB).
    public static let manifestAtMost = 256 << 10
    public static let filesAtMost = 512
    /// A file's size at most (the largest of the build is the style sheet, under 1 MiB).
    public static let fileAtMost = 8 << 20

    /// The types the endpoint serves, by a path's ending: scripts, the style sheet, the icon, and the one page. No SVG
    /// (it can run script), no web manifest, no JSON, no font, no map.
    public static func contentType(of path: String) -> String? {
        if path == page { return "text/html; charset=utf-8" }
        if path.hasSuffix(".js") { return "text/javascript; charset=utf-8" }
        if path.hasSuffix(".css") { return "text/css; charset=utf-8" }
        if path.hasSuffix(".png") { return "image/png" }
        return nil
    }

    public struct File: Sendable, Equatable {
        /// From the folder, with `/` between its parts: `js/store.js`.
        public let path: String
        /// Of the served bytes, in lowercase hex.
        public let sha256: String
        public let bytes: Int
        public let contentType: String
    }

    public struct Manifest: Sendable, Equatable {
        /// Sorted by path, in bytes.
        public let files: [File]
        private let byTarget: [String: File]

        fileprivate init(files: [File]) {
            self.files = files
            byTarget = Dictionary(uniqueKeysWithValues: files.map { ($0.path == ServePage.page ? "/" : "/" + $0.path, $0) })
        }

        /// The request targets that are a file of the page, exactly as a browser sends them: `/` and `/<path>`. No
        /// query, no fragment, no second spelling, no `/index.html`, not the manifest.
        public var targets: Set<String> { Set(byTarget.keys) }

        /// The file a request's target names, or nil (a 404): never one for a request that asks for a worker's script
        /// (`Service-Worker: script`, `asksAWorkerScript`), whatever its path.
        public func file(target: String, workerScript: Bool = false) -> File? {
            workerScript ? nil : byTarget[target]
        }
    }

    /// Whether a request's headers say it is a browser's fetch of a service worker's script: answered 404 on the serve
    /// origin, whatever it names (the page registers none, and its policy says `worker-src 'none'`).
    public static func asksAWorkerScript(_ headers: [(String, String)]) -> Bool {
        headers.contains { $0.0.lowercased() == "service-worker" }
    }

    /// One part of a path: letters, digits, `.`, `_` and `-`, not starting with a dot.
    private static func part(_ text: Substring) -> Bool {
        guard let first = text.utf8.first, first != UInt8(ascii: ".") else { return false }
        return text.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "-")
        }
    }

    /// A manifest's bytes, read whole or not at all: `{"v":1,"files":[{"path","sha256","bytes","type"}…]}` and nothing
    /// more in any object. Refused: another version; a path that isn't plain parts joined by `/`; a second entry of a
    /// path; a type that isn't this path's (`contentType(of:)`); a file a worker could be, by its name; the manifest
    /// itself as a file; no page.
    public static func manifest(_ data: Data) -> Manifest? {
        guard !data.isEmpty, data.count <= manifestAtMost,
              let top = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(top.keys) == ["v", "files"], let version = top["v"] as? NSNumber, !isBool(version), version.intValue == 1, version.doubleValue == 1,
              let listed = top["files"] as? [Any], !listed.isEmpty, listed.count <= filesAtMost else { return nil }
        var files: [File] = []
        var seen: Set<String> = []
        for one in listed {
            guard let entry = one as? [String: Any], Set(entry.keys) == ["path", "sha256", "bytes", "type"],
                  let path = entry["path"] as? String, let sha = entry["sha256"] as? String, let type = entry["type"] as? String,
                  let size = entry["bytes"] as? NSNumber, !isBool(size), size.doubleValue == Double(size.intValue),
                  size.intValue >= 0, size.intValue <= fileAtMost else { return nil }
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.isEmpty, parts.count <= 8, path.utf8.count <= 200, parts.allSatisfy(part) else { return nil }
            guard path != manifestName, type == contentType(of: path), !path.lowercased().contains("worker"),
                  !["sw.js", "service-worker.js"].contains(String(parts[parts.count - 1])) else { return nil }
            guard sha.utf8.count == 64, sha.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }) else { return nil }
            guard seen.insert(path).inserted else { return nil }
            files.append(File(path: path, sha256: sha, bytes: size.intValue, contentType: type))
        }
        guard seen.contains(page) else { return nil }
        return Manifest(files: files.sorted { Array($0.path.utf8).lexicographicallyPrecedes(Array($1.path.utf8)) })
    }

    private static func isBool(_ number: NSNumber) -> Bool { Platform.isBoolean(number) }

    /// Why `folder` isn't exactly what `manifest` says, one line a path: a file missing, a link or anything not a plain
    /// file, a size or a hash that differs, a file the manifest doesn't name. Empty: the folder is the manifest's. The
    /// endpoint serves nothing from a folder with a problem.
    public static func problems(in folder: URL, _ manifest: Manifest) -> [String] {
        var problems: [String] = []
        let manager = FileManager.default
        for file in manifest.files {
            let url = folder.appendingPathComponent(file.path)
            guard let attributes = try? manager.attributesOfItem(atPath: url.path) else { problems.append("\(file.path): missing"); continue }
            guard attributes[.type] as? FileAttributeType == .typeRegular else { problems.append("\(file.path): not a plain file"); continue }
            // The size first: a file that isn't the manifest's is never read whole.
            guard (attributes[.size] as? NSNumber)?.intValue == file.bytes else { problems.append("\(file.path): not the manifest's bytes"); continue }
            guard let body = try? Data(contentsOf: url) else { problems.append("\(file.path): can't be read"); continue }
            guard body.count == file.bytes, SHA256.hash(data: body).map({ String(format: "%02x", $0) }).joined() == file.sha256 else {
                problems.append("\(file.path): not the manifest's bytes"); continue
            }
        }
        let named = Set(manifest.files.map(\.path)).union([manifestName])
        let base = folder.resolvingSymlinksInPath().path + "/"
        if let walk = manager.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: []) {
            for case let url as URL in walk {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isDirectory == true, values?.isSymbolicLink != true { continue }
                let full = url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).path
                let path = full.hasPrefix(base) ? String(full.dropFirst(base.count)) : url.lastPathComponent
                if !named.contains(path) { problems.append("\(path): not in the manifest") }
            }
        }
        return problems.sorted()
    }
}
