import Dispatch
import Foundation

/// A session's conversation, condensed for the lead to read: prompts, replies, each tool run as one line with its
/// failures. Raw tool output stays out (the verifier looks at the real thing).
public enum SessionDigest {
    public static func text(_ log: ChatLog, limit: Int) -> String {
        var lines: [String] = []
        var run: [ChatTool] = []
        func flush() {
            guard !run.isEmpty else { return }
            let summary = ChatTimeline.summary(run)
            if !summary.isEmpty { lines.append("[\(summary)]") }
            for tool in run where tool.result?.failed == true {
                let first = tool.result?.output.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
                lines.append("✕ \(tool.title)\(first.isEmpty ? "" : ": \(clip(first, 200))")")
            }
            run = []
        }
        for entry in log.entries {
            switch entry.kind {
            case .prompt(let text, let images):
                flush()
                lines.append("You: \(clip(text, 600))\(images.isEmpty ? "" : " [\(images.count) image(s)]")")
            case .steered(let text, let fromLead):
                flush()
                lines.append("\(fromLead ? "Another agent" : "You") (while it worked): \(clip(text, 600))")
            case .reply(let text):
                flush()
                lines.append("Agent: \(clip(text, 1500))")
            case .tool(let tool):
                run.append(tool)
            }
        }
        flush()
        // What the lead reads leaves the session's secrets out (a token pasted into a prompt, printed by a tool).
        var text = Redaction.secrets(in: lines.joined(separator: "\n"))
        if text.count > limit {
            let marker = "[earlier part left out]\n"
            text = marker + String(text.suffix(limit - marker.count))
        }
        return text
    }

    static func clip(_ text: String, _ count: Int) -> String {
        let flat = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return flat.count > count ? String(flat.prefix(count)) + "…" : flat
    }
}

/// One request to the session host from a process other than the app (the lead's tool server): connect, say
/// hello, ask, wait for the answer.
public enum HostCall {
    public struct Failure: Error, CustomStringConvertible {
        public var description: String
        public init(description: String) { self.description = description }
    }

    /// The host's sessions (from its welcome).
    public static func sessions(socket: String = VibePaths.hostSocket.path, appKey: SymmetricKey? = HostConnection.appKey,
                                timeout: TimeInterval = 5) throws -> [HostSession] {
        try exchange(nil, socket: socket, timeout: timeout, appKey: appKey).sessions
    }

    /// Every project's live team sessions, counted (see `HostRequest.census`); nil from a host older than that, which
    /// doesn't count them. Throws when the host can't be asked or refuses.
    public static func census(socket: String = VibePaths.hostSocket.path, appKey: SymmetricKey? = HostConnection.appKey,
                              timeout: TimeInterval = 5) throws -> [HostCensus]? {
        let answer = try exchange(.census, socket: socket, timeout: timeout, requires: HostProtocol.Capability.census, appKey: appKey)
        guard answer.capable else { return nil }
        switch answer.reply {
        case .census(let counts)?: return counts
        case .error(let message)?: throw Failure(description: message)
        default: throw Failure(description: "The session host answered something else.")
        }
    }

    /// Sends `request` and returns the host's reply to it.
    /// `connectorWait`: through a connector, how long to wait for the host's answer to its byte, in place of half
    /// `timeout` (see `patience`): a caller whose own worst case must stay what it was.
    public static func request(_ request: HostRequest, socket: String = VibePaths.hostSocket.path,
                               appKey: SymmetricKey? = HostConnection.appKey, timeout: TimeInterval = 10,
                               connectorWait: TimeInterval? = nil) throws -> HostEvent {
        guard let reply = try exchange(request, socket: socket, timeout: timeout, connectorWait: connectorWait, appKey: appKey).reply else {
            throw Failure(description: "The session host didn't answer.")
        }
        return reply
    }

