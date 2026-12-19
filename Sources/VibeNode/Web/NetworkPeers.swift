import Foundation
import VibeCore

/// The user's other devices for the Network page's links (`network.peers`; the seamless design's part 3, links only:
/// review I2), from slice 2's read (`Tailnet.peers`: the root-only `tailscale status --json`, through the trusted
/// program, its environment and deadline; this login's own untagged, unexpired, not shared-in peers with a stable id).
/// Nothing here asks another node anything: a page opens each node on its own origin, through its own gate.
///
/// **Fail closed.** The whole answer is `notKnown` unless slice 2's read succeeds, MagicDNS is on and this device's
/// name is a MagicDNS name `Tailnet.name` takes. A peer is listed only when its name is on this device's tailnet (the
/// same name after the first label) and isn't this device's. No login name, address or key is sent: a name, a system
/// and an online flag.
extension Tailnet {
    /// The most peers sent (a tailnet's own devices; past it the rest are left out, by name order).
    public static let mostPeers = 64

    /// This machine's answer now. Blocks up to `patience` seconds: never on a request queue.
    public static func networkPeers(now: Date = Date()) -> WireKinds.NetworkPeers.Result {
        networkPeers(peers(now: now))
    }

    /// `program`'s answer (a test's scratch `tailscale`): exiting with anything but 0, or past `timeout`, is not known.
    static func networkPeers(program: String, timeout: TimeInterval, now: Date = Date()) -> WireKinds.NetworkPeers.Result {
        networkPeers(peers(program: program, timeout: timeout, now: now))
    }

    /// The answer from `status --json` (nil: none could be read).
    static func networkPeers(status: NodeWire.Value?, now: Date = Date()) -> WireKinds.NetworkPeers.Result {
        guard let status else { return .notKnown }
        return networkPeers(peers(status: status, now: now))
    }

    /// Slice 2's answer as the page's: a refusal is not known; so is MagicDNS off, or no MagicDNS name for this device.
    static func networkPeers(_ answer: Result<TailnetPeers, WebTokens.Refusal>) -> WireKinds.NetworkPeers.Result {
        guard case .success(let found) = answer, found.magicDNS, let ownName = found.selfName,
              let tailnet = tailnetOf(ownName) else { return .notKnown }
        var byName: [String: WireKinds.NetworkPeers.Device] = [:]
        for peer in found.peers where peer.name != ownName && tailnetOf(peer.name) == tailnet {
            byName[peer.name] = .init(name: peer.name, system: peerSystem(peer.os), online: peer.online)
        }
        let peers = byName.keys.sorted().prefix(mostPeers).compactMap { byName[$0] }
        return .init(known: true, this: .init(name: ownName, system: peerSystem(found.selfOS), online: found.selfOnline), peers: peers)
    }

    /// The name after its first label: `<tailnet>.ts.net`.
    private static func tailnetOf(_ name: String) -> String? {
        name.firstIndex(of: ".").map { String(name[name.index(after: $0)...]) }
    }

    /// Tailscale's `OS`, lowercase letters and digits, 1 to 16 of them; nil for anything else.
    static func peerSystem(_ given: String?) -> String? {
        guard let system = given?.lowercased(), (1...16).contains(system.count),
              system.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) }) else { return nil }
        return system
    }
}
