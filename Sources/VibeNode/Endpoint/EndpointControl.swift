import Foundation
import VibeCore

/// What crosses between linuxhost's node and its endpoint (the two-node design, "How the user's node talks to it, and
/// what crosses"): newline-delimited JSON on `control.sock`, each message at most 64 KiB and in one spelling, an
/// unknown kind closing the connection. From the node: `hello`, `own.summary`, `reads.close`, `reload`. From the
/// endpoint: `hello` (or the mismatch, with the line to run), `peer.summary`, `peer.state`, and `readers.state` (T3a's
/// addition to the design's table, version 2: whether reads are on and why not, the devices closed, the devices reading),
/// `relay.wanted` (an admitted reader's `/ws`: its device's stable id and a one-use relay id the node names on
/// `relay.sock`) and `revoke` (informational: the endpoint has already closed that relay's browser side), version 3.
/// Version 4 (several pinned peers on one endpoint, a hub's): one `peer.state` per pinned peer, each naming every pinned
/// stable id (`pinned`), and `peer.summary` naming the stable id of the peer it came from; a node keeps each under that
/// id only. A spoke's endpoint (`EndpointDial`) adds `origin` to the state of the hub it dials, last; a hub's states have
/// none, and are the bytes they were.
/// Never across: the node key, the listener, any network-facing connection, the hint file, the link's socket, any
/// signature. A relayed reader's frames cross `relay.sock`, never this socket.
///
/// `relay.sock`: one relayed WebSocket per connection, the node dialling (masked frames, as a link's dialer): its first
/// message names the relay (`relayNaming`), then the reader's messages both ways, text only, a browser's at most 64 KiB
/// (the listener's) and the node's at most `NodeWire.maxLine`.
public enum EndpointControl {
    public static let mostBytes = 64 * 1024

    /// A relay's id: 32 lowercase hex digits (16 random bytes), made by the endpoint for one admitted `/ws`.
    public static func isRelayID(_ text: String) -> Bool {
        text.utf8.count == 32 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// A new relay id.
    static func relayID() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
    }

