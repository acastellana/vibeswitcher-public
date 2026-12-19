import Foundation
import Testing
@testable import VibeCore

/// The summary one node sends the other (the two-node design, "What runs where"): caps and `cut`, mask first then
/// shorten, a receiver that takes the closed schema whole or refuses, masks again with its own masks, and never echoes
/// what it refused.
struct NodeSummaryTests {
    static let noMask: (String) -> String = { $0 }

    static func source(_ id: String, title: String = "a session", state: NodeSummary.State = .working, question: String? = nil,
                       activity: Int = 1_700_000_000, kind: NodeSummary.Kind = .plain) -> NodeSummary.Source {
        NodeSummary.Source(id: id, project: "project-1", title: title, state: state, question: question, activity: activity, kind: kind)
    }

    @Test func aSummaryRoundTrips() throws {
        let sources = [Self.source("s1", title: "Fix the “quoted” \\ thing", state: .waiting, question: "Which one?\nThe second line"),
                       Self.source("s2", title: "日本語のタイトル", state: .idle, kind: .lead)]
        let (made, bytes) = NodeSummary.make(seq: 4, sources: sources, mask: Self.noMask)
        #expect(made.sessions.count == 2 && !made.sessionsCut)
        #expect(made.sessions[0].question == "Which one?")
        let read = try NodeSummary.decode(bytes).get()
        #expect(read == made)
        // No \u escapes for printable text: the title is there as UTF-8.
        #expect(String(decoding: bytes, as: UTF8.self).contains("日本語のタイトル"))
    }

    @Test func textsAreCutToTheirCapsAtACharacterBoundary() throws {
        let long = String(repeating: "é", count: 200)          // 2 bytes each
        let (made, bytes) = NodeSummary.make(seq: 1, sources: [Self.source("s1", title: long, state: .waiting, question: long)], mask: Self.noMask)
        #expect(made.sessions[0].title.utf8.count == 160 && made.sessions[0].title == String(repeating: "é", count: 80))
        #expect(made.sessions[0].question?.utf8.count == 240)
        // A character that would straddle the cap is left out whole.
        let odd = "a" + String(repeating: "é", count: 200)
        let cut = NodeSummary.make(seq: 1, sources: [Self.source("s1", title: odd)], mask: Self.noMask).summary
        #expect(cut.sessions[0].title.utf8.count == 159)
        #expect((try? NodeSummary.decode(bytes).get()) != nil)
    }

    @Test func controlCharactersAreDropped() {
        let (made, _) = NodeSummary.make(seq: 1, sources: [Self.source("s1", title: "one\ttwo\u{1B}[31m\nthree\u{7F}", state: .waiting,
                                                                         question: "\n\n  \nfirst\u{0}line\r\nsecond")], mask: Self.noMask)
        #expect(made.sessions[0].title == "onetwo[31mthree")
        #expect(made.sessions[0].question == "firstline")
    }

    /// The sender masks the whole source first, then shortens: a code and a token that straddle the cap are masked,
    /// where cutting first would send their first halves.
    @Test func aCodeAndATokenStraddlingTheCapAreMasked() {
        let code = "tangowalnutzebra9"
        let token = "ghp" + "_" + String(repeating: "aB3dE6gH9", count: 4)
        let mask: (String) -> String = { Redaction.secrets(in: $0).replacingOccurrences(of: code, with: "…") }
        let title = String(repeating: "x", count: 150) + code + " tail"
        let question = String(repeating: "y", count: 225) + token + " tail"
        let (made, bytes) = NodeSummary.make(seq: 1, sources: [Self.source("s1", title: title, state: .waiting, question: question)], mask: mask)
        let sent = String(decoding: bytes, as: UTF8.self)
        #expect(!sent.contains("tangowal") && !sent.contains("ghp" + "_aB3"))
        #expect(made.sessions[0].title.utf8.count <= 160 && (made.sessions[0].question?.utf8.count ?? 0) <= 240)
        // Cut first, the halves would have gone out: the mask must see the whole text.
        #expect(String(title.prefix(160)).contains("tangowal"))
    }

