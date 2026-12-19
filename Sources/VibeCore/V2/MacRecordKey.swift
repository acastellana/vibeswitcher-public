import Foundation

public enum MacRecordKey {
    public static let isCheckedMacNode = true
    public enum Use: UInt8, Sendable {
        case open = 1, create, probe, receiver, confirm, resume
        var route: Platform.RecordPort.Route {
            switch self {
            case .open, .create, .resume: return .start
            case .probe, .confirm, .receiver: return .handover
            }
        }
    }
    public struct Item: Sendable {
        public let bytes: Data
        public let created: Bool
        public init(bytes: Data, created: Bool) { self.bytes = bytes; self.created = created }
    }
    public final class Grant: @unchecked Sendable {
        let bytes: Data
        let build: NodePins.Build
        let route: Platform.RecordPort.Route
        private let allowCreation: Bool
        private var remaining: [Use]
        private let lock = NSLock()
        private var probePID: pid_t?
        public init?(item: Item, build: NodePins.Build, switching: Bool, allowMissing: Bool) {
            guard item.bytes.count == 32 else { return nil }
            bytes = item.bytes
            self.build = build
            route = switching ? .handover : .start
            allowCreation = !switching && (item.created || allowMissing)
            remaining = switching ? [.probe, .confirm, .receiver] : [.open]
        }
        public func release(_ use: Use, pid: pid_t, parent: pid_t?, job: pid_t?, sameUser: Bool,
                                     code: Platform.ChildProof.Code?) -> Data? {
            lock.lock()
            defer { lock.unlock() }
            guard let job, job > 0, pid > 0, sameUser, let code, code.isHardened, code.cdhash == build.host,
                  let next = remaining.first else { return nil }
            if use == .create {
                guard next == .open, allowCreation else { return nil }
            } else if use == .resume {
                guard next == .open else { return nil }
            } else if use != next { return nil }
            if use == .probe || use == .confirm {
                guard parent == job, pid != job else { return nil }
                if use == .confirm, probePID != pid { return nil }
                probePID = pid
            } else if pid != job { return nil }
            remaining.removeFirst()
            return bytes
        }
    }
    public static func take(_ bytes: Data, sameUser: Bool, author: Platform.ChildProof.Code?, cli: Data) -> SymmetricKey? {
        guard sameUser, let author, author.isHardened, author.cdhash == cli, bytes.count == 32 else { return nil }
        return SymmetricKey(data: bytes)
    }
    public static func authorize(checked: Bool, terminal: Bool, consent: () -> Bool, read: () -> Item?) -> Item? {
        guard checked, terminal, consent(), let item = read(), item.bytes.count == 32 else { return nil }
        return item
    }
    /// Only the genuine checked host asks, at its lock boundary (or the verified target readiness step).
    public static func receive(_ use: Use, build: NodePins.Build) -> SymmetricKey? {
        guard isCheckedMacNode else { return nil }
        var challenge = SymmetricKey(size: .bits256).data
        challenge[0] = use.rawValue
        guard let packet = Platform.RecordPort.request(challenge, route: use.route),
              case .success(let pins) = NodePins.read(), pins.builds.contains(build) else { return nil }
        guard let author = Platform.ChildProof.code(of: packet.sender) else { return nil }
        // A terminal start from a newly installed CLI can open the older launchd job before switching it.
        let allowed = (use == .open || use == .create) ? pins.builds.map(\.cli) : [build.cli]
        guard let cli = allowed.first(where: { $0 == author.cdhash }) else { return nil }
        return take(packet.bytes, sameUser: Platform.RecordPort.sameUser(packet.sender), author: author, cli: cli)
    }

    /// The receive source serializes the use of the grant. The CLI owns this token for just its command.
    public final class Offer: @unchecked Sendable {
        private let grant: Grant
        public init(_ grant: Grant) { self.grant = grant }
        public func publish(job: @escaping @Sendable (Use) -> pid_t?) -> (any Platform.Cancellable)? {
            Platform.RecordPort.publish(grant.route) { [self] byte, token in
                guard let use = Use(rawValue: byte), let pid = job(use),
                      case .success(let pins) = NodePins.read(), pins.builds.contains(grant.build) else { return nil }
                let parent = Platform.Processes.link(token.pid)?.parent
                return grant.release(use, pid: token.pid, parent: parent, job: pid, sameUser: Platform.RecordPort.sameUser(token),
                                     code: Platform.ChildProof.code(of: token))
            }
        }
    }

}
