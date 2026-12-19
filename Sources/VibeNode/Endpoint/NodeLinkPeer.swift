import Foundation
import VibeCore

/// The link's limits (the two-node design, "The link").
public enum NodeLinkRules {
    /// From the upgrade to `ready`.
    public static let handshakeSeconds: TimeInterval = 10
    /// A `ping` when nothing else was sent for this long.
    public static let pingEvery: TimeInterval = 15
    /// No frame for this long: the link is down.
    public static let silenceSeconds: TimeInterval = 45
    /// A sender's summaries: one a second at most.
    public static let summaryEvery: TimeInterval = 1
    /// A receiver closes on a second `ping` within this.
    public static let pingAtMostEvery: TimeInterval = 5
    /// A receiver closes on more summaries than this within one second.
    public static let summariesASecond = 2
}

/// Both ends' proofs (the two-node design, "Then both keys"): linuxhost sends `challenge`, the Mac `hello`, linuxhost its
/// `proof`, the Mac its own, linuxhost `ready`. Each end builds the transcript from its own checks (its own stable id
/// from `status`, the peer's from `whois` and the pin) and verifies the other's signature under the other's role and
/// the pinned key. A self key, a signature under the verifier's own role, a second `hello`, anything out of order, or
/// the deadline, ends it; nothing else is sent or taken before `ready`.
public enum NodeLinkHandshake {
    static func random(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    private static func message(_ transport: NodeLinkTransport, by deadline: Date) -> NodeLinkMessage? {
        let left = Steady.left(until: deadline)
        guard left > 0, case .frame(.text(let text)) = transport.receive(within: left) else { return nil }
        return NodeLinkMessage(text: text)
    }

    /// Linuxhost's side. `pinned`: the peer the trust file names for the stable id `whois` gave. `stillCurrent`: asked
    /// just before `ready` (the policy generation the admission started under still holds).
    public static func accept(over transport: NodeLinkTransport, key: NodeKey, origin: String, ownStableID: String, pinned: NodePin,
                              deadline: Date, stillCurrent: () -> Bool) -> Bool {
        let challenge = random(TwoNodeTranscript.challengeBytes)
        guard transport.send(.text(NodeLinkMessage.challenge(challenge).text)),
              case .hello(let spki, let theirs)? = message(transport, by: deadline),
              NodeKey.canonical(spki: spki), spki != key.spki, NodeKey.fingerprint(spki: spki) == pinned.fingerprint else { return false }
        let inputs = TwoNodeTranscript.Inputs(origin: origin, challengeLinux: challenge, challengeMac: theirs, macSPKI: spki, linuxSPKI: key.spki,
                                              macStableID: pinned.stableID, linuxStableID: ownStableID)
        guard let proof = TwoNodeTranscript.proof(by: .linux, inputs, key: key),
              transport.send(.text(NodeLinkMessage.proofLinux(spki: key.spki, signature: proof).text)),
              case .proofMac(let signature)? = message(transport, by: deadline),
              TwoNodeTranscript.verifies(signature, by: .mac, inputs), stillCurrent() else { return false }
        return transport.send(.text(NodeLinkMessage.ready.text))
    }

    /// The Mac's side. `spki` and `sign`: its node key (on the Mac, the checked host's; the key never leaves it).
    public static func dial(over transport: NodeLinkTransport, spki: Data, sign: (Data) -> Data?, origin: String, ownStableID: String,
                            pinned: NodePin, deadline: Date) -> Bool {
        guard case .challenge(let theirs)? = message(transport, by: deadline) else { return false }
        let challenge = random(TwoNodeTranscript.challengeBytes)
        guard transport.send(.text(NodeLinkMessage.hello(spki: spki, challenge: challenge).text)),
              case .proofLinux(let linux, let signature)? = message(transport, by: deadline),
              NodeKey.canonical(spki: linux), linux != spki, NodeKey.fingerprint(spki: linux) == pinned.fingerprint else { return false }
        let inputs = TwoNodeTranscript.Inputs(origin: origin, challengeLinux: theirs, challengeMac: challenge, macSPKI: spki, linuxSPKI: linux,
                                              macStableID: ownStableID, linuxStableID: pinned.stableID)
        guard TwoNodeTranscript.verifies(signature, by: .linux, inputs),
              let mine = sign(TwoNodeTranscript.signed(by: .mac, inputs)),
              transport.send(.text(NodeLinkMessage.proofMac(signature: mine).text)),
              case .ready? = message(transport, by: deadline) else { return false }
        return true
    }
}

/// An admitted link, either end's (principal `node.peer`): it carries `summary` and `ping` only, each checked before
/// anything is done with it. An invalid message closes it, as do a second `ping` within 5 s, more than two summaries a
/// second, a summary whose `seq` doesn't rise, or 45 s with no frame. Its own summaries go out one a second at most,
/// the newest only, with a `ping` when 15 s passed with nothing sent.
public final class NodeLinkSession: @unchecked Sendable {
    private let transport: NodeLinkTransport
    private let condition = NSCondition()
    private var pending: NodeSummary?
    private var ended = false

