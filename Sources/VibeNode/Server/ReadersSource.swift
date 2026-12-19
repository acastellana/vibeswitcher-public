import Foundation
import VibeCore

/// What the node knows of the reads from the user's other devices, as the endpoint that serves them says it (the
/// two-node design's "Reads with no terminal"; the seamless design's part 2): what `readers.state` tells the loopback
/// page's panel, This node › Reading from your devices.
public struct ReadersState: Equatable, Sendable {
    /// Whether the user's other devices read this node's page, or why they don't.
    public enum Reads: Equatable, Sendable {
        case on
        /// Never set up: no endpoint, no trust file.
        case notSetUp
        /// Turned off (the trust file's `reads off`, or the turned-off hint's): reopening is root's.
        case off
        /// An account is Tailscale's operator, so it could change what Tailscale serves (C13): its name (empty: not known).
        case operatorSet(String)
        /// Tailscale's serve entry isn't exactly the setup's.
        case notExact
        /// The origin's custody is in doubt.
        case custody
        /// The origin once served something that wasn't the node's: retired for good, the setup moves to a new port.
        case retired
        /// The endpoint's control protocol isn't this node's: it needs updating.
        case needsUpdate
    }

    /// One of the user's devices, by Tailscale's stable id.
    public struct Device: Equatable, Sendable {
        public var id: String
        public var name: String?
        public var system: String?
        public init(id: String, name: String?, system: String?) {
            self.id = id
            self.name = name
            self.system = system
        }
    }

    public var reads: Reads
    /// The trust file's generation as the endpoint read it: what the helper's lines start from (`--from`); nil when it
    /// read none, and then no helper line is shown.
    public var generation: UInt64?
    /// The devices reading now.
    public var reading: [Device]
    /// The devices closed: stopped from the page, or blocked in the trust file.
    public var closed: [Device]
    /// The line to run that the endpoint names for this state (the setup line for `notSetUp` and `retired`, its update
    /// line for `needsUpdate`); nil: none.
    public var line: String?

    public init(reads: Reads, generation: UInt64? = nil, reading: [Device] = [], closed: [Device] = [], line: String? = nil) {
        self.reads = reads
        self.generation = generation
        self.reading = reading
        self.closed = closed
        self.line = line
    }
}

/// Why a closing wasn't done, in words for the user.
public struct ReadersRefusal: Error, Equatable, Sendable {
    public var why: String
    public init(_ why: String) { self.why = why }
}

/// The seam between the node's requests and what serves the user's other devices (the endpoint, over its control
/// socket: the adapter comes with the durable grant's slice; a test's fake until then). The node reads the state
/// through it and asks closings through it; there is no reopening here: that is root's helper's alone.
/// Both calls may block (a socket's round trip): the requests call them off their queue.
public protocol ReadersSource: Sendable {
    /// The state now.
    func state() -> ReadersState
    /// Stop reading from this device (`device`, its stable id) or Turn off (nil), at once; nil when done.
    func close(device: String?) -> ReadersRefusal?
}

/// This node › Reading from your devices: what the two kinds answer, from the switch (`Gate`) and the seam.
public enum Readers {
    /// Whether this node has the feature at all.
    public enum Gate: Equatable, Sendable {
        /// A Mac node: not available yet (the seamless design's I2).
        case mac
        /// The kill switch is off (`SeamlessReads.usersNode`): as a node without the feature.
        case off
        case on
    }

    /// This build's gate on this system.
    public static func gate(usersNode: Bool = SeamlessReads.usersNode, linux: Bool = SeamlessReads.systemAllows) -> Gate {
        !linux ? .mac : usersNode ? .on : .off
    }

    public static let macWords = "Reading from your other devices isn't available on a Mac node yet."
    public static let offWords = "reading from your other devices isn't set up on this node: nothing was closed"

    /// Root's helper, the one program that changes a Linux node's trust file (the two-node design's "The root helper").
    public static let helper = "/usr/local/libexec/vibeswitcher-trust"
    /// Read again's line: reads back on, from the trust file's generation.
    public static func readAgain(from generation: UInt64) -> String { "sudo -k \(helper) --reads on --from \(generation)" }
    /// Unblock's line for one device; nil unless `device` is a stable id.
    public static func unblock(_ device: String, from generation: UInt64) -> String? {
        isStableID(device) ? "sudo -k \(helper) --unblock \(device) --from \(generation)" : nil
    }
    /// The line that clears Tailscale's operator (the seamless design's C13 words).
    public static let clearOperator = "sudo /usr/bin/tailscale set --operator="

