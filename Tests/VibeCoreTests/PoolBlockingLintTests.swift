import Foundation
import Testing

/// No async test blocks a thread of Swift's cooperative pool on a wait, a read or a sleep: what blocks goes through
/// `offPool` (or an awaited helper built on it: `exited`, `RawClient.dialed`/`asked`/`head`/`frame`/`frames`,
/// `PageSocket.awaited…`), and the thread is given back while it waits.
///
/// 2026-11-30, v2's macOS runs: GitHub's macOS runner has 3 cores, so Swift Testing runs 3 tests at once on a pool of 3
/// threads. Tests that block those threads synchronously (a socket's poll, a semaphore's wait, `patiently`, a sleep)
/// can hold all three, and on macOS, while every pool thread is blocked, the kernel starts no thread for
/// `DispatchQueue.global()` either: whatever the code under test does there (the tailnet listener's login check) never
/// runs, and the readers time out after 30 s ('no head:', TailnetWebTests). One test can starve another's reply.
///
/// Read under Tests/, outside comments and string literals (`WallClockWaitLintTests.code`):
///  - each async `@Test` function's body, and each `Task.detached { }` body anywhere (it runs on the same pool);
///  - in them, each `blocking` name below, unless it's inside a closure that runs elsewhere: `offPool { }`,
///    `Thread { }`, `Thread.detachNewThread { }`, a queue's `.async { }`/`.asyncAfter(…) { }`, or a closure handed to a
///    type's initializer (`LeadVaultV2Client { }`; `Task { }` isn't one), by label (`write: { }`) or stored
///    (`x = { }`): a stand-in the code under test calls on its own threads;
///  - unless the line awaits before it (`await until { }`, the awaited `until`, isn't LiveScratch's blocking one).
/// A test on the main actor (`@MainActor` on it or on its type) runs on the main thread, not on the pool, and isn't read.
/// A sync `@Test` body holds a pool thread too: the same rule reads them, and their findings are `syncPending`, a
/// count that may only shrink (a follow-up converts them).
///
/// Known misses: a blocking call hidden in a helper whose name isn't in `blocking` (a rig's `stop()` that waits for a
/// child, a fixture's own reads); a closure handed over positionally and run inline. Known false positives: a trailing
/// closure the code under test runs on its own queue (allowed by name below, each with its reason).
struct PoolBlockingLintTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let scratch = Scratch()

    /// A blocking call: what it is, its pattern (Foundation's expressions), and a pattern that, found on its line,
    /// spares it (nil: none).
    static let blocking: [(what: String, pattern: String, spare: String?)] = [
        // A semaphore's, a group's, a condition's or a Patience's wait, a process's exit, a bounded wait for either.
        // Spared: a look that doesn't wait (a zero timeout).
        ("a wait", #"\.wait\("#, #"\.wait\(0\)"#),
        ("a wait", #"\.waitUntilExit\("#, nil),
        ("a wait", #"(?<![\w.])patiently\("#, nil),
        ("a wait", #"\.waited\("#, nil),
        ("a wait", #"(?<![\w.])waitForEnd\("#, nil),
        // A child's reap: spared when it doesn't wait (WNOHANG), or reaps a child the same line just SIGKILLed.
        ("a wait", #"(?<![\w.])waitpid\("#, #"WNOHANG|kill\([^;]*SIGKILL\)[^;]*;.*waitpid\("#),
        // A socket's: spared, a poll that doesn't wait (a zero timeout).
        ("a read", #"(?<![\w.])poll\("#, #"(?<![\w.])poll\([^,]+,[^,]+,\s*0\s*\)"#),
        ("a read", #"(?<![\w.])(?<!func )(recv|accept)\("#, #"MSG_DONTWAIT"#),
        // Helpers that hide one: RawClient's reads (WebSecurityTests); the page sockets LivePage (LiveScratch) and TermPage
        // (TerminalRelayTests): their upgrade, `until` and `next` (by the names the suites give them: `page`, `socket`).
        ("a read", #"\.(nextFrame|framesUntilClosed|readHead|readToEnd)\("#, nil),
        ("a read", #"\bRawClient\.ask\("#, nil),
        ("a read", #"\.upgrade\(host:"#, nil),
        ("a read", #"\.until\s*[({]"#, nil),
        ("a read", #"\b(LivePage|TermPage)\(port:"#, nil),
        ("a read", #"\bTermPage\.paired\("#, nil),
        ("a read", #"(?<![\w.])(page|socket)\.next\(\)"#, nil),
        ("a read", #"\bLiveScratch\.(open|confirm)\("#, nil),
        // A request to a host and its reply, on a socket (VibeCore's HostCall).
        ("a read", #"\bHostCall\.\w+\("#, nil),
        ("a sleep", #"Thread\.sleep\("#, nil),
        ("a sleep", #"(?<![\w.])(?<!func )(usleep|sleep|nanosleep)\s*\("#, nil),
    ]

    /// A type's declaration at the top of a file, and its attributes, on its line or the lines before (group 1).
    static let typeDeclaration = try! NSRegularExpression(
        pattern: #"^((?:@[\w.]+(?:\([^\n]*\))?[ \t]*(?:\n|[ \t]))*)(?:(?:final|private|fileprivate|public)\s+)*(?:struct|class|extension|enum|actor)\s+\w+"#,
        options: .anchorsMatchLines)
    static let compiled: [(what: String, pattern: NSRegularExpression, spare: NSRegularExpression?)] = blocking.map {
        (what: $0.what, pattern: try! NSRegularExpression(pattern: $0.pattern), spare: $0.spare.map { try! NSRegularExpression(pattern: $0) })
    }
    /// An `await` in the statement before the call (no `;` between): the awaited helper of that name.
    static let awaited = try! NSRegularExpression(pattern: #"\bawait\b[^;]*$"#)
    /// A line whose `{` opens a condition's, a loop's or a handler's block, which runs inline.
    static let controlFlow = try! NSRegularExpression(pattern: #"^\s*(if|else|while|for|guard|catch|switch|repeat|do|defer)\b"#)

    /// The uses kept, by file and a text on the line, each with its reason. One that matches nothing any more fails.
    static let allowed: [(path: String, text: String, reason: String)] = [
        // Stand-ins the code under test calls on its own threads, handed over by a trailing closure.
        ("Tests/VibeCoreTests/ProcessTableTests.swift", "reads.read(within: 0.3) { _ in release.wait(); return 1 }", "the read's stand-in, run by ProcessTable on a thread of its own under the 0.3 s limit the test checks"),
        ("Tests/VibeCoreTests/LeadAdvanceTests.swift", "release.wait()", "inside `server.background { }`: the server's pass, on its own queue, held until the test lets it go"),
        ("Tests/VibeCoreTests/LeadRecordsTests.swift", "release.wait()", "inside `server.background { }`: the server's pass, on its own queue, held until the test lets it go"),
        ("Tests/VibeCoreTests/SteerTests.swift", "_ = patiently(go, hangGuard)", "inside `SteerInbox.RewriteSeams.set(inbox) { }`: the rewrite's seam, run by the withdraw on the test's own Thread, held there until the test has read the inbox"),
        ("Tests/VibeNodeTests/ChangesTests.swift", "letGo.wait()", "inside `changes.subscribe { }`: the subscriber, called on the feed's queue, held until the test sent the rest"),
        ("Tests/VibeNodeTests/LivePageTests.swift", "connection.nextFrame()", "inside `standIn.start { }`: the stand-in server's connection, on its own thread"),
        ("Tests/VibeNodeTests/RequestsTests.swift", "_ = patiently(answer, 120)", "inside `requests(stub) { }`: the stub host's handler, on the stub's thread, held until the test answers"),
        ("Tests/VibeNodeTests/PageTighteningTests.swift", "default: return try HostCall.vault(request, socket: socket)", "inside `LeadVault(folder: …) { }`: the cards' vault, called by the node on its vault's queue"),
        // A nested function the test calls only through offPool.
        ("Tests/VibeHostTests/MacCheckedLastTests.swift", "ps.waitUntilExit()", "in `state()`, which the test calls only as `await offPool { state() }`"),
        // A HostCall function that opens no socket.
        ("Tests/VibeHostTests/HostCallLookTests.swift", "HostCall.vaultTimeout(for:", "a pure function of the request and the two patiences: it reads and waits on nothing"),
        ("Tests/VibeCoreTests/HostCallWaitTests.swift", "#expect(HostCall.timedOut(", "a pure function of the step and the two times, the words it says: it reads and waits on nothing"),
        // A reap of a child the same statement just SIGKILLed.
        ("Tests/VibeCoreTests/MacSleepLimitsTests.swift", "defer { kill(run.processIdentifier, SIGKILL); waitForEnd(run) }", "the defer's reap of the run it SIGKILLs first: it has ended"),
    ]

    /// The number of sync `@Test` bodies with a blocking call: may only go down. A follow-up makes them async and
    /// moves their waits off the pool.
    static let syncPending = 129

    /// A `{` opens a closure that runs elsewhere when the code before it on its line ends so.
    static let elsewhereExpression = try! NSRegularExpression(pattern: elsewhere)
    static let elsewhere = #"(\boffPool|\bThread\.detachNewThread|\.async(After)?(\([^()]*\))?|(?<!\bin )(?<!switch )(?<!case )(?<!-> )\b(?!Task\b)[A-Z]\w*(\([^()]*\))?|\b\w+:|[^=!<>]=)\s*$"#

    /// The index just past the `}` that closes the `{` at `open` in `bytes` (comments and strings already blanked).
    static func closing(_ bytes: [UInt8], _ open: Int) -> Int {
        var depth = 0
        var at = open
        while at < bytes.count {
            if bytes[at] == UInt8(ascii: "{") { depth += 1 }
            if bytes[at] == UInt8(ascii: "}") {
                depth -= 1
                if depth == 0 { return at + 1 }
            }
            at += 1
        }
        return bytes.count
    }

    enum Body: String { case async, sync, detached }

    /// Each blocking call in `text`'s async `@Test` bodies, sync ones and `Task.detached` bodies: its line, its
    /// function (the test's name, or `Task.detached`), the body's kind, what it is, and the line as written.
    static func findings(in text: String) -> [(line: Int, test: String, body: Body, what: String, text: String)] {
        // Comments and strings blanked, and every byte past ASCII a space: a UTF-16 offset is then a byte offset.
        let bytes = Array(WallClockWaitLintTests.code(text).utf8).map { $0 < 0x80 ? $0 : UInt8(ascii: " ") }
        let blanked = String(decoding: bytes, as: UTF8.self)
        let source = blanked as NSString
        let original = text.split(separator: "\n", omittingEmptySubsequences: false)
        func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
        var lineStarts: [Int] = [0]
        for (index, byte) in bytes.enumerated() where byte == UInt8(ascii: "\n") { lineStarts.append(index + 1) }
        /// The 1-based line of the byte at `offset`.
        func line(at offset: Int) -> Int {
            var low = 0, high = lineStarts.count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if lineStarts[middle] <= offset { low = middle } else { high = middle - 1 }
            }
            return low + 1
        }

        var bodies: [(name: String, kind: Body, open: Int, close: Int)] = []
        let all = NSRange(location: 0, length: source.length)
        for test in regex(#"@Test\b"#).matches(in: blanked, range: all) {
            let after = NSRange(location: test.range.upperBound, length: source.length - test.range.upperBound)
            guard let function = regex(#"\bfunc\s+(\w+)"#).firstMatch(in: blanked, range: after) else { continue }
            let name = source.substring(with: function.range(at: 1))
            // A test on the main actor (its own attribute, or its type's, at the file's top level) runs on the main
            // thread, not on the pool.
            // Its attributes: from the line before the `@Test` (`@MainActor` above it, or before it on its line) to `func`.
            let line = line(at: test.range.location)
            let from = lineStarts[max(0, line - 2)]
            let attributes = source.substring(with: NSRange(location: from, length: function.range.location - from))
            let before = NSRange(location: 0, length: test.range.location)
            let type = Self.typeDeclaration.matches(in: blanked, range: before).last
            if attributes.contains("@MainActor") || type.map({ source.substring(with: $0.range(at: 1)).contains("@MainActor") }) == true { continue }
            let start = function.range.upperBound
            guard let open = bytes[start...].firstIndex(of: UInt8(ascii: "{")) else { continue }
            let signature = String(decoding: bytes[start..<open], as: UTF8.self)
            let kind: Body = signature.range(of: #"\basync\b"#, options: .regularExpression) != nil ? .async : .sync
            bodies.append((name, kind, open, closing(bytes, open)))
        }
        for detached in regex(#"\bTask\.detached\b[^{\n]*\{"#).matches(in: blanked, range: all) {
            let open = detached.range.upperBound - 1
            bodies.append(("Task.detached", .detached, open, closing(bytes, open)))
        }

        let lines = blanked.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let elsewhere = Self.elsewhereExpression
        var found: [(Int, String, Body, String, String)] = []
        var seen = Set<Int>()
        for body in bodies {
            // The closures in it that run elsewhere.
            var away: [Range<Int>] = []
            for at in (body.open + 1)..<max(body.open + 1, body.close - 1) where bytes[at] == UInt8(ascii: "{") {
                let number = line(at: at)
                let before = String(decoding: bytes[lineStarts[number - 1]..<at], as: UTF8.self)
                // A condition's or a loop's block runs inline, whatever word ends the condition (`errno == EINTR {`).
                let statement = before.range(of: #"[^{};]*$"#, options: .regularExpression).map { String(before[$0]) } ?? before
                let inline = Self.controlFlow.firstMatch(in: statement, range: NSRange(location: 0, length: (statement as NSString).length)) != nil
                if !inline, elsewhere.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) != nil {
                    away.append(at..<closing(bytes, at))
                }
            }
            let first = line(at: body.open), last = line(at: max(body.open, body.close - 1))
            for number in first...last where !seen.contains(number) {
                let start = lineStarts[number - 1]
                let text = lines[number - 1]
                // Only the body's part of its first and last lines.
                let from = number == first ? body.open - start : 0
                let to = number == last ? min(text.utf8.count, body.close - start) : text.utf8.count
                guard from < to else { continue }
                let whole = NSRange(location: 0, length: text.utf8.count)
                rules: for rule in compiled {
                    for match in rule.pattern.matches(in: text, range: whole) {
                        let offset = match.range.location
                        guard offset >= from, offset < to, !away.contains(where: { $0.contains(start + offset) }) else { continue }
                        // An awaited call on this line before it: the awaited helper of that name.
                        guard Self.awaited.firstMatch(in: text, range: NSRange(location: 0, length: offset)) == nil else { continue }
                        if let spare = rule.spare, spare.firstMatch(in: text, range: whole) != nil { continue }
                        found.append((number, body.name, body.kind, rule.what, String(original[number - 1])))
                        seen.insert(number)
                        break rules
                    }
                }
            }
        }
        return found.sorted { $0.0 < $1.0 }
    }

    /// Each finding under `tree`/Tests that `allowed` doesn't list, as "PATH:LINE: WHAT in TEST", split into the async
    /// and detached bodies' (refused) and the sync bodies' (pending: their tests, "PATH TEST"), and the indices of the
    /// allowed entries met.
    static func scan(_ tree: URL = repo) throws -> (found: [String], pending: Set<String>, used: Set<Int>) {
        let tests = tree.appendingPathComponent("Tests")
        let files = (FileManager.default.subpaths(atPath: tests.path) ?? []).filter { $0.hasSuffix(".swift") }.sorted()
        var found: [String] = []
        var pending = Set<String>()
        var used = Set<Int>()
        for file in files {
            let path = "Tests/" + file
            for finding in findings(in: try String(contentsOf: tests.appendingPathComponent(file), encoding: .utf8)) {
                if let index = allowed.firstIndex(where: { WallClockWaitLintTests.names($0.path, path) && finding.text.contains($0.text) }) {
                    used.insert(index)
                } else if finding.body == .sync {
                    pending.insert("\(path) \(finding.test)")
                } else {
                    found.append("\(path):\(finding.line): \(finding.what) in \(finding.test)")
                }
            }
        }
        return (found, pending, used)
    }

    @Test func noAsyncTestBlocksAPoolThread() throws {
        let (found, pending, used) = try Self.scan()
        #expect(found.isEmpty, """
            \(found.count) blocking calls on Swift's cooperative pool, in an async test or a Task.detached body: move each \
            off the pool (`await offPool { … }`, `exited(_:)`, RawClient's awaited `dialed`/`asked`/`head`/`frame`/`frames`); \
            one that doesn't block (a closure the code under test runs on its own queue) goes in \
            PoolBlockingLintTests.allowed with its reason:
            \(found.joined(separator: "\n"))
            """)
        let stale = Self.allowed.indices.filter { !used.contains($0) }.map { "\(Self.allowed[$0].path): \(Self.allowed[$0].text)" }
        #expect(stale.isEmpty, "allowed, and no such line any more: \(stale)")
        #expect(Self.allowed.allSatisfy { !$0.reason.isEmpty })
        #expect(pending.count <= Self.syncPending, """
            \(pending.count) sync tests block a pool thread, more than the \(Self.syncPending) pending: make the new one \
            async and move its wait off the pool:
            \(pending.sorted().joined(separator: "\n"))
            """)
        if pending.count < Self.syncPending {
            Issue.record("\(pending.count) sync tests block a pool thread, fewer than the \(Self.syncPending) pending: lower syncPending to \(pending.count)")
        }
    }

    /// The rule on a fixture: each blocking form in an async test, a sync test and a detached body; not one sent off the
    /// pool, handed over as a stand-in, awaited, a zero-timeout poll, a non-waiting reap, a comment or a string.
    @Test func theRuleFindsEachForm() {
        let fixture = #"""
            struct T {
                @Test func reads() async throws {
                    _ = done.wait(timeout: .now() + 5)
                    #expect(patiently(sent, 5) == .success)
                    let frames = try client.framesUntilClosed()
                    var fds = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0)]
                    _ = poll(&fds, 1, 5_000)
                    _ = poll(&fds, 1, 0)
                    _ = waitpid(pid, &status, WNOHANG)
                    defer { kill(pid, SIGKILL); waitpid(pid, &status, 0) }
                    Thread.sleep(forTimeInterval: 0.1)
                    let got = try await offPool { try client.readHead() }
                    queue.async { _ = gate.wait() }
                    if ready { queue.async { _ = gate.wait() } }
                    let rig = Rig(write: { real in release.wait(); try real() })
                    store.lookup = { gate.wait(); return nil }
                    #expect(await until { done })
                    let replied = try #require(try socket.until { $0.id == "1" })
                    // gate.wait() in a comment
                    log("usleep(5) in a string")
                    group.addTask { recv(fd, &buffer, 1, 0) }
                    let vault = LeadVaultV2Client { request in gate.wait(); return .ok }
                    world.work.async(flags: .barrier) { gate.wait() }
                    Thread.detachNewThread { _ = accept(fd, nil, nil) }
                    _ = recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
                    Task { gate.wait() }
                    if errno == EINTR { _ = poll(&fds, 1, 5_000) }
                    let x = await f(); gate.wait()
                }
                func helper() { gate.wait() }
                @Test func held() throws {
                    gate.wait()
                }
                func later() {
                    Task.detached { gate.wait() }
                }
                @MainActor @Test func onMain() async { gate.wait() }
            }
            @MainActor
            @Suite(.serialized)
            struct OnMain {
                @Test func stalls() async { Thread.sleep(forTimeInterval: 1) }
            }
            """#
        let found = Self.findings(in: fixture)
        #expect(found.map(\.line) == [3, 4, 5, 7, 11, 18, 21, 26, 27, 28, 32, 35])
        #expect(found.map(\.body) == [.async, .async, .async, .async, .async, .async, .async, .async, .async, .async, .sync, .detached])
        #expect(found.first?.test == "reads")
    }

    /// A blocking call planted in a sample tree's Tests is found by the same scan, with its file, line and test; a sync
    /// test's is pending, not refused.
    @Test func aPlantedBlockingCallIsFound() throws {
        let tree = scratch.url("pool-blocking")
        let planted = tree.appendingPathComponent("Tests/VibeNodeTests/Planted.swift")
        try FileManager.default.createDirectory(at: planted.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
            import Testing
            struct PlantedTests {
                @Test func readsOnThePool() async throws {
                    let client = try await RawClient.dialed(port: 1)
                    let head = try client.readHead()
                    #expect(head.status == 200)
                }
                @Test func waitsInSync() {
                    _ = patiently(gate, 5)
                }
            }
            """.write(to: planted, atomically: true, encoding: .utf8)
        let scanned = try Self.scan(tree)
        #expect(scanned.found == ["Tests/VibeNodeTests/Planted.swift:5: a read in readsOnThePool"])
        #expect(scanned.pending == ["Tests/VibeNodeTests/Planted.swift waitsInSync"])
    }
}
