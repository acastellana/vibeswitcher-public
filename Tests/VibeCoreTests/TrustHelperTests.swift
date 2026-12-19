import Foundation
import Testing
@testable import VibeCore

/// The Linux root helper, `scripts/endpoint/vibeswitcher-trust` (the two-node design, "The pins", "The root helper" and
/// "Reopening, and who prunes the hint"): its own bytes run on a scratch trust folder (`TrustHelperFixture`), with this
/// test's uid as root's. What the terminal shows is what is written; the file changes only from exactly `--from`, under
/// the lock, on `yes`; only an absent file is generation 0; the endpoint's hint is folded above the committed watermark,
/// which never decreases; reopening is the helper's; and nothing in the folder chain may be a link or another's.
@Suite(.enabled(if: TrustHelperFixture.available, "needs /usr/bin/python3"))
struct TrustHelperTests {
    typealias Fixture = TrustHelperFixture

    static let header = "vibeswitcher-trust 1\n"
    static let owner = "owner 12345 user@example.com\n"
    static let peer = "peer \(Fixture.key()) nMac123CNTRL mac.tail1234.ts.net\n"

    /// A fixture whose trust file is already at generation 1: one peer, reads off.
    private func pinned() async throws -> Fixture {
        let fixture = try Fixture()
        let first = try await fixture.run(["--add", Fixture.node(), "--from", "0"])
        try #require(first.status == 0, "\(first.stderr)")
        return fixture
    }

    private func sha256(_ text: String) -> String { BuildInfo.sha256(of: Data(text.utf8)) }

    // MARK: What is shown is what is written

    @Test func printedBytesAreWrittenBytes() async throws {
        let fixture = try Fixture()
        let run = try await fixture.run(["--add", Fixture.node(), "--from", "0"])
        #expect(run.status == 0, "\(run.stderr)")
        let written = try #require(fixture.trustText())
        #expect(written == Self.header + "generation 1\n" + Self.owner + "reads off\n" + Self.peer)
        // The terminal showed exactly those bytes and their digest, and the last line says the same digest.
        #expect(run.proposed == written, "\(run.terminal)")
        #expect(run.shownDigest == sha256(written))
        #expect(run.stdout == "written: generation 1, \(sha256(written))\n")
        // The disclosure is printed at pin approval, and the answer is asked for last.
        #expect(run.terminal.contains("Pinning linuxhost sends it this Mac's session titles, first lines of waiting questions"))
        #expect(run.terminal.contains("Removing the pin stops future sends; it can't recall what was sent."))
        #expect(run.terminal.hasSuffix(TrustHelperRun.prompt))
        // The file is readable by all, written by root alone; no temporary file is left beside it.
        let mode = try #require(FileManager.default.attributesOfItem(atPath: fixture.trust.path)[.posixPermissions] as? Int)
        #expect(mode == 0o644)
        let lockMode = try #require(FileManager.default.attributesOfItem(atPath: fixture.lock.path)[.posixPermissions] as? Int)
        #expect(lockMode == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path).sorted() == [".trust.lock", "trust"])
    }

    @Test func theNodeLineIsWrittenVerbatimAsAPeerLine() async throws {
        let fixture = try await pinned()
        let line = Fixture.node(Fixture.key("a"), id: "nBox4567CNTRL", name: "box-2.tail1234.ts.net")
        let run = try await fixture.run(["--add", line, "--from", "1"])
        #expect(run.status == 0, "\(run.stderr)")
        // Only the first word changes: `node` becomes `peer`.
        let lines = try #require(fixture.trustText()).split(separator: "\n").map(String.init)
        #expect(lines.last == "peer" + line.dropFirst(4))
        #expect(lines[1] == "generation 2")
    }

