import Foundation

/// The login CLI's two exchanges. The platform wiring supplies audit-trailer evidence for each sender.
public struct MacLoginAsk {
    public static let isOn = false

    enum Outcome { case off, refused, released }
    enum Event: UInt8 { case login = 1, unlock = 2 }

    struct Binding {
        let event: Event
        let minted: UInt64

        init?(_ bytes: Data) {
            guard bytes.first == 7, bytes.count == 32,
                  let byte = bytes.dropFirst().first, let event = Event(rawValue: byte) else { return nil }
            self.event = event
            // The final 22 bytes are the host's randomness. The timestamp is unsigned, big-endian.
            minted = bytes.dropFirst(2).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        }
    }

    struct Identity: Equatable {
        let bootSession: UUID
        let asid: UInt32
    }

    struct Sender {
        var pid: pid_t
        var startTicks: UInt64
        var sameUser: Bool
        var code: Platform.ChildProof.Code?
    }

    struct Proof {
        let binding: Data
        let sender: Sender
        let identity: Identity
    }

    struct Budget {
        let spend: (Event, Identity) -> Bool
        let markApproved: (Identity) -> Void
    }

    typealias LoginRelease = (Proof) -> Data?
    typealias StartRelease = (MacRecordKey.Use, Sender) -> Data?
    /// Wait up to the supplied seconds for one proof. Drop the reply right when the callback returns nil.
    let listen: (TimeInterval, LoginRelease) -> Void
    let pins: () -> [NodePins.Build]
    let ownBuild: () -> NodePins.Build?
    let recordJobPID: (MacRecordKey.Use, NodePins.Build) -> pid_t?
    let startTicks: (pid_t) -> UInt64?
    let budget: Budget
    let authenticate: (Event, NodePins.Build, TimeInterval) -> Platform.Approval.Outcome
    /// System-wide continuous time in nanoseconds, in the same units as the binding.
    let now: () -> UInt64
    let readRecord: () -> Platform.RecordItemLookup
    let recordFileExists: () -> Bool
    /// Serve the start route for this call. True means its reply with the released bytes was delivered.
    let publish: (StartRelease) -> Bool

    func run(enabled: Bool = Self.isOn) -> Outcome {
        guard enabled else { return .off }
        var announcement: Proof?
        listen(30) { proof in
            if announcement == nil { announcement = proof }
            return nil
        }
        guard let proof = announcement, let binding = Binding(proof.binding),
              let build = pins().first, ownBuild() == build,
              proof.sender.sameUser, let code = proof.sender.code, code.isHardened, code.cdhash == build.host,
              canonicalJob(proof.sender, build) != nil, recordFileExists(),
              budget.spend(binding.event, proof.identity) else { return .refused }

        let askedAt = now()
        guard Self.within(30_000_000_000, from: binding.minted, to: askedAt),
              authenticate(binding.event, build, 60) == .approved,
              Self.within(75_000_000_000, from: askedAt, to: now()),
              case .found(let bytes) = readRecord(),
              let grant = MacRecordKey.Grant(item: .init(bytes: bytes, created: false), build: build,
                                             switching: false, allowMissing: false) else { return .refused }

        // A B1 open grant also accepts resume. Only open may reach this grant, and only while the
        // canonical job still names the granting process. Sample the clock after the live job lookup.
        func job(_ use: MacRecordKey.Use) -> pid_t? {
            guard use == .open, pins().first == build, recordFileExists(),
                  let pid = canonicalJob(proof.sender, build),
                  Self.within(75_000_000_000, from: askedAt, to: now()) else { return nil }
            return pid
        }
        var released = false
        let delivered = publish { use, sender in
            guard sender.pid == proof.sender.pid, sender.startTicks == proof.sender.startTicks,
                  let pid = job(use),
                  let reply = grant.release(use, pid: sender.pid, parent: nil, job: pid,
                                            sameUser: sender.sameUser, code: sender.code) else { return nil }
            released = true
            return reply
        }
        guard released && delivered else { return .refused }
        budget.markApproved(proof.identity)
        return .released
    }

    private func canonicalJob(_ sender: Sender, _ build: NodePins.Build) -> pid_t? {
        guard sender.pid > 0, sender.startTicks > 0, recordJobPID(.open, build) == sender.pid,
              startTicks(sender.pid) == sender.startTicks else { return nil }
        return sender.pid
    }

    private static func within(_ limit: UInt64, from start: UInt64, to end: UInt64) -> Bool {
        end >= start && end - start <= limit
    }
}