    @Test func overAHundredRowsTheEndedGoFirstThenTheIdle() {
        var sources: [NodeSummary.Source] = []
        for index in 0..<60 { sources.append(Self.source("working-\(index)", state: .working, activity: 1000 + index)) }
        for index in 0..<30 { sources.append(Self.source("idle-\(index)", state: .idle, activity: 2000 + index)) }
        for index in 0..<30 { sources.append(Self.source("ended-\(index)", state: .ended, activity: 3000 + index)) }
        let made = NodeSummary.make(seq: 1, sources: sources, mask: Self.noMask).summary
        #expect(made.sessions.count == 100 && made.sessionsCut)
        #expect(made.sessions.filter { $0.state == .ended }.count == 10)
        // The oldest ended went; the newest stayed.
        #expect(made.sessions.contains { $0.id == "ended-29" } && !made.sessions.contains { $0.id == "ended-0" })
        #expect(made.sessions.filter { $0.state == .working }.count == 60 && made.sessions.filter { $0.state == .idle }.count == 30)
    }

    /// The worst case (the review's finding 6): 100 waiting rows of quote characters, each doubling when escaped. The
    /// last trim drops working and waiting rows, oldest first, until the measured envelope fits.
    @Test func aHundredWaitingRowsOfQuotesFitByTheLastTrim() throws {
        let quotes = String(repeating: "\"", count: 400)
        let sources = (0..<100).map { Self.source("waiting-\($0)", title: quotes, state: .waiting, question: quotes, activity: 1000 + $0) }
        let (made, bytes) = NodeSummary.make(seq: 1, sources: sources, mask: Self.noMask)
        #expect(bytes.count <= NodeSummary.mostBytes)
        #expect(made.sessionsCut && made.sessions.count < 100 && made.sessions.count > 50)
        // The oldest went first.
        #expect(made.sessions.first?.id != "waiting-0" && made.sessions.last?.id == "waiting-99")
        #expect(try NodeSummary.decode(bytes).get() == made)
    }

    @Test func aRowThisSchemaCannotNameIsLeftOutAndSaid() {
        let made = NodeSummary.make(seq: 1, sources: [Self.source("ok"), Self.source("bad id"), Self.source("../up")], mask: Self.noMask).summary
        #expect(made.sessions.map(\.id) == ["ok"] && made.sessionsCut)
    }

    // MARK: The receiver

    static let good = #"{"v":2,"seq":2,"sessions":{"cut":false,"rows":[{"id":"s1","project":"p1","title":"t","state":"waiting","question":"q","activity":5,"kind":"lead"}]},"#
        + #""projects":{"cut":false,"rows":[{"id":"p1","name":"Wallet","folder":"dev/wallet","lead":"running","team":3,"cards":2}]},"#
        + #""cards":{"cut":false,"rows":[{"project":"p1","title":"Fix the fee","column":"running"}]},"#
        + #""load":{"load1":123,"load5":98,"cores":8,"memory":42,"running":2},"node":{"system":"linux","commit":"8fbe8aed3","started":1700000000}}"#

    @Test func theGoodMessageIsTaken() throws {
        let read = try NodeSummary.decode(Data(Self.good.utf8)).get()
        #expect(read.seq == 2 && read.sessions.count == 1 && read.sessions[0].question == "q")
    }