    @Test func theArgumentsAreCheckedBeforeAnythingIsOpened() async throws {
        let fixture = try Fixture()
        // Folders that would refuse: the grammar is refused first, and nothing is shown, asked of Tailscale or locked.
        try FileManager.default.removeItem(at: fixture.base)
        let bad: [[String]] = [
            ["--add", "node \(Fixture.key("a").uppercased()) nMac123CNTRL mac.tail1234.ts.net", "--from", "0"],
            ["--add", "peer \(Fixture.key()) nMac123CNTRL mac.tail1234.ts.net", "--from", "0"],
            ["--add", "node \(Fixture.key())  nMac123CNTRL mac.tail1234.ts.net", "--from", "0"],
            ["--add", "node \(Fixture.key()) nMac123CNTRL mac.tail1234.ts.net.", "--from", "0"],
            ["--add", "node \(Fixture.key()) nMac123CNTRL mac.example.com", "--from", "0"],
            ["--add", "node \(Fixture.key()) nMac123CNTRL -mac.tail1234.ts.net", "--from", "0"],
            ["--add", "node \(Fixture.key()) nM! mac.tail1234.ts.net", "--from", "0"],
            ["--add", Fixture.node() + "\nreads on", "--from", "0"],
            ["--add", Fixture.node(), "--from", "01"],
            ["--add", Fixture.node(), "--from", "-1"],
            ["--add", Fixture.node()],
            ["--add", Fixture.node(), "--from", "0", "--reads", "on"],
            ["--remove", "abc", "--from", "1"],
            ["--block", "n/../CNTRL", "--from", "1"],
            ["--reads", "yes", "--from", "1"],
            ["--grant", "nMac123CNTRL", "--from", "1"],
            [],
        ]
        for arguments in bad {
            let run = try await fixture.run(arguments)
            #expect(run.status == 1, "\(arguments)")
            #expect(run.stderr.hasSuffix(": nothing changed\n"), "\(arguments): \(run.stderr)")
            #expect(!run.stderr.contains("can't be opened"), "refused on its grammar, before the folders: \(run.stderr)")
            #expect(run.terminal.isEmpty && run.stdout.isEmpty)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.tailscaleLog.path))
    }

    @Test func anythingButYesChangesNothing() async throws {
        let fixture = try await pinned()
        let before = try #require(fixture.trustText())
        for answer in ["y\n", "YES\n", "yes \n", " yes\n", "yes please\n", "no\n", "\n", nil] as [String?] {
            let run = try await fixture.run(["--reads", "on", "--from", "1"], answer: answer)
            #expect(run.status == 1, "\(answer ?? "nothing")")
            #expect(run.stderr.contains("not `yes`: nothing changed"), "\(run.stderr)")
            #expect(run.stdout.isEmpty)
            // The proposal was shown; the file is as it was.
            #expect(run.proposed?.contains("reads on\n") == true)
            #expect(fixture.trustText() == before)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path).sorted() == [".trust.lock", "trust"])
    }

    // MARK: The generation and the lock

    @Test func aStaleFromChangesNothing() async throws {
        let fixture = try await pinned()
        #expect(try await fixture.run(["--reads", "on", "--from", "1"]).status == 0)
        let before = try #require(fixture.trustText())
        // The same line again: the file moved on to generation 2.
        for from in ["1", "0", "3"] {
            let stale = try await fixture.run(["--reads", "off", "--from", from])
            #expect(stale.status == 1)
            #expect(stale.stderr.contains("is at generation 2, not \(from): nothing changed"), "\(stale.stderr)")
            #expect(stale.terminal.isEmpty, "nothing is proposed from a stale generation")
            #expect(fixture.trustText() == before)
        }
        // An absent file is generation 0 and nothing else.
        let empty = try Fixture()
        let run = try await empty.run(["--add", Fixture.node(), "--from", "1"])
        #expect(run.status == 1 && run.stderr.contains("is absent (generation 0), not at generation 1"), "\(run.stderr)")
        #expect(empty.trustText() == nil)
    }

    @Test func twoChangesFromOneGenerationOneLands() async throws {
        let fixture = try await pinned()
        // The first holds the lock at its prompt; the second, from the same generation, waits for it.
        let first = try fixture.start(["--reads", "on", "--from", "1"])
        #expect(await first.waitForProposal() != nil)
        let second = try fixture.start(["--block", "nPhone1CNTRL", "--from", "1"])
        await first.answer()
        let landed = await first.finish()
        #expect(landed.status == 0, "\(landed.stderr)")
        // The second reads the file only once it has the lock: generation 2 by then, so it proposes nothing.
        let refused = await second.finish()
        #expect(refused.status == 1)
        #expect(refused.stderr.contains("is at generation 2, not 1: nothing changed"), "\(refused.stderr)")
        #expect(refused.terminal.isEmpty)
        let now = try #require(fixture.trustText())
        #expect(now.contains("generation 2\n") && now.contains("reads on\n") && !now.contains("block "))
    }

    @Test func aHeldLockTimesOutWithNothingChanged() async throws {
        let fixture = try await pinned()
        let before = try #require(fixture.trustText())
        // Another change holds the lock: a process with the lock file flocked, until its input ends.
        let held = fixture.root.appendingPathComponent("held")
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: Fixture.python)
        holder.arguments = ["-I", "-S", "-c", """
            import fcntl, os, sys
            fd = os.open(sys.argv[1], os.O_RDWR)
            fcntl.flock(fd, fcntl.LOCK_EX)
            open(sys.argv[2], "w").close()
            sys.stdin.read()
            """, fixture.lock.path, held.path]
        let input = Pipe()
        holder.standardInput = input
        try holder.run()
        defer { if holder.isRunning { holder.terminate() } }
        #expect(await eventually { FileManager.default.fileExists(atPath: held.path) || !holder.isRunning })
        try #require(holder.isRunning, "the lock's holder ended early")
        let run = try await fixture.run(["--remove", "nMac123CNTRL", "--from", "1"], lockWait: 0.2)
        #expect(run.status == 1)
        #expect(run.stderr.contains("another change holds the trust: nothing changed"), "\(run.stderr)")
        #expect(run.terminal.isEmpty && run.stdout.isEmpty)
        #expect(fixture.trustText() == before)
        // Once it is let go, the same line lands.
        try input.fileHandleForWriting.close()
        #expect(await exited(holder))
        #expect(try await fixture.run(["--remove", "nMac123CNTRL", "--from", "1"]).status == 0)
    }

    // MARK: First creation

    @Test func firstCreationDerivesTheOwnerAndWritesReadsOff() async throws {
        let fixture = try Fixture(status: Fixture.status(user: 1234567890123456, login: "someone@github"))
        let run = try await fixture.run(["--add", Fixture.node(), "--from", "0"])
        #expect(run.status == 0, "\(run.stderr)")
        #expect(fixture.trustText() == Self.header + "generation 1\nowner 1234567890123456 someone@github\nreads off\n" + Self.peer)
        // Asked of the fixture `tailscale`, once, as `status --json`.
        #expect(try String(contentsOf: fixture.tailscaleLog, encoding: .utf8) == "status --json\n")
        // Later edits keep the owner line byte for byte and never ask again, whatever Tailscale says by then.
        try fixture.setStatus(Fixture.status(user: 99, login: "another@example.com"))
        try FileManager.default.removeItem(at: fixture.tailscaleLog)
        #expect(try await fixture.run(["--reads", "off", "--from", "1"]).status == 0)
        #expect(fixture.trustText()?.contains("\nowner 1234567890123456 someone@github\n") == true)
        #expect(!FileManager.default.fileExists(atPath: fixture.tailscaleLog.path))
    }

    @Test func noOwnerNoFirstFile() async throws {
        let unreadable = [
            Fixture.status(state: "NeedsLogin"),
            Fixture.status(tags: "[\"tag:server\"]"),
            Fixture.status(user: 0),
            Fixture.status(login: ""),
            Fixture.status(login: "two words"),
            "{\"BackendState\":\"Running\",\"Self\":{\"UserID\":12345},\"User\":{}}",
            "not json",
        ]
        for status in unreadable {
            let fixture = try Fixture(status: status)
            let run = try await fixture.run(["--add", Fixture.node(), "--from", "0"])
            #expect(run.status == 1, "\(status)")
            #expect(run.stderr.contains("Tailscale account can't be read") && run.stderr.hasSuffix(": nothing changed\n"), "\(status): \(run.stderr)")
            #expect(run.terminal.isEmpty && fixture.trustText() == nil)
        }
        // A `tailscale` others than root could change, or a link to one, is never run.
        let fixture = try Fixture()
        try FileManager.default.setAttributes([.posixPermissions: 0o775], ofItemAtPath: fixture.tailscale.path)
        var run = try await fixture.run(["--add", Fixture.node(), "--from", "0"])
        #expect(run.status == 1 && run.stderr.contains("others than root can change it"), "\(run.stderr)")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.tailscale.path)
        let link = fixture.root.appendingPathComponent("tailscale-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.tailscale)
        fixture.overrides["tailscale"] = link.path
        run = try await fixture.run(["--add", Fixture.node(), "--from", "0"])
        #expect(run.status == 1 && run.stderr.contains("is a link"), "\(run.stderr)")
        #expect(!FileManager.default.fileExists(atPath: fixture.tailscaleLog.path) && fixture.trustText() == nil)
    }

    // MARK: Edits

    @Test func peersAreBoundedAndNeverTwice() async throws {
        let fixture = try await pinned()
        let before = try #require(fixture.trustText())
        // The same key, stable id or name again is refused.
        for line in [Fixture.node(Fixture.key(), id: "nOther1CNTRL", name: "other.tail1234.ts.net"),
                     Fixture.node(Fixture.key("b"), id: "nMac123CNTRL", name: "other.tail1234.ts.net"),
                     Fixture.node(Fixture.key("b"), id: "nOther1CNTRL", name: "mac.tail1234.ts.net")] {
            let run = try await fixture.run(["--add", line, "--from", "1"])
            #expect(run.status == 1 && run.stderr.contains("appears twice among the peers"), "\(run.stderr)")
        }
        #expect(fixture.trustText() == before)
        // Four peers at most.
        for (index, digit) in ["a", "b", "c"].enumerated() {
            let line = Fixture.node(Fixture.key(Character(digit)), id: "nPeer\(digit)1CNTRL", name: "peer-\(digit).tail1234.ts.net")
            #expect(try await fixture.run(["--add", line, "--from", "\(index + 1)"]).status == 0)
        }
        let fifth = try await fixture.run(["--add", Fixture.node(Fixture.key("d"), id: "nPeerd1CNTRL", name: "peer-d.tail1234.ts.net"), "--from", "4"])
        #expect(fifth.status == 1 && fifth.stderr.contains("at most 4 peers"), "\(fifth.stderr)")
        // A removal names a pinned peer; the generation is kept when no peer is left.
        let unknown = try await fixture.run(["--remove", "nNobody1CNTRL", "--from", "4"])
        #expect(unknown.status == 1 && unknown.stderr.contains("no peer has the stable id nNobody1CNTRL"), "\(unknown.stderr)")
        for (index, id) in ["nMac123CNTRL", "nPeera1CNTRL", "nPeerb1CNTRL", "nPeerc1CNTRL"].enumerated() {
            #expect(try await fixture.run(["--remove", id, "--from", "\(index + 4)"]).status == 0)
        }
        #expect(fixture.trustText() == Self.header + "generation 8\n" + Self.owner + "reads off\n")
    }

    @Test func blocksAndReads() async throws {
        let fixture = try await pinned()
        #expect(try await fixture.run(["--reads", "on", "--from", "1"]).status == 0)
        #expect(try await fixture.run(["--block", "nPhone1CNTRL", "--from", "2"]).status == 0)
        #expect(fixture.trustText() == Self.header + "generation 3\n" + Self.owner + "reads on\n" + Self.peer + "block nPhone1CNTRL\n")
        let again = try await fixture.run(["--block", "nPhone1CNTRL", "--from", "3"])
        #expect(again.status == 1 && again.stderr.contains("already blocked"), "\(again.stderr)")
        let never = try await fixture.run(["--unblock", "nTablet1CNTRL", "--from", "3"])
        #expect(never.status == 1 && never.stderr.contains("isn't blocked"), "\(never.stderr)")
        // `--reads on` shows the disclosure; `--reads off` and a block don't need it.
        let off = try await fixture.run(["--reads", "off", "--from", "3"])
        #expect(off.status == 0 && !off.terminal.contains("Pinning linuxhost"))
        let on = try await fixture.run(["--reads", "on", "--from", "4"])
        #expect(on.status == 0 && on.terminal.contains("Pinning linuxhost"))
        #expect(try await fixture.run(["--unblock", "nPhone1CNTRL", "--from", "5"]).status == 0)
        #expect(fixture.trustText() == Self.header + "generation 6\n" + Self.owner + "reads on\n" + Self.peer)
    }

    // MARK: The hint

    /// The second review's revocation finding: a block and `--reads off` say that the live stream ends and no new
    /// reads are admitted, and that delivered bytes stay; nothing stronger is promised anywhere in the helper.
    @Test func revocationClaimsOnlyTheLiveStreamAndNewReads() async throws {
        let fixture = try await pinned()
        #expect(try await fixture.run(["--reads", "on", "--from", "1"]).status == 0)
        let block = try await fixture.run(["--block", "nPhone1CNTRL", "--from", "2"])
        #expect(block.status == 0, "\(block.stderr)")
        #expect(block.terminal.contains("\n" + TrustFile.revocationWords + "\n"), "\(block.terminal)")
        let off = try await fixture.run(["--reads", "off", "--from", "3"])
        #expect(off.status == 0 && off.terminal.contains("\n" + TrustFile.revocationWords + "\n"))
        // An unblock and `--reads on` reopen: they don't say it.
        let unblock = try await fixture.run(["--unblock", "nPhone1CNTRL", "--from", "4"])
        #expect(unblock.status == 0 && !unblock.terminal.contains(TrustFile.revocationWords))
        #expect(TrustFile.revocationWords.contains("ends the live stream") && TrustFile.revocationWords.contains("no new reads"))
        // No word of the helper, the trust file's or the hint's sources promises that a screen is emptied or data taken back.
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for file in ["scripts/endpoint/vibeswitcher-trust", "Sources/VibeCore/V2/Nodes/TrustFile.swift", "Sources/VibeCore/V2/Nodes/ServeHint.swift",
                     "Sources/VibeNode/Endpoint/EndpointControl.swift", "Sources/VibeNode/Endpoint/NodeEndpoint.swift"] {
            let text = try String(contentsOf: repo.appendingPathComponent(file), encoding: .utf8).lowercased()
            for claim in ["clears the screen", "erases", "wipes", "logs the device out", "signs the device out", "removes what was", "deletes what was", "can no longer see"] {
                #expect(!text.contains(claim), "\(file) claims more than a block does: \(claim)")
            }
        }
    }

    @Test func theHintIsFoldedIntoTheProposal() async throws {
        let fixture = try await pinned()
        #expect(try await fixture.run(["--reads", "on", "--from", "1"]).status == 0)
        // A device closed (7), then another (9): each becomes a block line, shown before the `yes`.
        try fixture.writeHint(next: 10, ["{\"n\":7,\"device\":\"nPhone1CNTRL\"}", "{\"n\":9,\"device\":\"nTablet1CNTRL\"}"])
        var run = try await fixture.run(["--block", "nWatch12CNTRL", "--from", "2"])
        #expect(run.status == 0, "\(run.stderr)")
        #expect(run.terminal.contains("folded from the turned-off hint:\n  7: block nPhone1CNTRL\n  9: block nTablet1CNTRL\n  hint-folded 9 (was 0)\n"), "\(run.terminal)")
        #expect(fixture.trustText() == Self.header + "generation 3\n" + Self.owner + "reads on\n" + Self.peer
            + "block nPhone1CNTRL\nblock nTablet1CNTRL\nblock nWatch12CNTRL\nhint-folded 9\n")
        #expect(run.proposed == fixture.trustText())
        // Turn off (12) folds as `reads off`, in an edit about something else.
        try fixture.writeHint(next: 13, ["{\"n\":9,\"device\":\"nTablet1CNTRL\"}", "{\"n\":12,\"off\":true}"])
        run = try await fixture.run(["--unblock", "nWatch12CNTRL", "--from", "3"])
        #expect(run.status == 0, "\(run.stderr)")
        #expect(run.terminal.contains("  12: reads off (turned off)\n  hint-folded 12 (was 9)\n"), "\(run.terminal)")
        #expect(fixture.trustText() == Self.header + "generation 4\n" + Self.owner + "reads off\n" + Self.peer
            + "block nPhone1CNTRL\nblock nTablet1CNTRL\nhint-folded 12\n")
        // An overflow entry means all reads closed: `reads off`, numbered like any other.
        #expect(try await fixture.run(["--reads", "on", "--from", "4"]).status == 0)
        try fixture.writeHint(next: 80, ["{\"n\":79,\"overflow\":true}"])
        run = try await fixture.run(["--block", "nWatch12CNTRL", "--from", "5"])
        #expect(run.status == 0 && run.terminal.contains("  79: reads off (the hint overflowed: all reads closed)\n"), "\(run.terminal)")
        #expect(fixture.trustText()?.contains("\nreads off\n") == true && fixture.trustText()?.hasSuffix("\nhint-folded 79\n") == true)
        // The helper never writes the hint.
        #expect(try String(contentsOf: fixture.hint, encoding: .utf8) == "{\"version\":1,\"next\":80,\"entries\":[{\"n\":79,\"overflow\":true}]}")
    }