    /// A Tailscale stable id as the trust file takes one: 4 to 40 ASCII letters and digits.
    public static func isStableID(_ text: String) -> Bool {
        (4...40).contains(text.utf8.count) && text.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
    }

    /// A MagicDNS name: lowercase labels of `a-z`, `0-9` and `-` (1 to 63, not starting or ending with `-`), at least
    /// three of them, ending `.ts.net`, 253 bytes at most.
    static func isName(_ text: String) -> Bool {
        guard text.utf8.count <= 253, text.hasSuffix(".ts.net") else { return false }
        let labels = text.utf8.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        return labels.count >= 3 && labels.allSatisfy { label in
            (1...63).contains(label.count) && label.first != UInt8(ascii: "-") && label.last != UInt8(ascii: "-")
                && label.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || $0 == UInt8(ascii: "-") }
        }
    }

    /// A line the page may show to be pasted: one line of printable ASCII, 2000 bytes at most; nil otherwise.
    static func shownLine(_ line: String?) -> String? {
        guard let line, (1...2000).contains(line.utf8.count), line.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
        return line
    }

    /// A device as the page is told it: nil unless its id is a stable id; a name that isn't a MagicDNS name and a
    /// system that isn't lowercase letters and digits are left out.
    static func device(_ device: ReadersState.Device, line: String?) -> WireKinds.ReadersState.Device? {
        guard isStableID(device.id) else { return nil }
        let system = device.system.flatMap { name in
            (1...16).contains(name.utf8.count) && name.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) } ? name : nil
        }
        return .init(id: device.id, name: device.name.flatMap { isName($0) ? $0 : nil }, system: system, line: line)
    }

    /// `readers.state`'s answer. A Mac node says so; with the switch off, or no endpoint behind the seam, "not set up"
    /// and nothing else (the seam isn't asked).
    public static func state(gate: Gate, source: (any ReadersSource)?) -> WireKinds.ReadersState.Result {
        switch gate {
        case .mac: return .init(state: "mac")
        case .off: return .init(state: "not-set-up")
        case .on: break
        }
        guard let source else { return .init(state: "not-set-up") }
        let now = source.state()
        let closed = now.closed.compactMap { one in device(one, line: now.generation.flatMap { unblock(one.id, from: $0) }) }
        var result: WireKinds.ReadersState.Result
        switch now.reads {
        case .on:
            result = .init(state: "on", readers: now.reading.compactMap { device($0, line: nil) })
        case .notSetUp: result = .init(state: "not-set-up", line: shownLine(now.line))
        case .off: result = .init(state: "off", line: now.generation.map(readAgain(from:)))
        // An operator the endpoint gave no name for: the page says an account is, naming none.
        case .operatorSet(let name): result = .init(state: "operator", operator: name.isEmpty ? nil : ConfigSeal.inert(name, limit: 64), line: clearOperator)
        case .notExact: result = .init(state: "not-exact")
        case .custody: result = .init(state: "custody")
        case .retired: result = .init(state: "retired", line: shownLine(now.line))
        case .needsUpdate: result = .init(state: "needs-update", line: shownLine(now.line))
        }
        // The devices closed are told whenever reads are set up at all: each Unblock line is the helper's.
        if !closed.isEmpty, now.reads != .notSetUp { result.closed = closed }
        return result
    }

    /// `readers.close`: exactly one device by its stable id, or `all: true`; asked of the seam, whose refusal is the
    /// reply's. On a Mac node or with the switch off nothing is asked.
    public static func close(_ args: WireKinds.ReadersClose.Args, gate: Gate, source: (any ReadersSource)?) -> WireTaken<WireKinds.ReadersClose.Result> {
        let device: String?
        switch (args.device, args.all) {
        case (let id?, nil):
            guard isStableID(id) else { return .failure(.init(.badArgs, "readers.close's device is a Tailscale stable id (4 to 40 letters and digits)")) }
            device = id
        case (nil, true?): device = nil
        default: return .failure(.init(.badArgs, "readers.close takes one of device (a stable id) or all (true)"))
        }
        switch gate {
        case .mac: return .failure(.init(.unsupported, macWords))
        case .off: return .failure(.init(.off, offWords))
        case .on: break
        }
        guard let source else { return .failure(.init(.off, offWords)) }
        if let refusal = source.close(device: device) { return .failure(.init(.refused, ConfigSeal.inert(refusal.why, limit: 300))) }
        return .success(.init(closed: device == nil ? "all" : "device", device: device))
    }
}
