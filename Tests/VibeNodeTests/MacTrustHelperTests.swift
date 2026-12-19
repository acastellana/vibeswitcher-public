import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The Mac's root helper (`MacTrustHelper`, the program `vibeswitcher-trust`; the two-node design, "The root helper"),
/// its own code on a scratch trust folder with this test's uid as root's, as `TrustHelperTests` runs Linux's script:
/// what the terminal shows is what is written; the file changes only from exactly `--from`, under the lock, on `yes`;
/// only an absent file is generation 0; the owner is derived from Tailscale at first creation; nothing in the folder
/// chain may be a link or another's. And the built program loads only the system's libraries.
struct MacTrustHelperTests {
    final class Fixture: @unchecked Sendable {
        static let uid: uid_t = 501
        let scratch = Scratch()
        let base: URL
        let folder: URL
        let terminal: URL
        let answer: URL
        private let lock = NSLock()
        private var statusText: String? = TwoNodeWorld.status(own: .init(id: "nMac2222CNTRL", name: "mac.tail1234.ts.net", address: "100.64.0.2"), peers: [])
        private var asked = 0

        init() throws {
            base = scratch.url("mac-trust")
            folder = base.appendingPathComponent("Library/Application Support/VibeSwitcher")
            terminal = base.appendingPathComponent("tty-out")
            answer = base.appendingPathComponent("tty-in")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base.path)
        }

        var trust: URL { folder.appendingPathComponent("node-\(Self.uid).trust") }
        var lockFile: URL { folder.appendingPathComponent(MacTrustHelper.lockName) }
        func trustText() -> String? { try? String(contentsOf: trust, encoding: .utf8) }
        func set(status: String?) { lock.withLock { statusText = status } }
        var statusAsked: Int { lock.withLock { asked } }

        var seams: MacTrustHelper.Seams {
            var seams = MacTrustHelper.Seams()
            seams.base = base.path
            seams.rootUID = getuid()
            seams.owner = { _, _ in 0 }
            seams.sudoUID = String(Self.uid)
            seams.status = { [self] in
                let text = lock.withLock { () -> String? in
                    asked += 1
                    return statusText
                }
                guard let text, let value = NodeWire.decode(NodeWire.Value.self, Data(text.utf8)) else { return .failure(.init("no answer")) }
                return .success(value)
            }
            seams.ttyOut = terminal.path
            seams.ttyIn = answer.path
            seams.lockWait = 0.3
            return seams
        }

        struct Run {
            var result: Result<String, MacTrustHelper.Refused>
            var terminal: String

            var said: String? { try? result.get() }
            var why: String { if case .failure(let refused) = result { return refused.why } else { return "" } }
            /// The bytes shown between the proposal's marks.
            var proposed: String? {
                guard let start = terminal.range(of: "----- the new file, exactly -----\n"), let end = terminal.range(of: "----- end (") else { return nil }
                return String(terminal[start.upperBound..<end.lowerBound])
            }
            var shownDigest: String? {
                terminal.split(separator: "\n").first { $0.hasPrefix("sha256 ") }.map { String($0.dropFirst(7)) }
            }
        }