    @Test func theWatermarkNeverDecreasesAndAFoldedEntryIsNotFoldedAgain() async throws {
        let fixture = try await pinned()
        try fixture.writeHint(next: 8, ["{\"n\":7,\"device\":\"nPhone1CNTRL\"}"])
        #expect(try await fixture.run(["--reads", "on", "--from", "1"]).status == 0)
        #expect(fixture.trustText()?.hasSuffix("block nPhone1CNTRL\nhint-folded 7\n") == true)
        // Unblocked while the endpoint still holds entry 7 (it prunes only after its reload): 7 is at the watermark, so
        // neither this edit nor the next folds it again.
        var run = try await fixture.run(["--unblock", "nPhone1CNTRL", "--from", "2"])
        #expect(run.status == 0 && !run.terminal.contains("folded from the turned-off hint"), "\(run.terminal)")
        run = try await fixture.run(["--reads", "on", "--from", "3"])
        #expect(run.status == 0 && !run.terminal.contains("folded from the turned-off hint"), "\(run.terminal)")
        #expect(fixture.trustText() == Self.header + "generation 4\n" + Self.owner + "reads on\n" + Self.peer + "hint-folded 7\n")
        // A hint with only lower numbers, or none, or gone: the watermark stays.
        try fixture.writeHint(next: 4, ["{\"n\":3,\"off\":true}"])
        #expect(try await fixture.run(["--block", "nWatch12CNTRL", "--from", "4"]).status == 0)
        try fixture.writeHint(next: 4, [])
        #expect(try await fixture.run(["--unblock", "nWatch12CNTRL", "--from", "5"]).status == 0)
        try FileManager.default.removeItem(at: fixture.hint)
        #expect(try await fixture.run(["--block", "nWatch12CNTRL", "--from", "6"]).status == 0)
        #expect(fixture.trustText() == Self.header + "generation 7\n" + Self.owner + "reads on\n" + Self.peer + "block nWatch12CNTRL\nhint-folded 7\n")
        // A later closing of the same device has a higher number: it is folded.
        try fixture.writeHint(next: 9, ["{\"n\":8,\"device\":\"nPhone1CNTRL\"}"])
        #expect(try await fixture.run(["--unblock", "nWatch12CNTRL", "--from", "7"]).status == 0)
        #expect(fixture.trustText() == Self.header + "generation 8\n" + Self.owner + "reads on\n" + Self.peer + "block nPhone1CNTRL\nhint-folded 8\n")
    }

