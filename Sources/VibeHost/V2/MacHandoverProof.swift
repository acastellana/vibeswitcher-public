import Foundation
import VibeCore

/// v1's handover proof on the checked node's switch (the Mac spec's "Phase 1's steps 10 and 11", "The handover: v1's
/// refusals on the checked path"; v1's `HostHandover.Proof` and `receive` on main): an HMAC under a key derived from the
/// host's own vault key over the state's exact bytes, the secrets' digest, the process (its pid and start, as the
/// kernel reports them for the process checking: the same across the exec) and the lock (its path and its file). The
/// old host makes it over the bytes it parks with its keeper, in the turn before its exec; the keeper carries it beside
/// them, untouched (`MacHandoverKeeper.Parcel`); the new image checks it over the bytes as received, before the
/// descriptors are renumbered, the lock bound by `fstat` of the descriptor received for it, under **its own** vault key,
/// read once by `main` for its vault (the one seam phase 1's B1 replaces), before anything of the handover is taken.
/// A keyless host neither makes nor takes one: it hands over to no build, and takes no handover.
///
/// Its own domain and key info, so a by-path proof (v1's argv form) and a parcel's never stand for each other.
public enum MacHandoverProof {
    static let domain = Data("vibeswitcher-host checked CLI record handover proof 2".utf8)
    static let keyInfo = Data("dev.vibeswitcher.node-handover".utf8)
    /// The digest of no secrets.
    static let none = Data(count: 32)

    /// A proof as it travels: its tag and the secrets' digest, 32 bytes each.
    public struct Claim: Equatable, Sendable {
        public var tag: Data
        public var secrets: Data

        init(tag: Data, secrets: Data) {
            self.tag = tag
            self.secrets = secrets
        }

        /// Its 64 bytes as the parcel carries them.
        var bytes: Data { tag + secrets }

        /// Read from a parcel's 64 bytes; nil for any other count.
        init?(bytes: Data) {
            guard bytes.count == 64 else { return nil }
            tag = Data(bytes.prefix(32))
            secrets = Data(bytes.suffix(32))
        }
    }

    public struct Refused: Error, Equatable, CustomStringConvertible {
        public var description: String
        init(_ description: String) { self.description = description }
    }

