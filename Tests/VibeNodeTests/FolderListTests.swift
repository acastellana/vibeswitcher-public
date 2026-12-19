import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The system's calls with each one counted, and a hook run before a component is opened (a test changes the disk
/// between the look and the open).
final class CountedCalls: @unchecked Sendable {
    let opens = Locked(0)
    let lookups = Locked<[String]>([])
    let listings = Locked(0)
    let beforeOpen = Locked<(@Sendable ([UInt8]) -> Void)?>(nil)
    /// A sub-folder to report on another device than it is on (a mount inside the home).
    let mounted = Locked<String?>(nil)

    var all: Int { opens.value + lookups.value.count + listings.value }

    var calls: FolderLister.Calls {
        let system = FolderLister.Calls.system
        return FolderLister.Calls(
            openRoot: { [opens] path in opens.mutate { $0 += 1 }; return system.openRoot(path) },
            openChild: { [opens, beforeOpen] parent, name -> (fd: Int32, error: Int32) in
                opens.mutate { $0 += 1 }
                beforeOpen.value?(name)
                return system.openChild(parent, name)
            },
            status: system.status,
            statusAt: { [lookups, mounted] parent, path in
                let name = String(decoding: path, as: UTF8.self)
                lookups.mutate { $0.append(name) }
                guard var info = system.statusAt(parent, path) else { return nil }
                if name == mounted.value { info.st_dev += 1 }
                return info
            },
            statusOf: { [lookups] path in lookups.mutate { $0.append(path) }; return system.statusOf(path) },
            entries: { [listings] fd, limit in listings.mutate { $0 += 1 }; return system.entries(fd, limit) },
            close: system.close)
    }
}

/// `FolderLister` (the v2 design's "Browsing the node's folders"), each rule on a scratch home: only folders, one
/// level; the text judged before the disk; one answer for everything refused, whether or not it is there; no link
/// followed; sealed places by what they are; the bounds. Mac and Linux alike: nothing here lists a real home.
@Suite(.timeLimit(.minutes(5)))
struct FolderListerTests {
    private let scratch = Scratch()
    private let files = FileManager.default

    /// A scratch home with `folders` (each made, with what is above it), and its path as the system resolves it.
    private func home(_ folders: [String] = []) throws -> String {
        let home = scratch.url("home")
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        for folder in folders { try files.createDirectory(at: home.appendingPathComponent(folder), withIntermediateDirectories: true) }
        return home.path
    }

    private func ask(_ folder: String?, home: String, sealed: [String] = []) -> FolderLister.Ask {
        FolderLister.Ask(folder: folder, root: home, sealed: sealed)
    }

    @Test func filesNeverAppearAndFoldersComeSortedWithTheirMarks() throws {
        let home = try home(["beta", "Alpha", "repo/.git", "worktree", ".hidden", "inside"])
        try Data("gitdir: elsewhere\n".utf8).write(to: URL(fileURLWithPath: home + "/worktree/.git"))
        try Data("a file".utf8).write(to: URL(fileURLWithPath: home + "/notes.txt"))
        try Data("a file".utf8).write(to: URL(fileURLWithPath: home + "/zz-last"))
        try files.createSymbolicLink(atPath: home + "/linked-in", withDestinationPath: home + "/inside")
        try files.createSymbolicLink(atPath: home + "/linked-out", withDestinationPath: scratch.url("elsewhere").path)
        let listing = try FolderLister.list(ask(nil, home: home)).get()
        #expect(listing.folders.map(\.name) == ["Alpha", "beta", "inside", "repo", "worktree"], "folders only: no file, no link, nothing hidden")
        #expect(listing.folders.filter(\.repository).map(\.name) == ["repo", "worktree"], "a .git of any kind, itself never read")
        #expect(listing.folders.allSatisfy { $0.closed == nil } && !listing.more)
        #expect(listing.root == home && listing.folder == home)
        // One level: a sub-folder's own listing is another call's.
        try files.createDirectory(atPath: home + "/inside/deeper/deepest", withIntermediateDirectories: true)
        let below = try FolderLister.list(ask(home + "/inside", home: home)).get()
        #expect(below.folders.map(\.name) == ["deeper"] && below.folder == home + "/inside")
        // An empty folder lists nothing, and says so by listing nothing.
        #expect(try FolderLister.list(ask(home + "/beta", home: home)).get().folders.isEmpty)
    }