    @Test func unblockAndReadsOnReopen() async throws {
        let fixture = try await pinned()
        // Closed by the hint and never folded yet: the reopening edit folds them and drops them in the same proposal,
        // the watermark moving past both, so the endpoint's prune takes them and they aren't folded again.
        try fixture.writeHint(next: 9, ["{\"n\":7,\"device\":\"nPhone1CNTRL\"}", "{\"n\":8,\"off\":true}"])
        var run = try await fixture.run(["--unblock", "nPhone1CNTRL", "--from", "1"])
        #expect(run.status == 0, "\(run.stderr)")
        #expect(fixture.trustText() == Self.header + "generation 2\n" + Self.owner + "reads off\n" + Self.peer + "hint-folded 8\n")
        run = try await fixture.run(["--reads", "on", "--from", "2"])
        #expect(run.status == 0 && run.terminal.contains("Pinning linuxhost"))
        #expect(fixture.trustText() == Self.header + "generation 3\n" + Self.owner + "reads on\n" + Self.peer + "hint-folded 8\n")
        // `--reads on` over an `off` folded in the same edit: the user's reopening wins, and the watermark covers it.
        try fixture.writeHint(next: 11, ["{\"n\":10,\"off\":true}"])
        run = try await fixture.run(["--reads", "on", "--from", "3"])
        #expect(run.status == 0 && run.terminal.contains("  10: reads off (turned off)\n"), "\(run.terminal)")
        #expect(fixture.trustText() == Self.header + "generation 4\n" + Self.owner + "reads on\n" + Self.peer + "hint-folded 10\n")
    }

