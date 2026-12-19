import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The endpoint's own page (contract C's page half): the files `scripts/endpoint-web-build.sh` makes of `WebApp/` in
/// `Resources/endpoint-web/`, which the endpoint's updater copies from the commit's tree, and their manifest
/// (`ServePage`), the exact paths admission's step 4 classifies a reader's request by. No endpoint code here: the
/// serving half hands `ServePage.Manifest.targets` to `EndpointAdmission.classify` and answers with `file(target:)`.
struct ServeAssetsTests {
    let scratch = Scratch()
    static let folder = packageFolder.appendingPathComponent("Resources").appendingPathComponent("endpoint-web")
    static let script = packageFolder.appendingPathComponent("scripts").appendingPathComponent("endpoint-web-build.sh")

    /// Every file under `folder`, by its path from it; a link or anything not a plain file is named `!path`.
    static func files(in folder: URL) throws -> [String: Data] {
        var found: [String: Data] = [:]
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: []) else { return [:] }
        let base = folder.resolvingSymlinksInPath().path + "/"
        for case let url as URL in walk {
            let values = try url.resourceValues(forKeys: Set(keys))
            let path = String(url.resolvingSymlinksInPath().path.dropFirst(base.count))
            if values.isSymbolicLink == true { found["!" + url.lastPathComponent] = Data(); continue }
            if values.isDirectory == true { continue }
            if values.isRegularFile != true { found["!" + path] = Data(); continue }
            found[path] = try Data(contentsOf: url)
        }
        return found
    }

    static func committed() throws -> ServePage.Manifest {
        let data = try Data(contentsOf: folder.appendingPathComponent(ServePage.manifestName))
        return try #require(ServePage.manifest(data), "Resources/endpoint-web/manifest.json doesn't read as a manifest")
    }

    static func manifest(_ files: [[String: Any]], v: Int = 1) throws -> ServePage.Manifest? {
        ServePage.manifest(try JSONSerialization.data(withJSONObject: ["v": v, "files": files]))
    }

    static func entry(_ path: String, _ type: String? = nil) -> [String: Any] {
        ["path": path, "sha256": String(repeating: "a", count: 64), "bytes": 1, "type": type ?? ServePage.contentType(of: path) ?? "text/plain"]
    }

    // MARK: No worker

    @Test func thePageRegistersNoWorker() throws {
        let files = try Self.files(in: Self.folder)
        #expect(files.count > 10, "the reader build is there")
        // No file a worker could be, by name, and no code that starts one, in any file of the build.
        let words = ["serviceWorker", "ServiceWorker", "SharedWorker", "new Worker", "importScripts", "Worklet", "navigator.registerProtocolHandler"]
        for (path, body) in files {
            #expect(!path.lowercased().contains("worker") && !["sw.js", "service-worker.js"].contains((path as NSString).lastPathComponent), "\(path)")
            guard !path.hasSuffix(".png") else { continue }
            let text = try #require(String(data: body, encoding: .utf8), "\(path) isn't text")
            for word in words { #expect(!text.contains(word), "\(path) holds \(word)") }
        }
        // And nothing of the page that isn't a reader's: the mock, the terminal's vendored code, a web manifest.
        for path in files.keys {
            #expect(!path.hasPrefix("vendor/") && path != "js/mock.js" && !path.hasSuffix(".webmanifest") && !path.hasPrefix("wire/vectors"), "\(path)")
        }
    }

    @Test func aWorkerScriptRequestIs404() async throws {
        let manifest = try Self.committed()
        #expect(manifest.file(target: "/app.js") != nil)
        // Whatever the path, the page's own script included: a request that says it is for a worker's script gets none.
        for target in ["/app.js", "/", "/js/store.js", "/sw.js"] {
            #expect(manifest.file(target: target, workerScript: true) == nil, "\(target)")
        }
        #expect(ServePage.asksAWorkerScript([("Service-Worker", "script")]))
        #expect(ServePage.asksAWorkerScript([("service-worker", "anything")]), "any value: the header alone says it")
        #expect(!ServePage.asksAWorkerScript([("Accept", "*/*"), ("Sec-Fetch-Dest", "script")]))

        // Through the endpoint, to an admitted reader: 404, with the page's headers, and none of the file's bytes.
        let served = try Served()
        defer { served.world.stopAll() }
        for target in ["/app.js", "/", "/js/store.js"] {
            let answer = try #require(await served.ask(target, [("Service-Worker", "script"), ("Sec-Fetch-Dest", "serviceworker")]), "\(target): closed unread")
            #expect(answer.status == "HTTP/1.1 404 Not Found", "\(target)")
            #expect(answer.fields == Served.fields(contentType: "text/plain; charset=utf-8", bytes: 0), "\(target)")
            #expect(answer.body.isEmpty, "\(target)")
        }
        // The same file asked as a page's file, on the same endpoint: served.
        #expect(try await served.ask("/app.js")?.status == "HTTP/1.1 200 OK")
        // A worker's name the manifest never holds is closed at step 4, unanswered.
        #expect(try await served.closedAtClassify("/sw.js", [("Service-Worker", "script")]))
    }

    // MARK: The manifest

    @Test func everyServedPathIsInTheManifest() async throws {
        let manifest = try Self.committed()
        let files = try Self.files(in: Self.folder)
        #expect(files.keys.filter { $0.hasPrefix("!") } == [], "a link, or not a plain file")
        // The folder holds exactly the manifest's files and the manifest: nothing beside them could ever be served.
        #expect(Set(files.keys) == Set(manifest.files.map(\.path)).union([ServePage.manifestName]))
        #expect(manifest.files.map(\.path) == manifest.files.map(\.path).sorted(), "sorted in bytes")
        for file in manifest.files {
            let body = try #require(files[file.path], "\(file.path)")
            #expect(file.bytes == body.count, "\(file.path)")
            #expect(file.sha256 == SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined(), "\(file.path)")
            #expect(file.contentType == ServePage.contentType(of: file.path), "\(file.path)")
            #expect(manifest.file(target: file.path == "index.html" ? "/" : "/" + file.path) == file)
        }
        #expect(manifest.targets.count == manifest.files.count)
        #expect(manifest.targets.contains("/") && manifest.targets.contains("/app.js") && manifest.targets.contains("/style.css"))
        #expect(ServePage.problems(in: Self.folder, manifest).isEmpty, "\(ServePage.problems(in: Self.folder, manifest))")

        // Through the endpoint, with no node behind it (no control connection was ever made: the node is down): each
        // file of the manifest at its one target, its bytes as built, with the page's headers and nothing more.
        let served = try Served()
        defer { served.world.stopAll() }
        #expect(served.linuxhost.endpoint.pageRefusal == nil, "\(served.linuxhost.endpoint.pageRefusal ?? "")")
        for file in manifest.files {
            let target = file.path == ServePage.page ? "/" : "/" + file.path
            let answer = try #require(await served.ask(target), "\(target): closed unread")
            #expect(answer.status == "HTTP/1.1 200 OK", "\(target)")
            #expect(answer.fields == Served.fields(contentType: file.contentType, bytes: file.bytes), "\(target)")
            #expect(answer.body == files[file.path], "\(target)")
        }
        // The page says the node isn't running in the words its own files carry (js/views/frame.js's readerPage).
        let words = try #require(await served.ask("/js/i18n.js")).body
        #expect(String(decoding: words, as: UTF8.self).contains("node isn’t running"))
        #expect(served.linuxhost.outcomes.allSatisfy { $0.closedAt == nil || $0.closedAt == .reader }, "\(served.linuxhost.outcomes)")
    }

    @Test func aPathOutsideTheManifestIsClosed() async throws {
        let manifest = try Self.committed()
        // Exact targets only: no second name for a file, no query, no folder, nothing the build left out.
        let closed = ["/index.html", "/manifest.json", "/js/mock.js", "/sw.js", "/service-worker.js", "/vendor/xterm.js", "/app.js?x=1", "/app.js#x",
                      "//app.js", "/./app.js", "/js/../app.js", "/APP.JS", "/app.js/", "/js", "/js/", "app.js", "", "/%61pp.js", "/build.json",
                      "/ws", "/node", "/_/build/app.js", "/js/terminal.js", "/js/settings.js", "/reader/views/composer.js", "/favicon.ico", "/.well-known/x", "/wire/vectors.json"]
        for target in closed {
            #expect(!manifest.targets.contains(target), "\(target)")
            #expect(manifest.file(target: target) == nil, "\(target)")
        }

        // Through the endpoint: each closed at step 4, unanswered, before any lookup; and so is any spelling of a
        // parent folder or an encoded slash, which no manifest holds.
        let served = try Served()
        defer { served.world.stopAll() }
        let spelled = ["/js/%2e%2e/app.js", "/%2e%2e/app.js", "/js%2Fstore.js", "/js%2fstore.js", "/js/..%2Fapp.js", "/..", "/../app.js",
                       "/js/./store.js", "/%2Fapp.js", "/js/store.js%00", "/js/store.js;x"]
        for target in closed.filter({ $0.hasPrefix("/") && $0 != "/ws" && $0 != "/node" }) + spelled {
            #expect(try await served.closedAtClassify(target), "\(target)")
        }
        #expect(served.world.count("whois") == 0, "no lookup for a path outside the manifest")
        // What the endpoint read at its start is what it serves: a file swapped for a link afterwards serves the
        // manifest's bytes, never the link's target.
        let secret = served.world.scratch.url("secret.css")
        try Data("secret".utf8).write(to: secret)
        let style = served.web.appendingPathComponent("style.css")
        try FileManager.default.removeItem(at: style)
        try FileManager.default.createSymbolicLink(at: style, withDestinationURL: secret)
        let answer = try #require(await served.ask("/style.css"))
        #expect(answer.body == (try Self.files(in: Self.folder))["style.css"])
    }

    /// A folder that isn't exactly its manifest's, root's alone, serves no page at all: a link (to a file or a
    /// folder), anything not a plain file, a changed byte, a file beside the manifest's, a folder others can write.
    @Test func anUnusualFolderServesNoPage() async throws {
        // The committed build, as the updater installs it, is a page.
        let plain = try Served()
        #expect(Self.loads(plain.folder), "\(plain.linuxhost.endpoint.pageRefusal ?? "")")
        plain.world.stopAll()
        let cases: [(String, (URL) throws -> Void)] = [
            ("a link in a file's place", { web in
                try FileManager.default.removeItem(at: web.appendingPathComponent("app.js"))
                try FileManager.default.createSymbolicLink(at: web.appendingPathComponent("app.js"), withDestinationURL: Self.folder.appendingPathComponent("app.js"))
            }),
            ("a linked folder", { web in
                try FileManager.default.moveItem(at: web.appendingPathComponent("js"), to: web.deletingLastPathComponent().appendingPathComponent("js-real"))
                try FileManager.default.createSymbolicLink(at: web.appendingPathComponent("js"), withDestinationURL: web.deletingLastPathComponent().appendingPathComponent("js-real"))
            }),
            ("a pipe in a file's place", { web in
                try FileManager.default.removeItem(at: web.appendingPathComponent("style.css"))
                #expect(mkfifo(web.appendingPathComponent("style.css").path, 0o644) == 0)
            }),
            ("a folder in a file's place", { web in
                try FileManager.default.removeItem(at: web.appendingPathComponent("icon.png"))
                try FileManager.default.createDirectory(at: web.appendingPathComponent("icon.png"), withIntermediateDirectories: false)
            }),
            ("a changed byte", { web in try Data("export const READER = false;\n".utf8).write(to: web.appendingPathComponent("js/readerbuild.js")) }),
            ("a file beside the manifest's", { web in try Data("x".utf8).write(to: web.appendingPathComponent("js/extra.js")) }),
            ("a folder its group can write", { web in
                #expect(chmod(web.appendingPathComponent("js").path, 0o775) == 0)
            }),
            ("a manifest that isn't one", { web in try Data("{}".utf8).write(to: web.appendingPathComponent(ServePage.manifestName)) }),
        ]
        for (name, change) in cases {
            let served = try Served(change)
            defer { served.world.stopAll() }
            #expect(served.linuxhost.endpoint.pageRefusal != nil, "\(name)")
            #expect(!Self.loads(served.folder), "\(name)")
            // The page's own address is closed like any other: nothing is served from that folder.
            #expect(try await served.closedAtClassify("/"), "\(name)")
            #expect(try await served.closedAtClassify("/app.js"), "\(name)")
        }
        // A file owned by anyone but root (the owner seam's answer) serves no page either.
        let served = try Served(owner: { path, uid in path.hasSuffix("/app.js") ? 1000 : 0 })
        defer { served.world.stopAll() }
        #expect(served.linuxhost.endpoint.pageRefusal?.contains("app.js") == true)
        #expect(try await served.closedAtClassify("/"))
    }

    @Test func aManifestWithAnOddEntryIsNoManifest() throws {
        #expect(try Self.manifest([Self.entry("index.html"), Self.entry("app.js")]) != nil)
        let odd: [[String: Any]] = [
            Self.entry("../app.js"), Self.entry("/app.js"), Self.entry("js/../app.js"), Self.entry("js//app.js"), Self.entry(".hidden.js"),
            Self.entry("js/.x.js"), Self.entry("a b.js"), Self.entry("app.js?x"), Self.entry("x.svg", "image/svg+xml"), Self.entry("other.html"),
            Self.entry("js/index.html"), Self.entry("x.wasm", "application/wasm"), Self.entry("app.js", "text/html; charset=utf-8"),
            Self.entry("manifest.json"), Self.entry("x.webmanifest", "application/manifest+json"), Self.entry("sw.js"), Self.entry("js/worker.js"),
            Self.entry(""), Self.entry("js/"),
        ]
        for entry in odd {
            #expect(try Self.manifest([Self.entry("index.html"), entry]) == nil, "\(entry["path"] ?? "")")
        }
        // Whole or not at all: a second entry of a path, no page, another version, a field too many, a wrong hash or size.
        #expect(try Self.manifest([Self.entry("index.html"), Self.entry("app.js"), Self.entry("app.js")]) == nil)
        #expect(try Self.manifest([Self.entry("app.js")]) == nil)
        #expect(try Self.manifest([Self.entry("index.html")], v: 2) == nil)
        var more = Self.entry("app.js"); more["exec"] = true
        #expect(try Self.manifest([Self.entry("index.html"), more]) == nil)
        var short = Self.entry("app.js"); short["sha256"] = "abc"
        #expect(try Self.manifest([Self.entry("index.html"), short]) == nil)
        var negative = Self.entry("app.js"); negative["bytes"] = -1
        #expect(try Self.manifest([Self.entry("index.html"), negative]) == nil)
        #expect(ServePage.manifest(Data("[]".utf8)) == nil)
        #expect(ServePage.manifest(Data()) == nil)
        #expect(ServePage.manifest(Data(repeating: 0x20, count: ServePage.manifestAtMost + 1)) == nil)
    }

    @Test func aFolderThatIsntItsManifestsIsSaid() throws {
        let manifest = try Self.committed()
        let copy = scratch.url("web")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.folder, to: copy)
        #expect(ServePage.problems(in: copy, manifest).isEmpty)
        // A byte changed, a file beside the manifest's, a link in a file's place, a file gone: each said, none served.
        try Data("export const READER = false;\n".utf8).write(to: copy.appendingPathComponent("js/readerbuild.js"))
        try Data("x".utf8).write(to: copy.appendingPathComponent("js/extra.js"))
        try FileManager.default.removeItem(at: copy.appendingPathComponent("style.css"))
        try FileManager.default.createSymbolicLink(at: copy.appendingPathComponent("style.css"), withDestinationURL: copy.appendingPathComponent("app.js"))
        try FileManager.default.removeItem(at: copy.appendingPathComponent("icon.png"))
        let problems = ServePage.problems(in: copy, manifest)
        for path in ["js/readerbuild.js", "js/extra.js", "style.css", "icon.png"] {
            #expect(problems.contains { $0.contains(path) }, "\(path): \(problems)")
        }
        #expect(problems.count == 4, "\(problems)")
    }

    // MARK: Through the endpoint

    static func loads(_ folder: EndpointPage.Folder) -> Bool {
        if case .success = EndpointPage.load(folder) { return true }
        return false
    }

    /// A scratch endpoint whose page is a copy of the committed build in a scratch folder (root's, by the owner seam),
    /// with `reads on`, and the phone an eligible reader. No node: nothing connects to its control socket.
    final class Served: @unchecked Sendable {
        let world: TwoNodeWorld
        let linuxhost: TwoNodeWorld.Linuxhost
        let web: URL
        let folder: EndpointPage.Folder

        init(_ change: (URL) throws -> Void = { _ in }, owner: @escaping @Sendable (String, uid_t) -> uid_t = TwoNodeWorld.asRoot) throws {
            world = try TwoNodeWorld()
            try world.write(world.linuxTrust(peers: [world.macPin()], reads: true), .linux)
            let share = world.scratch.url("share")
            web = share.appendingPathComponent("web")
            try FileManager.default.createDirectory(at: share, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            try FileManager.default.copyItem(at: ServeAssetsTests.folder, to: web)
            try Self.installModes(web)
            try change(web)
            folder = EndpointPage.Folder(base: share.path, components: ["web"], owner: owner)
            linuxhost = try world.linuxhost { [folder] in $0.web = folder }
        }

        /// The modes the updater installs the page with (folders 0755, files 0644), whatever the checkout's umask gave
        /// the copy (a CI checkout's 0664 is a file its group can write: refused, rightly).
        static func installModes(_ web: URL) throws {
            #expect(chmod(web.path, 0o755) == 0)
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
            for case let url as URL in FileManager.default.enumerator(at: web, includingPropertiesForKeys: keys) ?? .init() {
                let values = try url.resourceValues(forKeys: Set(keys))
                guard values.isSymbolicLink != true else { continue }
                #expect(chmod(url.path, values.isDirectory == true ? 0o755 : 0o644) == 0, "\(url.path)")
            }
        }

        /// The fields of every answer of the page: the page's headers, then its length and the close.
        static func fields(contentType: String, bytes: Int) -> [String] {
            (WebSecurityHeaders.serve(contentType: contentType) + [("Content-Length", "\(bytes)"), ("Connection", "close")]).map { "\($0.0): \($0.1)" }
        }

        struct Answer {
            var status: String
            var fields: [String]
            var body: Data
        }

        /// A request as the page's own would make it, from the phone (`/` a navigation, any other a same-origin fetch,
        /// `more` after), and the whole answer up to the endpoint's close; nil when it closed with nothing sent.
        func ask(_ target: String, _ more: [(String, String)] = []) async throws -> Answer? {
            var head = "GET \(target) HTTP/1.1\r\nHost: \(world.linux.name):\(NodeLinks.originPort)\r\n"
            head += target == "/" && more.isEmpty ? "Sec-Fetch-Site: none\r\nSec-Fetch-Mode: navigate\r\n" : "Sec-Fetch-Site: same-origin\r\n"
            for field in more { head += "\(field.0): \(field.1)\r\n" }
            let fd = try world.connect(to: linuxhost, from: world.phone)
            defer { Sys.close(fd) }
            _ = SocketIO.write(fd, Data((head + "\r\n").utf8))
            let got = await offPool { () -> [UInt8] in
                var got: [UInt8] = []
                while let chunk = SocketIO.read(fd, upTo: 65536, within: hangGuard), !chunk.isEmpty { got += chunk }
                return got
            }
            guard !got.isEmpty else { return nil }
            let text = Data(got)
            let end = try #require(text.range(of: Data("\r\n\r\n".utf8)), "an answer with a head")
            let lines = String(decoding: text[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            return Answer(status: lines[0], fields: Array(lines.dropFirst()), body: Data(text[end.upperBound...]))
        }

        /// Whether a request for `target` is closed with nothing answered, before any lookup: at step 4, or at step 3
        /// for a target the request head itself refuses (a fragment).
        func closedAtClassify(_ target: String, _ more: [(String, String)] = []) async throws -> Bool {
            let early = { [linuxhost] in linuxhost.outcomes.filter { $0.closedAt == .classify || $0.closedAt == .head }.count }
            let before = early()
            guard try await ask(target, more) == nil else { return false }
            return await eventually { early() > before }
        }
    }

    // MARK: The build

    func build(out: URL, _ more: [String] = []) async throws -> CommandRun {
        let home = scratch.url("build-home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return try await run(URL(fileURLWithPath: "/bin/bash"), [Self.script.path, "--out", out.path] + more, environment: scratchEnvironment(home))
    }

    /// Stale: the checked-in folder is what the build makes of `WebApp/` today, byte for byte, and made twice the same.
    @Test func theCommittedPageIsTodaysBuild() async throws {
        let out = scratch.url("built").appendingPathComponent("web")
        let ran = try await build(out: out)
        #expect(ran.status == 0, "\(ran.errors)")
        let fresh = try Self.files(in: out)
        let committed = try Self.files(in: Self.folder)
        #expect(Set(fresh.keys) == Set(committed.keys))
        for (path, body) in fresh {
            #expect(committed[path] == body, "\(path) is stale: run scripts/endpoint-web-build.sh (at each merge of WebApp/, as webapp-embed.sh)")
        }
    }

    @Test func theBuildIsAReadersAndNothingElse() throws {
        let files = try Self.files(in: Self.folder)
        let text = { (path: String) in String(data: try #require(files[path], "\(path)"), encoding: .utf8) ?? "" }
        // The constant, not a question asked of the address or of the node.
        #expect(try text("js/readerbuild.js").contains("export const READER = true;"))
        #expect(try !text("js/readerbuild.js").contains("location"))
        // The composer, the terminal, the settings, This node and the images are the reader's stand-ins.
        let source = packageFolder.appendingPathComponent("WebApp")
        for path in ["js/readerbuild.js", "js/views/composer.js", "js/views/terminal.js", "js/views/settings.js", "js/views/node.js", "js/images.js"] {
            let standIn = try Data(contentsOf: source.appendingPathComponent("reader").appendingPathComponent(String(path.dropFirst(3))))
            #expect(files[path] == standIn, "\(path)")
            #expect(files[path] != (try Data(contentsOf: source.appendingPathComponent(path))), "\(path)")
        }
        // The page's own policy, which the header's is sent over: the same, but for what a meta tag can't carry.
        let page = try text("index.html")
        let meta = WebSecurityHeaders.servePolicy.replacingOccurrences(of: "; frame-ancestors 'none'", with: "")
            + "; form-action 'none'; require-trusted-types-for 'script'; trusted-types 'none'"
        #expect(page.contains(#"<meta http-equiv="Content-Security-Policy" content="\#(meta)">"#))
        #expect(page.contains(#"<html lang="en" data-build="reader">"#))
        #expect(!page.contains("blob:") && !page.contains("manifest") && !page.contains("worker-src 'self'"))
    }
}