    /// How long `vault` waits for a round trip by default (`LeadVault.standard`'s calls but a look). The hook sets its
    /// own (`hookTimeout`).
    nonisolated(unsafe) public static var vaultTimeout: TimeInterval = 5

    /// How long a look at the agents' config waits (`isLook`): the host hashes every watched file for it, one look at a
    /// time (`LookGate`: one asked meanwhile waits for the running one, then shares the next), so it takes what the
    /// files and the machine make it, where `vaultTimeout` is a round trip's. Its callers are a lead's gates (merge,
    /// start_worker, an audit's finders) and a branch run's end, each inside a tool call that runs for minutes and says
    /// how it goes (`ToolProgress`): a look that gave up at 5 s refused the merge or the start for nothing (2026-11-30, the
    /// server check: "the session host couldn't say whether the agents' config is as sealed (… didn't answer in time)",
    /// NodeAcceptanceTests A15 and BranchCodeHostTests' hook merge on a 5-minute load of 28). Still bounded: a host
    /// that never answers ends the look at this, and the gate refuses as before. The hook sets it to its 1 s as well
    /// (`waitAsTheHook`).
    nonisolated(unsafe) public static var lookTimeout: TimeInterval = 30

    /// The hook's wait, for every vault call it makes, a look's too: it runs on every event of every session, and the
    /// agent waits on it.
    public static let hookTimeout: TimeInterval = 1

    /// Every vault call of this process waits `hookTimeout` at most (the hook's, at its start).
    public static func waitAsTheHook() {
        vaultTimeout = hookTimeout
        lookTimeout = hookTimeout
    }

    /// Whether `request` has the host look at the agents' config (`LeadVault.checkConfig`'s check, a branch run's end,
    /// the app's own writes sealed): what `LeadVault.Book` hashes before it answers.
    public static func isLook(_ request: LeadVault.Request) -> Bool { request.isLook }

    /// How long `request` waits for the host's answer: `look` for a look (never less than `roundTrip`), else
    /// `roundTrip` (by default `lookTimeout` and `vaultTimeout`).
    public static func vaultTimeout(for request: LeadVault.Request, roundTrip: TimeInterval = HostCall.vaultTimeout,
                                    look: TimeInterval = HostCall.lookTimeout) -> TimeInterval {
        isLook(request) ? max(roundTrip, look) : roundTrip
    }

    /// Asks the host's lead vault. Throws only when the host can't be asked; one that doesn't know the request (older
    /// than the app) refuses it. `timeout`: nil, `vaultTimeout(for:)` as the timeouts are then (a look's, a round trip's).
    /// `peer`: the host's process judged before anything is sent (`HostConnection`'s): the errand filer's check that the
    /// host it asks is its own ancestor (`ErrandFiling.hostCheck`).
    public static func vault(_ request: LeadVault.Request, socket: String = VibePaths.hostSocket.path,
                             timeout: TimeInterval? = nil, peer: ((pid_t?) -> String?)? = nil) throws -> LeadVault.Reply {
        let timeout = timeout ?? vaultTimeout(for: request)
        guard let answer = try exchange(.vault(request), socket: socket, timeout: timeout, peer: peer).reply else {
            throw Failure(description: "The session host didn't answer.")
        }
        switch answer {
        case .vault(let reply): return reply
        case .error(let message): return .refused(message)
        default: return .refused("The session host answered something else.")
        }
    }

    /// Sends a request the host doesn't answer (`input`, `resize`). Input returns once the host has read it: a
    /// request it does answer follows on the same connection, and the host reads them in order (closing right after
    /// writing would lose what's still in the socket's buffer, over ~8 KB).
    public static func send(_ request: HostRequest, socket: String = VibePaths.hostSocket.path,
                            appKey: SymmetricKey? = HostConnection.appKey, timeout: TimeInterval = 5) throws {
        if case .input(let id, _, _) = request {
            let answer = try exchange(request, then: .screen(id: id), socket: socket, timeout: timeout, appKey: appKey)
            // A host answers input only to refuse it (its buffer for that program is full).
            if let refusal = answer.refusal { throw Failure(description: refusal) }
            guard answer.reply != nil else { throw Failure(description: "The session host didn't take the input.") }
            return
        }
        _ = try exchange(request, socket: socket, timeout: timeout, expectsReply: false, appKey: appKey)
    }

