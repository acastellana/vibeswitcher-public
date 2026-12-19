import Foundation
import VibeCore

/// A checked node host's proof of its server child (the Mac spec's "Phase 1's steps 10 and 11"; the keeper design's
/// K4a-ii, its server leg): the child is spawned holding no connector and no other descriptor, with a port of the host's
/// as its registered port 0 (`Platform.Spawn.registeredPort`), and proves its code by one Mach message
/// (`Platform.ChildProof`). The host takes the first message on that port alone and requires: a proof's exact form for the
/// server's role; its audit trailer's pid the spawned pid; the kernel's record by that token (never Security's check of
/// a file at a path) the cdhash expected, valid, hardened, not debuggable. Only then may the caller make the connector
/// and hand it out (`Platform.ChildProof.handOut`, to the proof's own reply right). Anything else: the child is ended
/// (`SIGKILL`) and reaped by its exit source, off the host's queue, and nothing is handed out.
///
/// The spawn runs on a queue of its own and the wait on another (a receive source and a timer: no thread is held while
/// it waits), the limit counted from the spawn's dispatch, so neither holds the host's queue; only the outcome comes back
/// to it (N4 (b)'s sentences 1 to 3). A start that only ran out of time says so, accusing nothing (sentence 4).
final class ServerChildProof: @unchecked Sendable {
    /// What a start came to, told once on the caller's queue.
    enum Outcome {
        /// Proven: the child's pid, the token its proof named (its connector's sender from now on), and the reply right
        /// its handout goes to (the caller's to use, or to `discard`).
        case proven(pid: pid_t, token: Platform.PeerToken, reply: Platform.ChildProof.Reply)
        /// Refused, in words for the log: the child (if one started) ended and reaped. `timedOut`: no proof came in time.
        case refused(String, timedOut: Bool)
    }

    /// How long a proof may take, from the spawn's dispatch.
    static let limit = Platform.ChildProof.limit

    /// Why `received` isn't the proof of the child `pid` running `expected` as a server child, hardened; nil when it
    /// is. `code`: the kernel's record of a token (tests give one).
    /// `binding`: what the child's proof must say of how it was started (`ServerChildBinding`, of the spawn's argv
    /// and environment); trusted only once its code is the expected code.
    static func refusal(_ received: Platform.ChildProof.Received, pid: pid_t, expected: Data, binding: Data,
                        code: (Platform.PeerToken) -> Platform.ChildProof.Code? = Platform.ChildProof.code(of:)) -> String? {
        switch received {
        case .timedOut: return "it sent no proof within \(Int(limit)) s"
        case .failed(let why): return "its proof couldn't be read: \(why)"
        case .otherForm(let why): return "what it sent isn't a server child's proof: \(why)"
        case .proof(let proof):
            guard proof.role == .server else { return "its proof is for another role (\(proof.role))" }
            guard proof.token.pid == pid else { return "the proof came from pid \(proof.token.pid), not the child pid \(pid)" }
            guard let running = code(proof.token) else {
                return "the proof's sender (pid \(pid)) no longer runs the code that sent it (it exec'd or exited since its send)"
            }
            guard running.cdhash == expected else {
                return "the proof's sender (pid \(pid)) runs \(NodePins.hex(running.cdhash)), not the server the node's record pins (\(NodePins.hex(expected)))"
            }
            guard running.isHardened else { return "the proof's sender (pid \(pid)) doesn't run with the Hardened Runtime, or can be debugged" }
            guard proof.binding == binding else {
                return "the proof's sender (pid \(pid)) was started with other arguments or another environment than this host gave it"
            }
            return nil
        }
    }

    /// A start under way: `cancel` ends it (its child ended and reaped, nothing told).
    final class Attempt: Platform.Cancellable, @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var wait: (any Platform.Cancellable)?
        private var child: pid_t?
        fileprivate let proof: ServerChildProof

        fileprivate init(proof: ServerChildProof) { self.proof = proof }

        var isCancelled: Bool { lock.withLock { cancelled } }

        func cancel() {
            let wait = lock.withLock { () -> (any Platform.Cancellable)? in
                cancelled = true
                defer { self.wait = nil }
                return self.wait
            }
            wait?.cancel()
            if let child = takeChild() { proof.end(child) }
        }

        fileprivate func hold(_ wait: any Platform.Cancellable) { lock.withLock { self.wait = wait } }

        /// The spawned child, until it is proven or ended: ended by `cancel`. False when cancelled already.
        fileprivate func started(_ pid: pid_t) -> Bool {
            lock.withLock {
                guard !cancelled else { return false }
                child = pid
                return true
            }
        }

