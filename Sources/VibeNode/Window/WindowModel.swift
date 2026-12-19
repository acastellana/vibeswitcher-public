import Foundation
import VibeCore

/// The Mac window's states (docs/superpowers/specs/2026-12-08-v2-mac-window.md, "Finding the node, and the three states"):
/// what the node's own answers (`status`, over its socket) and the window's own key say the window shows. Pure: the clock is
/// handed in, so a test steps it. Nothing here guesses a port; the page's address is built from the node's answer, and
/// checked (`WindowAddress`).
public enum WindowAddress {
    /// The page's origin as a browser and the node's gate name it (`host:port`): what a proof is made for.
    public static func origin(port: Int) -> String { "127.0.0.1:\(port)" }

    /// The page's address, or nil for a port that can't be the node's: below 1024, above 65535, or (`expected`: the user's
    /// node serves its one web port, `NodeWeb.port`, so a process of the user's that answered as the node with another
    /// is no node's page) another than the node's own. A scratch node takes any (`expected` nil).
    public static func url(port: Int?, expected: Int? = nil) -> URL? {
        guard let port, (1024...65535).contains(port), expected.map({ $0 == port }) ?? true else { return nil }
        return URL(string: "http://\(origin(port: port))/")
    }
}

/// What a look at the node found.
public enum WindowProbe: Equatable, Sendable {
    /// No server answered, or it said nothing readable: why, in words.
    case down(String)
    /// A server answered `status`.
    case up(WindowNodeFacts)
}

/// What the node says of itself that the window needs: who it is (a restart or a switch changes it) and its web.
public struct WindowNodeFacts: Equatable, Sendable {
    /// The server's build (`hello.server.commit`): a switch changes it, and with it the page's files.
    public var commit: String
    /// The server's own start and the host's (`hello.server.startedAt`, `hello.host.startedAt`) and the connection's `epoch`.
    public var serverStarted: String
    public var hostStarted: String?
    public var epoch: String
    /// `status.web.state` (`off` or listening) and its port.
    public var webOn: Bool
    public var port: Int?
    /// `status.web.acts.level` when the node says it: `off` means the window reads and acts on nothing.
    public var actsLevel: String?
    /// How many open cards need the owner (`status.cards`: questions, approvals, config and base moves): the menu-bar count.
    public var needs: Int

    public init(commit: String, serverStarted: String, hostStarted: String?, epoch: String, webOn: Bool, port: Int?, actsLevel: String? = nil, needs: Int = 0) {
        self.commit = commit
        self.serverStarted = serverStarted
        self.hostStarted = hostStarted
        self.epoch = epoch
        self.webOn = webOn
        self.port = port
        self.actsLevel = actsLevel
        self.needs = needs
    }

    /// Who this server is: another one (a restart, a switch, a handover) is another page, loaded again.
    public var identity: String { [commit, serverStarted, hostStarted ?? "-", epoch].joined(separator: "|") }
}

/// What the window shows.
public enum WindowScreen: Equatable, Sendable {
    /// "The node isn't running." and the one command (`WindowModel.startCommand`); the node is never started from here.
    case notRunning(why: String)
    /// The node runs and its web isn't up yet: the window waits, and says so.
    case opening
    /// The window isn't paired (first run, a declined dialog, a key the node no longer keeps): one button, Touch ID.
    /// `why`: what the last try said, if any. `actsOff`: the node's `web_acts` is off, so a pairing could do nothing yet.
    case pair(why: String?)
    /// The pairing's dialog is open at the Mac.
    case pairing
    /// The node's page. `generation` changes whenever the node is another (a restart, a switch): the view loads again.
    case page(url: URL, generation: Int)
}

public struct WindowModel: Equatable, Sendable {
    /// The one command the window shows when the node isn't running (never run by the window).
    public static let startCommand = "vibeswitcher start"
    /// How long the node may run with its web off, the window holding a key, before the window offers to pair again: a node
    /// keeps its web up while it keeps a lasting key, so web off for this long means it keeps none.
    public static let openingPatience: TimeInterval = 8

    /// The user's node serves its one web port; nil for a scratch node's.
    public var expectedPort: Int?
    /// Whether the window holds a key the node is believed to keep (set by a pairing, cleared when the node says it ended).
    public private(set) var paired: Bool
    public private(set) var pairingWhy: String?
    public private(set) var pairingOpen = false
    public private(set) var generation = 0
    private var identity: String?
    private var openingSince: TimeInterval?

    public init(paired: Bool, expectedPort: Int? = nil) {
        self.paired = paired
        self.expectedPort = expectedPort
    }

    /// The screen for what a look found, `now` on a monotonic clock in seconds.
    public mutating func screen(for probe: WindowProbe, now: TimeInterval) -> WindowScreen {
        guard case .up(let facts) = probe else {
            // A node that went away: the page is dropped, and what it will be when it is back isn't this one's.
            identity = nil
            openingSince = nil
            if case .down(let why) = probe { return .notRunning(why: why) }
            return .notRunning(why: "no answer")
        }
        if identity != facts.identity {
            generation += 1
            identity = facts.identity
        }
        if pairingOpen { return .pairing }
        guard paired else { return .pair(why: pairingWhy) }
        guard facts.webOn, let url = WindowAddress.url(port: facts.port, expected: expectedPort) else {
            let since = openingSince ?? now
            openingSince = since
            if now - since >= Self.openingPatience { return .pair(why: "The node isn't serving its page for this window: pair it again.") }
            return .opening
        }
        openingSince = nil
        return .page(url: url, generation: generation)
    }

    /// A pairing's dialog is open (`pairing`) or ended: a success pairs it; a failure says why and offers it again.
    public mutating func pairing(started: Bool) {
        pairingOpen = started
        if started { pairingWhy = nil }
    }

    public mutating func pairingEnded(_ outcome: Result<Void, WindowFailure>) {
        pairingOpen = false
        switch outcome {
        case .success:
            paired = true
            pairingWhy = nil
        case .failure(let failure):
            paired = false
            pairingWhy = failure.text
        }
    }

    /// The node says the window's key isn't kept (the page's `lasting-ended`): the key is forgotten, the window pairs again.
    public mutating func keyEnded() {
        paired = false
        pairingWhy = "The node no longer keeps this window's key (it was revoked, or the node started over): pair it again."
        openingSince = nil
    }
}

/// Why a pairing or a request didn't happen, in words the window shows.
public struct WindowFailure: Error, Equatable, Sendable {
    public var text: String
    public init(_ text: String) { self.text = text }
}