    @Test func aClosingMadeAfterTheSnapshotIsKeptForTheNextWrite() async throws {
        let fixture = try await pinned()
        try fixture.writeHint(next: 8, ["{\"n\":7,\"device\":\"nPhone1CNTRL\"}"])
        #expect(try await fixture.run(["--reads", "on", "--from", "1"]).status == 0)
        // The helper has read the snapshot (7) and shows its unblock; before the `yes`, the device is closed again and
        // the endpoint gives that closing a new number (8).
        let unblock = try fixture.start(["--unblock", "nPhone1CNTRL", "--from", "2"])
        let proposal = try #require(await unblock.waitForProposal())
        #expect(TrustHelperRun.proposed(in: proposal) == Self.header + "generation 3\n" + Self.owner + "reads on\n" + Self.peer + "hint-folded 7\n")
        try fixture.writeHint(next: 9, ["{\"n\":8,\"device\":\"nPhone1CNTRL\"}"])
        #expect(await unblock.answer())
        let run = await unblock.finish()
        #expect(run.status == 0, "\(run.stderr)")
        // What was written is what was shown: the watermark is the snapshot's 7, so the endpoint's prune keeps 8 …
        #expect(fixture.trustText() == run.proposed)
        #expect(fixture.trustText()?.hasSuffix("hint-folded 7\n") == true)
        // … and the next write folds it: the device is blocked again.
        #expect(try await fixture.run(["--reads", "on", "--from", "3"]).status == 0)
        #expect(fixture.trustText() == Self.header + "generation 4\n" + Self.owner + "reads on\n" + Self.peer + "block nPhone1CNTRL\nhint-folded 8\n")
    }

