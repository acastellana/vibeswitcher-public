import Foundation

/// Caps prompts for a proven login or unlock grant. Rolling the item back can buy
/// more prompts. Key release requires its own approval and proof.
public struct MacLoginBudget {
    /// The kernel boot session UUID and the ASID from the proven host's trailer.
    public struct Identity: Equatable, Sendable {
        public let bootSession: UUID
        public let hostASID: UInt32

        public init(bootSession: UUID, hostASID: UInt32) {
            self.bootSession = bootSession
            self.hostASID = hostASID
        }
    }

    /// The event decoded from the host's proof.
    public enum Event: Sendable { case login, unlock }
    public enum Read { case found(Data), absent, denied }

    /// All operations use the explicitly named login keychain and this service, with UI disabled.
    public static let service = "dev.vibeswitcher.node-record"
    public protocol KeyStore {
        func read(account: String) -> Read

        /// Succeeds only when the item still holds `previous` (nil means insert if absent).
        /// Success means the new value is durable before the caller proceeds to the dialog.
        func write(_ value: Data, account: String, replacing previous: Data?) -> Bool
    }

    private let account: String
    private let isInstalled: Bool
    private let store: any KeyStore

    /// The caller supplies its own cdhash and the CLI cdhash from the first pinned build.
    public init?(ownCLI: Data, installedCLI: Data, store: any KeyStore) {
        guard ownCLI.count == 20, installedCLI.count == 20 else { return nil }
        account = "asks." + NodePins.hex(ownCLI.prefix(8))
        isInstalled = ownCLI == installedCLI
        self.store = store
    }

    public func spend(_ event: Event, for identity: Identity) -> Bool {
        guard isInstalled, case .found(let bytes) = store.read(account: account),
              let stored = Record.decode(bytes) else { return false }
        var record = stored.identity == identity ? stored : Record(identity: identity)
        guard !record.approved else { return false }
        switch event {
        case .login: guard record.count == 0 else { return false }
        case .unlock: guard record.count < 2 else { return false }
        }
        record.count += 1
        return store.write(record.bytes, account: account, replacing: bytes)
    }

    /// Called after release to the proven host. A delayed completion cannot mark a newer login approved.
    public func markApproved(for identity: Identity) -> Bool {
        guard isInstalled, case .found(let bytes) = store.read(account: account),
              let record = Record.decode(bytes), record.identity == identity, record.count > 0 else { return false }
        return writeApproval(for: identity, count: record.count, replacing: bytes)
    }

    /// Called after the typed start opens the record and its no-UI proving read succeeds.
    /// This is the only path that can provision an absent item.
    public func recordTypedStart(for identity: Identity) -> Bool {
        let previous: Data?
        switch store.read(account: account) {
        case .denied: return false
        case .absent: previous = nil
        case .found(let bytes): previous = bytes
        }
        if let previous, let stored = Record.decode(previous), stored.identity == identity {
            return writeApproval(for: identity, count: stored.count, replacing: previous)
        }
        return writeApproval(for: identity, count: 0, replacing: previous)
    }

    private func writeApproval(for identity: Identity, count: Int, replacing previous: Data?) -> Bool {
        var record = Record(identity: identity, count: count, approved: true)
        var expected = previous
        while !store.write(record.bytes, account: account, replacing: expected) {
            // A concurrent spend can advance the count twice at most. Preserve it,
            // and stop on a storage failure, a rollback, or a change of login.
            guard case .found(let bytes) = store.read(account: account),
                  let winner = Record.decode(bytes), winner.identity == identity else { return false }
            if winner.approved { return true }
            guard winner.count > record.count else { return false }
            record.count = winner.count
            expected = bytes
        }
        return true
    }

    private struct Record {
        let identity: Identity
        var count = 0
        var approved = false

        var bytes: Data {
            let asid = String(format: "%010u", identity.hostASID)
            return Data("v2 \(identity.bootSession.uuidString) \(asid) \(count) \(approved ? 1 : 0)".utf8)
        }

        static func decode(_ bytes: Data) -> Self? {
            // Fixed ASCII widths: version 2, UUID 36, unsigned decimal ASID 10,
            // count and approval one each, with four separating spaces.
            guard bytes.count == 54, let text = String(data: bytes, encoding: .ascii) else { return nil }
            let fields = text.split(separator: " ", omittingEmptySubsequences: false)
            guard fields.count == 5, fields[0] == "v2", fields[1].utf8.count == 36,
                  let boot = UUID(uuidString: String(fields[1])),
                  fields[2].utf8.count == 10, fields[2].utf8.allSatisfy({ (48...57).contains($0) }),
                  let asid = UInt32(fields[2]), let count = Int(fields[3]), (0...2).contains(count),
                  fields[3].utf8.count == 1, fields[4] == "0" || fields[4] == "1" else { return nil }
            return Self(identity: Identity(bootSession: boot, hostASID: asid), count: count, approved: fields[4] == "1")
        }
    }
}