    /// Writes these into the session as one unit (see `HostRequest.inputUnit`): a message's text and its Enter, with
    /// nothing anyone else types into the session in between. Throws when they didn't all go in. A host from before
    /// units gets them one by one as plain input, each `delay` after the one before, as before.
    public static func type(_ writes: [HostInput.Write], into id: UUID, socket: String = VibePaths.hostSocket.path,
                            appKey: SymmetricKey? = HostConnection.appKey,
                            timeout: TimeInterval = 40) throws {
        guard !writes.isEmpty else { return }
        // Long enough to wait behind another client's unit (a held one waits 10 s at most for its next part).
        let answer = try exchange(.inputUnit(id: id, writes: writes, more: false), socket: socket, timeout: timeout,
                                  requires: HostProtocol.Capability.inputUnits, appKey: appKey)
        guard answer.capable else {
            for write in writes {
                if write.delay > 0 { usleep(useconds_t(write.delay * 1_000_000)) }
                try send(.input(id: id, bytes: Data(write.bytes), reply: false), socket: socket, appKey: appKey)
            }
            return
        }
        switch answer.reply {
        case .ok?: return
        case .error(let message)?: throw Failure(description: message)
        default: throw Failure(description: "The session host answered something else.")
        }
    }

    /// How long a call retries a connect the host refused (a burst filled its backlog), with backoff, before failing:
    /// at most half its timeout (the hook's is 1 s, and its agent waits on it). By a path only (see `patience`).
    public static let connectPatience: TimeInterval = 1

    /// How long a call with `timeout` waits for its connection; its reply then waits `timeout`, as it always has. By a
    /// path, `connectPatience` (at most half the timeout): a connect is the kernel's, refused only while the backlog is
    /// full. Through a connector registered for the path (Linux's app, a helper outside the box through the door, a
    /// scratch node's test stand-in), the connection is the host's answer to a byte, made on its one queue, which a
    /// loaded host or a handover (the old image's exec, the new one's start) holds for seconds: half the timeout, so a
    /// host that never answers still ends the call within it (2026-11-30, the server check: a census with 60 s gave up
    /// 1 s into a handover's new image, and the switch tests' calls after a switch, with "the session host didn't
    /// answer its connector"). The hook's 1 s call waits 0.5 s either way.
    static func patience(timeout: TimeInterval, viaConnector: Bool) -> TimeInterval {
        viaConnector ? timeout / 2 : min(connectPatience, timeout / 2)
    }

    /// `value` seconds as an error says them: whole, or to a tenth.
    static func seconds(_ value: TimeInterval) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    /// What a call that gave up says: at which step (`step`: the host's welcome never came, the request not sent, or no
    /// answer to it) and how long it waited of how long it allows, e.g. "(no answer to the request after 30.0 s of 30 s)".
    static func timedOut(step: String, waited: TimeInterval, allowed: TimeInterval) -> String {
        "The session host didn't answer in time (\(step) after \(String(format: "%.1f", waited)) s of \(seconds(allowed)) s)."
    }

    /// The same, by whether the host's welcome came (main's two steps).
    static func timedOut(welcomed: Bool, waited: TimeInterval, allowed: TimeInterval) -> String {
        timedOut(step: welcomed ? "no answer to the request" : "no welcome", waited: waited, allowed: allowed)
    }