        /// The spawned child, taken once: whoever takes it ends it or owns it (so no pid is ever ended twice, which
        /// could reach another process once the first end had reaped it).
        fileprivate func takeChild() -> pid_t? {
            lock.withLock {
                defer { child = nil }
                return child
            }
        }
    }

    private let queue = DispatchQueue(label: "vibeswitcher.host.server-child-proof")
    private let spawnQueue = DispatchQueue(label: "vibeswitcher.host.server-child-spawn")
    /// The exit watches of children ended here, held until each is reaped.
    private var reaping: [pid_t: any Platform.Cancellable] = [:]

    /// `spawn` started as a server child that must prove `expected` (its `registeredPort` set here; nothing else of it
    /// changed), and judged: `done` once, on `queue` (the host's), unless the attempt is cancelled first. `code`: the
    /// kernel's record (tests give one).
    static func start(_ spawn: Platform.Spawn, expected: Data, limit: TimeInterval = limit, on queue: DispatchQueue,
                      code: @escaping @Sendable (Platform.PeerToken) -> Platform.ChildProof.Code? = Platform.ChildProof.code(of:),
                      _ done: @escaping (Outcome) -> Void) -> Attempt {
        let proof = ServerChildProof()
        let attempt = Attempt(proof: proof)
        proof.run(spawn, expected: expected, limit: limit, attempt: attempt, code: code) { outcome in
            queue.async {
                // Cancelled meanwhile: `cancel` took the child and ended it (or takes it here, if it came in between).
                guard !attempt.isCancelled else {
                    if case .proven(_, _, let reply) = outcome { reply.discard() }
                    if let pid = attempt.takeChild() { proof.end(pid) }
                    return
                }
                // The proven child is the caller's from here on.
                _ = attempt.takeChild()
                done(outcome)
            }
        }
        return attempt
    }

    /// The spawn and the wait, settled on `queue` (this proof's own).
    private func run(_ spawn: Platform.Spawn, expected: Data, limit: TimeInterval, attempt: Attempt,
                     code: @escaping @Sendable (Platform.PeerToken) -> Platform.ChildProof.Code?, _ tell: @escaping (Outcome) -> Void) {
        guard Platform.ChildProof.isAvailable, let port = Platform.ChildProof.Port.make() else {
            queue.async { tell(.refused("no port could be made for its proof", timedOut: false)) }
            return
        }
        var spawn = spawn
        spawn.registeredPort = port.name
        // What the genuine server will say it was started with, and must.
        let binding = ServerChildBinding.digest(arguments: spawn.arguments, environment: spawn.environment ?? [])
        // On `queue`: what has come so far.
        let state = Pending()
        let settle = {
            guard !state.settled else { return }
            if let received = state.received, let pid = state.pid {
                state.settled = true
                if let why = Self.refusal(received, pid: pid, expected: expected, binding: binding, code: code) {
                    if case .proof(let proof) = received { proof.reply.discard() }
                    if let child = attempt.takeChild() { self.end(child) }
                    if case .timedOut = received { return tell(.refused(Self.timeoutWords, timedOut: true)) }
                    return tell(.refused(why, timedOut: false))
                }
                guard case .proof(let proof) = received else { return }
                tell(.proven(pid: pid, token: proof.token, reply: proof.reply))
            } else if case .timedOut? = state.received {
                // The spawn hasn't returned by the limit: refused now; a child it yields later is ended then.
                state.settled = true
                tell(.refused(Self.timeoutWords, timedOut: true))
            }
        }
        let wait = Platform.ChildProof.awaitProof(on: port, queue: queue, limit: limit) { got in
            state.received = got
            settle()
        }
        attempt.hold(wait)
        spawnQueue.async {
            let result = spawn.start()
            self.queue.async {
                switch result {
                case .failure(let error):
                    wait.cancel()
                    guard !state.settled else { return }
                    state.settled = true
                    tell(.refused(error.code == ENOTSUP ? "this Mac can't give a child the port its proof goes to (its registered ports)"
                                  : "it didn't start (errno \(error.code))", timedOut: false))
                case .success(let started):
                    // Too late to count (refused at the limit, or the attempt cancelled): ended.
                    guard !state.settled, attempt.started(started) else {
                        self.end(started)
                        return
                    }
                    state.pid = started
                    settle()
                }
            }
        }
    }

    /// What a start has had so far: read and written on `queue` alone.
    private final class Pending: @unchecked Sendable {
        var pid: pid_t?
        var received: Platform.ChildProof.Received?
        var settled = false
    }

    /// The words of a proof that only ran out of time: they accuse nothing (N4 (b), sentence 4).
    static let timeoutWords = "the node's server didn't prove itself in time (the Mac may be very busy, or something is holding its file): "
        + "it is started again; if this keeps happening, restart your node (vibeswitcher stop, then vibeswitcher start)"

    /// `pid` ended (`SIGKILL`) and reaped by its exit source, off the caller's queue, never by a wait that can block.
    func end(_ pid: pid_t) {
        queue.async { [self] in
            kill(pid, SIGKILL)
            // Held, and holding this proof, until the child is reaped.
            let watch = Platform.ProcessExit.watch(pid, queue: queue) {
                // It has exited: this wait returns at once.
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0, errno == EINTR {}
                self.queue.async { self.reaping[pid] = nil }
            }
            reaping[pid] = watch
            // The Mac's source may miss a child that ended before it began (ProcessExit's own note): looked at once here.
            var status: Int32 = 0
            if waitpid(pid, &status, WNOHANG) == pid {
                watch.cancel()
                reaping[pid] = nil
            }
        }
    }
}