    /// The cases of the test below, typed on their own: as one argument of `@Test` Linux's type checker gives up on them.
    static let cases1: [String] = [
        good.replacingOccurrences(of: #""v":2"#, with: #""v":1"#),                                  // T1's version
        good.replacingOccurrences(of: #""seq":2"#, with: #""seq":2,"extra":1"#),                    // an unknown field
        good.replacingOccurrences(of: #""kind":"lead""#, with: #""kind":"lead","url":"https://x""#),
        good.replacingOccurrences(of: #""seq":2"#, with: #""seq":"2""#),                            // a wrong type
        good.replacingOccurrences(of: #""seq":2"#, with: #""seq":2.5"#),
        good.replacingOccurrences(of: #""seq":2"#, with: #""seq":-1"#),
        good.replacingOccurrences(of: #""cut":false"#, with: #""cut":0"#),
        good.replacingOccurrences(of: #""activity":5"#, with: #""activity":true"#),
        good.replacingOccurrences(of: #""id":"s1""#, with: #""id":"s 1""#),                         // a bad id
        good.replacingOccurrences(of: #""id":"s1""#, with: #""id":"""#),
        good.replacingOccurrences(of: #""project":"p1""#, with: #""project":"../p""#),
        good.replacingOccurrences(of: #""state":"waiting""#, with: #""state":"running""#),
        good.replacingOccurrences(of: #""kind":"lead""#, with: #""kind":"boss""#),
        good.replacingOccurrences(of: #""title":"t""#, with: #""title":"a\nb""#),                   // a control character
        good.replacingOccurrences(of: #""title":"t""#, with: #""title":"a\u0007b""#),
        good.replacingOccurrences(of: #""title":"t""#, with: #""title":"\u0074""#),            // a second spelling
        good.replacingOccurrences(of: #""question":"q""#, with: #""question":"""#),
        good.replacingOccurrences(of: #""title":"t""#, with: "\"title\":\"" + String(repeating: "a", count: 161) + "\""),
        good.replacingOccurrences(of: #""question":"q""#, with: "\"question\":\"" + String(repeating: "a", count: 241) + "\""),
        good.replacingOccurrences(of: #""seq":2"#, with: #""seq": 2"#),                             // a space
        good.replacingOccurrences(of: #"{"v":2,"#, with: #"{"v":2,"v":2,"#),                       // a key twice
        good + "\n",
        "[" + good + "]",
        "",
        "not json",
    ]

    @Test(arguments: cases1)
    func anythingElseIsRefusedWhole(_ text: String) {
        #expect(NodeSummary.decode(Data(text.utf8)) == .failure(NodeSummary.Refused()))
    }

    @Test func tooManyRowsATwiceUsedIdAndTooManyBytesAreRefused() {
        func message(_ rows: [String]) -> Data {
            Data((#"{"v":2,"seq":1,"sessions":{"cut":false,"rows":[\#(rows.joined(separator: ","))]},"# + Self.empty).utf8)
        }
        func row(_ id: String, title: String = "t") -> String { #"{"id":"\#(id)","title":"\#(title)","state":"idle","activity":1,"kind":"plain"}"# }
        #expect((try? NodeSummary.decode(message((0..<100).map { row("s\($0)") })).get()) != nil)
        #expect(NodeSummary.decode(message((0..<101).map { row("s\($0)") })) == .failure(NodeSummary.Refused()))
        #expect(NodeSummary.decode(message([row("same"), row("same")])) == .failure(NodeSummary.Refused()))
        // Within every row's caps, over the message's: 100 rows of 160 three-byte-escaped... quotes double on the wire.
        let quotes = String(repeating: "\\\"", count: 160)
        let big = message((0..<100).map { #"{"id":"s\#($0)","title":"\#(quotes)","state":"waiting","question":"\#(quotes)\#(quotes.prefix(160))","activity":1,"kind":"plain"}"# })
        #expect(big.count > NodeSummary.mostBytes)
        #expect(NodeSummary.decode(big) == .failure(NodeSummary.Refused()))
    }

    /// A refusal says nothing of what was refused: no reason, no bytes.
    @Test func theRefusedBytesAreNeverEchoed() {
        let secret = "ghp" + "_" + String(repeating: "Z", count: 36)
        let refused = NodeSummary.decode(Data(Self.good.replacingOccurrences(of: #""seq":2"#, with: "\"seq\":2,\"\(secret)\":1").utf8))
        guard case .failure(let why) = refused else { Issue.record("taken"); return }
        #expect(!String(describing: why).contains(secret) && !String(reflecting: why).contains(secret))
        #expect(!"\(why)".contains("ZZZZ"))
        #expect(!NodeSummary.refusedWords.contains("{"))
    }

    /// The receiver's own masks, at storage and again at every emission: its pairing code and a token the sender let
    /// through are masked whatever the sender did.
    @Test func theReceiverMasksWithItsOwnMasks() throws {
        let code = "walnuttigerzinc42"
        let token = "ghp" + "_" + String(repeating: "aB3dE6gH9", count: 4)
        let (_, bytes) = NodeSummary.make(seq: 1, sources: [Self.source("s1", title: "pair with \(code)", state: .waiting, question: "use \(token) ok?")],
                                          mask: Self.noMask)
        let read = try NodeSummary.decode(bytes).get()
        let mine: (String) -> String = { Redaction.secrets(in: $0).replacingOccurrences(of: code, with: "…") }
        let stored = read.masked(mine)
        #expect(!stored.sessions[0].title.contains(code) && stored.sessions[0].title.hasPrefix("pair with "))
        #expect(stored.sessions[0].question?.contains("ghp" + "_aB3") == false)
        // A code made after storage is masked at emission.
        let later = "zebrayarrowwolf77"
        let (_, more) = NodeSummary.make(seq: 2, sources: [Self.source("s1", title: "now \(later)")], mask: Self.noMask)
        let kept = try NodeSummary.decode(more).get().masked(mine)
        #expect(kept.sessions[0].title.contains(later))
        #expect(!kept.masked { $0.replacingOccurrences(of: later, with: "…") }.sessions[0].title.contains(later))
        // Masked text stays within its cap.
        let wide = try NodeSummary.decode(NodeSummary.make(seq: 3, sources: [Self.source("s1", title: String(repeating: "k", count: 160))], mask: Self.noMask).bytes).get()
        #expect(wide.masked { $0.replacingOccurrences(of: "k", with: "…") }.sessions[0].title.utf8.count <= NodeSummary.titleBytes)
    }

    // MARK: Projects, cards, load and the node (T2)

    /// The envelope after the sessions with every other section empty: what a test that writes its own sessions ends with.
    static let empty = #""projects":{"cut":false,"rows":[]},"cards":{"cut":false,"rows":[]},"#
        + #""load":{"load1":0,"load5":0,"cores":0,"memory":0,"running":0},"node":{"started":0}}"#

    static func project(_ id: String, name: String = "Wallet", folder: String = "dev/wallet", lead: NodeSummary.Lead = .running) -> NodeSummary.Project {
        NodeSummary.Project(id: id, name: name, folder: folder, lead: lead, team: 3, cards: 2)
    }

    static func card(_ project: String, title: String = "Fix the fee", column: String = "running") -> NodeSummary.Card {
        NodeSummary.Card(project: project, title: title, column: column)
    }

    static let facts = NodeSummary.Facts(projects: [project("p1"), project("p2", name: "Notes", folder: "notes", lead: .none)],
                                         cards: [card("p1"), card("p1", title: "Ship it", column: "planned")],
                                         load: .init(load1: 123, load5: 98, cores: 8, memory: 42, running: 2),
                                         node: .init(system: .macos, commit: "8fbe8aed3", started: 1_700_000_000))

    @Test func everySectionRoundTrips() throws {
        let (made, bytes) = NodeSummary.make(seq: 3, sources: [Self.source("s1", state: .waiting)], facts: Self.facts, mask: Self.noMask)
        #expect(made.projects == Self.facts.projects && made.cards == Self.facts.cards && made.load == Self.facts.load && made.node == Self.facts.node)
        #expect(!made.projectsCut && !made.cardsCut)
        #expect(try NodeSummary.decode(bytes).get() == made)
        let read = try NodeSummary.decode(Data(Self.good.utf8)).get()
        #expect(read.projects == [Self.project("p1")] && read.cards == [Self.card("p1")])
        #expect(read.load == .init(load1: 123, load5: 98, cores: 8, memory: 42, running: 2))
        #expect(read.node == .init(system: .linux, commit: "8fbe8aed3", started: 1_700_000_000))
        // A node whose system and commit aren't known leaves them out.
        let bare = NodeSummary.make(seq: 1, sources: [], mask: Self.noMask)
        #expect(String(decoding: bare.bytes, as: UTF8.self).hasSuffix(#","node":{"started":0}}"#))
        #expect(try NodeSummary.decode(bare.bytes).get() == bare.summary)
    }

    /// Each new text is cut to its cap at a character boundary; a folder keeps its end.
    @Test func theNewTextsAreCutToTheirCaps() throws {
        let long = String(repeating: "é", count: 200)
        let deep = String(repeating: "sub/", count: 60) + "wallet"
        let facts = NodeSummary.Facts(projects: [Self.project("p1", name: long, folder: deep)],
                                      cards: [Self.card("p1", title: long, column: long)])
        let (made, bytes) = NodeSummary.make(seq: 1, sources: [], facts: facts, mask: Self.noMask)
        #expect(made.projects[0].name.utf8.count == 80 && made.cards[0].title.utf8.count == 160 && made.cards[0].column.utf8.count == 32)
        #expect(made.projects[0].folder.utf8.count <= 160 && made.projects[0].folder.hasPrefix("…/") && made.projects[0].folder.hasSuffix("sub/wallet"))
        #expect(try NodeSummary.decode(bytes).get() == made)
    }

    /// A project the schema can't carry (a folder outside home or climbing out, a bad id, no name) and a card with no
    /// title are left out by the sender, and the section says so.
    @Test func theSenderLeavesOutWhatTheSchemaCantCarry() {
        let facts = NodeSummary.Facts(projects: [Self.project("ok"), Self.project("abs", folder: "/etc"), Self.project("home", folder: "~/dev"),
                                                 Self.project("up", folder: "dev/../../etc"), Self.project("bad id"), Self.project("blank", name: "\n")],
                                      cards: [Self.card("ok"), Self.card("ok", title: ""), Self.card("../x"), Self.card("abs", title: "outside home")])
        let made = NodeSummary.make(seq: 1, sources: [], facts: facts, mask: Self.noMask).summary
        #expect(made.projects.map(\.id) == ["ok"] && made.projectsCut)
        // A project left out takes its cards with it.
        #expect(made.cards.map(\.project) == ["ok"] && made.cardsCut)
        // The sender's own check is in bytes too: a combining mark after `/` or a dot doesn't make a folder of it.
        let marked = NodeSummary.Facts(projects: [Self.project("slash", folder: "/\u{301}etc"), Self.project("dots", folder: "dev/..\u{301}/etc")])
        #expect(NodeSummary.make(seq: 1, sources: [], facts: marked, mask: Self.noMask).summary.projects.isEmpty)
        // A commit that isn't one is left out; the numbers stay in range.
        let odd = NodeSummary.make(seq: -4, sources: [], facts: .init(load: .init(load1: -1, memory: 140), node: .init(commit: "not-a-commit", started: -9)),
                                   mask: Self.noMask).summary
        #expect(odd.node.commit == nil && odd.load.load1 == 0 && odd.load.memory == 100 && odd.node.started == 0 && odd.seq == 0)
    }

    @Test func overTheirCountsProjectsAndCardsAreCut() {
        // 40 projects: the 8 that go are the last ones no session names.
        let projects = (0..<40).map { Self.project("p\($0)") }
        let cards = (0..<230).map { Self.card("p1", title: "card \($0)") }
        let sources = [NodeSummary.Source(id: "s1", project: "p39", title: "t", state: .working, activity: 1, kind: .lead)]
        let made = NodeSummary.make(seq: 1, sources: sources, facts: .init(projects: projects, cards: cards), mask: Self.noMask).summary
        #expect(made.projects.count == 32 && made.projectsCut && made.projects.contains { $0.id == "p39" })
        #expect(made.projects.map(\.id) == (0..<31).map { "p\($0)" } + ["p39"])
        #expect(made.cards.count == 200 && made.cardsCut && made.cards.last?.title == "card 199")
        // A project cut for its count takes its cards with it: none goes out under an id the summary doesn't carry.
        let spread = NodeSummary.make(seq: 1, sources: [], facts: .init(projects: projects, cards: (0..<40).map { Self.card("p\($0)") }),
                                      mask: Self.noMask).summary
        #expect(spread.cards.map(\.project) == spread.projects.map(\.id) && spread.cards.count == 32 && spread.cardsCut)
    }

    /// The design's trim order: ended sessions, then cards, then idle sessions, then projects with no session, and
    /// working and waiting sessions last.
    static func quotes(_ count: Int) -> String { String(repeating: "\"", count: count) }

    @Test func theTrimFollowsTheDesignsOrder() throws {
        let wide = String(repeating: "w", count: 150)
        var sessions: [NodeSummary.Source] = []
        for index in 0..<30 { sessions.append(Self.source("ended-\(index)", title: wide, state: .ended, activity: index)) }
        for index in 0..<30 { sessions.append(Self.source("idle-\(index)", title: wide, state: .idle, activity: index)) }
        for index in 0..<40 {
            sessions.append(NodeSummary.Source(id: "busy-\(index)", project: "named", title: wide, state: .waiting, question: wide, activity: index, kind: .plain))
        }
        var projects = [Self.project("named")]
        for index in 0..<31 { projects.append(Self.project("lone-\(index)", name: String(repeating: "n", count: 80), folder: String(repeating: "f", count: 160))) }
        // Cards alone fill the budget: every ended session goes, then cards, and the idle ones stay.
        let manyCards = [NodeSummary.Card](repeating: Self.card("named", title: String(repeating: "c", count: 160)), count: 200)
        let first = NodeSummary.make(seq: 1, sources: sessions, facts: .init(projects: projects, cards: manyCards), mask: Self.noMask)
        let kept = first.summary
        #expect(first.bytes.count <= NodeSummary.mostBytes)
        #expect(!kept.sessions.contains { $0.state == .ended } && kept.sessionsCut)
        #expect(kept.cards.count < 200 && kept.cards.count > 0 && kept.cardsCut)
        #expect(kept.sessions.filter { $0.state == .idle }.count == 30 && kept.projects.count == 32)
        // Heavier, with quotes (each doubles when escaped): every card goes, then every idle session, then projects no
        // session names, from the end; the waiting sessions all stay, and the project they name.
        var heavy: [NodeSummary.Source] = []
        for index in 0..<10 { heavy.append(Self.source("ended-\(index)", state: .ended, activity: index)) }
        for index in 0..<10 { heavy.append(Self.source("idle-\(index)", title: Self.quotes(160), state: .idle, activity: index)) }
        for index in 0..<55 {
            heavy.append(NodeSummary.Source(id: "busy-\(index)", project: "named", title: Self.quotes(160), state: .waiting, question: Self.quotes(240),
                                            activity: index, kind: .plain))
        }
        var lonely = [Self.project("named")]
        for index in 0..<31 { lonely.append(Self.project("lone-\(index)", name: Self.quotes(80), folder: Self.quotes(160))) }
        let quotedCards = [NodeSummary.Card](repeating: Self.card("named", title: Self.quotes(160)), count: 200)
        let second = NodeSummary.make(seq: 1, sources: heavy, facts: .init(projects: lonely, cards: quotedCards), mask: Self.noMask)
        let left = second.summary
        #expect(second.bytes.count <= NodeSummary.mostBytes)
        #expect(left.cards.isEmpty && left.cardsCut)
        #expect(!left.sessions.contains { $0.state == .ended || $0.state == .idle })
        #expect(left.sessions.filter { $0.state == .waiting }.count == 55)
        #expect(left.projects.count < 32 && left.projects.count > 1 && left.projectsCut)
        // From the end: the first lone projects and the named one stay.
        let ids: [String] = ["named"] + (0..<(left.projects.count - 1)).map { "lone-\($0)" }
        #expect(left.projects.map(\.id) == ids)
        #expect(try NodeSummary.decode(second.bytes).get() == left)
    }

    /// The worst case with every section full: 100 waiting rows of quote characters (each doubling when escaped),
    /// 32 projects and 200 cards of them too. Cards go, then the projects no session names, then the oldest waiting
    /// rows, until the measured envelope fits.
    @Test func itAlwaysFits() throws {
        let quotes = String(repeating: "\"", count: 400)
        let sources = (0..<100).map {
            NodeSummary.Source(id: "waiting-\($0)", project: "p\($0 % 16)", title: quotes, state: .waiting, question: quotes, activity: 1000 + $0, kind: .worker)
        }
        let projects = (0..<32).map { Self.project("p\($0)", name: quotes, folder: quotes) }
        let cards = (0..<200).map { Self.card("p\($0 % 32)", title: quotes, column: quotes) }
        let load = NodeSummary.Load(load1: 1 << 53, load5: 1 << 53, cores: 1 << 53, memory: 100, running: 1 << 53)
        let node = NodeSummary.Node(system: .linux, commit: String(repeating: "f", count: 40), started: 1 << 53)
        let (made, bytes) = NodeSummary.make(seq: 1 << 53, sources: sources, facts: .init(projects: projects, cards: cards, load: load, node: node), mask: Self.noMask)
        #expect(bytes.count <= NodeSummary.mostBytes)
        #expect(made.cards.isEmpty && made.cardsCut)
        #expect(made.projects.map(\.id) == (0..<16).map { "p\($0)" } && made.projectsCut)
        #expect(made.sessionsCut && made.sessions.count < 100 && made.sessions.count > 20)
        #expect(made.sessions.first?.id != "waiting-0" && made.sessions.last?.id == "waiting-99")
        #expect(made.load == load && made.node == node)
        #expect(try NodeSummary.decode(bytes).get() == made)
    }

    /// The sender masks a card's title (and a project's name, and a column) whole before it cuts: a token and a code
    /// that straddle the cap don't go out in halves.
    @Test func aSecretStraddlingTheCutIsMasked() {
        let code = "tangowalnutzebra9"
        let token = "ghp" + "_" + String(repeating: "aB3dE6gH9", count: 4)
        let mask: (String) -> String = { Redaction.secrets(in: $0).replacingOccurrences(of: code, with: "…") }
        let title = String(repeating: "x", count: 145) + token + " tail"
        let name = String(repeating: "n", count: 70) + code
        let column = String(repeating: "c", count: 25) + code
        let facts = NodeSummary.Facts(projects: [Self.project("p1", name: name, folder: "dev/" + token)],
                                      cards: [Self.card("p1", title: title), Self.card("p1", title: String(repeating: "y", count: 150) + code, column: column)])
        let (made, bytes) = NodeSummary.make(seq: 1, sources: [], facts: facts, mask: mask)
        let sent = String(decoding: bytes, as: UTF8.self)
        #expect(!sent.contains("ghp" + "_aB3") && !sent.contains("tangowal") && !sent.contains("tango"))
        #expect(made.cards.count == 2 && made.cards.allSatisfy { $0.title.utf8.count <= 160 && $0.column.utf8.count <= 32 })
        // Cut first, the halves would have gone out: the mask must see the whole text.
        #expect(String(title.prefix(160)).contains("ghp" + "_aB3") && String(name.prefix(80)).contains("tango"))
    }

    /// The cases of the test below, typed on their own (Linux's type checker).
    static let cases2: [String] = [
        good.replacingOccurrences(of: #""cards":2}"#, with: #""cards":2,"extra":1}"#),                     // an unknown field
        good.replacingOccurrences(of: #""column":"running"}"#, with: #""column":"running","url":"https://x"}"#),
        good.replacingOccurrences(of: #""running":2}"#, with: #""running":2,"swap":1}"#),
        good.replacingOccurrences(of: #""started":1700000000}"#, with: #""started":1700000000,"path":"/x"}"#),
        good.replacingOccurrences(of: #","projects":{"cut":false,"rows":["#, with: #","projects":{"cut":false,"more":1,"rows":["#),
        good.replacingOccurrences(of: #""folder":"dev/wallet""#, with: #""folder":"dev/../etc""#),       // a folder with ..
        good.replacingOccurrences(of: #""folder":"dev/wallet""#, with: #""folder":"..""#),
        good.replacingOccurrences(of: #""folder":"dev/wallet""#, with: #""folder":"/etc""#),             // / first
        good.replacingOccurrences(of: #""folder":"dev/wallet""#, with: #""folder":"~/dev""#),            // ~ first
        good.replacingOccurrences(of: #""folder":"dev/wallet""#, with: #""folder":"~""#),
        good.replacingOccurrences(of: #""folder":"dev/wallet""#, with: #""folder":"""#),
        // A combining mark after the `/`, the `~` or a dot makes one character of them: refused all the same.
        good.replacingOccurrences(of: #""folder":"dev/wallet""#, with: "\"folder\":\"/\u{301}etc\""),
        good.replacingOccurrences(of: #""folder":"dev/wallet""#, with: "\"folder\":\"~\u{301}/dev\""),
        good.replacingOccurrences(of: #""folder":"dev/wallet""#, with: "\"folder\":\"dev/..\u{301}/etc\""),
        good.replacingOccurrences(of: #""name":"Wallet""#, with: "\"name\":\"" + String(repeating: "a", count: 81) + "\""),   // over a cap
        good.replacingOccurrences(of: #""folder":"dev/wallet""#, with: "\"folder\":\"" + String(repeating: "a", count: 161) + "\""),
        good.replacingOccurrences(of: #""title":"Fix the fee""#, with: "\"title\":\"" + String(repeating: "a", count: 161) + "\""),
        good.replacingOccurrences(of: #""column":"running""#, with: "\"column\":\"" + String(repeating: "a", count: 33) + "\""),
        good.replacingOccurrences(of: #""name":"Wallet""#, with: #""name":"""#),
        good.replacingOccurrences(of: #""title":"Fix the fee""#, with: #""title":"""#),
        good.replacingOccurrences(of: #""name":"Wallet""#, with: #""name":"Wal\nlet""#),               // a control character
        good.replacingOccurrences(of: #""id":"p1","name""#, with: #""id":"p 1","name""#),               // a bad id
        good.replacingOccurrences(of: #"{"project":"p1","title":"Fix"#, with: #"{"project":"../p1","title":"Fix"#),
        good.replacingOccurrences(of: #""lead":"running""#, with: #""lead":"boss""#),                    // a value off the list
        good.replacingOccurrences(of: #""system":"linux""#, with: #""system":"windows""#),
        good.replacingOccurrences(of: #""commit":"8fbe8aed3""#, with: #""commit":"HEAD~1""#),
        good.replacingOccurrences(of: #""memory":42"#, with: #""memory":101"#),
        good.replacingOccurrences(of: #""team":3"#, with: #""team":-3"#),                                 // a wrong number
        good.replacingOccurrences(of: #""load1":123"#, with: #""load1":1.23"#),
        good.replacingOccurrences(of: #""cards":2}"#, with: #""cards":"2"}"#),
        good.replacingOccurrences(of: #""lead":"running","team":3"#, with: #""team":3,"lead":"running""#), // another order
        good.replacingOccurrences(of: #""load":{"load1":123,"load5":98,"cores":8,"memory":42,"running":2},"#, with: ""), // a section missing
        good.replacingOccurrences(of: #""cards":{"cut":false,"rows":[{"project":"p1","title":"Fix the fee","column":"running"}]},"#,
                                  with: #""cards":[{"project":"p1","title":"Fix the fee","column":"running"}],"#),
        good.replacingOccurrences(of: #","node":{"#, with: #","node":null,"x":{"#),
    ]

    @Test(arguments: cases2)
    func aNewSectionOutsideTheSchemaIsRefusedWhole(_ text: String) {
        #expect(NodeSummary.decode(Data(text.utf8)) == .failure(NodeSummary.Refused()))
    }

    @Test func overTheirCountsProjectsOrCardsRefuseTheWholeMessage() {
        func message(projects: Int, cards: Int, same: Bool = false) -> Data {
            let projectRows = (0..<projects).map { #"{"id":"p\#(same ? 0 : $0)","name":"n","folder":"f","lead":"none","team":0,"cards":0}"# }
            let cardRows = (0..<cards).map { _ in #"{"project":"p0","title":"t","column":"c"}"# }
            return Data((#"{"v":2,"seq":1,"sessions":{"cut":false,"rows":[]},"projects":{"cut":false,"rows":["# + projectRows.joined(separator: ",")
                + #"]},"cards":{"cut":false,"rows":["# + cardRows.joined(separator: ",")
                + #"]},"load":{"load1":0,"load5":0,"cores":0,"memory":0,"running":0},"node":{"started":0}}"#).utf8)
        }
        #expect((try? NodeSummary.decode(message(projects: 32, cards: 200)).get()) != nil)
        #expect(NodeSummary.decode(message(projects: 33, cards: 0)) == .failure(NodeSummary.Refused()))
        #expect(NodeSummary.decode(message(projects: 0, cards: 201)) == .failure(NodeSummary.Refused()))
        #expect(NodeSummary.decode(message(projects: 2, cards: 0, same: true)) == .failure(NodeSummary.Refused()))
    }

    /// The receiver's own masks over the new texts too, at storage and at every emission, each within its cap.
    @Test func theReceiverMasksTheNewTextsWithItsOwnMasks() throws {
        let code = "walnuttigerzinc42"
        let token = "ghp" + "_" + String(repeating: "aB3dE6gH9", count: 4)
        let facts = NodeSummary.Facts(projects: [Self.project("p1", name: "pair \(code)", folder: "dev/\(code)")],
                                      cards: [Self.card("p1", title: "use \(token) now", column: "col \(code)")])
        let read = try NodeSummary.decode(NodeSummary.make(seq: 1, sources: [], facts: facts, mask: Self.noMask).bytes).get()
        #expect(read.projects[0].name.contains(code) && read.cards[0].title.contains("ghp" + "_aB3"))
        let mine: (String) -> String = { Redaction.secrets(in: $0).replacingOccurrences(of: code, with: "…") }
        let stored = read.masked(mine)
        #expect(!stored.projects[0].name.contains(code) && !stored.projects[0].folder.contains(code) && stored.projects[0].name.hasPrefix("pair "))
        #expect(!stored.cards[0].title.contains("ghp" + "_aB3") && !stored.cards[0].column.contains(code))
        #expect(NodeSummary.isFolder(stored.projects[0].folder))
        // A mask that would make a folder no folder leaves `…`.
        #expect(read.masked { $0 == "dev/\(code)" ? "/\(code)" : $0 }.projects[0].folder == "…")
        let wide = try NodeSummary.decode(NodeSummary.make(seq: 2, sources: [], facts: .init(cards: [Self.card("p1", title: String(repeating: "k", count: 160))]),
                                                           mask: Self.noMask).bytes).get()
        #expect(wide.masked { $0.replacingOccurrences(of: "k", with: "…") }.cards[0].title.utf8.count <= NodeSummary.cardTitleBytes)
    }
}