    /// `requires`: a capability the request needs (see `HostProtocol.Capability`); a host whose welcome doesn't list it
    /// isn't sent the request, and `capable` is false.
    private static func exchange(_ request: HostRequest?, then follow: HostRequest? = nil, socket: String, timeout: TimeInterval,
                                 connectorWait: TimeInterval? = nil,
                                 expectsReply: Bool = true, requires: String? = nil, appKey: SymmetricKey? = HostConnection.appKey,
                                 peer: ((pid_t?) -> String?)? = nil) throws
        -> (sessions: [HostSession], reply: HostEvent?, refusal: String?, capable: Bool) {
        let queue = DispatchQueue(label: "vibeswitcher.host-call")
        let viaConnector = HostConnection.connector(for: socket) != nil
        let patience = viaConnector ? (connectorWait ?? Self.patience(timeout: timeout, viaConnector: true))
            : Self.patience(timeout: timeout, viaConnector: false)
        let done = DispatchSemaphore(value: 0)
        var sessions: [HostSession]?
        var reply: HostEvent?
        var refusal: String?
        var requestSeq: Int?
        var waitingFor: Int?
        var closed = false
        var capable = true
        var unsent: Error?
        // Made on `queue`, with its handlers, in one go: what the reader hands over (the host's challenge, an end) comes
        // after them, never to a connection with none yet, nor while they're being set.
        let connection = try queue.sync { () throws -> HostConnection in
            let connection = try HostConnection(path: socket, queue: queue, appKey: appKey, patience: patience, peer: peer)
            connection.onClose = {
                closed = true
                done.signal()
            }
            connection.onEvent = { envelope in
                if case .welcome(_, _, let list, let capabilities, _, _) = envelope.event, sessions == nil {
                    sessions = list
                    if let requires, !(capabilities ?? []).contains(requires) {
                        capable = false
                        done.signal()
                    } else if let request {
                        // It didn't go out (too large for a frame): nothing that follows may be taken as its receipt.
                        do {
                            waitingFor = try connection.send(request)
                        } catch {
                            unsent = error
                            done.signal()
                            return
                        }
                        requestSeq = waitingFor
                        // Its answer is the follow-up's: it comes once the host has read both.
                        if let follow { waitingFor = try? connection.send(follow) }
                        // Nothing comes back for it: give the write a moment to leave, then we're done.
                        else if !expectsReply { queue.asyncAfter(deadline: .now() + 0.05) { done.signal() } }
                    } else {
                        done.signal()
                    }
                } else if follow != nil, envelope.replyTo == requestSeq, case .error(let message) = envelope.event {
                    refusal = message
                } else if let waitingFor, envelope.replyTo == waitingFor {
                    reply = envelope.event
                    done.signal()
                }
            }
            return connection
        }
        defer { queue.sync { connection.close() } }
        try queue.sync { _ = try connection.send(.hello(protocolVersion: HostProtocol.version, app: "vibeswitcher-mcp")) }
        let asked = Platform.Clock.steadyDate()
        guard done.wait(timeout: .now() + timeout) == .success else {
            // Which step it was still at, and after how long: a run's log then says whether the host was slow to welcome
            // (its queue held) or to answer the request itself.
            let step = queue.sync { sessions == nil ? "no welcome" : request == nil || requestSeq == nil ? "the request not sent" : "no answer to the request" }
            throw Failure(description: Self.timedOut(step: step, waited: Platform.Clock.steadyDate().timeIntervalSince(asked), allowed: timeout))
        }
        if let unsent = queue.sync(execute: { unsent }) { throw Failure(description: "\(unsent)") }
        return try queue.sync {
            // A host that drops the connection (handing over to a new build, stopping: its clients' fds don't go
            // with it) has no sessions to tell and answered nothing: never "no sessions".
            guard let sessions else {
                throw Failure(description: "The session host closed the connection before its welcome (it may be restarting).")
            }
            if closed, capable, request != nil, expectsReply, reply == nil, refusal == nil {
                throw Failure(description: "The session host closed the connection before answering (it may be restarting).")
            }
            return (sessions, reply, refusal, capable)
        }
    }
}
