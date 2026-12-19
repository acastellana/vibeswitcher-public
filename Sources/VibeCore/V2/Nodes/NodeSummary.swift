import Foundation

/// What one node tells the other over the link (the two-node design, "What runs where"): one JSON message holding the
/// whole current state, in a closed schema of four parts: the sessions, the projects, the cards, and the load and the
/// node's facts. The user's choice (2026-12-01, Q2): projects, leads, sessions (title, state, a waiting question's first
/// line), card titles and load; never a transcript, terminal output, an image, a URL, a key, a setting or a path
/// outside home.
///
/// | Section  | Fields                                                              | Caps (UTF-8 bytes)           |
/// | -------- | ------------------------------------------------------------------- | ---------------------------- |
/// | sessions | id, project, title, state, question, activity, kind                 | 100 rows; title 160, q. 240  |
/// | projects | id, name, folder (relative to home), lead, team, cards (open ones)  | 32 rows; name 80, folder 160 |
/// | cards    | project, title, column                                              | 200 rows; title 160, col. 32 |
/// | load     | load1, load5 (hundredths), cores, memory (% used), running          | one                          |
/// | node     | system (`macos`, `linux`), commit (7 to 40 hex), started            | one                          |
///
/// **The sender masks first, then shortens** (`make`): every text's full source goes through the sender's masks (its
/// `Redaction` and its live pairing codes, given as `mask`), and only then is a question cut to its first line and
/// each text to its byte cap, at a character boundary (a folder keeps its end): a code or token that straddles the
/// cut is masked already. The load and node sections hold no text: numbers, an enum and a hex commit.
/// **It always fits**: the whole envelope is measured, and rows are trimmed until it is `mostBytes` at most, in the
/// design's order: ended sessions, then cards, then idle sessions, then projects no session names, and last the
/// working and waiting sessions (sessions oldest activity first, cards and projects from the end); a trimmed section
/// says `cut`.
///
/// **The receiver trusts none of that** (`decode`): the message is taken only when it is exactly what this build's
/// own encoder would write for it (so an unknown field, a wrong type, a second spelling, a bad id, a folder with `..`,
/// `/` first or `~` first, a text over its cap, a control character, too many rows or more than `mostBytes` refuses
/// the whole message), and the refusal carries none of the refused bytes. The receiver then applies its own masks at
/// storage and again at every emission (`masked`).
public struct NodeSummary: Equatable, Sendable {
    public enum State: String, Sendable, CaseIterable { case working, waiting, idle, ended }
    public enum Kind: String, Sendable, CaseIterable { case lead, worker, plain }
    /// A project's lead: a live lead session (`running`), a lead set up whose session isn't running (`held`), or none.
    public enum Lead: String, Sendable, CaseIterable { case running, held, none }
    public enum System: String, Sendable, CaseIterable { case macos, linux }

    public struct Session: Equatable, Sendable {
        public var id: String
        public var project: String?
        public var title: String
        public var state: State
        /// The waiting question's first line.
        public var question: String?
        /// Its last activity, in seconds since 1970.
        public var activity: Int
        public var kind: Kind

        public init(id: String, project: String? = nil, title: String, state: State, question: String? = nil, activity: Int, kind: Kind) {
            self.id = id
            self.project = project
            self.title = title
            self.state = state
            self.question = question
            self.activity = activity
            self.kind = kind
        }
    }

    /// A project of the node's (a sender's source holds its texts whole, a summary's row them masked and cut).
    public struct Project: Equatable, Sendable {
        public var id: String
        public var name: String
        /// Its folder relative to the node's home: never `/` or `~` first, never `..`.
        public var folder: String
        public var lead: Lead
        /// How many sessions of its team run.
        public var team: Int
        /// How many of its cards are open.
        public var cards: Int

        public init(id: String, name: String, folder: String, lead: Lead, team: Int, cards: Int) {
            self.id = id
            self.name = name
            self.folder = folder
            self.lead = lead
            self.team = team
            self.cards = cards
        }
    }

    /// A card on a project's board: its title and the column it is in.
    public struct Card: Equatable, Sendable {
        public var project: String
        public var title: String
        public var column: String

        public init(project: String, title: String, column: String) {
            self.project = project
            self.title = title
            self.column = column
        }
    }

