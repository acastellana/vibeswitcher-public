import Foundation
import VibeCore

/// An errand a session files for the user (the errands design's slice 1): `ask.user` (a question) or `ui.show` (text it
/// made, for the user's look), version 1. A closed shape, decoded closed: a field this version doesn't name, or a value
/// outside its words, is refused (`bad-args`) naming it, never skipped. Version 1 has no image: one is refused
/// `unsupported`, naming the gate it waits for.
///
/// Everything in it is the session's words: the node shows it marked so, inert, and never parses an option for a commit,
/// a grant or an approval.
public struct ErrandAsk: StampedAsk, Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case askUser = "ask.user"
        case uiShow = "ui.show"
    }

    public enum Priority: String, Sendable, CaseIterable {
        case low, normal, high
    }

    /// The answer's shape: one of the options, or text of `textBytes` at most.
    public enum Form: String, Sendable, CaseIterable {
        case choice, text
    }

    /// The session's own proposal: an option, or words of its own.
    public enum Proposal: Equatable, Sendable {
        case option(Int)
        case text(String)
    }

    /// A `ui.show` block: text the session made, with a caption.
    public struct Block: Equatable, Sendable {
        public var text: String
        public var caption: String?
    }

    /// The request's id (its file's name, a UUID), the asking session (lower case) and when it was filed: the stamp
    /// covers them.
    public var id: String
    public var session: String
    public var created: Date
    public var kind: Kind
    public var question: String
    public var options: [String]
    public var priority: Priority
    public var whyNow: String?
    public var proposal: Proposal?
    /// Seconds from admission after which it ends `no-answer` (nil: it waits until its deadline).
    public var decideIn: TimeInterval?
    /// Seconds from admission after which it ends `expired`.
    public var deadline: TimeInterval
    public var answer: Form
    public var blocks: [Block]
    /// An earlier errand's id: a link in the record, nothing else.
    public var after: String?

    /// An option as the user tells it from the others: its compatibility form (NFKC), case folded, every invisible
    /// character dropped (format characters: zero-width spaces and joiners, soft hyphens, the BOM, bidi marks), every run
    /// of spacing or line breaks one space, trimmed. Letters that look alike across scripts (a Cyrillic а beside a Latin a)
    /// aren't folded: the design says so.
    static func distinguishing(_ option: String) -> String {
        let folded = option.precomposedStringWithCompatibilityMapping.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        let visible = folded.unicodeScalars.filter { $0.properties.generalCategory != .format && !$0.properties.isDefaultIgnorableCodePoint }
        return visible.split { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }
            .map { String(String.UnicodeScalarView($0)) }.joined(separator: " ")
    }

    // MARK: Limits

    public static let version = 1
    public static let questionBytes = 2 * 1024
    public static let optionsAtMost = 8
    public static let optionBytes = 200
    public static let whyNowBytes = 500
    public static let proposalBytes = 500
    public static let textBytes = 4 * 1024
    public static let blocksAtMost = 8
    public static let blockBytes = 16 * 1024
    public static let captionBytes = 200
    public static let afterBytes = 120
    public static let defaultDeadline: TimeInterval = 24 * 3600
    public static let deadlineAtMost: TimeInterval = 7 * 24 * 3600

    /// Every field version 1 names.
    public static let fields: Set<String> = ["version", "id", "session", "created", "kind", "question", "options", "priority", "whyNow",
                                             "proposal", "decideIn", "deadline", "answer", "blocks", "after"]
    /// Fields that name an image, in the errand or a block: refused until the isolated origin (`imageGate`).
    public static let imageFields: Set<String> = ["image", "images", "png", "jpeg", "webp", "imageData", "imageURL"]
    public static let blockFields: Set<String> = ["text", "caption"]
    /// Why an image is refused, in the refusal's own words.
    public static let imageGate = "images wait for the isolated origin: this node's errands show text only"

    /// Why a request isn't one: `bad-args` (a shape outside version 1), `unsupported` (an image).
    public struct Refusal: Error, Equatable, CustomStringConvertible {
        public var code: NodeWire.Code
        public var description: String
        init(_ code: NodeWire.Code, _ description: String) {
            self.code = code
            self.description = description
        }
        static func bad(_ text: String) -> Refusal { Refusal(.badArgs, text) }
    }

    // MARK: Decoding, closed

    /// `bytes` as version 1, or why not.
    public static func decode(_ bytes: Data) throws -> ErrandAsk {
        guard let object = (try? JSONSerialization.jsonObject(with: bytes, options: [])) as? [String: Any] else {
            throw Refusal.bad("an errand is one JSON object")
        }
        return try decode(object)
    }

    static func decode(_ object: [String: Any]) throws -> ErrandAsk {
        // An image first, by name: it is refused for what it is, not as an unknown field.
        if let image = object.keys.sorted().first(where: { imageFields.contains($0) }) {
            throw Refusal(.unsupported, "\(image): \(imageGate)")
        }
        if let unknown = object.keys.sorted().first(where: { !fields.contains($0) }) {
            throw Refusal.bad("\(ConfigSeal.inert(unknown, limit: 40)) isn't a field of an errand (version \(version))")
        }
        guard let given = object["version"], !isBool(given), (given as? Int) == version else {
            throw Refusal.bad("version is \(version)")
        }
        func string(_ key: String, bytes limit: Int, required: Bool = true) throws -> String? {
            guard let value = object[key], !(value is NSNull) else {
                if required { throw Refusal.bad("\(key) is needed") }
                return nil
            }
            guard let text = value as? String else { throw Refusal.bad("\(key) is text") }
            guard text.utf8.count <= limit else { throw Refusal.bad("\(key) is \(limit) bytes at most") }
            guard !text.utf8.contains(0) else { throw Refusal.bad("\(key) holds a NUL") }
            return text
        }
        func seconds(_ key: String) throws -> TimeInterval? {
            guard let value = object[key], !(value is NSNull) else { return nil }
            guard let number = value as? NSNumber, !isBool(value), number.doubleValue.isFinite, number.doubleValue > 0 else {
                throw Refusal.bad("\(key) is a number of seconds above 0")
            }
            return number.doubleValue
        }
        guard let id = try string("id", bytes: 36), WalletRequestFormat.isID(id) else { throw Refusal.bad("id is a request's id (a UUID)") }
        guard let session = try string("session", bytes: 36), UUID(uuidString: session) != nil else { throw Refusal.bad("session is a session's id") }
        guard let createdText = try string("created", bytes: 40), let created = NodeWire.date(createdText) else {
            throw Refusal.bad("created is a date (ISO 8601)")
        }
        guard let kindText = try string("kind", bytes: 16), let kind = Kind(rawValue: kindText) else {
            throw Refusal.bad("kind is \(Kind.allCases.map(\.rawValue).joined(separator: " or "))")
        }
        guard let question = try string("question", bytes: questionBytes), !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Refusal.bad("question is needed")
        }
        var options: [String] = []
        if let value = object["options"], !(value is NSNull) {
            guard let list = value as? [Any] else { throw Refusal.bad("options is a list of text") }
            guard list.count <= optionsAtMost else { throw Refusal.bad("options are \(optionsAtMost) at most") }
            for item in list {
                guard let option = item as? String, !option.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw Refusal.bad("each option is text")
                }
                guard option.utf8.count <= optionBytes else { throw Refusal.bad("each option is \(optionBytes) bytes at most") }
                guard !option.utf8.contains(0) else { throw Refusal.bad("an option holds a NUL") }
                // No two options the user can't tell apart (the second and third reviews, F4b): the same once case, width,
                // compatibility forms, spacing and line breaks are set aside, as the page folds them; nor two the terminal
                // prints alike (`ErrandFiling.terminalOption`: a private-use or other replaced character prints as one mark).
                guard !options.contains(where: { Self.distinguishing($0) == Self.distinguishing(option)
                                                 || Self.distinguishing(ErrandFiling.terminalOption($0)) == Self.distinguishing(ErrandFiling.terminalOption(option)) }) else {
                    throw Refusal.bad("two options read the same: each option says something the others don't")
                }
                options.append(option)
            }
        }
        let priorityText = try string("priority", bytes: 16, required: false) ?? Priority.normal.rawValue
        guard let priority = Priority(rawValue: priorityText) else {
            throw Refusal.bad("priority is \(Priority.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        let whyNow = try string("whyNow", bytes: whyNowBytes, required: false)
        guard let formText = try string("answer", bytes: 16), let form = Form(rawValue: formText) else {
            throw Refusal.bad("answer is choice or text")
        }
        if form == .choice && options.count < 2 { throw Refusal.bad("a choice needs 2 options at least") }
        var proposal: Proposal?
        if let value = object["proposal"], !(value is NSNull) {
            if !isBool(value), !(value is String), let index = value as? Int {
                guard options.indices.contains(index) else { throw Refusal.bad("proposal names an option by its index") }
                proposal = .option(index)
            } else if let text = value as? String {
                guard text.utf8.count <= proposalBytes, !text.utf8.contains(0) else { throw Refusal.bad("proposal is \(proposalBytes) bytes at most") }
                proposal = .text(text)
            } else {
                throw Refusal.bad("proposal is an option's index or text")
            }
        }
        let deadline = try seconds("deadline") ?? defaultDeadline
        guard deadline <= deadlineAtMost else { throw Refusal.bad("deadline is 7 days at most") }
        let decideIn = try seconds("decideIn")
        if let decideIn, decideIn >= deadline { throw Refusal.bad("decideIn is less than the deadline") }
        var blocks: [Block] = []
        if let value = object["blocks"], !(value is NSNull) {
            guard let list = value as? [Any] else { throw Refusal.bad("blocks is a list") }
            guard list.count <= blocksAtMost else { throw Refusal.bad("blocks are \(blocksAtMost) at most") }
            for item in list {
                guard let block = item as? [String: Any] else { throw Refusal.bad("each block is an object") }
                if let image = block.keys.sorted().first(where: { imageFields.contains($0) }) {
                    throw Refusal(.unsupported, "a block's \(image): \(imageGate)")
                }
                if let unknown = block.keys.sorted().first(where: { !blockFields.contains($0) }) {
                    throw Refusal.bad("\(ConfigSeal.inert(unknown, limit: 40)) isn't a field of a block")
                }
                guard let text = block["text"] as? String, !text.isEmpty else { throw Refusal.bad("each block has text") }
                guard text.utf8.count <= blockBytes, !text.utf8.contains(0) else { throw Refusal.bad("each block is \(blockBytes / 1024) KiB of text at most") }
                var caption: String?
                if let value = block["caption"], !(value is NSNull) {
                    guard let text = value as? String, text.utf8.count <= captionBytes, !text.utf8.contains(0) else {
                        throw Refusal.bad("a caption is \(captionBytes) bytes of text at most")
                    }
                    caption = text
                }
                blocks.append(Block(text: text, caption: caption))
            }
        }
        switch kind {
        case .askUser: guard blocks.isEmpty else { throw Refusal.bad("blocks are ui.show's") }
        case .uiShow: guard !blocks.isEmpty else { throw Refusal.bad("ui.show shows a block at least") }
        }
        let after = try string("after", bytes: afterBytes, required: false)
        return ErrandAsk(id: id.lowercased(), session: session.lowercased(), created: created, kind: kind, question: question, options: options,
                         priority: priority, whyNow: whyNow, proposal: proposal, decideIn: decideIn, deadline: deadline, answer: form,
                         blocks: blocks, after: after)
    }

    /// Whether a JSON value is true or false (an NSNumber of a Bool on Darwin, which `is Bool` can't tell from 1).
    static func isBool(_ value: Any) -> Bool {
        if let number = value as? NSNumber { return String(cString: number.objCType) == "c" }
        return value is Bool
    }

    /// The JSON a filer writes for these fields (`vs-errand`, tests): what `decode` reads back.
    public func encoded() -> Data {
        var object: [String: Any] = ["version": Self.version, "id": id, "session": session, "created": NodeWire.dateText(created),
                                     "kind": kind.rawValue, "question": question, "priority": priority.rawValue, "deadline": deadline,
                                     "answer": answer.rawValue]
        if !options.isEmpty { object["options"] = options }
        if let whyNow { object["whyNow"] = whyNow }
        switch proposal {
        case .option(let index): object["proposal"] = index
        case .text(let text): object["proposal"] = text
        case nil: break
        }
        if let decideIn { object["decideIn"] = decideIn }
        if !blocks.isEmpty { object["blocks"] = blocks.map { block -> [String: Any] in
            var fields: [String: Any] = ["text": block.text]
            if let caption = block.caption { fields["caption"] = caption }
            return fields
        } }
        if let after { object["after"] = after }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    public init(id: String, session: String, created: Date, kind: Kind, question: String, options: [String] = [], priority: Priority = .normal,
                whyNow: String? = nil, proposal: Proposal? = nil, decideIn: TimeInterval? = nil, deadline: TimeInterval = ErrandAsk.defaultDeadline,
                answer: Form, blocks: [Block] = [], after: String? = nil) {
        self.id = id
        self.session = session
        self.created = created
        self.kind = kind
        self.question = question
        self.options = options
        self.priority = priority
        self.whyNow = whyNow
        self.proposal = proposal
        self.decideIn = decideIn
        self.deadline = deadline
        self.answer = answer
        self.blocks = blocks
        self.after = after
    }

    /// The proposal in words: an option's text, or the session's own.
    public var proposalText: String? {
        switch proposal {
        case .option(let index): return options.indices.contains(index) ? options[index] : nil
        case .text(let text): return text
        case nil: return nil
        }
    }
}