        func run(_ arguments: [String], answer typed: String = "yes\n", _ configure: (inout MacTrustHelper.Seams) -> Void = { _ in }) throws -> Run {
            try? FileManager.default.removeItem(at: terminal)
            try Data(typed.utf8).write(to: answer)
            var seams = seams
            configure(&seams)
            let result = MacTrustHelper.change(arguments, seams: seams)
            return Run(result: result, terminal: (try? String(contentsOf: terminal, encoding: .utf8)) ?? "")
        }
    }

    static func key(_ digit: Character = "9") -> String { String(repeating: digit, count: 64) }
    static func node(_ key: String = key(), id: String = "nLinux11CNTRL", name: String = "linuxhost.tail1234.ts.net") -> String { "node \(key) \(id) \(name)" }
    static let header = "vibeswitcher-trust 1\n"
    static let owner = "owner \(TwoNodeWorld.userID) \(TwoNodeWorld.login)\n"
    static let peer = "peer \(key()) nLinux11CNTRL linuxhost.tail1234.ts.net\n"
    private func sha256(_ text: String) -> String { BuildInfo.sha256(of: Data(text.utf8)) }

    private func pinned() throws -> Fixture {
        let fixture = try Fixture()
        let first = try fixture.run(["--add", Self.node(), "--from", "0"])
        try #require(first.said != nil, "\(first.why)")
        return fixture
    }

    // MARK: What is shown is what is written

    @Test func printedBytesAreWrittenBytes() throws {
        let fixture = try Fixture()
        let run = try fixture.run(["--add", Self.node(), "--from", "0"])
        let written = try #require(fixture.trustText(), "\(run.why)")
        // The Mac's file: no `reads` line; the `node` line as a `peer` line, only its first word changed.
        #expect(written == Self.header + "generation 1\n" + Self.owner + Self.peer)
        #expect(run.proposed == written, "\(run.terminal)")
        #expect(run.shownDigest == sha256(written))
        #expect(run.said == "written: generation 1, \(sha256(written))")
        let read = try #require(MacTrustHelper.written(run.said ?? ""))
        #expect(read.generation == 1 && read.digest == sha256(written))
        // The disclosure at pin approval, the question last.
        #expect(run.terminal.contains(MacTrustHelper.disclosure) && run.terminal.contains("Removing the pin stops future sends; it can't recall what was sent."))
        #expect(run.terminal.hasSuffix("Type yes to write it: "))
        #expect(run.terminal.hasPrefix("vibeswitcher-trust: \(fixture.trust.path), generation 0 -> 1\n"))
        let mode = try #require(FileManager.default.attributesOfItem(atPath: fixture.trust.path)[.posixPermissions] as? Int)
        #expect(mode == 0o644)
        let lockMode = try #require(FileManager.default.attributesOfItem(atPath: fixture.lockFile.path)[.posixPermissions] as? Int)
        #expect(lockMode == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path).sorted() == [".trust.lock", "node-501.trust"])
        // What it wrote is what the node's reader takes.
        let reader = TrustReader(side: .mac, uid: Fixture.uid, base: fixture.base.path, owner: { _, _ in 0 })
        let file = try reader.read().get()
        #expect(file.generation == 1 && file.peers.map(\.line) == [Self.node()] && file.reads == nil)
    }

    @Test func aRemovalKeepsTheGenerationRisingWithNoPeerLeft() throws {
        let fixture = try pinned()
        let run = try fixture.run(["--remove", "nLinux11CNTRL", "--from", "1"])
        let written = try #require(fixture.trustText())
        #expect(written == Self.header + "generation 2\n" + Self.owner, "\(run.why)")
        #expect(run.said == "written: generation 2, \(sha256(written))")
        // A removal is no pin: no disclosure. The owner isn't asked of Tailscale again.
        #expect(!run.terminal.contains("Pinning linuxhost") && fixture.statusAsked == 1)
        let unknown = try fixture.run(["--remove", "nOther99CNTRL", "--from", "2"])
        #expect(unknown.why == "no peer has the stable id nOther99CNTRL" && fixture.trustText() == written)
        // And a pin again from there.
        let again = try fixture.run(["--add", Self.node(), "--from", "2"])
        #expect(again.said?.hasPrefix("written: generation 3, ") == true && fixture.trustText() == Self.header + "generation 3\n" + Self.owner + Self.peer)
    }

    // MARK: Arguments only

    @Test func theArgumentsAreCheckedBeforeAnythingIsOpened() throws {
        let fixture = try Fixture()
        let refused: [[String]] = [
            [], ["--add", Self.node()], ["--add", Self.node(), "--from"], ["--add", Self.node(), "--from", "0", "more"],
            ["--add", Self.node(), "--to", "0"], ["--add", Self.node(), "--from", "-1"], ["--add", Self.node(), "--from", "01"],
            ["--add", Self.node(), "--from", "9223372036854775807"], ["--add", Self.node(), "--from", "99999999999999999999"],
            ["--add", "peer \(Self.key()) nLinux11CNTRL linuxhost.tail1234.ts.net", "--from", "0"],
            ["--add", Self.node() + " ", "--from", "0"], ["--add", "node  \(Self.key()) nLinux11CNTRL linuxhost.tail1234.ts.net", "--from", "0"],
            ["--add", Self.node(Self.key().uppercased().replacingOccurrences(of: "9", with: "A")), "--from", "0"],
            ["--add", Self.node(String(Self.key().dropLast())), "--from", "0"],
            ["--add", Self.node(id: "n-1"), "--from", "0"], ["--add", Self.node(name: "linuxhost.example.com"), "--from", "0"],
            ["--add", Self.node(name: "Linuxhost.tail1234.ts.net"), "--from", "0"], ["--add", Self.node() + "\nreads on", "--from", "0"],
            ["--remove", "n 1", "--from", "0"], ["--remove", "../x", "--from", "0"],
            ["--reads", "on", "--from", "0"], ["--block", "nLinux11CNTRL", "--from", "0"], ["--unblock", "nLinux11CNTRL", "--from", "0"],
            ["--from", "0", "--add", Self.node()],
        ]
        for arguments in refused {
            let run = try fixture.run(arguments)
            #expect(run.said == nil, "\(arguments) was taken")
        }
        // Nothing was opened or made: no lock, no file, nothing shown, Tailscale not asked.
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.terminal.path) && fixture.statusAsked == 0)
    }

    @Test func anythingButYesChangesNothing() throws {
        let fixture = try pinned()
        let before = fixture.trustText()
        for typed in ["", "\n", "y\n", "Yes\n", "yes \n", " yes\n", "yes\r\n", "yess\n", "no\n", "yes yes yes yes yes yes\n"] {
            let run = try fixture.run(["--remove", "nLinux11CNTRL", "--from", "1"], answer: typed)
            #expect(run.why == "not `yes`" && fixture.trustText() == before, "typed \(typed.debugDescription)")
            #expect(run.proposed == Self.header + "generation 2\n" + Self.owner, "it was shown first")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path).sorted() == [".trust.lock", "node-501.trust"])
        // No terminal at all: nothing changes.
        let blind = try fixture.run(["--remove", "nLinux11CNTRL", "--from", "1"]) { $0.ttyOut = "/nonexistent/tty"; $0.ttyIn = "/nonexistent/tty" }
        #expect(blind.why.contains("no terminal") && fixture.trustText() == before)
    }

    // MARK: The generation

    @Test func aStaleFromChangesNothing() throws {
        let fixture = try pinned()
        let before = fixture.trustText()
        for start in ["0", "2", "7"] {
            let run = try fixture.run(["--remove", "nLinux11CNTRL", "--from", start])
            #expect(run.why.contains(start == "0" ? "is at generation 1, not 0" : "is at generation 1, not \(start)") && fixture.trustText() == before, "\(run.why)")
            #expect(run.terminal.isEmpty, "nothing is proposed from a stale generation")
        }
        // An absent file is generation 0 and nothing else.
        let fresh = try Fixture()
        let run = try fresh.run(["--add", Self.node(), "--from", "1"])
        #expect(run.why.contains("is absent (generation 0), not at generation 1") && fresh.trustText() == nil && fresh.statusAsked == 0)
    }

    @Test func twoChangesFromOneGenerationOneLands() throws {
        let fixture = try pinned()
        let second = Self.node(Self.key("a"), id: "nBox4567CNTRL", name: "box.tail1234.ts.net")
        let first = try fixture.run(["--add", second, "--from", "1"])
        let other = try fixture.run(["--remove", "nLinux11CNTRL", "--from", "1"])
        #expect(first.said != nil && other.why.contains("is at generation 2, not 1"))
        #expect(fixture.trustText() == Self.header + "generation 2\n" + Self.owner + Self.peer + "peer \(Self.key("a")) nBox4567CNTRL box.tail1234.ts.net\n")
    }

    @Test func aHeldLockTimesOutWithNothingChanged() throws {
        let fixture = try pinned()
        let before = fixture.trustText()
        // Another change holds the lock (another open file description, as another process has).
        // Granted at once: the fixture's change gave its lock back before it returned (the test below).
        let held = open(fixture.lockFile.path, O_RDWR | O_CLOEXEC)
        try #require(held >= 0, "the lock file can't be opened (errno \(errno))")
        defer { _ = close(held) }
        let taken = flock(held, LOCK_EX | LOCK_NB), code = errno
        try #require(taken == 0, "the fixture's change has returned and its lock is still held (errno \(code), EWOULDBLOCK is \(EWOULDBLOCK))")
        let run = try fixture.run(["--remove", "nLinux11CNTRL", "--from", "1"])
        #expect(run.why == "another change holds the trust" && fixture.trustText() == before && run.terminal.isEmpty)
        // Released: the same change lands.
        _ = flock(held, LOCK_UN)
        #expect(try fixture.run(["--remove", "nLinux11CNTRL", "--from", "1"]).said != nil)
    }

    /// Programs started from other threads, as the suites beside this one start theirs, until `stop()`.
    final class Spawning: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private let ended = DispatchGroup()

        /// A program that does nothing, where this system keeps it.
        static let program = ["/usr/bin/true", "/bin/true"].first { FileManager.default.isExecutableFile(atPath: $0) }

        init(threads: Int, program: String) {
            for _ in 0..<threads {
                ended.enter()
                Thread.detachNewThread { [self] in
                    defer { ended.leave() }
                    // Started and collected by `runToEnd` (posix_spawn, bounded waits); one that can't start is no matter.
                    while !lock.withLock({ stopped }) { _ = try? runToEnd(program, []) }
                }
            }
        }

        /// Returns once every thread has ended.
        func stop() {
            lock.withLock { stopped = true }
            ended.wait()
        }
    }

    /// A change gives its lock back before it returns, itself (`LOCK_UN`), not by closing its descriptor alone: `flock`
    /// holds until every copy of the descriptor is closed, and a program another thread is starting just then holds a
    /// copy until its `exec` (close-on-exec closes it only there). So a change made in this process straight after
    /// (a test's, here beside suites that start programs) found the lock held by nobody it could name: under load
    /// `aHeldLockTimesOutWithNothingChanged` failed 1 run in 6 on its own first `flock` (the audit's F1). Here programs
    /// are started from four threads all the while, and after each change the lock must be free at once.
    @Test func theLockIsFreeOnceAChangeReturnsWhateverElseTheProcessStarts() throws {
        let fixture = try pinned()
        let before = fixture.trustText()
        let program = try #require(Spawning.program, "no `true` to start")
        let spawning = Spawning(threads: 4, program: program)
        defer { spawning.stop() }
        for round in 1...60 {
            // A change that takes the lock, reads the trust and refuses.
            let run = try fixture.run(["--remove", "nOther99CNTRL", "--from", "1"])
            try #require(run.why == "no peer has the stable id nOther99CNTRL", "round \(round): \(run.why)")
            let probe = open(fixture.lockFile.path, O_RDWR | O_CLOEXEC)
            try #require(probe >= 0, "round \(round): the lock file can't be opened (errno \(errno))")
            let taken = flock(probe, LOCK_EX | LOCK_NB), code = errno
            // This probe's own lock goes the same way: given back, then closed.
            if taken == 0 { _ = flock(probe, LOCK_UN) }
            _ = close(probe)
            try #require(taken == 0, "round \(round): the change returned and its lock is still held (errno \(code), EWOULDBLOCK is \(EWOULDBLOCK))")
        }
        #expect(fixture.trustText() == before)
    }

    // MARK: First creation

    @Test func firstCreationDerivesTheOwnerFromTailscale() throws {
        let fixture = try Fixture()
        #expect(try fixture.run(["--add", Self.node(), "--from", "0"]).said != nil)
        #expect(fixture.trustText()?.contains("\n" + Self.owner) == true && fixture.statusAsked == 1)
        // Later changes keep the owner the file has, whatever Tailscale says now.
        fixture.set(status: nil)
        #expect(try fixture.run(["--remove", "nLinux11CNTRL", "--from", "1"]).said != nil)
        #expect(fixture.trustText() == Self.header + "generation 2\n" + Self.owner && fixture.statusAsked == 1)
    }

    @Test func noOwnerNoFirstFile() throws {
        let stopped = TwoNodeWorld.status(own: .init(id: "nMac2222CNTRL", name: "mac.tail1234.ts.net", address: "100.64.0.2"), peers: [])
            .replacingOccurrences(of: #""BackendState":"Running""#, with: #""BackendState":"Stopped""#)
        let tagged = TwoNodeWorld.status(own: .init(id: "nMac2222CNTRL", name: "mac.tail1234.ts.net", address: "100.64.0.2"), peers: [], tagged: ["nMac2222CNTRL"])
        for status in [nil, "{}", "not json", stopped, tagged] {
            let fixture = try Fixture()
            fixture.set(status: status)
            let run = try fixture.run(["--add", Self.node(), "--from", "0"])
            #expect(run.why.contains("so no first file is written") && fixture.trustText() == nil && run.terminal.isEmpty, "\(status ?? "no answer"): \(run.why)")
        }
    }

    @Test func peersAreBoundedAndNeverTwice() throws {
        let fixture = try pinned()
        for (line, why) in [(Self.node(Self.key(), id: "nBox4567CNTRL", name: "box.tail1234.ts.net"), "pinned already"),
                            (Self.node(Self.key("a")), "pinned already"),
                            (Self.node(Self.key("a"), id: "nBox4567CNTRL"), "pinned already")] {
            let run = try fixture.run(["--add", line, "--from", "1"])
            #expect(run.why.contains(why), "\(line): \(run.why)")
        }
        var generation = 1
        for (index, digit) in ["a", "b", "c"].enumerated() {
            let run = try fixture.run(["--add", Self.node(Self.key(Character(digit)), id: "nBox\(index)567CNTRL", name: "box-\(index).tail1234.ts.net"), "--from", String(generation)])
            #expect(run.said != nil, "\(run.why)")
            generation += 1
        }
        let fifth = try fixture.run(["--add", Self.node(Self.key("d"), id: "nBox9567CNTRL", name: "box-9.tail1234.ts.net"), "--from", "4"])
        #expect(fifth.why == "at most 4 peers")
    }

    // MARK: The file and its folders

    @Test func aMalformedFileRefusesTheEdit() throws {
        let good = Self.header + "generation 1\n" + Self.owner + Self.peer
        let malformed = [
            "", "\n", "vibeswitcher-trust 2\ngeneration 1\n" + Self.owner, Self.header + "generation 0\n" + Self.owner,
            Self.header + "generation 1\n", Self.header + "generation 1\n" + Self.owner + "reads off\n",
            good + "block nPhone33CNTRL\n", good + Self.peer, good.replacingOccurrences(of: "generation 1", with: "generation  1"),
            String(good.dropLast()), good + "\n", good.replacingOccurrences(of: "\n", with: "\r\n"),
            good + String(repeating: "#", count: 4096),
        ]
        for text in malformed {
            let fixture = try Fixture()
            try Data(text.utf8).write(to: fixture.trust)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.trust.path)
            for arguments in [["--add", Self.node(Self.key("a"), id: "nBox4567CNTRL", name: "box.tail1234.ts.net"), "--from", "1"], ["--remove", "nLinux11CNTRL", "--from", "1"],
                              ["--add", Self.node(), "--from", "0"]] {
                let run = try fixture.run(arguments)
                #expect(run.why.contains("it isn't edited") && fixture.trustText() == text && run.terminal.isEmpty, "\(text.prefix(60).debugDescription): \(run.why)")
            }
        }
        // A file others could write is no trust to build on.
        let fixture = try pinned()
        try FileManager.default.setAttributes([.posixPermissions: 0o664], ofItemAtPath: fixture.trust.path)
        let run = try fixture.run(["--remove", "nLinux11CNTRL", "--from", "1"])
        #expect(run.why.contains("writable by its group or others") && run.why.contains("it isn't edited"))
    }

    @Test func aSymlinkInTheChainRefuses() throws {
        let files = FileManager.default
        // The folder itself a link to one of the user's.
        let linked = try Fixture()
        let elsewhere = linked.base.appendingPathComponent("elsewhere")
        try files.createDirectory(at: elsewhere, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try files.removeItem(at: linked.folder)
        try files.createSymbolicLink(at: linked.folder, withDestinationURL: elsewhere)
        let run = try linked.run(["--add", Self.node(), "--from", "0"])
        let leftThere = try files.contentsOfDirectory(atPath: elsewhere.path)
        #expect(run.why.contains("is a link") && leftThere.isEmpty, "\(run.why)")
        // The trust file a link.
        let file = try pinned()
        let other = file.base.appendingPathComponent("other-trust")
        try files.moveItem(at: file.trust, to: other)
        try files.createSymbolicLink(at: file.trust, withDestinationURL: other)
        let before = try String(contentsOf: other, encoding: .utf8)
        let second = try file.run(["--remove", "nLinux11CNTRL", "--from", "1"])
        let after = try String(contentsOf: other, encoding: .utf8)
        #expect(second.why.contains("is a link") && second.why.contains("it isn't edited") && after == before, "\(second.why)")
        // The lock a link: never opened through.
        let locked = try Fixture()
        let target = locked.base.appendingPathComponent("lock-target")
        try files.createSymbolicLink(at: locked.lockFile, withDestinationURL: target)
        let third = try locked.run(["--add", Self.node(), "--from", "0"])
        #expect(third.said == nil && !files.fileExists(atPath: target.path) && locked.trustText() == nil, "\(third.why)")
        // A temporary file's name a link: unlinked, never written through.
        let temporary = try pinned()
        let victim = temporary.base.appendingPathComponent("victim")
        try Data("untouched\n".utf8).write(to: victim)
        try files.createSymbolicLink(at: temporary.folder.appendingPathComponent(".trust.new"), withDestinationURL: victim)
        #expect(try temporary.run(["--remove", "nLinux11CNTRL", "--from", "1"]).said != nil)
        #expect(try String(contentsOf: victim, encoding: .utf8) == "untouched\n")
    }

    @Test func aFolderOrLockOpenToOthersRefuses() throws {
        let files = FileManager.default
        for mode in [0o775, 0o757, 0o777] {
            let fixture = try Fixture()
            try files.setAttributes([.posixPermissions: mode], ofItemAtPath: fixture.folder.path)
            let run = try fixture.run(["--add", Self.node(), "--from", "0"])
            #expect(run.why.contains("writable by its group or others") && fixture.trustText() == nil, "\(run.why)")
        }
        // A folder above it.
        let above = try Fixture()
        try files.setAttributes([.posixPermissions: 0o777], ofItemAtPath: above.base.appendingPathComponent("Library").path)
        #expect(try above.run(["--add", Self.node(), "--from", "0"]).why.contains("Library is writable by its group or others"))
        // A folder not root's (the seam says whose).
        let users = try Fixture()
        let run = try users.run(["--add", Self.node(), "--from", "0"]) { seams in
            let folder = users.folder.path
            seams.owner = { path, _ in path == folder ? 501 : 0 }
        }
        #expect(run.why.contains("is not owned by root") && users.trustText() == nil)
        // A lock others can open.
        let lock = try Fixture()
        try Data().write(to: lock.lockFile)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lock.lockFile.path)
        #expect(try lock.run(["--add", Self.node(), "--from", "0"]).why.contains(".trust.lock is open to its group or others"))
        // A missing folder is never made by the helper: the install makes it.
        let missing = try Fixture()
        try files.removeItem(at: missing.folder)
        let none = try missing.run(["--add", Self.node(), "--from", "0"])
        #expect(none.why.contains("is missing") && !files.fileExists(atPath: missing.folder.path))
    }

    @Test func onlyRootThroughSudoRunsIt() throws {
        let fixture = try Fixture()
        let notRoot = try fixture.run(["--add", Self.node(), "--from", "0"]) { $0.rootUID = getuid() &+ 1 }
        #expect(notRoot.why == "run it with sudo: only root changes the trust")
        for uid in ["", "0", "root", "501 ", "-1", "0501", "99999999999"] {
            let run = try fixture.run(["--add", Self.node(), "--from", "0"]) { $0.sudoUID = uid }
            #expect(run.why.contains("run it with sudo from your own account"), "SUDO_UID \(uid.debugDescription): \(run.why)")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path).isEmpty)
        // The trust it edits is the sudo caller's own, by its uid.
        let other = try fixture.run(["--add", Self.node(), "--from", "0"]) { $0.sudoUID = "502" }
        #expect(other.said != nil && FileManager.default.fileExists(atPath: fixture.folder.appendingPathComponent("node-502.trust").path) && fixture.trustText() == nil)
    }

    // MARK: The program

    static let program = builtProducts.appendingPathComponent("vibeswitcher-trust")

    /// The built program, not root, changes nothing and says why; an argument error says the usage.
    @Test func theProgramRefusesWithoutRoot() async throws {
        let scratch = Scratch()
        var environment = scratchEnvironment(scratch.url("trust-home"))
        environment["SUDO_UID"] = nil
        let ran = try await run(Self.program, ["--add", Self.node(), "--from", "0"], environment: environment)
        #expect(ran.status == 1 && ran.output.isEmpty)
        // A test run as root (a container's) gets as far as sudo's own variable, which isn't there.
        let why = geteuid() == 0 ? "run it with sudo from your own account (SUDO_UID names whose trust this is)" : "run it with sudo: only root changes the trust"
        #expect(ran.errors == "vibeswitcher-trust: \(why): nothing changed\n", "\(ran.errors)")
    }

    /// Root runs it: it loads only the system's libraries, by absolute path, and names no run path of its own (the
    /// install deletes the toolchain's and refuses any other; here the load commands themselves are read).
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/otool"), "needs otool (the Mac)"))
    func linksOnlySystemLibraries() async throws {
        let listed = try await run(URL(fileURLWithPath: "/usr/bin/otool"), ["-L", Self.program.path], environment: [:])
        try #require(listed.status == 0, "\(listed.errors)")
        let libraries = listed.output.split(separator: "\n").dropFirst().map { $0.trimmingCharacters(in: .whitespaces).components(separatedBy: " (").first ?? "" }
        #expect(!libraries.isEmpty)
        for library in libraries {
            #expect(library.hasPrefix("/usr/lib/") || (library.hasPrefix("/System/Library/Frameworks/") && library.contains(".framework/")), "it loads \(library)")
            #expect(!library.contains("..") && !library.hasPrefix("@"), "it loads \(library)")
        }
        let commands = try await run(URL(fileURLWithPath: "/usr/bin/otool"), ["-l", Self.program.path], environment: [:])
        #expect(!commands.output.contains("LC_DYLD_ENVIRONMENT"))
    }
}
