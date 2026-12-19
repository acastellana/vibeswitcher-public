import Foundation
import Testing
@testable import VibeCore

/// The Mac's node key across a rollback B → A → save → B (the two-node design, "The key"; the review's finding 5): an
/// older build decodes only the listed fields of the vault's record and re-encodes its own, so a field of the key's own
/// would be dropped by A's save and B would make a new key, stranded behind linuxhost's pin. The key is kept inside
/// `plugin`, which every build since `4040373f` carries whole.
struct NodeKeyRollbackTests {
    /// The record as the build at `8c393895` reads and writes it: a frozen copy of `LeadVaultV2.Book`'s stored fields
    /// and decoding there (`Sources/VibeCore/V2/LeadVaultV2.swift:265-340`). It knows nothing of a node key.
    struct BookAt8c393895: Codable {
        var actions: [LeadVaultV2.UserAction] = []
        var seals: [String: Double] = [:]
        var retired: [String: Double] = [:]
        var checked: [String: Double] = [:]
        var first: [String: Double] = [:]
        var spent: [String: Double] = [:]
        var targets: [String: String] = [:]
        var plugin: [String: String] = [:]

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            actions = try container.decodeIfPresent([LeadVaultV2.UserAction].self, forKey: .actions) ?? []
            seals = try container.decodeIfPresent([String: Double].self, forKey: .seals) ?? [:]
            retired = try container.decodeIfPresent([String: Double].self, forKey: .retired) ?? [:]
            checked = try container.decodeIfPresent([String: Double].self, forKey: .checked) ?? [:]
            first = try container.decodeIfPresent([String: Double].self, forKey: .first) ?? [:]
            spent = try container.decodeIfPresent([String: Double].self, forKey: .spent) ?? [:]
            targets = try container.decodeIfPresent([String: String].self, forKey: .targets) ?? [:]
            plugin = try container.decodeIfPresent([String: String].self, forKey: .plugin) ?? [:]
        }

        /// The older build's own writers: each replaces only its prefix's entries (`setPart`, lines 314-317).
        mutating func setPart(_ prefix: String, _ part: [String: String]) {
            plugin = plugin.filter { !$0.key.hasPrefix(prefix) }
            for (key, value) in part { plugin[prefix + key] = value }
        }
    }

    @Test func theKeySurvivesAnOlderBuildsSave() throws {
        // B makes the key at the record's first open and saves.
        var b = LeadVaultV2.Book()
        let made = b.nodeKeyMadeAtFirstOpen()
        let key = try #require(made)
        b.plugins = ["cards": true]
        let savedByB = try JSONEncoder().encode(b)

        // A opens the record, changes what it knows (every writer it has), and saves.
        var a = try JSONDecoder().decode(BookAt8c393895.self, from: savedByB)
        a.setPart("on:", ["cards": "false", "errands": "true"])
        a.setPart("settled:", ["cards:1": "12"])
        a.setPart("setting:", ["cards.show": "all"])
        a.seals["message-1"] = 5
        let savedByA = try JSONEncoder().encode(a)

        // B again: the same key, never a new one.
        var back = try JSONDecoder().decode(LeadVaultV2.Book.self, from: savedByA)
        #expect(back.nodeKey?.fingerprint == key.fingerprint)
        let again = back.nodeKeyMadeAtFirstOpen()
        #expect(again?.fingerprint == key.fingerprint)
        #expect(back.plugins == ["cards": false, "errands": true])
        #expect(back.seals["message-1"] == 5)
    }

    /// Why not a field of its own: A's save drops whatever it doesn't list.
    @Test func aFieldOfItsOwnWouldNotSurvive() throws {
        var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(LeadVaultV2.Book())) as? [String: Any])
        saved["nodeKey"] = NodeKey().stored
        let a = try JSONDecoder().decode(BookAt8c393895.self, from: JSONSerialization.data(withJSONObject: saved))
        let after = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(a)) as? [String: Any])
        #expect(after["nodeKey"] == nil)
    }

    /// The record with the key present is the record the `config held` look reads (the 2026-11-22 crash came with a
    /// tenth stored field): no stored field is added, the Book keeps its eight, and it reads back whole with the key.
    @Test func aConfigLookWithTheKeyPresent() throws {
        var book = LeadVaultV2.Book()
        let made = book.nodeKeyMadeAtFirstOpen()
        let key = try #require(made)
        let saved = try JSONEncoder().encode(book)
        let fields = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        #expect(Set(fields.keys) == ["actions", "seals", "retired", "checked", "first", "spent", "targets", "plugin"])
        let read = try JSONDecoder().decode(LeadVaultV2.Book.self, from: saved)
        #expect(read == book)
        #expect(read.nodeKey?.fingerprint == key.fingerprint)
        // The record's own requests leave the key where it is, whatever they change beside it.
        var held: LeadVaultV2.Book? = read
        _ = LeadVaultV2.answer(.setPluginSetting(key: "cards.show", value: "all"), from: .app, book: &held, on: true)
        _ = LeadVaultV2.answer(.setShows(level: "text"), from: .app, book: &held, on: true)
        #expect(held?.nodeKey?.fingerprint == key.fingerprint)
    }

    /// A key this build can't read is never replaced: a new key would strand the node behind the other side's pin.
    @Test func anUnreadableKeyIsNeverReplaced() {
        var book = LeadVaultV2.Book()
        book.plugin[LeadVaultV2.Book.nodeKeyField] = "another build's key"
        let made = book.nodeKeyMadeAtFirstOpen()
        #expect(made == nil)
        #expect(book.plugin[LeadVaultV2.Book.nodeKeyField] == "another build's key")
    }
}