    /// The node's load: the 1- and 5-minute load averages in hundredths, its cores, the memory used in percent and
    /// how many of its sessions run.
    public struct Load: Equatable, Sendable {
        public var load1: Int
        public var load5: Int
        public var cores: Int
        public var memory: Int
        public var running: Int

        public init(load1: Int = 0, load5: Int = 0, cores: Int = 0, memory: Int = 0, running: Int = 0) {
            self.load1 = load1
            self.load5 = load5
            self.cores = cores
            self.memory = memory
            self.running = running
        }
    }

    /// The node's facts: its system, the commit of its build and when its server started (seconds since 1970); a
    /// system or commit not known is absent.
    public struct Node: Equatable, Sendable {
        public var system: System?
        public var commit: String?
        public var started: Int

        public init(system: System? = nil, commit: String? = nil, started: Int = 0) {
            self.system = system
            self.commit = commit
            self.started = started
        }
    }

    /// Everything but the sessions, as the sender has it: the texts whole.
    public struct Facts: Equatable, Sendable {
        public var projects: [Project]
        public var cards: [Card]
        public var load: Load
        public var node: Node

        public init(projects: [Project] = [], cards: [Card] = [], load: Load = .init(), node: Node = .init()) {
            self.projects = projects
            self.cards = cards
            self.load = load
            self.node = node
        }
    }

    /// Rises within a link.
    public var seq: Int
    public var sessions: [Session]
    /// Whether the sender trimmed sessions to fit.
    public var sessionsCut: Bool
    public var projects: [Project]
    public var projectsCut: Bool
    public var cards: [Card]
    public var cardsCut: Bool
    public var load: Load
    public var node: Node

    public init(seq: Int, sessions: [Session], sessionsCut: Bool = false, projects: [Project] = [], projectsCut: Bool = false,
                cards: [Card] = [], cardsCut: Bool = false, load: Load = .init(), node: Node = .init()) {
        self.seq = seq
        self.sessions = sessions
        self.sessionsCut = sessionsCut
        self.projects = projects
        self.projectsCut = projectsCut
        self.cards = cards
        self.cardsCut = cardsCut
        self.load = load
        self.node = node
    }

    /// The schema's version: 2 since the summary carries projects, cards, load and the node (T2).
    public static let version = 2
    /// The whole message, at most (the listener's own cap is 64 KiB).
    public static let mostBytes = 60 * 1024
    public static let mostSessions = 100
    public static let titleBytes = 160
    public static let questionBytes = 240
    public static let mostProjects = 32
    public static let nameBytes = 80
    public static let folderBytes = 160
    public static let mostCards = 200
    public static let cardTitleBytes = 160
    public static let columnBytes = 32
    /// The largest number a field holds (what JSON's readers keep exactly).
    static let largestNumber = 1 << 53
    /// What the card says when a message was refused. Never the bytes.
    public static let refusedWords = "a summary was refused"

    /// A refused message: no reason that could carry its bytes.
    public struct Refused: Error, Equatable, Sendable {
        public init() {}
    }

    // MARK: The sender

    /// A session as the sender has it: its texts whole, as their source wrote them.
    public struct Source: Equatable, Sendable {
        public var id: String
        public var project: String?
        public var title: String
        public var state: State
        public var question: String?
        public var activity: Int
        public var kind: Kind

        public init(id: String, project: String? = nil, title: String, state: State, question: String? = nil, activity: Int, kind: Kind) {
            self.id = id
            self.project = project
            self.title = title
            self.state = state
            self.question = question
            self.activity = activity
            self.kind = kind
        }
    }