    /// Rule 1 and rule 6: what the text alone refuses never reaches the disk, and everything refused gets the one
    /// answer, whether or not what was asked for is there.
    @Test func whatIsRefusedGetsOneAnswerWhetherOrNotItIsThere() throws {
        let home = try home(["dev", "vsnode/v2", ".ssh", "real"])
        let outside = scratch.url("outside")
        try files.createDirectory(at: outside.appendingPathComponent("there"), withIntermediateDirectories: true)
        try Data("a file".utf8).write(to: URL(fileURLWithPath: home + "/file.txt"))
        try files.createSymbolicLink(atPath: home + "/to-there", withDestinationPath: outside.appendingPathComponent("there").path)
        try files.createSymbolicLink(atPath: home + "/to-nothing", withDestinationPath: outside.appendingPathComponent("gone").path)
        try files.createSymbolicLink(atPath: home + "/to-real", withDestinationPath: home + "/real")
        let sealed = [home + "/vsnode"]

        // By the text alone: no call at all, there or not.
        let byText = [outside.path + "/there", outside.path + "/gone", "/", "/etc", home + "/..", home + "/../" + URL(fileURLWithPath: home).lastPathComponent,
                      home + "/dev/..", home + "/dev/../dev", home + "/./dev", home + "/dev/", home + "//dev", home + "/.ssh", home + "/.gone",
                      home + "/dev/.git", "dev", "~/dev", home + "x", home + "/de\u{7}v", home + "/a\tb", home + "/" + String(repeating: "n", count: 121),
                      home + "/" + String(repeating: "p/", count: 2100) + "p"]
        for folder in byText {
            let counted = CountedCalls()
            #expect(FolderLister.list(ask(folder, home: home, sealed: sealed), calls: counted.calls) == .failure(.notListed), "\(folder.prefix(80))")
            #expect(counted.all == 0, "\(folder.prefix(80)): refused on its text, before the disk was asked anything")
        }

        // By the walk: a link (to something there, to nothing, to a folder inside), the state folder and what is in it,
        // a file, a folder that isn't there, another case of a name. The same answer, and no component was opened.
        let byWalk = [home + "/to-there", home + "/to-nothing", home + "/to-real", home + "/to-there/x", home + "/vsnode", home + "/vsnode/v2",
                      home + "/file.txt", home + "/gone", home + "/gone/deeper", home + "/DEV", home + "/Real"]
        for folder in byWalk {
            let counted = CountedCalls()
            #expect(FolderLister.list(ask(folder, home: home, sealed: sealed), calls: counted.calls) == .failure(.notListed), "\(folder)")
            #expect(counted.opens.value == 1, "\(folder): only the home was opened")
        }
        // The two links are told apart by nothing: the same calls for one whose target is there and one whose isn't.
        let (there, nothing) = (CountedCalls(), CountedCalls())
        _ = FolderLister.list(ask(home + "/to-there", home: home, sealed: sealed), calls: there.calls)
        _ = FolderLister.list(ask(home + "/to-nothing", home: home, sealed: sealed), calls: nothing.calls)
        #expect(there.lookups.value.sorted() == nothing.lookups.value.sorted() && there.listings.value == nothing.listings.value)

        // The sealed place isn't listed either; the folders beside it are.
        #expect(try FolderLister.list(ask(nil, home: home, sealed: sealed)).get().folders.map(\.name) == ["dev", "real"])
        #expect(try FolderLister.list(ask(home + "/dev", home: home, sealed: sealed)).get().folders.isEmpty, "and a folder that is there lists")
    }

    /// Rule 2: the root is judged by what was opened.
    @Test func aHomeThatIsTheWholeDiskOrAnothersIsRefused() throws {
        let home = try home(["dev"])
        let counted = CountedCalls()
        #expect(FolderLister.list(ask(nil, home: "/"), calls: counted.calls) == .failure(.notListed))
        #expect(counted.all == 0, "a home of / is refused on its text")
        // A home that is a link to /, or // : opened, found to be /, and nothing of it listed.
        let slash = scratch.url("slash").path
        try files.createSymbolicLink(atPath: slash, withDestinationPath: "/")
        for root in [slash, "//", "/."] {
            let counted = CountedCalls()
            #expect(FolderLister.list(ask(nil, home: root), calls: counted.calls) == .failure(.notListed), "\(root)")
            #expect(counted.listings.value == 0, "\(root): nothing of / was listed")
        }
        // Another user's folder.
        var others = ask(nil, home: home)
        others.uid = getuid() &+ 1
        #expect(FolderLister.list(others) == .failure(.notListed))
        // A home that is sealed itself, a relative one, one that isn't there.
        #expect(FolderLister.list(ask(nil, home: home, sealed: [home])) == .failure(.notListed))
        #expect(FolderLister.list(ask(nil, home: "home")) == .failure(.notListed))
        #expect(FolderLister.list(ask(nil, home: scratch.url("no-home").path)) == .failure(.notListed))
        #expect(try FolderLister.list(ask(nil, home: home)).get().folders.map(\.name) == ["dev"])
    }