    /// The first message on a `relay.sock` connection: the relay it is.
    public static func relayNaming(_ relay: String) -> String { #"{"kind":"relay","relay":"\#(relay)"}"# }

    /// The relay id `text` names, nil unless it is exactly `relayNaming` of one.
    public static func relayNamed(_ text: String) -> String? {
        let head = #"{"kind":"relay","relay":""#
        guard text.utf8.count == head.utf8.count + 32 + 2, text.hasPrefix(head), text.hasSuffix(#""}"#) else { return nil }
        let id = String(text.dropFirst(head.count).dropLast(2))
        guard isRelayID(id), relayNaming(id) == text else { return nil }
        return id
    }

    /// What a node whose control protocol isn't the endpoint's is told.
    public static let mismatchWords = "the endpoint needs updating: run `sudo -k /usr/local/libexec/vibeswitcher-endpoint-update <commit>` on this computer, with the commit `vibeswitcher nodes build-commit` prints on the Mac"

    /// A message from the node.
    public enum FromNode: Equatable, Sendable {
        case hello(version: Int)
        /// Linuxhost's own summary, masked by the node; the endpoint re-validates the closed schema and caps.
        case ownSummary(Data)
        /// Turn off (`device` nil) or Stop reading from this device. There is no reopen message.
        case readsClose(device: String?)
        case reload

        public var line: Data {
            switch self {
            case .hello(let version): return Data(#"{"kind":"hello","version":\#(version)}"#.utf8)
            case .ownSummary(let summary): return Data(#"{"kind":"own.summary","summary":"#.utf8) + summary + Data("}".utf8)
            case .readsClose(let device?): return Data(#"{"kind":"reads.close","device":"\#(device)"}"#.utf8)
            case .readsClose(nil): return Data(#"{"kind":"reads.close","all":true}"#.utf8)
            case .reload: return Data(#"{"kind":"reload"}"#.utf8)
            }
        }

        /// The message `line` is, nil unless it is exactly one this build writes.
        public init?(line: Data) {
            guard line.count <= mostBytes else { return nil }
            if let summary = EndpointControl.embedded(line, kind: "own.summary") {
                self = .ownSummary(summary)
                return
            }
            guard line.count <= 256, let fields = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let kind = fields["kind"] as? String else { return nil }
            let message: FromNode
            switch kind {
            case "hello":
                guard let version = fields["version"] as? Int, (0...1_000_000).contains(version) else { return nil }
                message = .hello(version: version)
            case "reads.close":
                if let device = fields["device"] as? String, TrustFile.isStableID(device) { message = .readsClose(device: device) }
                else if fields["all"] as? Bool == true { message = .readsClose(device: nil) }
                else { return nil }
            case "reload": message = .reload
            default: return nil
            }
            guard message.line == line else { return nil }
            self = message
        }
    }

    /// One pinned peer's link as the endpoint sees it: what the node's card of that peer says. The endpoint sends one
    /// for each pinned peer, in the trust file's order, or one with no peer when none is pinned.
    public struct PeerState: Equatable, Sendable {
        /// The trust file's generation the endpoint has read (0: none it could read): "removal durable" is the helper's
        /// word; this is what the endpoint runs under.
        public var generation: UInt64
        /// The pinned peer's stable id and name (empty: no peer is pinned; its card is purged).
        public var peer: String
        public var name: String
        public var reachable: Bool
        /// Since when (seconds since 1970): linked since, or unreachable (the link closed) since.
        public var since: Int
        /// The last summary was refused.
        public var refused: Bool
        /// Every peer pinned under `generation`, by stable id, each once, at most `TrustFile.mostPeers`: `peer` among
        /// them (empty with no peer). The node's cards of any other id go.
        public var pinned: [String]
        /// The https origin of the hub this endpoint dials (`NodeLinks.origin` of `name`): the node's card gets its Open
        /// link from it. Only a spoke's endpoint gives one, and only for the one peer it dials.
        public var origin: String?

        /// `pinned` nil: `peer` alone (none with no peer).
        public init(generation: UInt64, peer: String, name: String, reachable: Bool, since: Int, refused: Bool, pinned: [String]? = nil,
                    origin: String? = nil) {
            self.generation = generation
            self.peer = peer
            self.name = name
            self.reachable = reachable
            self.since = since
            self.refused = refused
            self.pinned = pinned ?? (peer.isEmpty ? [] : [peer])
            self.origin = origin
        }

        /// Whether `pinned` is a list a state carries: stable ids, each once, at most `TrustFile.mostPeers`, holding
        /// `peer` (and empty with none); and any `origin` the one pinned peer's own name with a port, nothing else.
        var isConsistent: Bool {
            isOriginConsistent && pinned.count <= TrustFile.mostPeers && Set(pinned).count == pinned.count && pinned.allSatisfy(TrustFile.isStableID)
                && (peer.isEmpty ? pinned.isEmpty : pinned.contains(peer))
        }

        private var isOriginConsistent: Bool {
            guard let origin else { return true }
            let port = origin.split(separator: ":").last.flatMap { UInt16($0) } ?? 0
            return !peer.isEmpty && pinned == [peer] && port > 0 && origin.utf8.elementsEqual(NodeLinks.origin(name: name, port: port).utf8)
        }
    }

    /// Who reads linuxhost's page from the user's other devices, as the endpoint admits them: what the loopback page's
    /// panel (This node › Reading from your devices) is drawn from. Sent after the greeting and whenever it changes.
    /// The node adds the lines to run (Read again, Unblock, the setup and update lines): none crosses here.
    public struct ReadersReport: Equatable, Sendable {
        /// Whether readers are admitted, or why not, in the words of the node's `readers.state`.
        public enum Reads: String, Equatable, Sendable, CaseIterable {
            case on
            /// No trust file the endpoint can read, or one of another Tailscale owner.
            case notSetUp = "not-set-up"
            /// `reads off` in the trust file, or Turn off (the hint).
            case off
            /// An account is Tailscale's operator (C13).
            case operatorSet = "operator"
            /// Tailscale's serve entry isn't exactly the endpoint's.
            case notExact = "not-exact"
            /// The origin's custody can't be established: the Serve record, or Tailscale's status, can't be read.
            case custody
            /// The origin is retired.
            case retired
        }

        /// A device reading now: its stable id, and its MagicDNS name when Tailscale gave one.
        public struct Device: Equatable, Sendable {
            public var id: String
            public var name: String?
            public init(id: String, name: String? = nil) {
                self.id = id
                self.name = name
            }
        }

        public var reads: Reads
        /// With `operatorSet`: the operator's account name, when it is one (letters, digits, `.`, `_`, `-`, 64 at most).
        public var operatorName: String?
        /// The trust file's generation the endpoint runs under (0: none).
        public var generation: UInt64
        /// The devices reading now, by stable id, each once.
        public var reading: [Device]
        /// The devices closed (a `block` line or the hint), by stable id, each once.
        public var closed: [String]

        public init(reads: Reads, operatorName: String? = nil, generation: UInt64, reading: [Device] = [], closed: [String] = []) {
            self.reads = reads
            self.operatorName = operatorName
            self.generation = generation
            self.reading = reading
            self.closed = closed
        }

        /// An operator's name as the report carries one.
        public static func isOperatorName(_ text: String) -> Bool {
            (1...64).contains(text.utf8.count)
                && text.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 0x2E || $0 == 0x5F || $0 == 0x2D }
        }

        /// The most a report's line holds: 26 readers and 128 closed devices fit well within.
        public static let mostBytes = 16 * 1024
    }

    /// A message from the endpoint.
    public enum FromEndpoint: Equatable, Sendable {
        case hello(version: Int)
        case mismatch(version: Int)
        /// A pinned peer's summary, under its stable id, strictly decoded and capped by the endpoint; the node applies
        /// its own masks.
        case peerSummary(peer: String, Data)
        case peerState(PeerState)
        case readersState(ReadersReport)
        /// An admitted reader's `/ws` wants a relay stream: its device's stable id, and the one-use relay id to name.
        case relayWanted(device: String, relay: String)
        /// Informational: the endpoint has closed this relay's browser side (a block, reads off, a changed owner).
        case revoke(relay: String)

        public var line: Data {
            switch self {
            case .hello(let version): return Data(#"{"kind":"hello","version":\#(version)}"#.utf8)
            case .mismatch(let version): return Data(#"{"kind":"mismatch","version":\#(version)}"#.utf8)
            case .peerSummary(let peer, let summary): return Data(#"{"kind":"peer.summary","peer":"\#(peer)","summary":"#.utf8) + summary + Data("}".utf8)
            case .peerState(let state):
                let pinned = state.pinned.map { #""\#($0)""# }.joined(separator: ",")
                let origin = state.origin.map { #","origin":"\#($0)""# } ?? ""
                return Data(#"{"kind":"peer.state","generation":\#(state.generation),"peer":"\#(state.peer)","name":"\#(state.name)","reachable":\#(state.reachable),"since":\#(state.since),"refused":\#(state.refused),"pinned":[\#(pinned)]\#(origin)}"#.utf8)
            case .readersState(let report):
                // Every text is checked before it is written: a name that isn't one is left out, so the line is always JSON.
                let reading = report.reading.filter { TrustFile.isStableID($0.id) }.map { device -> String in
                    if let name = device.name, TrustFile.isName(name) { return #"{"id":"\#(device.id)","name":"\#(name)"}"# }
                    return #"{"id":"\#(device.id)"}"#
                }
                let closed = report.closed.filter(TrustFile.isStableID).map { #"{"id":"\#($0)"}"# }
                let named = report.reads == .operatorSet ? report.operatorName.flatMap { ReadersReport.isOperatorName($0) ? #","operator":"\#($0)""# : nil } ?? "" : ""
                return Data(#"{"kind":"readers.state","reads":"\#(report.reads.rawValue)"\#(named),"generation":\#(report.generation),"reading":[\#(reading.joined(separator: ","))],"closed":[\#(closed.joined(separator: ","))]}"#.utf8)
            case .relayWanted(let device, let relay): return Data(#"{"kind":"relay.wanted","device":"\#(device)","relay":"\#(relay)"}"#.utf8)
            case .revoke(let relay): return Data(#"{"kind":"revoke","relay":"\#(relay)"}"#.utf8)
            }
        }

        public init?(line: Data) {
            guard line.count <= mostBytes else { return nil }
            if let (peer, summary) = EndpointControl.peerSummary(line) {
                self = .peerSummary(peer: peer, summary)
                return
            }
            if let report = EndpointControl.readersReport(line) {
                self = .readersState(report)
                return
            }
            guard line.count <= 1024, let fields = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let kind = fields["kind"] as? String else { return nil }
            let message: FromEndpoint
            switch kind {
            case "hello", "mismatch":
                guard let version = fields["version"] as? Int, (0...1_000_000).contains(version) else { return nil }
                message = kind == "hello" ? .hello(version: version) : .mismatch(version: version)
            case "peer.state":
                guard let generation = (fields["generation"] as? NSNumber)?.uint64Value, let peer = fields["peer"] as? String,
                      let name = fields["name"] as? String, peer.isEmpty ? name.isEmpty : TrustFile.isStableID(peer) && TrustFile.isName(name),
                      let reachable = fields["reachable"] as? Bool, let since = fields["since"] as? Int, since >= 0,
                      let refused = fields["refused"] as? Bool, let pinned = fields["pinned"] as? [String] else { return nil }
                let state = PeerState(generation: generation, peer: peer, name: name, reachable: reachable, since: since, refused: refused, pinned: pinned,
                                      origin: fields["origin"] as? String)
                guard state.isConsistent else { return nil }
                message = .peerState(state)
            case "relay.wanted":
                guard let device = fields["device"] as? String, TrustFile.isStableID(device), let relay = fields["relay"] as? String,
                      EndpointControl.isRelayID(relay) else { return nil }
                message = .relayWanted(device: device, relay: relay)
            case "revoke":
                guard let relay = fields["relay"] as? String, EndpointControl.isRelayID(relay) else { return nil }
                message = .revoke(relay: relay)
            default: return nil
            }
            guard message.line == line else { return nil }
            self = message
        }
    }

    /// The report `line` is, nil unless it is exactly a `readers.state` this build writes.
    static func readersReport(_ line: Data) -> ReadersReport? {
        let head = Data(#"{"kind":"readers.state","#.utf8)
        guard line.count <= ReadersReport.mostBytes, line.prefix(head.count) == head,
              let fields = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let reads = (fields["reads"] as? String).flatMap(ReadersReport.Reads.init(rawValue:)),
              let generation = (fields["generation"] as? NSNumber)?.uint64Value,
              let reading = fields["reading"] as? [[String: Any]], let closed = fields["closed"] as? [[String: Any]] else { return nil }
        var report = ReadersReport(reads: reads, operatorName: fields["operator"] as? String, generation: generation)
        for device in reading {
            guard let id = device["id"] as? String else { return nil }
            report.reading.append(.init(id: id, name: device["name"] as? String))
        }
        for device in closed {
            guard let id = device["id"] as? String else { return nil }
            report.closed.append(id)
        }
        // One spelling: what was read is what this build writes (so every id, name and operator is one).
        guard FromEndpoint.readersState(report).line == line else { return nil }
        return report
    }

    /// The stable id and the summary's bytes in `{"kind":"peer.summary","peer":"<id>","summary":<bytes>}`, nil when
    /// `line` isn't exactly that with a stable id.
    static func peerSummary(_ line: Data) -> (String, Data)? {
        let head = Data(#"{"kind":"peer.summary","peer":""#.utf8)
        guard line.prefix(head.count) == head else { return nil }
        let rest = line.dropFirst(head.count)
        guard let quote = rest.prefix(41).firstIndex(of: UInt8(ascii: "\"")) else { return nil }
        let peer = String(decoding: rest[..<quote], as: UTF8.self)
        guard TrustFile.isStableID(peer) else { return nil }
        let whole = Data(#"{"kind":"peer.summary","peer":"\#(peer)","summary":"#.utf8)
        guard line.count > whole.count + 1, line.prefix(whole.count) == whole, line.last == UInt8(ascii: "}") else { return nil }
        return (peer, Data(line.dropFirst(whole.count).dropLast()))
    }

    /// The summary's bytes in `{"kind":"<kind>","summary":<bytes>}`, nil when `line` isn't exactly that.
    static func embedded(_ line: Data, kind: String) -> Data? {
        let head = Data(#"{"kind":"\#(kind)","summary":"#.utf8)
        guard line.count > head.count + 1, line.prefix(head.count) == head, line.last == UInt8(ascii: "}") else { return nil }
        return line.dropFirst(head.count).dropLast()
    }

    /// Whole lines from a socket, each within `mostBytes`: nil at the stream's end, on an error, or on a line too long.
    final class Lines {
        private let fd: Int32
        private var buffer: [UInt8] = []

        init(fd: Int32) { self.fd = fd }

        /// The next line, without its newline. `idle`: how long one read may wait before `stopped` is asked again.
        /// When `deadline` is given (on `Platform.Clock.steadyDate()`), returns nil once reached.
        func next(stopped: () -> Bool, idle: TimeInterval = 1, deadline: Date? = nil) -> Data? {
            while true {
                if let end = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[..<end])
                    buffer.removeFirst(end + 1)
                    return line
                }
                guard buffer.count <= EndpointControl.mostBytes, !stopped() else { return nil }
                var wait = idle
                if let deadline {
                    let left = deadline.timeIntervalSince(Platform.Clock.steadyDate())
                    guard left > 0 else { return nil }
                    wait = min(wait, left)
                }
                guard let bytes = SocketIO.read(fd, upTo: 64 * 1024, within: wait) else {
                    if stopped() { return nil }
                    if let deadline, Platform.Clock.steadyDate() >= deadline { return nil }
                    // A timeout: nothing came yet. An error ends in an empty read at the next turn.
                    var watched = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    if poll(&watched, 1, 0) < 0 { return nil }
                    if watched.revents & Int16(POLLNVAL | POLLERR) != 0 { return nil }
                    continue
                }
                guard !bytes.isEmpty else { return nil }
                buffer.append(contentsOf: bytes)
            }
        }
    }
}