    public init(transport: NodeLinkTransport) { self.transport = transport }

    /// This end's summary now: sent when the link's pace allows, a newer one replacing it meanwhile. Its `seq` is the
    /// link's own.
    public func offer(_ summary: NodeSummary) {
        condition.lock()
        pending = summary
        condition.signal()
        condition.unlock()
    }

    public func close() {
        condition.lock()
        ended = true
        condition.broadcast()
        condition.unlock()
        transport.close()
    }

    /// Runs the link on this thread until it ends. `onSummary`: the other end's summary, taken whole, or refused (the
    /// link then ends).
    public func run(onSummary: (Result<NodeSummary, NodeSummary.Refused>) -> Void) {
        let sender = Thread { [self] in send() }
        sender.name = "node-link-send"
        sender.start()
        defer { close() }
        var lastPing: Date?
        var summaries: [Date] = []
        var lastSeq = 0
        while true {
            guard case .frame(let frame) = transport.receive(within: NodeLinkRules.silenceSeconds) else { return }
            let now = Steady.now()
            switch frame {
            case .text(let text):
                guard NodeLinkMessage(text: text) == .ping else { return }
                if let lastPing, now.timeIntervalSince(lastPing) < NodeLinkRules.pingAtMostEvery { return }
                lastPing = now
            case .binary(let data):
                summaries = summaries.filter { now.timeIntervalSince($0) < 1 } + [now]
                guard summaries.count <= NodeLinkRules.summariesASecond else { return }
                switch NodeSummary.decode(data) {
                case .success(let summary) where summary.seq > lastSeq:
                    lastSeq = summary.seq
                    onSummary(.success(summary))
                default:
                    onSummary(.failure(NodeSummary.Refused()))
                    return
                }
            }
        }
    }

    private func send() {
        var seq = 0
        var lastSummary = Steady.now().addingTimeInterval(-NodeLinkRules.summaryEvery)
        var lastFrame = Steady.now()
        while true {
            condition.lock()
            while !ended {
                let now = Steady.now()
                if pending != nil, now.timeIntervalSince(lastSummary) >= NodeLinkRules.summaryEvery { break }
                if now.timeIntervalSince(lastFrame) >= NodeLinkRules.pingEvery { break }
                var wake = lastFrame.addingTimeInterval(NodeLinkRules.pingEvery)
                if pending != nil { wake = min(wake, lastSummary.addingTimeInterval(NodeLinkRules.summaryEvery)) }
                Steady.wait(condition, seconds: Steady.left(until: wake))
            }
            if ended { condition.unlock(); return }
            var frame = NodeLinkFrame.text(NodeLinkMessage.ping.text)
            if var summary = pending, Steady.now().timeIntervalSince(lastSummary) >= NodeLinkRules.summaryEvery {
                pending = nil
                seq += 1
                summary.seq = seq
                frame = .binary(summary.encoded)
                lastSummary = Steady.now()
            }
            condition.unlock()
            lastFrame = Steady.now()
            guard transport.send(frame) else { close(); return }
        }
    }
}