    /// The message for `sources` and `facts`: masked, then shortened, then trimmed until its bytes fit.
    public static func make(seq: Int, sources: [Source], facts: Facts = .init(), mask: (String) -> String) -> (summary: NodeSummary, bytes: Data) {
        var made = NodeSummary(seq: clamp(seq), sessions: [], load: clamped(facts.load), node: clamped(facts.node))
        for source in sources {
            // A row this schema can't name is left out, and the section says so.
            guard isID(source.id), source.project.map(isID) ?? true else { made.sessionsCut = true; continue }
            let question = source.question.map { text(mask($0), firstLine: true, cap: questionBytes) }.flatMap { $0.isEmpty ? nil : $0 }
            made.sessions.append(Session(id: source.id, project: source.project, title: text(mask(source.title), firstLine: false, cap: titleBytes),
                                         state: source.state, question: question, activity: clamp(source.activity), kind: source.kind))
        }
        // A project left out takes its cards with it: they don't leave the node under an id the summary doesn't carry.
        var leftOut = Set<String>()
        for source in facts.projects {
            let row = Project(id: source.id, name: text(mask(source.name), firstLine: false, cap: nameBytes),
                              folder: folder(mask(source.folder)), lead: source.lead, team: clamp(source.team), cards: clamp(source.cards))
            guard isID(row.id), !row.name.isEmpty, isFolder(row.folder), !made.projects.contains(where: { $0.id == row.id }) else {
                made.projectsCut = true
                if !made.projects.contains(where: { $0.id == row.id }) { leftOut.insert(source.id) }
                continue
            }
            made.projects.append(row)
        }
        for source in facts.cards {
            let row = Card(project: source.project, title: text(mask(source.title), firstLine: false, cap: cardTitleBytes),
                           column: text(mask(source.column), firstLine: false, cap: columnBytes))
            guard isID(row.project), !leftOut.contains(row.project), !row.title.isEmpty, !row.column.isEmpty else { made.cardsCut = true; continue }
            made.cards.append(row)
        }
        made.trim()
        return (made, made.encoded)
    }

    /// Drops rows, in the design's order, until each section is within its count and the whole envelope within
    /// `mostBytes`; a section that lost a row says `cut`.
    private mutating func trim() {
        // Sessions in the order they go: ended, idle, then working and waiting, each oldest first.
        func rank(_ row: Session) -> Int { row.state == .ended ? 0 : row.state == .idle ? 1 : 2 }
        let order = sessions.indices.sorted { (rank(sessions[$0]), sessions[$0].activity, $0) < (rank(sessions[$1]), sessions[$1].activity, $1) }
        var keptSessions = Set(sessions.indices), keptProjects = Set(projects.indices), keptCards = Set(cards.indices)
        let sessionBytes = sessions.map { Self.encode($0).utf8.count }
        let projectBytes = projects.map { Self.encode($0).utf8.count }
        let cardBytes = cards.map { Self.encode($0).utf8.count }

        func dropSession(_ ranks: Set<Int>) -> Bool {
            guard let next = order.first(where: { keptSessions.contains($0) && ranks.contains(rank(sessions[$0])) }) else { return false }
            keptSessions.remove(next)
            sessionsCut = true
            return true
        }
        func dropCard() -> Bool {
            guard let next = keptCards.max() else { return false }
            keptCards.remove(next)
            cardsCut = true
            return true
        }
        /// The last project no kept session names (`any`: the last project at all).
        func dropProject(any: Bool) -> Bool {
            let named = Set(keptSessions.compactMap { sessions[$0].project })
            guard let next = keptProjects.filter({ any || !named.contains(projects[$0].id) }).max() else { return false }
            keptProjects.remove(next)
            projectsCut = true
            return true
        }
        // The counts first.
        while keptSessions.count > Self.mostSessions, dropSession([0, 1, 2]) {}
        while keptProjects.count > Self.mostProjects, dropProject(any: false) || dropProject(any: true) {}
        // A project cut for its count takes its cards with it (as `make` does for one left out).
        let gone = Set(projects.map(\.id)).subtracting(keptProjects.map { projects[$0].id })
        let orphans = keptCards.filter { gone.contains(cards[$0].project) }
        if !orphans.isEmpty {
            keptCards.subtract(orphans)
            cardsCut = true
        }
        while keptCards.count > Self.mostCards, dropCard() {}
        // Then the bytes: the rows' own bytes and their commas added to the envelope's, which is measured whole.
        func size() -> Int {
            func rows(_ kept: Set<Int>, _ bytes: [Int]) -> Int { kept.reduce(0) { $0 + bytes[$1] } + max(kept.count - 1, 0) }
            let shell = NodeSummary(seq: seq, sessions: [], sessionsCut: sessionsCut, projectsCut: projectsCut, cardsCut: cardsCut, load: load, node: node)
            return shell.encoded.count + rows(keptSessions, sessionBytes) + rows(keptProjects, projectBytes) + rows(keptCards, cardBytes)
        }
        // The design's order: ended sessions, cards, idle sessions, projects no session names, working and waiting
        // sessions; and, never needed (they fit in a quarter of the budget), any project.
        func drop(_ step: Int) -> Bool {
            switch step {
            case 0: return dropSession([0])
            case 1: return dropCard()
            case 2: return dropSession([1])
            case 3: return dropProject(any: false)
            case 4: return dropSession([2])
            default: return dropProject(any: true)
            }
        }
        let steps = 6
        func apply() {
            sessions = sessions.indices.filter(keptSessions.contains).map { sessions[$0] }
            projects = projects.indices.filter(keptProjects.contains).map { projects[$0] }
            cards = cards.indices.filter(keptCards.contains).map { cards[$0] }
        }
        var step = 0
        while size() > Self.mostBytes, step < steps {
            if !drop(step) { step += 1 }
        }
        // The measure that counts: the whole envelope as it is sent.
        let (allSessions, allProjects, allCards) = (sessions, projects, cards)
        apply()
        while encoded.count > Self.mostBytes, step < steps {
            (sessions, projects, cards) = (allSessions, allProjects, allCards)
            if !drop(step) { step += 1 }
            apply()
        }
    }

