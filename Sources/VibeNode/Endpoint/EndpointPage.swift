import Foundation
import VibeCore

/// The endpoint's own page, served from its root-owned files (contract C's serving half; the two-node design's
/// "Readers: trusted page, relayed data, revocation that holds"). Never the user's node: an admitted reader's asset
/// request is answered here, from what `load` read once at the endpoint's start, so the page loads with the node down
/// and then says so ("linuxhost's node isn't running", the page's own words).
///
/// Closed on anything unusual: the folder is read by the root walk (`Platform.Files.readRootRecord`: every folder and
/// file root's, written by nobody else, no link followed, a regular file), each file must be its manifest's bytes, and
/// the folder must hold nothing the manifest doesn't name (`ServePage.problems`). Any of that failing serves no page
/// at all: no target is handed to step 4, so every asset request is closed there unanswered.
public struct EndpointPage: Sendable {
    /// Where the updater installs the page: `/usr/local/share/vibeswitcher-endpoint/web/`, root's.
    public static let folderComponents = ["usr", "local", "share", "vibeswitcher-endpoint", "web"]
    /// The most the page's files may come to, all together: they are held in memory (the build's are about 2 MiB).
    public static let mostBytes = 32 << 20

    /// The page's folder: `components` below `base`, every folder and file root's as `owner` reports a uid (production:
    /// the file's own; a test's scratch folder: its seam).
    public struct Folder: Sendable {
        public var base: String
        public var components: [String]
        public var owner: @Sendable (String, uid_t) -> uid_t

        public init(base: String, components: [String], owner: @escaping @Sendable (String, uid_t) -> uid_t = { $1 }) {
            self.base = base
            self.components = components
            self.owner = owner
        }

        public static let production = Folder(base: "/", components: EndpointPage.folderComponents)

        var path: String { (base == "/" ? "" : base) + "/" + components.joined(separator: "/") }
    }

    public let manifest: ServePage.Manifest
    /// Each file's bytes by its target (`/` for the page), as read and checked at the start.
    private let bodies: [String: Data]

    /// The exact targets step 4 classifies as the page's (`EndpointAdmission.classify`).
    public var targets: Set<String> { manifest.targets }

    /// The page in `folder`, read whole, or why there is none.
    public static func load(_ folder: Folder) -> Result<EndpointPage, NodeEndpoint.Refusal> {
        func read(_ parts: [String], atMost: Int) -> Result<Data, NodeEndpoint.Refusal> {
            switch Platform.Files.readRootRecord(folder.components + parts, base: folder.base, maxBytes: max(atMost, 1), owner: folder.owner) {
            case .success(let data): return .success(data)
            case .failure(let why): return .failure(NodeEndpoint.Refusal(why.description))
            }
        }
        let manifest: ServePage.Manifest
        switch read([ServePage.manifestName], atMost: ServePage.manifestAtMost) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let data):
            guard let read = ServePage.manifest(data) else {
                return .failure(NodeEndpoint.Refusal("\(folder.path)/\(ServePage.manifestName): not a manifest this build reads"))
            }
            manifest = read
        }
        guard manifest.files.reduce(0, { $0 + $1.bytes }) <= mostBytes else {
            return .failure(NodeEndpoint.Refusal("\(folder.path): the manifest's files come to more than \(mostBytes) bytes"))
        }
        var bodies: [String: Data] = [:]
        for file in manifest.files {
            switch read(file.path.split(separator: "/").map(String.init), atMost: file.bytes) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let body):
                guard body.count == file.bytes, SHA256.hash(data: body).map({ String(format: "%02x", $0) }).joined() == file.sha256 else {
                    return .failure(NodeEndpoint.Refusal("\(folder.path)/\(file.path): not the manifest's bytes"))
                }
                bodies[file.path == ServePage.page ? "/" : "/" + file.path] = body
            }
        }
        // Nothing beside the manifest's files: a folder that isn't exactly its manifest's is no page.
        let problems = ServePage.problems(in: URL(fileURLWithPath: folder.path), manifest)
        guard problems.isEmpty else { return .failure(NodeEndpoint.Refusal("\(folder.path): \(problems.joined(separator: "; "))")) }
        return .success(EndpointPage(manifest: manifest, bodies: bodies))
    }

    /// The answer to an admitted reader's request for one of the page's targets: the file, or 404 when the request asks
    /// for a worker's script (`Service-Worker`, whatever its path) or names no file of this page. Every answer carries
    /// the page's headers (`WebSecurityHeaders.serve`: its exact policy, `no-store`), its length and the close.
    public func answer(_ request: WebRequest) -> Data {
        let worker = ServePage.asksAWorkerScript(request.headers.fields.map { ($0.name, $0.value) })
        guard let file = manifest.file(target: request.target, workerScript: worker), let body = bodies[request.target] else { return Self.notFound }
        return Self.response("200 OK", contentType: file.contentType, body: body)
    }

    /// The 404 of the serve origin: the page's headers, no body.
    public static let notFound = response("404 Not Found", contentType: "text/plain; charset=utf-8", body: Data())

    static func response(_ status: String, contentType: String, body: Data) -> Data {
        var head = "HTTP/1.1 \(status)\r\n"
        for (name, value) in WebSecurityHeaders.serve(contentType: contentType) + [("Content-Length", String(body.count)), ("Connection", "close")] {
            head += "\(name): \(value)\r\n"
        }
        return Data((head + "\r\n").utf8) + body
    }
}
