import Foundation
@testable import VibeCore

/// A session host on a scratch socket that answers each vault request as `answer` says (a test's `LeadVault.Book`),
/// except that it holds the reply to one `hold` picks until the test lets it go (`release`), as a busy host does while
/// it hashes the watched files for a look. With `welcomes` false it never says its welcome. One thread a connection,
/// so a held reply holds nobody else's. Through the platform layer's socket calls (v2's merge of 2026-12-01): on Linux too.
final class HeldHost: @unchecked Sendable {
    let path: String
    private let listener: Int32
    private let lock = NSLock()
    private var heldCount = 0, released = false, stopped = false
    private let letGo = DispatchSemaphore(value: 0)
    private let hold: @Sendable (LeadVault.Request) -> Bool
    private let answer: @Sendable (LeadVault.Request) -> LeadVault.Reply
    private let welcomes: Bool

    /// How many replies it holds (or held) so far.
    var held: Int {
        lock.lock()
        defer { lock.unlock() }
        return heldCount
    }

    init(in scratch: Scratch, welcomes: Bool = true, hold: @escaping @Sendable (LeadVault.Request) -> Bool,
         answer: @escaping @Sendable (LeadVault.Request) -> LeadVault.Reply = { _ in .ok }) throws {
        path = try scratch.shortFolder("vsh-held") + "/h.sock"
        listener = try UnixSocket.listen(path: path)
        self.hold = hold
        self.answer = answer
        self.welcomes = welcomes
        let listener = listener
        Thread.detachNewThread { [weak self] in
            // The listener is this thread's to close, on its way out, never `deinit`'s: closed there while this loop
            // still polls it, its number went to the next host's listener (a test's next host, or another test's),
            // whose call this loop then took and closed unanswered, "closed the connection before its welcome" (v2's
            // CI, run 46968274277: aHooksLookStillGivesUpAtOneSecond, its look never sent).
            defer { Sys.close(listener) }
            while true {
                let fd = Platform.Sockets.accept(listener)
                guard fd >= 0 else {
                    if self?.isStopped ?? true { return }
                    usleep(5_000)
                    continue
                }
                guard let self else { Sys.close(fd); return }
                Thread.detachNewThread { self.serve(fd) }
            }
        }
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    /// Lets every held reply go, and any held from now on goes at once.
    func release() {
        lock.lock()
        let first = !released
        released = true
        lock.unlock()
        if first { letGo.signal() }
    }

    private func serve(_ fd: Int32) {
        defer { Sys.close(fd) }
        Platform.Sockets.noSigPipe(socket: fd)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
        var decoder = HostFrameDecoder()
        guard let hello = Self.frame(fd, &decoder) else { return }
        guard welcomes else {
            // Says nothing until the client gives up and closes.
            _ = Self.frame(fd, &decoder)
            return
        }
        write(fd, HostEventEnvelope(replyTo: hello.seq, event: .welcome(protocolVersion: HostProtocol.version, hostBuild: 0, sessions: [])))
        while let envelope = Self.frame(fd, &decoder) {
            guard case .vault(let request) = envelope.request else { continue }
            if hold(request) {
                lock.lock()
                heldCount += 1
                let wait = !released
                lock.unlock()
                if wait {
                    // Each waiter passes the signal on, so one release lets them all go (bounded: a hang guard).
                    _ = letGo.wait(timeout: .now() + hangGuard)
                    letGo.signal()
                }
            }
            write(fd, HostEventEnvelope(replyTo: envelope.seq, event: .vault(answer(request))))
        }
    }

    private func write(_ fd: Int32, _ envelope: HostEventEnvelope) {
        guard let payload = try? HostCoding.encode(envelope) else { return }
        let frame = HostFrame.encode(.control, payload)
        _ = frame.withUnsafeBytes { Platform.Sockets.send(fd, $0.baseAddress, $0.count) }
    }

    /// The next request the client sends on `fd`; nil once it closes.
    private static func frame(_ fd: Int32, _ decoder: inout HostFrameDecoder) -> HostRequestEnvelope? {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            if let frame = try? decoder.next() { return try? HostCoding.decode(HostRequestEnvelope.self, from: frame.payload) }
            let read = Sys.read(fd, &buffer, buffer.count)
            guard read > 0 else { return nil }
            decoder.append(Data(buffer[0..<read]))
        }
    }

    deinit {
        lock.lock()
        stopped = true
        lock.unlock()
        release()
        // No more calls. The listener isn't touched here at all: its accept thread (polling, nonblocking) sees this
        // host gone at its next accept and closes it as it ends (see `init`), maybe before this line, so a shutdown
        // here could land on whatever socket got its number since.
        unlink(path)
    }
}
