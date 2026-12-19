import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// v1's handover refusals on the checked node's switch (the Mac spec's "Phase 1's steps 10 and 11", "The handover: v1's
/// refusals on the checked path"): the sender without its vault key starts no keeper and parks nothing; the receiver
/// takes a parcel only once v1's proof (the state's exact bytes, the secrets' digest, this process, this lock) holds
/// under its **own** key, before anything is adopted, and keyless takes none; the vault file is written only from a
/// proven handover. The keys are in memory (no Keychain); the lock is a scratch file this process holds through the
/// descriptor the state names; the secrets go through `HostHandover.SecretChannel` as a switch sends them.
@Suite(.serialized, hostTestLimit)
struct CheckedHandoverProofTests {
    let scratch = Scratch()

    /// A state as a checked node's switch parks it: its lock held by this process through `lockFD`, its secrets in a
    /// channel; its bytes; the lock's path; the vault file (a sentinel's bytes in it).
    final class Parcel {
        var state: HostHandover.State
        var bytes: Data
        let lockPath: String
        let vaultFile: URL
        let sentinel = Data("a vault sealed before this handover".utf8)
        var held: [Int32] = []

        init(folder: URL, secrets: Data?) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            lockPath = folder.appendingPathComponent("host.lock").path
            let lock = open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
            guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileLocking) }
            let (listen, other) = Platform.Sockets.pair(type: Platform.Sockets.stream)!
            let secretFD = try secrets.map { try HostHandover.SecretChannel.make($0) }
            state = HostHandover.State(fromBuild: 7, startedAt: Date(timeIntervalSince1970: 1_800_000_000), lockFD: lock, listenFD: listen,
                                       secretFD: secretFD, sessions: [])
            state.fromCheckedNode = true
            bytes = MacHandoverKeeper.encode(state)!
            vaultFile = folder.appendingPathComponent("lead/vault.sealed")
            try FileManager.default.createDirectory(at: vaultFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try sentinel.write(to: vaultFile)
            held = [lock, listen, other] + (secretFD.map { [$0] } ?? [])
        }

        var vaultIsUntouched: Bool { (try? Data(contentsOf: vaultFile)) == sentinel }

        /// The consumer closes this channel. Its numeric descriptor can immediately be reused by another test.
        func transferSecrets(_ state: HostHandover.State) {
            if let fd = state.secretFD { held.removeAll { $0 == fd } }
        }

        deinit { held.forEach { Sys.close($0) } }
    }

    /// What the old host held in memory: a vault's own bytes, as `secretsForHandover` gives them.
    let secrets = LeadVault.Book(restoring: nil).serialized

    func parcel(secrets: Data? = nil) throws -> Parcel {
        try Parcel(folder: scratch.url("vshp"), secrets: secrets ?? self.secrets)
    }

    // MARK: The sender

    /// A checked node host whose vault key couldn't be read (or that has none: every rebuilt host until phase 1's B1)
    /// refuses the switch before anything else: the record isn't read, so no keeper is started from it and nothing is
    /// parked. Red before: `keeperTarget` went on to the record and the keeper with no key at all.
    @Test(.enabled(if: Platform.CodeIdentity.isAvailable, "the checked node's switch: the Mac's")) func aCheckedHostWhoseKeyReadFailsStartsNoKeeperAndParksNothing() throws {
        let row = NodePins.Build(commit: "c0ffee0", host: Data(repeating: 1, count: 20), server: Data(repeating: 2, count: 20), cli: Data(repeating: 3, count: 20))
        let host = try TestHost(checkedNode: HostImages.CheckedNode(build: row, serverPath: "/nonexistent/bin/vibeswitcher-server", server: row.server))
        #expect(host.server.handoverKey == nil)
        let read = ProofBox(false)
        let target = host.server.keeperTarget("/nonexistent/bin/vibeswitcher-host", pins: { read.set(true); return .failure(NodePins.Refused("not read")) }(),
                                              cdhashOf: { _ in read.set(true); return nil })
        guard case .failure(let why)? = target else {
            Issue.record("not refused: \(String(describing: target))")
            return
        }
        #expect(why.description.contains("no vault key to prove the handover with"), "\(why)")
        #expect(!read.get(), "the record or the target was read before the key was asked")
    }

    /// With its key the checked host goes on to the record (the control): the refusal above is the key's.
    @Test(.enabled(if: Platform.CodeIdentity.isAvailable, "the checked node's switch: the Mac's")) func aKeyedCheckedHostGoesOnToTheRecord() throws {
        let row = NodePins.Build(commit: "c0ffee0", host: Data(repeating: 1, count: 20), server: Data(repeating: 2, count: 20), cli: Data(repeating: 3, count: 20))
        let host = try TestHost(checkedNode: HostImages.CheckedNode(build: row, serverPath: "/nonexistent/bin/vibeswitcher-server", server: row.server))
        host.server.handoverKey = SymmetricKey(size: .bits256)
        let read = ProofBox(false)
        _ = host.server.keeperTarget("/nonexistent/bin/vibeswitcher-host", pins: { read.set(true); return .failure(NodePins.Refused("not read")) }(),
                                     cdhashOf: { _ in nil })
        #expect(read.get())
    }

    /// The target is a real hardened scratch keeper with this build's parcel framing. With the checked node
    /// off it has no checked key provider. The old host must refuse before even asking for live secrets.
    @Test(.enabled(if: Platform.CodeIdentity.isAvailable)) func unreadyTargetLeavesTheOldHostsLiveRightsAlone() async throws {
        let dir = scratch.url("keeper-readiness")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("vibeswitcher-host").path
        try installProgram(hostLauncher, atPath: target)
        let pinned = try MacKeeperHandoverTests.sign(target, "dev.vibeswitcher.test.keeper.readiness")
        let row = NodePins.Build(commit: "c0ffee0", host: pinned, server: Data(repeating: 2, count: 20), cli: Data(repeating: 3, count: 20))
        var config = HostServer.Config(socketPath: dir.appendingPathComponent("host.sock").path, lockPath: dir.appendingPathComponent("host.lock").path,
                                       shell: "/bin/sh", launcher: target, baseEnvironment: [:], hostBuild: 1)
        config.checkedNode = HostImages.CheckedNode(build: row, serverPath: dir.appendingPathComponent(BuildInfo.server).path, server: row.server)
        let host = HostServer(config: config)
        host.handoverKey = SymmetricKey(size: .bits256)
        let reached = ProofBox(false)
        host.secretsForHandover = { reached.set(true); return Data() }
        let result: HostEvent = await withCheckedContinuation { done in
            host.queue.async { host.handOverThroughKeeper(to: target, expected: pinned) { done.resume(returning: $0) } }
        }
        guard case .error(let why) = result else { Issue.record("accepted an unready target"); return }
        #expect(why.contains("readiness"), "\(why)")
        #expect(!reached.get())
        #expect(host.queue.sync { !host.handingOver })
    }

    // MARK: The receiver

    enum Interruption: CaseIterable { case killed, suspended, late }

    @Test(arguments: Interruption.allCases)
    func interruptedSwitchKeepsSessionsUntilTerminalStart(_ interruption: Interruption) throws {
        let sender = MacRecordKeyTests()
        let key = SymmetricKey(data: sender.bytes)
        let book = LeadVault.Book(restoring: nil)
        try #require(book.adoptAppKey(Data(repeating: 9, count: 32)))
        let secrets = book.serialized
        let parcel = try parcel(secrets: secrets)
        try VaultStorage(file: parcel.vaultFile, key: key).save(secrets)
        let sealed = try Data(contentsOf: parcel.vaultFile)

        var size = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
        var failure: Int32 = 0
        let session = try #require(PTYSpawn.spawn(launcher: hostLauncher, executable: "/bin/cat", args: ["/bin/cat"],
                                                  env: [], directory: parcel.vaultFile.deletingLastPathComponent().path,
                                                  size: &size, failure: &failure))
        parcel.held.append(session.masterFD)
        var reaped = false
        defer {
            if !reaped {
                kill(session.pid, SIGKILL)
                while waitpid(session.pid, nil, 0) < 0 && errno == EINTR {}
            }
        }
        let info = HostSession(id: UUID(), tty: "scratch", childPID: session.pid, cwd: "/", command: nil, label: "held",
                               agent: nil, title: "", startedAt: Date(), cols: 80, rows: 24, exit: nil)
        parcel.state.sessions = [.init(info: info, masterFD: session.masterFD, output: Data(), pendingInput: Data([65]))]
        parcel.bytes = try #require(MacHandoverKeeper.encode(parcel.state))
        let claim = try #require(MacHandoverProof.make(vaultKey: key, state: parcel.bytes, secrets: secrets,
                                                       lockFD: parcel.state.lockFD, lockPath: parcel.lockPath))
        let job: pid_t = 42
        var original: MacRecordKey.Grant? = try sender.grant(switching: true)
        for role in [MacRecordKey.Use.probe, .confirm] {
            try #require(original?.release(role, pid: 43, parent: job, job: job, sameUser: true, code: sender.code(sender.row.host)) == sender.bytes)
        }
        if interruption == .killed { original = nil }
        let start = try sender.grant()
        var wakes = 0
        var notices: [String] = []
        var requests: [MacRecordKey.Use] = []
        let received = try MacRecordStorage.receiverKey(receive: { use in
            requests.append(use)
            if use == .receiver {
                // No route after a kill. A suspended handler times out. A slow handler's reply
                // comes after timeout, while the receiver is waiting on the separate start route.
                return nil
            }
            guard use == .resume, wakes > 0 else { return nil }
            if wakes == 1 {
                return MacRecordKey.take(sender.bytes, sameUser: true, author: sender.code(sender.row.server), cli: sender.row.cli)
            }
            guard let bytes = start.release(use, pid: job, parent: 1, job: job, sameUser: true, code: sender.code(sender.row.host)) else { return nil }
            return MacRecordKey.take(bytes, sameUser: true, author: sender.code(sender.row.cli), cli: sender.row.cli)
        }, wait: {
            wakes += 1
            try #require(wakes <= 2)
            #expect(notices == ["The node's record is locked. Run vibeswitcher start in Terminal."])
            if interruption == .late, wakes == 1 {
                #expect(original?.release(.receiver, pid: job, parent: 1, job: job, sameUser: true, code: sender.code(sender.row.host)) == sender.bytes)
            }
            #expect(parcel.state.descriptors.allSatisfy(HostHandover.isOpen))
            #expect(isatty(session.masterFD) == 1)
            reaped = waitpid(session.pid, nil, WNOHANG) == session.pid
            try #require(!reaped)
            #expect(try Data(contentsOf: parcel.vaultFile) == sealed)
        }, notice: { notices.append($0) })
        #expect(requests == [.receiver, .resume, .resume, .resume])
        #expect(wakes == 2 && notices.count == 1)
        let receivedKey = try #require(received)
        parcel.transferSecrets(parcel.state)
        let restored = try MacHandoverProof.adopt(parcel.state, bytes: parcel.bytes, claim: claim, lockPath: parcel.lockPath,
                                                  key: receivedKey, vaultFile: parcel.vaultFile, logPath: nil).get()
        #expect(restored.state.sessions == parcel.state.sessions)
        #expect(isatty(restored.state.sessions[0].masterFD ?? -1) == 1)
        #expect(restored.vault.appKey?.data == book.appKey?.data)
        #expect(try Data(contentsOf: parcel.vaultFile) == sealed)
    }

    /// A keyless receiver takes nothing: refused before the proof or the secrets are read, the vault file untouched, the
    /// secrets' channel unread.
    @Test func aKeylessReceiverAdoptsNothing() throws {
        let parcel = try parcel()
        let key = SymmetricKey(size: .bits256)
        let claim = try #require(MacHandoverProof.make(vaultKey: key, state: parcel.bytes, secrets: secrets, lockFD: parcel.state.lockFD, lockPath: parcel.lockPath))
        let adopted = MacHandoverProof.adopt(parcel.state, bytes: parcel.bytes, claim: claim, lockPath: parcel.lockPath, key: nil,
                                             vaultFile: parcel.vaultFile, logPath: nil)
        guard case .failure(let why) = adopted else { Issue.record("adopted"); return }
        #expect(why.description.contains("no vault key"), "\(why)")
        #expect(parcel.vaultIsUntouched)
        let secretFD = try #require(parcel.state.secretFD)
        parcel.transferSecrets(parcel.state)
        #expect(HostHandover.SecretChannel.take(secretFD) == secrets, "the secrets were read before the proof")
    }

    /// A parcel the running host holding this key didn't make (a free lock's holder, a substituted sender: here, a proof
    /// under another key) is refused, and the vault file is untouched. Red before: a checked start took any parcel
    /// whose lock it held, and sealed its secrets into the vault file.
    @Test func aParcelWhoseProofDoesntHoldIsRefusedWithTheVaultFileUntouched() throws {
        let parcel = try parcel()
        let other = SymmetricKey(size: .bits256)
        let claim = try #require(MacHandoverProof.make(vaultKey: other, state: parcel.bytes, secrets: secrets, lockFD: parcel.state.lockFD, lockPath: parcel.lockPath))
        let adopted = MacHandoverProof.adopt(parcel.state, bytes: parcel.bytes, claim: claim, lockPath: parcel.lockPath, key: SymmetricKey(size: .bits256),
                                             vaultFile: parcel.vaultFile, logPath: nil)
        guard case .failure(let why) = adopted else { Issue.record("adopted"); return }
        #expect(why.description.contains("its proof doesn't hold"), "\(why)")
        #expect(parcel.vaultIsUntouched)
        // No proof at all: refused too.
        guard case .failure = MacHandoverProof.adopt(parcel.state, bytes: parcel.bytes, claim: nil, lockPath: parcel.lockPath,
                                                     key: other, vaultFile: parcel.vaultFile, logPath: nil) else { Issue.record("adopted"); return }
        #expect(parcel.vaultIsUntouched)
    }

    /// The state's bytes changed after the proof was made (another session's descriptor, another build): refused.
    @Test func aParcelWhoseStateBytesChangedAfterItsProofIsRefused() throws {
        let parcel = try parcel()
        let key = SymmetricKey(size: .bits256)
        let claim = try #require(MacHandoverProof.make(vaultKey: key, state: parcel.bytes, secrets: secrets, lockFD: parcel.state.lockFD, lockPath: parcel.lockPath))
        var changed = parcel.state
        changed.fromBuild = 8
        let bytes = try #require(MacHandoverKeeper.encode(changed))
        #expect(bytes != parcel.bytes)
        guard case .failure(let why) = MacHandoverProof.adopt(changed, bytes: bytes, claim: claim, lockPath: parcel.lockPath, key: key,
                                                              vaultFile: parcel.vaultFile, logPath: nil) else { Issue.record("adopted"); return }
        #expect(why.description.contains("its proof doesn't hold"), "\(why)")
        #expect(parcel.vaultIsUntouched)
    }

    /// Secrets other than the ones the proof names (the channel replaced): refused once read, the vault untouched.
    @Test func aParcelWhoseSecretsArentItsProofsIsRefused() throws {
        let parcel = try parcel(secrets: Data("another vault".utf8))
        let key = SymmetricKey(size: .bits256)
        let claim = try #require(MacHandoverProof.make(vaultKey: key, state: parcel.bytes, secrets: secrets, lockFD: parcel.state.lockFD, lockPath: parcel.lockPath))
        parcel.transferSecrets(parcel.state)
        guard case .failure(let why) = MacHandoverProof.adopt(parcel.state, bytes: parcel.bytes, claim: claim, lockPath: parcel.lockPath, key: key,
                                                              vaultFile: parcel.vaultFile, logPath: nil) else { Issue.record("adopted"); return }
        #expect(why.description.contains("aren't the ones its proof names"), "\(why)")
        #expect(parcel.vaultIsUntouched)
    }

    /// A proof made for another lock, another lock path, or another process doesn't hold here.
    @Test func aProofForAnotherLockIsRefused() throws {
        let parcel = try parcel()
        let other = try self.parcel()
        let key = SymmetricKey(size: .bits256)
        let forOther = try #require(MacHandoverProof.make(vaultKey: key, state: parcel.bytes, secrets: secrets, lockFD: other.state.lockFD, lockPath: parcel.lockPath))
        #expect(!MacHandoverProof.holds(forOther, key: key, state: parcel.bytes, lockFD: parcel.state.lockFD, lockPath: parcel.lockPath))
        let forPath = try #require(MacHandoverProof.make(vaultKey: key, state: parcel.bytes, secrets: secrets, lockFD: parcel.state.lockFD, lockPath: other.lockPath))
        #expect(!MacHandoverProof.holds(forPath, key: key, state: parcel.bytes, lockFD: parcel.state.lockFD, lockPath: parcel.lockPath))
        let this = try #require(MacHandoverProof.Process.this)
        let forProcess = try #require(MacHandoverProof.make(vaultKey: key, state: parcel.bytes, secrets: secrets, lockFD: parcel.state.lockFD,
                                                            lockPath: parcel.lockPath, process: .init(pid: this.pid, started: this.started + 1)))
        #expect(!MacHandoverProof.holds(forProcess, key: key, state: parcel.bytes, lockFD: parcel.state.lockFD, lockPath: parcel.lockPath))
    }

    /// The proof holds through the keeper's renumbering: made over the bytes parked, checked over the bytes received,
    /// the lock bound by the open file whatever its number in the new image. Adopted then, and the vault file sealed
    /// with the handed secrets under the receiver's key.
    @Test func theProofHoldsThroughTheKeepersRenumbering() throws {
        let parcel = try parcel()
        let key = SymmetricKey(size: .bits256)
        try VaultStorage(file: parcel.vaultFile, key: key).save(secrets)
        let claim = try #require(MacHandoverProof.make(vaultKey: key, state: parcel.bytes, secrets: secrets, lockFD: parcel.state.lockFD, lockPath: parcel.lockPath))
        // As the keeper gives them: other numbers for the same open files.
        var received = parcel.state
        let copies = received.descriptors.map { fcntl($0, F_DUPFD_CLOEXEC, 100) }
        parcel.held += copies
        let renumbered = try #require(MacHandoverKeeper.renumber(&received, to: copies))
        #expect(renumbered.lockFD != parcel.state.lockFD)
        parcel.transferSecrets(renumbered)
        guard case .success(let adopted) = MacHandoverProof.adopt(renumbered, bytes: parcel.bytes, claim: claim, lockPath: parcel.lockPath, key: key,
                                                                  vaultFile: parcel.vaultFile, logPath: nil) else { Issue.record("refused"); return }
        #expect(adopted.secrets == secrets)
        #expect(adopted.state.secretFD == nil)
        try requireSavedVault(parcel, key: key, book: adopted.vault)
    }

    /// The saver can finish on a retry. Wait for the replacement to open under the receiver's key,
    /// then compare every field to the original parcel. A fresh JSONEncoder may reorder object keys.
    private func requireSavedVault(_ parcel: Parcel, key: SymmetricKey, book: LeadVault.Book) throws {
        let storage = VaultStorage(file: parcel.vaultFile, key: key)
        var opened: Data?
        try #require(eventuallyBlocking {
            opened = storage.load()
            return opened != nil
        }, "the destination never opened under the receiver's key")
        let saved = try #require(opened)
        func fields(_ data: Data) throws -> NSDictionary {
            try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
        }
        let carried = try fields(secrets)
        #expect(try fields(saved) == carried)
        #expect(try fields(book.serialized) == carried)
    }

    private func adopt(_ parcel: Parcel, key: SymmetricKey, logPath: String? = nil) throws -> Result<(state: HostHandover.State, handedOver: HostHandover.State, secrets: Data?, vault: LeadVault.Book, record: MacRecordStorage), MacHandoverProof.Refused> {
        let claim = try #require(MacHandoverProof.make(vaultKey: key, state: parcel.bytes, secrets: secrets,
                                                       lockFD: parcel.state.lockFD, lockPath: parcel.lockPath))
        parcel.transferSecrets(parcel.state)
        return MacHandoverProof.adopt(parcel.state, bytes: parcel.bytes, claim: claim, lockPath: parcel.lockPath,
                                      key: key, vaultFile: parcel.vaultFile, logPath: logPath)
    }

    @Test func lockReplacedAfterIntakeRefusesVaultConstruction() throws {
        let parcel = try parcel()
        let key = SymmetricKey(size: .bits256)
        #expect(HostImages.nodeLockRefusal(parcel.state.lockFD, parcel.lockPath) == nil)
        try Data().write(to: URL(fileURLWithPath: parcel.lockPath), options: .atomic)
        guard case .failure = try adopt(parcel, key: key) else {
            Issue.record("constructed the vault after the node lock was replaced")
            return
        }
        #expect(parcel.vaultIsUntouched)
    }

    @Test func lockReplacedAfterAdoptionStopsSubsequentSave() throws {
        let parcel = try parcel()
        let key = SymmetricKey(size: .bits256)
        try VaultStorage(file: parcel.vaultFile, key: key).save(secrets)
        let book = try adopt(parcel, key: key).get().vault
        let before = try Data(contentsOf: parcel.vaultFile)
        try Data().write(to: URL(fileURLWithPath: parcel.lockPath), options: .atomic)
        #expect(book.adoptAppKey(Data(repeating: 1, count: 32)))
        #expect(try Data(contentsOf: parcel.vaultFile) == before)
    }

    @Test func lockReplacedBeforePendingRetryStopsTheWrite() throws {
        let parcel = try parcel()
        let key = SymmetricKey(size: .bits256)
        try VaultStorage(file: parcel.vaultFile, key: key).save(secrets)
        let folder = URL(fileURLWithPath: parcel.vaultFile.deletingLastPathComponent().path, isDirectory: false)
        let log = folder.deletingLastPathComponent().appendingPathComponent("save.log")
        let book = try adopt(parcel, key: key, logPath: log.path).get().vault
        let before = try Data(contentsOf: parcel.vaultFile)
        let held = folder.appendingPathExtension("held")
        try FileManager.default.moveItem(at: folder, to: held)
        try Data().write(to: folder)
        #expect(book.adoptAppKey(Data(repeating: 2, count: 32)))
        #expect(try String(contentsOf: log, encoding: .utf8).contains("couldn't save"))
        try Data().write(to: URL(fileURLWithPath: parcel.lockPath), options: .atomic)
        try FileManager.default.moveItem(at: folder, to: folder.appendingPathExtension("blocker"))
        try FileManager.default.moveItem(at: held, to: folder)
        withExtendedLifetime(book) {
            #expect(eventuallyBlocking {
                let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
                return text.contains("no longer holds its lock") || text.contains("saved after failing")
            })
        }
        #expect(try Data(contentsOf: parcel.vaultFile) == before)
    }

    @Test func adoptionLeavesAnExistingReadableVaultInPlace() throws {
        let parcel = try parcel()
        let key = SymmetricKey(size: .bits256)
        let disk = VaultStorage(file: parcel.vaultFile, key: key)
        let other = LeadVault.Book(restoring: nil)
        #expect(other.adoptAppKey(Data(repeating: 9, count: 32)))
        try disk.save(other.serialized)
        let before = try Data(contentsOf: parcel.vaultFile)
        #expect(throws: MacHandoverProof.Refused.self) { _ = try adopt(parcel, key: key).get() }
        #expect(try Data(contentsOf: parcel.vaultFile) == before)
    }

    @Test(arguments: [false, true]) func adoptionRefusesAnUnreadableVaultWithoutMovingIt(firstWriteFails: Bool) throws {
        let parcel = try parcel()
        let key = SymmetricKey(size: .bits256)
        let otherKey = SymmetricKey(size: .bits256)
        let original = LeadVault.Book(restoring: nil).serialized
        let disk = VaultStorage(file: parcel.vaultFile, key: otherKey)
        try disk.save(original)
        let ciphertext = try Data(contentsOf: parcel.vaultFile)
        #expect(disk.load() == original)
        #expect(VaultStorage(file: parcel.vaultFile, key: key).load() == nil)
        let folder = URL(fileURLWithPath: parcel.vaultFile.deletingLastPathComponent().path, isDirectory: false)
        let held = folder.appendingPathExtension("held")
        let log = folder.deletingLastPathComponent().appendingPathComponent("save.log")
        if firstWriteFails {
            try FileManager.default.moveItem(at: folder, to: held)
            try Data().write(to: folder)
        }
        #expect(throws: MacHandoverProof.Refused.self) { _ = try adopt(parcel, key: key, logPath: log.path).get() }
        if firstWriteFails {
            try FileManager.default.moveItem(at: folder, to: folder.appendingPathExtension("blocker"))
            try FileManager.default.moveItem(at: held, to: folder)
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(files == [parcel.vaultFile.lastPathComponent])
        #expect(try Data(contentsOf: parcel.vaultFile) == ciphertext)
    }

    /// The parcel on the wire: the proof beside the state's bytes, both as sent; a parcel without the proof's place
    /// (a build before it) isn't read.
    @Test func theParcelCarriesTheProofBesideTheBytes() throws {
        let parcel = try parcel()
        let key = SymmetricKey(size: .bits256)
        let claim = try #require(MacHandoverProof.make(vaultKey: key, state: parcel.bytes, secrets: secrets, lockFD: parcel.state.lockFD, lockPath: parcel.lockPath))
        let (a, b) = try #require(Platform.Sockets.pair(type: Platform.Sockets.stream))
        defer { Sys.close(a); Sys.close(b) }
        #expect(MacHandoverKeeper.send(.init(data: parcel.bytes, proof: claim, descriptors: [parcel.state.lockFD]), over: a))
        let got = try #require(MacHandoverKeeper.receive(over: b))
        parcel.held += got.descriptors
        #expect(got.data == parcel.bytes && got.proof == claim && got.descriptors.count == 1)
        // A build before the proof: its length, its bytes, then the descriptors' count where the proof's place is.
        var old = Data()
        withUnsafeBytes(of: UInt64(parcel.bytes.count).bigEndian) { old.append(contentsOf: $0) }
        old.append(parcel.bytes)
        withUnsafeBytes(of: UInt32(0).bigEndian) { old.append(contentsOf: $0) }
        old.append(Data(count: 68))
        _ = old.withUnsafeBytes { Sys.write(a, $0.baseAddress!, $0.count) }
        #expect(MacHandoverKeeper.receive(over: b) == nil)
    }
}
