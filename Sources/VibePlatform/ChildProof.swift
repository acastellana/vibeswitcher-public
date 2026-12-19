import Foundation

extension Platform {
    /// A child proving its code to the host that spawned it, and the host's answer, by Mach messages (the Mac spec's
    /// "Phase 1's steps 10 and 11"; the keeper design's K4a-ii, its server leg). Each message is judged by its audit
    /// trailer, the sender as it was at the send (K-M1 (n)), and by the kernel's record of that token (`code(of:)`),
    /// never by a socket's peer token, which names whoever last used an end (K-M1 (b), (c), (g)).
    ///
    /// The order: the host makes a receive port (`Port.make`) and spawns the child with it as its registered port 0
    /// (`Platform.Spawn.registeredPort`; not its bootstrap port: libxpc binds its launchd pipe to the bootstrap port a
    /// process starts with, measured on macOS 27.2); the child takes it (`takeHostPort`, clearing its registered ports)
    /// and sends one proof naming its role (`prove`); the host takes the first message alone (`awaitProof`) and judges
    /// it; only then it sends the handout (`handOut`): one descriptor as a fileport, to the send-once right the proof
    /// carried, whose receive right only the proving task holds; the child judges the handout's own trailer.
    ///
    /// The Mac's calls are in ChildProof+Darwin.swift; Linux has none (ChildProof+Linux.swift refuses each).
    public enum ChildProof {
        /// Whether this system has it: the Mac.
        public static var isAvailable: Bool { System.isAvailable }

        /// The server's argument for the proof mode: its connector comes by a handout it judges, not inherited.
        public static let flag = "--host-proof"

        /// What a proof is for: one byte of its body. Each receiver takes only its own (the proof review's D7).
        public enum Role: UInt8, Sendable {
            case server = 1
            /// Phase 2's (K4a-ii's parser leg, K4c): named so no other protocol's byte can stand for them.
            case parser = 2
            case handoverKeeper = 3
            case newImage = 4
            case nodeRecord = 5
        }

        /// The names a proven server child's environment may hold: the host spawns it with these alone (from its own
        /// fixed environment), and the child refuses any other at its first statement.
        public static let serverEnvironmentNames: Set<String> = ["PATH", "HOME", "TMPDIR", "USER", "LOGNAME", "SHELL", "LANG",
                                                                 "VIBESWITCHER_HOME", "SWIFT_BACKTRACE", "__CF_USER_TEXT_ENCODING"]

        /// How long each side waits: the host for the proof (from the spawn's dispatch), the child for its handout.
        public static let limit: TimeInterval = 10

        /// The proof's and the handout's identifiers and their bodies' first eight bytes (each body's first 16 bytes:
        /// the eight, the role byte, seven zeros; a proof's then carries the 32 bytes of its binding,
        /// `ServerChildBinding`, the digest of the argv and environment its sender was started with).
        static let proofID: Int32 = 0x7673_7072
        static let handoutID: Int32 = 0x7673_686f
        static let proofPrefix = Array("vsproof1".utf8)
        static let handoutPrefix = Array("vshand01".utf8)

        /// The 16 bytes of a body with `prefix` and `role`.
        static func body(_ prefix: [UInt8], _ role: Role) -> [UInt8] { prefix + [role.rawValue] + [UInt8](repeating: 0, count: 7) }

        /// The role a body names, when it is exactly `prefix`, a known role and seven zeros; nil otherwise.
        static func role(of body: [UInt8], prefix: [UInt8]) -> Role? {
            guard body.count == 16, Array(body.prefix(8)) == prefix, body[9..<16].allSatisfy({ $0 == 0 }) else { return nil }
            return Role(rawValue: body[8])
        }

        /// The kernel's record of the process a token names, as it runs now: its cdhash and its status word. Nil once
        /// the token's pid exec'd or exited since (its pidversion isn't the token's), and on Linux.
        public struct Code: Equatable, Sendable {
            public var cdhash: Data
            public var status: UInt32

            public init(cdhash: Data, status: UInt32) {
                self.cdhash = cdhash
                self.status = status
            }

            /// Valid, under the Hardened Runtime, without `get-task-allow`, not debugged (xnu's <kern/cs_blobs.h> flags, as
            /// `Keep.CodeIdentity.isHardened(status:)` reads Security's status word).
            public var isHardened: Bool {
                status & 0x0000_0001 != 0 && status & 0x0001_0000 != 0 && status & (0x0000_0004 | 0x1000_0000) == 0
            }
        }

        /// The kernel's record (`csops_audittoken`, `CS_OPS_CDHASH` and `CS_OPS_STATUS`) of the process `token` names:
        /// no file is read, so a rename over its path changes nothing here (D1). Nil when it refuses (a stale token).
        public static func code(of token: Platform.PeerToken) -> Code? { System.code(of: token) }

        /// A receive right of this task, with a send right made for it: what a child is given, and where its proof comes.
        public struct Port: Equatable, Sendable {
            public let name: UInt32

            /// A new one; nil when none can be made (and on Linux).
            public static func make() -> Port? { System.makePort().map(Port.init(name:)) }