    @Test func the65thBlockFoldsAsReadsOffAndARemovalStillSucceeds() async throws {
        let fixture = try await pinned()
        #expect(try await fixture.run(["--reads", "on", "--from", "1"]).status == 0)
        // 65 devices closed since the last write, and a peer removal: 64 block lines, the 65th as `reads off`, the peer gone.
        let entries = (1...65).map { "{\"n\":\($0),\"device\":\"nDev\(String(format: "%03d", $0))CNTRL\"}" }
        try fixture.writeHint(next: 66, entries)
        let run = try await fixture.run(["--remove", "nMac123CNTRL", "--from", "2"])
        #expect(run.status == 0, "\(run.stderr)")
        #expect(run.terminal.contains("  65: no room for another blocked device (at most 64, in 4096 bytes), so nDev065CNTRL is folded as `reads off`\n"), "\(run.terminal)")
        let blocks = (1...64).map { "block nDev\(String(format: "%03d", $0))CNTRL\n" }.joined()
        #expect(fixture.trustText() == Self.header + "generation 3\n" + Self.owner + "reads off\n" + blocks + "hint-folded 65\n")
        // A 65th block by hand is refused; the file's 64 stay.
        let more = try await fixture.run(["--block", "nOneMoreCNTRL", "--from", "3"])
        #expect(more.status == 1 && more.stderr.contains("at most 64 blocked devices"), "\(more.stderr)")
    }

    @Test func aMalformedHintFoldsAsReadsOffAndNeverBlocksARemoval() async throws {
        let malformed = [
            "not json", "[]", "{\"version\":2,\"next\":1,\"entries\":[]}", "{\"version\":1,\"entries\":[]}",
            "{\"version\":1,\"next\":3,\"entries\":[{\"n\":2}]}", "{\"version\":1,\"next\":3,\"entries\":[{\"n\":2,\"device\":\"x y\"}]}",
            "{\"version\":1,\"next\":3,\"entries\":[{\"n\":0,\"off\":true}]}", "{\"version\":1,\"next\":3,\"entries\":[{\"n\":2,\"off\":false}]}",
            "{\"version\":1,\"next\":3,\"entries\":[{\"n\":\"2\",\"off\":true}]}", "{\"version\":1,\"next\":3,\"entries\":[{\"n\":2,\"off\":true,\"more\":1}]}",
            "{\"version\":1,\"next\":3,\"entries\":[],\"more\":1}",
        ]
        for hint in malformed {
            let fixture = try await pinned()
            #expect(try await fixture.run(["--reads", "on", "--from", "1"]).status == 0)
            try Data(hint.utf8).write(to: fixture.hint)
            // Reopening is refused while the closures can't be read …
            let reopen = try await fixture.run(["--reads", "on", "--from", "2"])
            #expect(reopen.status == 1 && reopen.stderr.contains("the turned-off hint can't be read, so reads stay off"), "\(hint): \(reopen.stderr)")
            // … and a removal goes through, closing all reads on the way, the watermark where it was.
            let run = try await fixture.run(["--remove", "nMac123CNTRL", "--from", "2"])
            #expect(run.status == 0, "\(hint): \(run.stderr)")
            #expect(run.terminal.contains("the turned-off hint can't be read: folded as `reads off`, `hint-folded` unchanged"), "\(run.terminal)")
            #expect(fixture.trustText() == Self.header + "generation 3\n" + Self.owner + "reads off\n", "\(hint)")
        }
        // A link where the hint should be is unreadable too, never followed.
        let fixture = try await pinned()
        let target = fixture.root.appendingPathComponent("elsewhere")
        try Data("{\"version\":1,\"next\":1,\"entries\":[]}".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: fixture.hint, withDestinationURL: target)
        let run = try await fixture.run(["--reads", "on", "--from", "1"])
        #expect(run.status == 1 && run.stderr.contains("the turned-off hint can't be read"), "\(run.stderr)")
    }