    /// Rule 3: what was opened must be what was judged. A folder swapped for a link after the look is refused by
    /// `O_NOFOLLOW`, never followed; one swapped for another folder is refused for not being the one judged.
    @Test func aFolderSwappedBetweenTheLookAndTheOpenIsRefused() throws {
        let home = try home(["dev/app", "other/secret"])
        let outside = scratch.url("outside")
        try files.createDirectory(at: outside.appendingPathComponent("private"), withIntermediateDirectories: true)
        let linked = CountedCalls()
        linked.beforeOpen.value = { [files] name in
            guard name == Array("dev".utf8) else { return }
            try? files.moveItem(atPath: home + "/dev", toPath: home + "/dev-was")
            try? files.createSymbolicLink(atPath: home + "/dev", withDestinationPath: outside.path)
        }
        #expect(FolderLister.list(ask(home + "/dev", home: home), calls: linked.calls) == .failure(.notListed), "a link in its place isn't followed")

        let home2 = try self.home(["dev/app", "other/secret"])
        let moved = CountedCalls()
        moved.beforeOpen.value = { [files] name in
            guard name == Array("dev".utf8) else { return }
            try? files.moveItem(atPath: home2 + "/dev", toPath: home2 + "/dev-was")
            try? files.moveItem(atPath: home2 + "/other", toPath: home2 + "/dev")
        }
        #expect(FolderLister.list(ask(home2 + "/dev", home: home2), calls: moved.calls) == .failure(.notListed), "another folder in its place isn't the one judged")
    }

    /// Rule 4, on a volume that ignores case (the Mac's): a sealed place is told by what it is, so no other spelling of
    /// its name opens it; and on any volume a name is entered only by its exact bytes.
    @Test func aSealedPlaceIsSealedUnderAnySpelling() throws {
        let home = try home(["Library/Keychains", "Projects"])
        let sealed = [home + "/Library"]
        for folder in [home + "/Library", home + "/library", home + "/LIBRARY", home + "/Library/Keychains", home + "/projects"] {
            #expect(FolderLister.list(ask(folder, home: home, sealed: sealed)) == .failure(.notListed), "\(folder)")
        }
        #expect(try FolderLister.list(ask(nil, home: home, sealed: sealed)).get().folders.map(\.name) == ["Projects"])
        // A sealed place reached by a link's name in the sealed list is sealed as the folder it is.
        let aliased = scratch.url("alias").path
        try files.createSymbolicLink(atPath: aliased, withDestinationPath: home + "/Projects")
        #expect(try FolderLister.list(ask(nil, home: home, sealed: sealed + [aliased])).get().folders.isEmpty)
        // The platform's own list: the node's state folder everywhere; on the Mac the Library and the consent folders.
        let platform = FolderLister.sealed(home: "/home/u", nodeRoot: "/home/u/.vibeswitcher")
        #expect(platform.first == "/home/u/.vibeswitcher")
        #expect(Array(platform.dropFirst()) == Platform.HomeFolders.sealedNames.map { "/home/u/" + $0 })
        #if os(macOS)
        #expect(Set(Platform.HomeFolders.sealedNames) == ["Library", "Desktop", "Documents", "Downloads", "Pictures", "Music", "Movies"])
        #else
        #expect(Platform.HomeFolders.sealedNames.isEmpty, "Linux keeps such things in hidden folders, which are never listed")
        #endif
    }

    /// Rule 5: a mount inside the home is listed closed, never entered, and nothing is looked up inside it.
    @Test func aMountInsideTheHomeIsListedClosedAndNeverEntered() throws {
        let home = try home(["dev", "nas/.git"])
        let counted = CountedCalls()
        counted.mounted.value = "nas"
        let listing = try FolderLister.list(ask(nil, home: home), calls: counted.calls).get()
        #expect(listing.folders == [.init(name: "dev", repository: false, closed: nil), .init(name: "nas", repository: false, closed: .mount)])
        #expect(!counted.lookups.value.contains("nas/.git"), "no lookup inside another filesystem")
        let opens = counted.opens.value
        #expect(FolderLister.list(ask(home + "/nas", home: home), calls: counted.calls) == .failure(.notListed))
        #expect(counted.opens.value == opens + 1, "only the home was opened again, never the mount")
    }