    static func key(from vaultKey: SymmetricKey) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: vaultKey, info: keyInfo, outputByteCount: 32)
    }

    static func digest(_ secrets: Data?) -> Data { secrets.map { Data(SHA256.hash(data: $0)) } ?? none }

    /// A fresh switch challenge. The parcel format alone says nothing about which proof a build verifies.
    /// Both roles use their own vault key and the parcel verifier's scheme and key derivation.
    struct Readiness {
        enum Stage: UInt8 { case beforeParking = 1, beforeExec }
        enum Role: UInt8 { case sender = 1, target }

        static let marker = Data("vsready1".utf8) // outside the range of permitted parcel lengths
        // An older target exits if its receiver handout times out after exec.
        static let scheme = Data(SHA256.hash(data: domain + Data(" held receiver".utf8)))
        let nonce: Data
        let target: Data

        init(target: Data, nonce: Data = SymmetricKey(size: .bits256).data) {
            self.target = target
            self.nonce = nonce
        }

        func tag(_ role: Role, at stage: Stage, key vaultKey: SymmetricKey) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: message(role, stage), using: key(from: vaultKey)))
        }

        func accepts(_ tag: Data, from role: Role, at stage: Stage, key vaultKey: SymmetricKey) -> Bool {
            HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: message(role, stage), using: key(from: vaultKey))
        }

        private func message(_ role: Role, _ stage: Stage) -> Data {
            Self.marker + Self.scheme + Data([role.rawValue, stage.rawValue]) + nonce + target
        }
    }

    /// The process a proof is for: this one (a test's another). `started`: its start, as the kernel has it
    /// (`Platform.Processes.link`'s `startTicks`: an exec in place keeps it).
    struct Process: Equatable {
        var pid: pid_t
        var started: UInt64

        static var this: Process? { Platform.Processes.link(getpid()).map { Process(pid: getpid(), started: $0.startTicks) } }
    }

    /// The proof for `state` (its bytes as parked) with `secrets`, by `process`, holding the lock `lockFD` at
    /// `lockPath`; nil when the process or the lock can't be told.
    static func make(vaultKey: SymmetricKey, state: Data, secrets: Data?, lockFD: Int32, lockPath: String,
                     process: Process? = .this) -> Claim? {
        let secrets = digest(secrets)
        guard let process, let message = message(state: state, secrets: secrets, lockFD: lockFD, lockPath: lockPath, process: process) else {
            return nil
        }
        return Claim(tag: Data(HMAC<SHA256>.authenticationCode(for: message, using: key(from: vaultKey))), secrets: secrets)
    }

    static func holds(_ claim: Claim, key vaultKey: SymmetricKey, state: Data, lockFD: Int32, lockPath: String,
                      process: Process? = .this) -> Bool {
        guard let process, let message = message(state: state, secrets: claim.secrets, lockFD: lockFD, lockPath: lockPath, process: process) else {
            return false
        }
        return HMAC<SHA256>.isValidAuthenticationCode(claim.tag, authenticating: message, using: key(from: vaultKey))
    }

    private static func message(state: Data, secrets: Data, lockFD: Int32, lockPath: String, process: Process) -> Data? {
        var lock = stat()
        guard fstat(lockFD, &lock) == 0 else { return nil }
        var message = domain
        for number in [UInt64(UInt32(bitPattern: process.pid)), process.started, UInt64(truncatingIfNeeded: lock.st_dev),
                       UInt64(lock.st_ino)] {
            withUnsafeBytes(of: number.bigEndian) { message.append(contentsOf: $0) }
        }
        let path = Data(lockPath.utf8)
        withUnsafeBytes(of: UInt64(path.count).bigEndian) { message.append(contentsOf: $0) }
        message.append(path)
        message.append(Data(SHA256.hash(data: state)))
        message.append(secrets)
        return message
    }

    /// Check a later start's key without consuming any of the held parcel's descriptors.
    public static func holds(_ taken: MacHandoverKeeper.Taken, key: SymmetricKey, lockPath: String) -> Bool {
        guard let claim = taken.proof else { return false }
        return holds(claim, key: key, state: taken.bytes, lockFD: taken.state.lockFD, lockPath: lockPath)
    }

    /// A checked node's new image taking the switch it was started for, after the keeper's proofs and
    /// `HostImages.mayTakeHandover` (its lock held through the descriptor received for it): in v1's order, its own key
    /// (`key`, the one `main` read; none: refused), the proof (none, or not holding for `bytes`, this process and this lock:
    /// refused), then the secrets taken and checked against the proof's digest. Their bytes when all hold (nil: none were
    /// carried); why not otherwise. Nothing is adopted here: the caller builds the vault from what this returns
    /// (`adopt`), so a refusal leaves the vault file as it was. Every descriptor the state names stays the caller's to
    /// close (a checked node exits on any refusal, which closes them all).
    public static func receive(_ state: inout HostHandover.State, bytes: Data, claim: Claim?, lockPath: String,
                               key: SymmetricKey?) -> Result<Data?, Refused> {
        guard let key else { return .failure(Refused("this host has no vault key to check its proof with: nothing taken")) }
        guard let claim else { return .failure(Refused("it carries no proof that the running host made it: nothing taken")) }
        guard holds(claim, key: key, state: bytes, lockFD: state.lockFD, lockPath: lockPath) else {
            return .failure(Refused("its proof doesn't hold for this state, this process and this lock under this host's vault key: nothing taken"))
        }
        // Read only now, from the descriptor the proven state names (v1's order: the review of the vault key's I3).
        let secrets = HostHandover.takeSecrets(from: &state)
        guard digest(secrets) == claim.secrets else { return .failure(Refused("its secrets aren't the ones its proof names: nothing taken")) }
        return .success(secrets)
    }

    /// Authenticate the parcel, revalidate its held lock and build the vault from the proven secrets.
    /// The first save preserves any existing vault. A refusal leaves the destination untouched.
    public static func adopt(_ state: HostHandover.State, bytes: Data, claim: Claim?, lockPath: String, key: SymmetricKey?,
                             vaultFile: URL, logPath: String?) -> Result<(state: HostHandover.State, handedOver: HostHandover.State, secrets: Data?, vault: LeadVault.Book, record: MacRecordStorage), Refused> {
        // The saver may outlive the server's descriptor (a queued retry). Own a close-on-exec reference to
        // that same open file description, so reuse of the server's descriptor number cannot authorize a write.
        let fd = fcntl(state.lockFD, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
        let lock = fd >= 0 ? FileHandle(fileDescriptor: fd, closeOnDealloc: true) : nil
        var taken = state
        switch receive(&taken, bytes: bytes, claim: claim, lockPath: lockPath, key: key) {
        case .failure(let why): return .failure(why)
        case .success(let secrets):
            guard let lock else { return .failure(Refused("the verified lock couldn't be retained")) }
            if let why = HostImages.nodeLockRefusal(lock.fileDescriptor, lockPath) { return .failure(Refused(why)) }
            guard let key, let secrets, LeadVault.Book.reads(secrets) else {
                return .failure(Refused("the confirmed parcel carries no readable record"))
            }
            do {
                let record = try MacRecordStorage(file: vaultFile, key: key, create: false, lock: lock, lockPath: lockPath,
                                                  restored: secrets, logPath: logPath)
                return .success((taken, state, secrets, record.book, record))
            } catch { return .failure(Refused("the saved record conflicts with the handover; its files were preserved")) }
        }
    }
}