    // MARK: Refusals

    @Test func aMalformedFileRefusesTheEdit() async throws {
        let good = Self.header + "generation 3\n" + Self.owner + "reads on\n" + Self.peer + "block nPhone1CNTRL\nhint-folded 7\n"
        let fixture = try Fixture()
        // The canonical file is taken as it is.
        try fixture.writeTrust(good)
        #expect(try await fixture.run(["--reads", "off", "--from", "3"]).status == 0)
        // The widest owner id and watermark both sides take, 2^63 - 1 (19 digits), and the Swift reader reads what the
        // helper writes with them (the blind check: the helper took 20 digits, the reader 18).
        let widest = Self.header + "generation 3\nowner 9223372036854775807 user@example.com\nreads on\n" + Self.peer + "hint-folded 9223372036854775807\n"
        let wide = try Fixture()
        try wide.writeTrust(widest)
        let edited = try await wide.run(["--reads", "off", "--from", "3"])
        #expect(edited.status == 0, "\(edited.stderr)")
        #expect(TrustFile.parse(Data(try #require(wide.trustText()).utf8), side: .linux).map(\.ownerID) == .success(Int(Int64.max)))
        let malformed: [String] = [
            "",
            "generation 3\n" + Self.owner + "reads on\n",
            "vibeswitcher-trust 2\ngeneration 3\n" + Self.owner + "reads on\n",
            Self.header + "generation 0\n" + Self.owner + "reads off\n",
            Self.header + "generation 03\n" + Self.owner + "reads off\n",
            Self.header + "generation 3\nreads on\n" + Self.owner,
            Self.header + "generation 3\n" + Self.owner + "reads maybe\n",
            Self.header + "generation 3\n" + Self.owner + Self.peer,
            Self.header + "generation 3\nowner 0 user@example.com\nreads on\n",
            Self.header + "generation 3\nowner 9223372036854775808 user@example.com\nreads on\n",
            Self.header + "generation 3\nowner 12345678901234567890 user@example.com\nreads on\n",
            Self.header + "generation 3\nowner 12345 two words\nreads on\n",
            Self.header + "generation 3\n" + Self.owner + "reads on\n" + Self.peer.dropLast(),
            Self.header + "generation 3\n" + Self.owner + "reads on \n" + Self.peer,
            Self.header + "generation 3\n" + Self.owner + "reads on\n\n" + Self.peer,
            Self.header + "generation 3\n" + Self.owner + "reads on\n" + Self.peer.replacingOccurrences(of: " nMac", with: "  nMac"),
            Self.header + "generation 3\n" + Self.owner + "reads on\n" + Self.peer.replacingOccurrences(of: "999", with: "99F"),
            Self.header + "generation 3\n" + Self.owner + "reads on\n" + Self.peer.replacingOccurrences(of: ".ts.net", with: ".ts.net."),
            Self.header + "generation 3\n" + Self.owner + "reads on\n" + Self.peer + Self.peer,
            Self.header + "generation 3\n" + Self.owner + "reads on\nblock nPhone1CNTRL\n" + Self.peer,
            Self.header + "generation 3\n" + Self.owner + "reads on\nblock nPhone1CNTRL\nblock nPhone1CNTRL\n",
            Self.header + "generation 3\n" + Self.owner + "reads on\nhint-folded 7\nblock nPhone1CNTRL\n",
            Self.header + "generation 3\n" + Self.owner + "reads on\nhint-folded 0\n",
            Self.header + "generation 3\n" + Self.owner + "reads on\ngrant everything\n",
            Self.header + "generation 3\n" + Self.owner + "reads on\n" + Self.peer.replacingOccurrences(of: "mac.", with: "m\u{e4}c."),
            Self.header + "generation 3\n" + Self.owner + "reads on\n" + String(repeating: "block nPhone1CNTRL\n", count: 300),
        ]
        for text in malformed {
            try fixture.writeTrust(text)
            for arguments in [["--reads", "off", "--from", "3"], ["--remove", "nMac123CNTRL", "--from", "3"], ["--add", Fixture.node(Fixture.key("a"), id: "nNew1234CNTRL", name: "new.tail1234.ts.net"), "--from", "0"]] {
                let run = try await fixture.run(arguments)
                #expect(run.status == 1, "\(text)")
                #expect(run.stderr.contains("is malformed") && run.stderr.contains("it isn't edited: nothing changed"), "\(text): \(run.stderr)")
                #expect(run.terminal.isEmpty)
            }
            #expect(fixture.trustText() == text, "left byte for byte")
        }
        // A file another account owns or could write isn't root's record.
        try fixture.writeTrust(good)
        try FileManager.default.setAttributes([.posixPermissions: 0o664], ofItemAtPath: fixture.trust.path)
        let run = try await fixture.run(["--reads", "off", "--from", "3"])
        #expect(run.status == 1 && run.stderr.contains("is open to others than root (mode 664)"), "\(run.stderr)")
    }