    /// The bounds: more sub-folders than a reply lists, or more entries than a scan looks at, and the reply says so.
    @Test func aFolderPastTheBoundsSaysItIsCut() throws {
        let home = try home((0..<510).map { String(format: "big/f%03d", $0) } + ["small/a", "small/b"])
        let big = try FolderLister.list(ask(home + "/big", home: home)).get()
        #expect(big.folders.count == 500 && big.more, "\(big.folders.count)")
        #expect(big.folders.first?.name == "f000" && big.folders.last?.name == "f499", "the first by name")
        let small = try FolderLister.list(ask(home + "/small", home: home)).get()
        #expect(small.folders.count == 2 && !small.more)
        // The scan's own bound: files count toward it, and a folder past it can't be entered from the page.
        for index in 0..<30 { try Data().write(to: URL(fileURLWithPath: home + String(format: "/small/file%02d", index))) }
        var scanned = ask(home + "/small", home: home)
        scanned.bounds.scanned = 8
        let cut = try FolderLister.list(scanned).get()
        #expect(cut.more && cut.folders.count <= 2)
        #expect(FolderLister.Bounds().folders == 500 && FolderLister.Bounds().scanned == 20_000 && FolderLister.Bounds().nameCharacters == 120)
    }

    /// A long name is cut and a name with a control character is shown inert: either is listed closed, and can't be
    /// entered from the page.
    @Test func aLongOrOddNameIsCutInertAndClosed() throws {
        let long = String(repeating: "long-", count: 40)
        let odd = "red\u{1B}[31malert", lined = "two\nlines", bidi = "safe\u{202E}gpj.exe"
        let home = try home([long, odd, lined, bidi, "plain", "Año nuevo ✨"])
        let listing = try FolderLister.list(ask(nil, home: home)).get()
        let named = Dictionary(listing.folders.map { ($0.name, $0.closed) }, uniquingKeysWith: { first, _ in first })
        #expect(named[String(long.prefix(120)) + "…"] == .some(.name), "cut at 120 characters: \(named.keys.sorted())")
        #expect(named["red\u{FFFD}[31malert"] == .some(.name) && named["two\u{FFFD}lines"] == .some(.name) && named["safe\u{FFFD}gpj.exe"] == .some(.name))
        #expect(named["plain"] == .some(nil) && named["Año nuevo ✨"] == .some(nil), "an ordinary name, accents and symbols included, is as it is")
        for name in listing.folders.map(\.name) {
            #expect(name.unicodeScalars.allSatisfy { ![.control, .format].contains($0.properties.generalCategory) }, "\(name.debugDescription)")
            #expect(name.count <= 121)
        }
        for name in [long, odd, lined, bidi] { #expect(FolderLister.list(ask(home + "/" + name, home: home)) == .failure(.notListed)) }
        // Entered by the name as the listing gave it (the page sends those bytes back: a volume may keep an accent
        // composed or not, and the walk takes the name only as it is on the disk).
        let accented = try #require(listing.folders.first { $0.name == "Año nuevo ✨" }?.name)
        #expect(try FolderLister.list(ask(home + "/" + accented, home: home)).get().folders.isEmpty)
        // 300 characters, which no volume here stores as one name: the shown form alone.
        let shown = FolderLister.shown(Array(String(repeating: "x", count: 300).utf8), limit: 120)
        #expect(shown.count == 121 && shown.hasSuffix("…"))
        // Bytes that aren't UTF-8 (a Linux volume keeps them): shown as the mark, never exactly.
        #expect(FolderLister.shown([0x66, 0xFF, 0x6F], limit: 120) == "f\u{FFFD}o" && !FolderLister.shownExactly([0x66, 0xFF, 0x6F], limit: 120))
    }

    /// The other answer: a folder its parent lists that the system won't open.
    @Test(.enabled(if: getuid() != 0, "root opens anything")) func aFolderTheSystemWontOpenSaysItCantBeRead() throws {
        let home = try home(["locked/inner", "open"])
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: home + "/locked")
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home + "/locked") }
        #expect(try FolderLister.list(ask(nil, home: home)).get().folders.map(\.name) == ["locked", "open"], "its parent lists it")
        #expect(FolderLister.list(ask(home + "/locked", home: home)) == .failure(.unreadable))
        #expect(FolderLister.list(ask(home + "/locked/inner", home: home)) == .failure(.unreadable))
    }

    /// Linux's and the Mac's path forms, by the text alone.
    @Test func linuxAndMacPathFormsAreReadAlike() {
        let parts = { (folder: String?, root: String) in FolderLister.components(of: folder, root: root)?.map { String(decoding: $0, as: UTF8.self) } }
        #expect(parts("/home/u/dev/app", "/home/u") == ["dev", "app"])
        #expect(parts("/Users/me/Projects/My App", "/Users/me") == ["Projects", "My App"])
        #expect(parts("/root/srv", "/root") == ["srv"])
        #expect(parts(nil, "/home/u") == [] && parts("", "/Users/me") == [] && parts("/Users/me", "/Users/me") == [])
        #expect(parts("/home/u2/dev", "/home/u") == nil && parts("/home/u", "/home/u/dev") == nil && parts("/Users/Me/dev", "/Users/me") == nil)
        #expect(parts("/home/u/dev", "/home/u/") == nil, "a home written with a last slash lists itself alone")
        // A name's bytes are kept as typed: composed and decomposed accents are different names to the walk.
        let composed = FolderLister.components(of: "/home/u/caf\u{E9}", root: "/home/u"), decomposed = FolderLister.components(of: "/home/u/cafe\u{301}", root: "/home/u")
        #expect(composed != nil && decomposed != nil && composed != decomposed)
        // A folder made with bytes that aren't UTF-8 (Linux keeps them) is listed closed.
        #if os(Linux)
        let home = scratch.url("bytes-home").path
        let odd = (Array(home.utf8) + [0x2F, 0x66, 0xFF, 0x6F, 0]).map { CChar(bitPattern: $0) }
        #expect(mkdir(home, 0o700) == 0)
        #expect(mkdir(odd, 0o700) == 0)
        #expect((try? FolderLister.list(FolderLister.Ask(folder: nil, root: home, sealed: [])).get().folders) == [.init(name: "f\u{FFFD}o", repository: false, closed: .name)])
        #endif
    }
}