            /// Its receive right and the send right made with it let go: nothing sent to it is read again.
            public func destroy() { System.destroy(name) }
        }

        /// A send-once right to the port a proof named: where its handout goes, once.
        public struct Reply: Sendable {
            let name: UInt32
            init(name: UInt32) { self.name = name }

            /// Let go unused: the proof's sender gets no handout (its wait ends with nothing).
            public func discard() { System.release(name) }
        }

        /// A proof as it came: the role its body named, its sender's token from the trailer, and where to answer.
        public struct Proof: Sendable {
            public var role: Role
            public var token: Platform.PeerToken
            /// The 32 bytes its sender says bind it to how it was started (`ServerChildBinding`): trusted only once its
            /// code is proven.
            public var binding: Data
            public var reply: Reply
        }

        /// What `awaitProof` found: the first message on the port, judged for its form alone (its sender is the
        /// caller's to judge), or why none counts.
        public enum Received: Sendable {
            case proof(Proof)
            /// A message came, but not of a proof's exact form (its size, its rights, its identifier, its body): destroyed.
            case otherForm(String)
            /// Nothing within the limit.
            case timedOut
            /// The port couldn't be read: why.
            case failed(String)
        }

        /// Waits off the caller's queue, holding no thread, for the first message on `port` within `limit` (from now),
        /// on `queue`: `done` is called once, on `queue`, with what came, and `port` is destroyed then whatever it was.
        /// `cancel` ends the wait (`done` isn't called then; the port is destroyed).
        public static func awaitProof(on port: Port, queue: DispatchQueue, limit: TimeInterval,
                                      _ done: @escaping @Sendable (Received) -> Void) -> any Platform.Cancellable {
            System.awaitProof(on: port.name, queue: queue, limit: limit, done)
        }

        /// The handout: `fd` (left open here: the caller closes its copy) as a fileport, with `role`, to the proof's
        /// reply right, which is used up either way. Nil once sent; why, when it couldn't be.
        public static func handOut(_ fd: Int32, role: Role, to reply: Reply) -> String? {
            System.handOut(fd, role: role, to: reply.name)
        }

        // MARK: The child's side

        /// The child's first act after its clear, in the proof mode: its registered ports read and cleared at once
        /// (before anything else can read them or a spawn pass them on, since registered ports pass to a child spawned
        /// or forked while they are held, measured), slot 0 the host's port and the rest null. Why not, when not: no
        /// port, or another set beside it.
        public static func takeHostPort() -> Result<UInt32, ChildProofRefused> { System.takeHostPort() }

        /// Whether this task holds any registered port. Nil when it can't be read, and on Linux.
        public static func holdsRegisteredPorts() -> Bool? { System.holdsRegisteredPorts() }

        /// A checked node start's registered ports cleared, before anything spawns (the Mac spec's "Phase 1's steps 10
        /// and 11"): a registered port passes to every child spawned while it's held, so whatever was there, a session's
        /// choice or launchd's own, reaches no child of the host; the one a child gets is the one its spawn names
        /// (`Platform.Spawn.registeredPort`). Cleared, not refused: launchd starts every job holding one (slot 0, a send
        /// right the job holds by no other name; PORTS-1 in docs/process/v2-mac-measurements.md, measured on macOS 27.2),
        /// so a checked start can't tell launchd's from a session's, and needs neither: nothing in the host reads its own
        /// registered ports (only a proving child does, `takeHostPort`, given its own by its spawn). Nil once cleared and
        /// read back empty; why not, when it can't be read, cleared, or isn't empty after; on Linux, refused.
        public static func clearStartPorts() -> ChildProofRefused? { System.clearStartPorts() }

        /// The proof as the child sends it: a receive port made now, one message of `role` to `host`, then the first
        /// message on that port within `limit`, which must be a handout of `role`: its sender's token (for the caller to
        /// judge) and the descriptor it carried, made close-on-exec. Why not, when not; nothing is left open then.
        public static func prove(role: Role, to host: UInt32, binding: Data, limit: TimeInterval) -> Result<(token: Platform.PeerToken, fd: Int32), ChildProofRefused> {
            guard binding.count == 32 else { return .failure(ChildProofRefused("a proof's binding is 32 bytes")) }
            return System.prove(role: role, to: host, binding: binding, limit: limit)
        }

        /// This process's environment as the C library holds it (`environ`), every entry as it is, a name given twice
        /// twice: what a proven server's binding and environment rule read (Foundation's dictionary keeps one value per
        /// name). Nil for an entry that isn't text (not UTF-8).
        public static func rawEnvironment() -> [String]? { System.rawEnvironment() }

        /// Every exception mask of this task and of its calling thread set to no port (the image's first statement,
        /// the keeper design's "The first statement" (1): `EXC_MASK_ALL`, `EXC_MASK_CRASH` and `EXC_MASK_CORPSE_NOTIFY`).
        /// False when either call failed. Linux: true (it has none).
        public static func clearExceptionPorts() -> Bool { System.clearExceptionPorts() }
    }

    /// Why a child's side of a proof refused, in plain words.
    public struct ChildProofRefused: Error, Equatable, CustomStringConvertible {
        public var description: String
        public init(_ description: String) { self.description = description }
    }
}