    @Test func aSymlinkInTheChainRefuses() async throws {
        // The account's folder a link to a real, well-formed one.
        var fixture = try await pinned()
        let moved = fixture.base.appendingPathComponent("etc/vibeswitcher/real")
        try FileManager.default.moveItem(at: fixture.folder, to: moved)
        try FileManager.default.createSymbolicLink(at: fixture.folder, withDestinationURL: moved)
        var run = try await fixture.run(["--reads", "on", "--from", "1"])
        #expect(run.status == 1 && run.stderr.contains("can't be opened, or is a link") && run.terminal.isEmpty, "\(run.stderr)")
        // A folder above it a link.
        fixture = try await pinned()
        let etc = fixture.base.appendingPathComponent("etc"), elsewhere = fixture.base.appendingPathComponent("etc-real")
        try FileManager.default.moveItem(at: etc, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: etc, withDestinationURL: elsewhere)
        run = try await fixture.run(["--reads", "on", "--from", "1"])
        #expect(run.status == 1 && run.stderr.contains("/etc can't be opened, or is a link") && run.terminal.isEmpty, "\(run.stderr)")
        // The trust file itself a link (to a well-formed file, or to nothing): never generation 0, never followed.
        fixture = try await pinned()
        let real = fixture.folder.appendingPathComponent("trust-real")
        try FileManager.default.moveItem(at: fixture.trust, to: real)
        for target in [real, fixture.folder.appendingPathComponent("nothing")] {
            try? FileManager.default.removeItem(at: fixture.trust)
            try FileManager.default.createSymbolicLink(at: fixture.trust, withDestinationURL: target)
            for from in ["1", "0"] {
                run = try await fixture.run(["--reads", "on", "--from", from])
                #expect(run.status == 1 && run.stderr.contains("/trust can't be opened, or is a link") && run.terminal.isEmpty, "\(run.stderr)")
            }
        }
        // The lock file a link.
        fixture = try await pinned()
        try FileManager.default.removeItem(at: fixture.lock)
        try FileManager.default.createSymbolicLink(at: fixture.lock, withDestinationURL: fixture.root.appendingPathComponent("lock-elsewhere"))
        run = try await fixture.run(["--reads", "on", "--from", "1"])
        #expect(run.status == 1 && run.stderr.contains("the lock file can't be opened, or is a link") && run.terminal.isEmpty, "\(run.stderr)")
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("lock-elsewhere").path))
    }

    @Test func aFolderOrLockOpenToOthersRefuses() async throws {
        var fixture = try await pinned()
        let before = try #require(fixture.trustText())
        for folder in [fixture.folder, fixture.base.appendingPathComponent("etc/vibeswitcher"), fixture.base] {
            try FileManager.default.setAttributes([.posixPermissions: 0o775], ofItemAtPath: folder.path)
            let run = try await fixture.run(["--reads", "on", "--from", "1"])
            #expect(run.status == 1 && run.stderr.contains("is open to others than root (mode 775)") && run.terminal.isEmpty, "\(run.stderr)")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        }
        // The lock is root's alone: a lock others could open could be held against every change.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.lock.path)
        let run = try await fixture.run(["--reads", "on", "--from", "1"])
        #expect(run.status == 1 && run.stderr.contains("the lock file is open to others than root (mode 644)"), "\(run.stderr)")
        #expect(fixture.trustText() == before)
        // The account's folder missing: the setup line makes it, never the helper.
        fixture = try Fixture()
        try FileManager.default.removeItem(at: fixture.folder)
        let missing = try await fixture.run(["--add", Fixture.node(), "--from", "0"])
        #expect(missing.status == 1 && missing.stderr.contains("is missing: the endpoint's setup line makes it"), "\(missing.stderr)")
        #expect(!FileManager.default.fileExists(atPath: fixture.folder.path))
    }

    @Test func onlyRootThroughSudoRunsIt() async throws {
        let fixture = try Fixture()
        // Not root (the uid the checks expect is another's).
        fixture.overrides["root_uid"] = Int(getuid()) + 1
        var run = try await fixture.run(["--add", Fixture.node(), "--from", "0"])
        #expect(run.status == 1 && run.stderr.contains("run it with sudo: only root changes the trust"), "\(run.stderr)")
        fixture.overrides["root_uid"] = nil
        // The account is sudo's SUDO_UID, a number that isn't root's; nothing else names it.
        fixture.overrides["sudo_uid"] = NSNull()
        for uid in [nil, "0", "", "abc", "1000 ", "01000", "../1000"] as [String?] {
            run = try await fixture.run(["--add", Fixture.node(), "--from", "0"], environment: uid.map { ["SUDO_UID": $0] } ?? [:])
            #expect(run.status == 1 && run.stderr.contains("run it with sudo from your own account"), "\(uid ?? "unset"): \(run.stderr)")
        }
        run = try await fixture.run(["--add", Fixture.node(), "--from", "0"], environment: ["SUDO_UID": "1000"])
        #expect(run.status == 0, "\(run.stderr)")
        #expect(fixture.trustText() != nil)
    }
}