/// `folder.list` as a request (`FolderListRequest.swift`): its reply, its four answers, and what bounds it. And who
/// may ask: a session's process and a hook are refused before any directory is read, as is every page that doesn't act.
/// Mac and Linux alike, on a server with no host behind it (the voice is judged before the host is needed).
@Suite(.timeLimit(.minutes(5)))
struct FolderListRequestTests {
    private let scratch = Scratch()

    private struct NoHost: HostDialer {
        func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw HostLink.Failure("no host in this test") }
    }

    /// A lister that counts what it is asked, and holds each listing at a gate until the test lets it go.
    final class GatedLister: @unchecked Sendable {
        let asked = Locked<[FolderLister.Ask]>([])
        let gate = DispatchSemaphore(value: 0)
        let held = Locked(false)
        func list(_ ask: FolderLister.Ask) -> Result<FolderLister.Listing, FolderLister.Refusal> {
            asked.mutate { $0.append(ask) }
            if held.value { gate.wait() }
            return FolderLister.list(ask)
        }
    }

    private func server(rule: VoiceRule = VoiceRule(mode: .weaker, scopes: [], uid: getuid(), says: "a test's")) throws -> (Requests, GatedLister, home: String, notes: Locked<[String]>) {
        let root = scratch.url("node-root")
        let home = scratch.url("home")
        for folder in ["dev/app/.git", "dev/notes", "tunes"] { try FileManager.default.createDirectory(at: home.appendingPathComponent(folder), withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let queue = DispatchQueue(label: "folder-list-tests")
        let notes = Locked<[String]>([])
        let requests = Requests(link: HostLink(dialer: NoHost(), root: root, queue: queue), sessions: nil, rule: rule, root: root,
                                hostSocket: scratch.url("h.sock").path, commit: "test", hostPID: 1, note: { line in notes.mutate { $0.append(line) } })
        requests.home = home.path
        let lister = GatedLister()
        requests.folderLister = { lister.list($0) }
        return (requests, lister, home.path, notes)
    }

    /// The handler itself, past the voice: what the user's terminal or an acting page is answered.
    /// `replies`: counts every reply the request is given (one, whatever its listing does later).
    private func listed(_ requests: Requests, _ folder: String? = nil, replies: Locked<Int>? = nil) -> Locked<NodeWire.Reply?> {
        let reply = Locked<NodeWire.Reply?>(nil)
        let request = NodeWire.Request(id: UUID().uuidString, kind: "folder.list", args: folder.map { ["folder": .string($0)] })
        requests.queue.async {
            requests.folderList(request, page: true) { answer in
                replies?.mutate { $0 += 1 }
                reply.value = answer
            }
        }
        return reply
    }

    private func answer(_ reply: Locked<NodeWire.Reply?>) async throws -> NodeWire.Reply {
        try #require(await eventually(timeout: 60) { reply.value != nil }, "no reply")
        return try #require(reply.value)
    }

    private func handled(_ requests: Requests, _ kind: String, from facts: PeerFacts) -> Locked<NodeWire.Reply?> {
        let reply = Locked<NodeWire.Reply?>(nil)
        requests.queue.async { requests.handle(NodeWire.Request(id: UUID().uuidString, kind: kind), from: facts) { reply.value = $0 } }
        return reply
    }

    @Test func theReplyNamesTheFoldersTheirMarksAndNothingElse() async throws {
        let (requests, lister, home, notes) = try server()
        let top = try await answer(listed(requests))
        try #require(top.ok, "\(top)")
        #expect(String(decoding: NodeWire.line(try #require(top.result)).dropLast(), as: UTF8.self)
            == #"{"folder":"\#(home)","folders":[{"name":"dev"},{"name":"tunes"}],"more":false,"root":"\#(home)"}"#)
        let dev = try await answer(listed(requests, home + "/dev"))
        #expect(dev.result?["folders"] == .array([.object(["name": .string("app"), "repository": .bool(true)]), .object(["name": .string("notes")])]), "\(dev)")
        #expect(try dev.result?.wire(WireKinds.FolderList.Result.self).folder == home + "/dev")
        // The root is the node's home and the sealed places its own: the request names neither.
        #expect(lister.asked.value.map(\.root) == [home, home] && lister.asked.value.allSatisfy { $0.sealed.first == requests.root.path })
        // The one sentence for everything refused, with no path in it; noted by its class, never the folder.
        let refused = try await answer(listed(requests, home + "/../etc"))
        #expect(refused.error == .init(.refused, FolderListWords.notListed), "\(refused)")
        let gone = try await answer(listed(requests, home + "/dev/gone"))
        #expect(gone.error == refused.error, "the same words for a folder that isn't there")
        for words in [FolderListWords.notListed, FolderListWords.unreadable, FolderListWords.slow, FolderListWords.busy] { #expect(!words.contains("/")) }
        #expect(notes.value.count == 2 && notes.value.allSatisfy { $0.hasPrefix("folder.list from a page: refused") && !$0.contains(home) && !$0.contains("etc") }, "\(notes.value)")
        #expect(requests.queue.sync { requests.folderLists } == 0)
    }

    /// The lead's second condition: a listing that is blocked holds no other request, and the bound and the deadline
    /// can't be used to stall the server. The listing waits at an injected gate; nothing here waits on a clock.
    @Test func aBlockedListingHoldsNoOtherRequestAndIsAnsweredAtItsDeadline() async throws {
        let (requests, lister, home, _) = try server()
        lister.held.value = true
        requests.queue.sync { requests.folderListWait = 3600 }
        let blocked = listed(requests, home + "/dev")
        try #require(await eventually(timeout: 60) { lister.asked.value.count == 1 }, "the listing never started")
        // Another request is answered while the listing waits: a read anyone may ask, on the same queue.
        let other = try await answer(handled(requests, "settings", from: Self.terminal))
        #expect(other.re.isEmpty == false && blocked.value == nil, "answered while the listing is blocked: \(other)")
        // A second listing waits too (its deadline short): answered at its deadline without its listing, in the
        // deadline's words, and its call keeps its place.
        requests.queue.sync { requests.folderListWait = 0.05 }
        let lateReplies = Locked(0)
        let late = try await answer(listed(requests, home, replies: lateReplies))
        #expect(late.error == .init(.refused, FolderListWords.slow), "\(late)")
        #expect(requests.queue.sync { requests.folderLists } == 2 && lister.asked.value.count == 2)
        // A third is refused at once, nothing read.
        let third = try await answer(listed(requests, home))
        #expect(third.error == .init(.refused, FolderListWords.busy) && lister.asked.value.count == 2, "\(third)")
        // And still another request is answered.
        #expect(try await answer(handled(requests, "settings", from: Self.terminal)).re.isEmpty == false)
        // The gate opens: the first listing answers, the late one's call returns unanswered (its request was answered
        // once, at its deadline, and isn't again), and both places are free.
        lister.held.value = false
        lister.gate.signal()
        lister.gate.signal()
        let first = try await answer(blocked)
        #expect(first.result?["folders"]?.array?.count == 2, "\(first)")
        try #require(await eventually(timeout: 60) { requests.queue.sync { requests.folderLists } == 0 })
        #expect(lateReplies.value == 1, "one reply a request, whenever its listing returns")
        requests.queue.sync { requests.folderListWait = 3600 }
        #expect(try await answer(listed(requests, home)).ok)
    }

    static let pid: pid_t = 9_000_931
    /// The user's terminal, as the rule reads it.
    static let terminal = PeerFacts(pid: pid, uid: getuid(), cgroup: nil, ancestry: [.init(pid: pid, startTicks: 5)],
                                    terminal: .named("ttytest-folders"), sessionMarker: false, underRunner: false)
    /// A session's process: an agent, or a command in its shell (its environment carries the session's marker).
    static let session: PeerFacts = {
        var facts = terminal
        facts.sessionMarker = true
        return facts
    }()
    /// A hook: a session's child with no terminal of its own, the marker in its environment.
    static let hook: PeerFacts = {
        var facts = session
        facts.terminal = .none
        return facts
    }()
    /// Branch code (a worker's tests), and another user's process.
    static let runner: PeerFacts = {
        var facts = terminal
        facts.underRunner = true
        return facts
    }()
    static let stranger: PeerFacts = {
        var facts = terminal
        facts.uid = getuid() &+ 1
        return facts
    }()

    /// A session's process, a hook, branch code and another user are refused by the voice, before any directory is
    /// read; the user's terminal passes it (and is then told the host isn't there, in this test).
    @Test func aSessionsProcessAndAHookAreRefusedBeforeAnyDirectoryIsRead() async throws {
        for mode in [VoiceRule.Mode.weaker, .closed] {
            let (requests, lister, _, _) = try server(rule: VoiceRule(mode: mode, scopes: [], uid: getuid(), says: "a test's"))
            for (who, facts) in [("a session's process", Self.session), ("a hook", Self.hook), ("branch code", Self.runner), ("another user", Self.stranger)] {
                let reply = try await answer(handled(requests, "folder.list", from: facts))
                #expect(reply.error?.code == NodeWire.Code.voice.rawValue, "\(who) under \(mode): \(reply)")
            }
            let users = try await answer(handled(requests, "folder.list", from: Self.terminal))
            #expect(users.error?.code == (mode == .closed ? NodeWire.Code.voice.rawValue : NodeWire.Code.notYet.rawValue), "the terminal under \(mode): \(users)")
            #expect(lister.asked.value.isEmpty, "under \(mode): nothing was listed for anyone the voice refused")
        }
        // The socket routes it as the user's voice and nothing else: no read anyone may ask, no page's read.
        #expect(Principal.process(Self.session).route("folder.list") == .usersVoice)
        #expect(NodeWire.kinds["folder.list"] == .user && !NodeWire.changesState("folder.list") && !Requests.recorded.contains("folder.list"))
        #expect(!LiveHub.kinds.contains("folder.list"))
    }

    /// A page that only reads and drafts (the tailnet's, the phone's; a loopback page not paired, or paired while
    /// acting is off) is refused by its screen, and its hello doesn't list the kind; a page that acts is handed on.
    @Test func aPageWithoutTheActingRightAndARemotePageAreRefusedBeforeTheHandler() throws {
        let request = NodeWire.Request(id: "1", kind: "folder.list", args: ["folder": .string("/")])
        for rights: LiveRights in [[], [.read], [.read, .draft], [.read, .draft, .watch]] {
            #expect(Principal.page(rights, terminals: false).refusal(request)?.error?.code == NodeWire.Code.voice.rawValue, "\(rights)")
            #expect(!Principal.page(rights, terminals: true).kinds.contains("folder.list"), "\(rights): no button on such a page")
            #expect(!WebAccess.kinds(for: rights).contains("folder.list"))
        }
        #expect(Principal.page([.read, .draft, .watch, .act], terminals: false).route("folder.list") == .pageVoice)
        #expect(KindSpec.spec("folder.list")?.page == .acts)

        // The tailnet's screen, as `NodeLive` builds it (no acting pages, nowhere for a user's request to go): refused
        // whatever its connection's rights say, and nothing reaches the handler behind it.
        let behind = RecordingHandler()
        let tailnet = WebRequestScreen(behind, terminals: false)
        for rights: LiveRights in [[.read, .draft], [.read, .draft, .watch, .act]] {
            let page = Recorder()
            tailnet.opened(page, rights: rights)
            tailnet.text(NodeWire.line(request).dropLast(), on: page)
            let reply = try #require(page.messages.last, "\(rights)")
            #expect(reply["ok"] == .bool(false) && [NodeWire.Code.voice.rawValue, NodeWire.Code.actsEnded.rawValue].contains(reply["error"]?["code"]?.string ?? ""), "\(rights): \(reply)")
        }
        #expect(behind.kinds.isEmpty, "nothing was handed on")
    }

    /// The loopback page's own gate and screen: a page that took a pairing code and was never confirmed in a terminal
    /// is refused; confirmed, its request reaches the acting path.
    @Test func onTheLoopbackOnlyAConfirmedActingPageReachesTheKind() throws {
        let rig = try ActingAttackTests.Rig(scratch)
        defer { rig.stop() }
        _ = try rig.acting.set(level: "trust")
        let unconfirmed = try rig.agentClient()
        let code = rig.access.openCode(now: Date())
        #expect(try rig.auth(unconfirmed, ["pair": code]).rights == ["read", "draft"])
        #expect(try rig.act(unconfirmed, "folder.list") == "voice")
        #expect(rig.reached.value.isEmpty)
        let id = PagePairing.codeID(digest: WebTokens.digest(code))
        let pairing = try #require(rig.access.takePairing(code: id))
        let secret = rig.acting.confirmed(token: pairing.token, tokenEnds: pairing.tokenEnds)
        #expect(rig.screen.confirmPairing(id, secret: secret, rights: [.read, .draft, .watch, .act]))
        _ = try unconfirmed.nextFrame()
        #expect(try rig.act(unconfirmed, "folder.list") == "acted")
        #expect(rig.reached.value == ["folder.list"])
        // Acting turned off: the same page is refused again.
        _ = try rig.acting.set(level: "off")
        #expect(try rig.act(unconfirmed, "folder.list") != "acted")
        #expect(rig.reached.value == ["folder.list"])
    }
}

/// `folder.list` through a whole scratch node (a host, sessions, a lead): Linux only, for CI.
@Suite(NodeTraits.linuxOnly, .timeLimit(.minutes(5)))
struct FolderListNodeTests {
    private let scratch = Scratch()

    /// The user's terminal is answered, a lead's root is marked a project, and a process under a live session's
    /// program (its ancestry), on a live session's terminal, or with its marker is refused with nothing listed.
    @Test func theUsersTerminalListsAndALiveSessionsProcessIsRefused() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let lead = try await world.world.lead().session
        let home = URL(fileURLWithPath: world.repo).deletingLastPathComponent().path
        let asked = Locked(0)
        world.queue.sync {
            world.requests.home = home
            world.requests.folderLister = { ask in asked.mutate { $0 += 1 }; return FolderLister.list(ask) }
        }
        let reply = try #require(await world.ask("folder.list", action: nil))
        let folders = try #require(try reply.result?.wire(WireKinds.FolderList.Result.self).folders, "\(reply)")
        let project = try #require(folders.first { $0.name == URL(fileURLWithPath: world.repo).lastPathComponent }, "\(folders)")
        #expect(project.repository == true && project.project == true)
        #expect(asked.value == 1)
        #expect(await world.actions().allSatisfy { $0.kind != "folder.list" }, "a read: the vault records nothing")

        var under = CardWorld.user
        under.ancestry = [.init(pid: CardWorld.userPID, startTicks: 5), .init(pid: lead.childPID, startTicks: 1)]
        var onItsTerminal = CardWorld.user
        onItsTerminal.terminal = .named(lead.tty)
        var marked = CardWorld.user
        marked.sessionMarker = true
        for facts in [under, onItsTerminal, marked] {
            let refused = try #require(await world.ask("folder.list", action: nil, from: facts))
            #expect(refused.error?.code == NodeWire.Code.voice.rawValue, "\(refused)")
        }
        #expect(asked.value == 1, "nothing was listed for a session's process")
    }
}