    /// A masked text as a row carries it: a question's first line that isn't blank, control characters dropped, cut to
    /// `cap` bytes of UTF-8 at a character boundary.
    static func text(_ masked: String, firstLine: Bool, cap: Int) -> String {
        var source = Substring(masked)
        if firstLine {
            source = masked.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) } ?? ""
        }
        var kept = ""
        var bytes = 0
        for character in source {
            let piece = clean(character)
            guard !piece.isEmpty else { continue }
            guard bytes + piece.utf8.count <= cap else { break }
            kept += piece
            bytes += piece.utf8.count
        }
        return kept
    }

    /// A masked folder as a row carries it: control characters dropped, and over `folderBytes` its end kept after
    /// `…/`, at a character boundary (a folder's end names it).
    static func folder(_ masked: String) -> String {
        let pieces = masked.map(clean).filter { !$0.isEmpty }
        guard pieces.reduce(0, { $0 + $1.utf8.count }) > folderBytes else { return pieces.joined() }
        var kept: [String] = []
        var bytes = "…/".utf8.count
        for piece in pieces.reversed() {
            guard bytes + piece.utf8.count <= folderBytes else { break }
            kept.append(piece)
            bytes += piece.utf8.count
        }
        return "…/" + kept.reversed().joined()
    }

    private static func clean(_ character: Character) -> String {
        let scalars = character.unicodeScalars.filter { $0.properties.generalCategory != .control }
        var clean = String.UnicodeScalarView()
        clean.append(contentsOf: scalars)
        return String(clean)
    }

    /// An id: 1 to 64 of `A-Z`, `a-z`, `0-9`, `_` and `-`.
    public static func isID(_ text: String) -> Bool {
        (1...64).contains(text.utf8.count) && text.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-")
        }
    }

    /// A folder relative to home: 1 to `folderBytes` bytes, one line, never `/` or `~` first, never `..` anywhere. In
    /// bytes, not characters: a combining mark after the `/`, the `~` or a dot makes one character of them, which a
    /// comparison of characters would miss.
    public static func isFolder(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard let first = bytes.first, first != UInt8(ascii: "/"), first != UInt8(ascii: "~"), fits(text, folderBytes) else { return false }
        return !zip(bytes, bytes.dropFirst()).contains { $0 == UInt8(ascii: ".") && $1 == UInt8(ascii: ".") }
    }

    /// A build's commit: 7 to 40 lowercase hex digits.
    public static func isCommit(_ text: String) -> Bool {
        (7...40).contains(text.utf8.count) && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func clamp(_ number: Int) -> Int { min(max(number, 0), largestNumber) }

    private static func clamped(_ load: Load) -> Load {
        Load(load1: clamp(load.load1), load5: clamp(load.load5), cores: clamp(load.cores), memory: min(clamp(load.memory), 100), running: clamp(load.running))
    }

    private static func clamped(_ node: Node) -> Node {
        Node(system: node.system, commit: node.commit.flatMap { isCommit($0) ? $0 : nil }, started: clamp(node.started))
    }

    // MARK: The one encoding

    /// The message's bytes: UTF-8 JSON, keys in this order, no space, `"` and `\` the only escapes.
    public var encoded: Data {
        var out = "{\"v\":\(Self.version),\"seq\":\(seq)"
        out += ",\"sessions\":{\"cut\":\(sessionsCut),\"rows\":[" + sessions.map(Self.encode).joined(separator: ",") + "]}"
        out += ",\"projects\":{\"cut\":\(projectsCut),\"rows\":[" + projects.map(Self.encode).joined(separator: ",") + "]}"
        out += ",\"cards\":{\"cut\":\(cardsCut),\"rows\":[" + cards.map(Self.encode).joined(separator: ",") + "]}"
        out += ",\"load\":{\"load1\":\(load.load1),\"load5\":\(load.load5),\"cores\":\(load.cores),\"memory\":\(load.memory),\"running\":\(load.running)}"
        out += ",\"node\":{"
        if let system = node.system { out += "\"system\":\"\(system.rawValue)\"," }
        if let commit = node.commit { out += "\"commit\":\(Self.quoted(commit))," }
        out += "\"started\":\(node.started)}}"
        return Data(out.utf8)
    }

    private static func encode(_ row: Session) -> String {
        var out = "{\"id\":\(quoted(row.id))"
        if let project = row.project { out += ",\"project\":\(quoted(project))" }
        out += ",\"title\":\(quoted(row.title)),\"state\":\"\(row.state.rawValue)\""
        if let question = row.question { out += ",\"question\":\(quoted(question))" }
        return out + ",\"activity\":\(row.activity),\"kind\":\"\(row.kind.rawValue)\"}"
    }

    private static func encode(_ row: Project) -> String {
        "{\"id\":\(quoted(row.id)),\"name\":\(quoted(row.name)),\"folder\":\(quoted(row.folder)),\"lead\":\"\(row.lead.rawValue)\","
            + "\"team\":\(row.team),\"cards\":\(row.cards)}"
    }

    private static func encode(_ row: Card) -> String {
        "{\"project\":\(quoted(row.project)),\"title\":\(quoted(row.title)),\"column\":\(quoted(row.column))}"
    }

    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: The receiver

    /// The summary `data` holds, or `Refused`: taken only when it is within every cap and exactly the bytes this
    /// build's encoder writes for what it read.
    public static func decode(_ data: Data) -> Result<NodeSummary, Refused> {
        guard data.count <= mostBytes, let top = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(top.keys) == ["v", "seq", "sessions", "projects", "cards", "load", "node"], number(top["v"]) == version,
              let seq = number(top["seq"]),
              let (sessionsCut, sessionRows) = section(top["sessions"], most: mostSessions),
              let (projectsCut, projectRows) = section(top["projects"], most: mostProjects),
              let (cardsCut, cardRows) = section(top["cards"], most: mostCards),
              let load = load(top["load"]), let node = node(top["node"]) else {
            return .failure(Refused())
        }
        var sessions: [Session] = []
        for row in sessionRows {
            guard let session = session(row) else { return .failure(Refused()) }
            sessions.append(session)
        }
        var projects: [Project] = []
        for row in projectRows {
            guard let project = project(row) else { return .failure(Refused()) }
            projects.append(project)
        }
        var cards: [Card] = []
        for row in cardRows {
            guard let card = card(row) else { return .failure(Refused()) }
            cards.append(card)
        }
        guard Set(sessions.map(\.id)).count == sessions.count, Set(projects.map(\.id)).count == projects.count else { return .failure(Refused()) }
        let summary = NodeSummary(seq: seq, sessions: sessions, sessionsCut: sessionsCut, projects: projects, projectsCut: projectsCut,
                                  cards: cards, cardsCut: cardsCut, load: load, node: node)
        // The closed schema, whole: an unknown field, a second spelling, a number written another way, a repeated key.
        guard summary.encoded == data else { return .failure(Refused()) }
        return .success(summary)
    }

    /// A section, `{"cut":…,"rows":[…]}`, with at most `most` rows.
    private static func section(_ value: Any?, most: Int) -> (Bool, [Any])? {
        guard let section = value as? [String: Any], Set(section.keys) == ["cut", "rows"], let cut = section["cut"] as? Bool,
              let rows = section["rows"] as? [Any], rows.count <= most else { return nil }
        return (cut, rows)
    }

    private static func session(_ row: Any) -> Session? {
        guard let fields = row as? [String: Any],
              Set(fields.keys).isSubset(of: ["id", "project", "title", "state", "question", "activity", "kind"]),
              let id = fields["id"] as? String, isID(id), let title = fields["title"] as? String, fits(title, titleBytes),
              let state = (fields["state"] as? String).flatMap(State.init(rawValue:)),
              let kind = (fields["kind"] as? String).flatMap(Kind.init(rawValue:)),
              let activity = number(fields["activity"]) else { return nil }
        var session = Session(id: id, title: title, state: state, activity: activity, kind: kind)
        if let project = fields["project"] {
            guard let project = project as? String, isID(project) else { return nil }
            session.project = project
        }
        if let question = fields["question"] {
            guard let question = question as? String, !question.isEmpty, fits(question, questionBytes) else { return nil }
            session.question = question
        }
        return session
    }

    private static func project(_ row: Any) -> Project? {
        guard let fields = row as? [String: Any], Set(fields.keys) == ["id", "name", "folder", "lead", "team", "cards"],
              let id = fields["id"] as? String, isID(id), let name = fields["name"] as? String, !name.isEmpty, fits(name, nameBytes),
              let folder = fields["folder"] as? String, isFolder(folder),
              let lead = (fields["lead"] as? String).flatMap(Lead.init(rawValue:)),
              let team = number(fields["team"]), let cards = number(fields["cards"]) else { return nil }
        return Project(id: id, name: name, folder: folder, lead: lead, team: team, cards: cards)
    }

    private static func card(_ row: Any) -> Card? {
        guard let fields = row as? [String: Any], Set(fields.keys) == ["project", "title", "column"],
              let project = fields["project"] as? String, isID(project),
              let title = fields["title"] as? String, !title.isEmpty, fits(title, cardTitleBytes),
              let column = fields["column"] as? String, !column.isEmpty, fits(column, columnBytes) else { return nil }
        return Card(project: project, title: title, column: column)
    }

    private static func load(_ value: Any?) -> Load? {
        guard let fields = value as? [String: Any], Set(fields.keys) == ["load1", "load5", "cores", "memory", "running"],
              let load1 = number(fields["load1"]), let load5 = number(fields["load5"]), let cores = number(fields["cores"]),
              let memory = number(fields["memory"]), memory <= 100, let running = number(fields["running"]) else { return nil }
        return Load(load1: load1, load5: load5, cores: cores, memory: memory, running: running)
    }

    private static func node(_ value: Any?) -> Node? {
        guard let fields = value as? [String: Any], Set(fields.keys).isSubset(of: ["system", "commit", "started"]),
              let started = number(fields["started"]) else { return nil }
        var node = Node(started: started)
        if let system = fields["system"] {
            guard let system = (system as? String).flatMap(System.init(rawValue:)) else { return nil }
            node.system = system
        }
        if let commit = fields["commit"] {
            guard let commit = commit as? String, isCommit(commit) else { return nil }
            node.commit = commit
        }
        return node
    }

    /// A whole number from 0 to `largestNumber`. (A truth value reads as 0 or 1 here on some systems: the comparison
    /// with this build's own encoding, which writes a number, refuses it.)
    private static func number(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, let whole = value as? Int, Double(whole) == number.doubleValue,
              (0...largestNumber).contains(whole) else { return nil }
        return whole
    }

    /// Within `cap` bytes with no control character (so one line).
    private static func fits(_ text: String, _ cap: Int) -> Bool {
        text.utf8.count <= cap && !text.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// The summary with the receiver's own masks over every text, each within its cap still: at storage and again at
    /// every emission. A folder its mask makes no folder is shown as `…`.
    public func masked(_ mask: (String) -> String) -> NodeSummary {
        var copy = self
        copy.sessions = sessions.map { row in
            var row = row
            row.title = Self.text(mask(row.title), firstLine: false, cap: Self.titleBytes)
            row.question = row.question.map { Self.text(mask($0), firstLine: true, cap: Self.questionBytes) }
            return row
        }
        copy.projects = projects.map { row in
            var row = row
            row.name = Self.text(mask(row.name), firstLine: false, cap: Self.nameBytes)
            let folder = Self.folder(mask(row.folder))
            row.folder = Self.isFolder(folder) ? folder : "…"
            return row
        }
        copy.cards = cards.map { row in
            var row = row
            row.title = Self.text(mask(row.title), firstLine: false, cap: Self.cardTitleBytes)
            row.column = Self.text(mask(row.column), firstLine: false, cap: Self.columnBytes)
            return row
        }
        return copy
    }
}
