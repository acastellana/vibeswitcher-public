import Foundation
import VibeCore

/// The open errand cards (without their drafts) and the day's admission counts across a server restart (the errands
/// design's slice 1), in `<root>/v2/errand-cards.json`, taken back only while the file's SHA-256 is the digest the vault
/// keeps (`LeadVaultV2.Request.keepErrands`, which only the server sets): each write goes to the partial file, its digest
/// to the vault, then the rename, as `CardKeep` writes (its design copied; `CardKeep` itself isn't used). A file whose
/// digest isn't the vault's, or a missing one the vault vouches for, holds errands until the node's host restarts
/// (`Errands.distrust`; slice 1 has no re-arm); after a host restart the vault starts over, and nothing is taken back, so a process of the
/// user's that writes or removes the file can neither plant a card nor reset a count.
///
/// Format 2 (the errands design's slice 1, round 4: "The keep as a state machine"): the errands' whole durable state
/// (`ErrandLedger`), every card with its state (`open`, or `settled` with its outcome and the act that made it), the
/// `done` entries for a day (each naming the act that ended its card), the counts, the committed mutes and the requests filed, and the
/// generation (one more at each commit). Only this format is read: errands were never on in a build a user ran, so there
/// is no older keep to migrate (the round-four review's item 6, cut); a keep of any other format, or missing a field of
/// this one, holds errands, said plainly.
///
/// The only encoder of an errand card besides its two views (`ErrandCardLint`): it writes `Kept`, which has no draft.
final class ErrandKeep: @unchecked Sendable {
    /// A card as kept: never its draft.
    struct Kept: Codable, Equatable {
        var id: String
        var code: String
        var request: String
        /// The ask as the filer's JSON (`ErrandAsk.encoded`), read back closed.
        var ask: String
        var session: String
        var startedAt: Double
        var role: String
        var project: String
        var name: String
        var place: String
        var admittedAt: Date
        /// `open`, or `settled` with `outcome`.
        var state: String
        var outcome: Outcome?
    }

    /// How a settled card ended, and the act that ended it.
    struct Outcome: Codable, Equatable {
        /// `ErrandCard.State`'s raw value (never `open`).
        var state: String
        var choice: Int?
        var text: String?
        var by: String?
        var at: Date
        var act: String
    }

    /// A card whose ending's effects are all done: kept a day for its act's retry.
    struct Done: Codable, Equatable {
        var id: String
        var act: String
        var state: String
        var at: Date
    }

    struct Count: Codable, Equatable {
        var at: Date
        var session: String
        var project: String
    }

    struct File: Codable, Equatable {
        var format = ErrandKeep.format
        var generation = 0
        var cards: [Kept]
        var done: [Done] = []
        var admitted: [Count]
        /// Each muted session: until when.
        var mutes: [String: Date]
        /// The mutes' act ids, each with when it was taken (a day).
        var muteActs: [String: Date] = [:]
        /// The request ids admitted (each once).
        var filed: [String]
    }

    /// The one format this build reads and writes.
    static let format = 2
    static let bytesAtMost = 4 * 1024 * 1024
    let writes = DispatchQueue(label: "vibenode.errands.keep", qos: .utility)
    var written: String?

    static func url(root: URL) -> URL { root.appendingPathComponent("v2", isDirectory: true).appendingPathComponent("errand-cards.json") }
    static func partialURL(root: URL) -> URL { url(root: root).appendingPathExtension("partial") }

    /// `card` as kept (`act`: the act that settled it, when it isn't open).
    static func kept(_ card: ErrandCard, act: String? = nil) -> Kept {
        var kept = Kept(id: card.id, code: card.code, request: card.request, ask: String(decoding: card.ask.encoded(), as: UTF8.self), session: card.asker.session,
                        startedAt: card.asker.startedAt, role: card.asker.role.rawValue, project: card.asker.project, name: card.asker.name,
                        place: card.asker.place, admittedAt: card.admittedAt, state: "open")
        if !card.isOpen {
            kept.state = "settled"
            var outcome = Outcome(state: card.state.rawValue, by: card.answeredBy, at: card.closedAt ?? card.admittedAt, act: act ?? "")
            switch card.answer {
            case .choice(let index)?: outcome.choice = index
            case .text(let text)?: outcome.text = text
            case nil: break
            }
            kept.outcome = outcome
        }
        return kept
    }

    /// A kept card as a card again (open, or closed as it settled); nil when it doesn't read back.
    static func card(_ kept: Kept) -> ErrandCard? {
        guard let ask = try? ErrandAsk.decode(Data(kept.ask.utf8)), let role = ErrandStamp.Role(rawValue: kept.role) else { return nil }
        var card = ErrandCard(id: kept.id, code: kept.code, request: kept.request, ask: ask,
                              asker: .init(session: kept.session, startedAt: kept.startedAt, role: role, project: kept.project, name: kept.name, place: kept.place),
                              admittedAt: kept.admittedAt)
        switch kept.state {
        case "open":
            guard kept.outcome == nil else { return nil }
        case "settled":
            guard let outcome = kept.outcome, let state = ErrandCard.State(rawValue: outcome.state), state != .open, !outcome.act.isEmpty else { return nil }
            card.state = state
            card.answeredBy = outcome.by
            card.closedAt = outcome.at
            if let index = outcome.choice {
                guard outcome.text == nil, ask.options.indices.contains(index) else { return nil }
                card.answer = .choice(index)
            } else if let text = outcome.text {
                card.answer = .text(text)
            }
            guard (state == .answered) == (card.answer != nil) else { return nil }
        default:
            return nil
        }
        return card
    }

    static func encoded(_ file: File) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .secondsSince1970
        return (try? encoder.encode(file)) ?? Data()
    }

    /// What `vouched` (the vault's digest) takes back of the two files' bytes: nothing while the vault vouches for none
    /// (a host restart started it over: the counts start at zero, whatever the files hold); a failure, which holds
    /// errands (`Errands.distrust`), when it vouches for bytes that are missing, other, or don't read (the slice's
    /// review, finding 7: never a silent reset to zero).
    static func taken(file: Data?, partial: Data?, vouched: String?) -> Result<File?, CardKeep.Refusal> {
        guard let vouched else { return .success(nil) }
        guard file != nil || partial != nil else { return .failure(.init("the vault vouches for a keep that isn't there")) }
        guard let bytes = [file, partial].compactMap({ $0 }).first(where: { BuildInfo.sha256(of: $0) == vouched }) else {
            return .failure(.init("its bytes aren't the ones the vault keeps the digest of"))
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        // Its format first, so another one is said as such (never migrated: no build a user ran had errands on).
        struct Format: Decodable { var format: Int }
        if let other = (try? decoder.decode(Format.self, from: bytes))?.format, other != format {
            return .failure(.init("it is keep format \(other), not this build's format \(format)"))
        }
        guard let read = try? decoder.decode(File.self, from: bytes), read.format == format else {
            return .failure(.init("it doesn't read as this build's keep (format \(format))"))
        }
        return .success(read)
    }
}
