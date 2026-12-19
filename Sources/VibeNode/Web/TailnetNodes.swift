import Foundation
import VibeCore

/// This machine as its own root-only `tailscale status --json` names it (the two-node design, "Showing it"): its
/// owner (the numeric user id and the login name, byte for byte what a trust file's `owner` line holds), its stable
/// node id and its MagicDNS name. What `nodes show` prints the pin line from and what both ends of a link check
/// before any frame.
public struct TailnetOwn: Equatable, Sendable {
    public var userID: Int
    public var login: String
    public var stableID: String
    public var name: String

    public init(userID: Int, login: String, stableID: String, name: String) {
        self.userID = userID
        self.login = login
        self.stableID = stableID
        self.name = name
    }
}

/// A connection's other end as `tailscale whois --json <address:port>` names it: its stable id and name, whether it
/// is tagged, and its login name (never sent anywhere: compared with this machine's own, byte for byte).
public struct TailnetLinkPeer: Equatable, Sendable {
    public var stableID: String
    public var name: String?
    public var tagged: Bool
    public var login: String?

    public init(stableID: String, name: String?, tagged: Bool, login: String?) {
        self.stableID = stableID
        self.name = name
        self.tagged = tagged
        self.login = login
    }
}

extension Tailnet {
    /// This machine now, asked of the root-only `tailscale`. Off any request queue.
    public static func ownNode() -> Result<TailnetOwn, WebTokens.Refusal> {
        guard case .success(let program) = trustedProgram(), let own = ownNode(answer(program, ["status", "--json"], timeout: patience)) else {
            return .failure(unverified)
        }
        return .success(own)
    }

    /// The peer at `endpoint` (an accepted or connected socket's remote `address:port`), asked of the root-only
    /// `tailscale whois`: the same program and environment as every other read.
    public static func peer(endpoint: String) -> TailnetLinkPeer? {
        guard case .success(let program) = trustedProgram() else { return nil }
        return peer(whois: answer(program, ["whois", "--json", endpoint], timeout: patience))
    }

    /// `status --json`'s own node: running, untagged, an owner with a login name, a stable id and a MagicDNS name in the
    /// trust file's grammar. Nil for anything else.
    static func ownNode(_ status: NodeWire.Value?) -> TailnetOwn? {
        guard let own = own(status), let device = status?["Self"], let id = device["ID"]?.string, TrustFile.isStableID(id),
              let name = name(device["DNSName"]?.string), TrustFile.isName(name) else { return nil }
        return TailnetOwn(userID: own.id, login: own.login, stableID: id, name: name)
    }

    /// `whois --json`'s node: nil unless it names a stable id in the trust file's grammar.
    static func peer(whois: NodeWire.Value?) -> TailnetLinkPeer? {
        guard let node = whois?["Node"], node.object != nil, let id = node["StableID"]?.string, TrustFile.isStableID(id) else { return nil }
        return TailnetLinkPeer(stableID: id, name: name(node["Name"]?.string), tagged: !untagged(node), login: loginName(whois?["UserProfile"]))
    }

    /// Why a link's other end isn't this owner's own untagged device, or nil: `whois` of the connection names an
    /// untagged node with this machine's login, byte for byte, present under that stable id among the eligible peers of
    /// this machine's own `status` (the owner's, untagged, not shared in, unexpired).
    static func linkPeerRefusal(_ peer: TailnetLinkPeer?, own: TailnetOwn, status: NodeWire.Value?, now: Date) -> String? {
        guard let peer else { return "Tailscale names no device for this connection" }
        guard !peer.tagged else { return "the device is tagged" }
        guard let login = peer.login, login.utf8.elementsEqual(own.login.utf8) else { return "the device is signed in to another account" }
        guard peer.stableID != own.stableID else { return "the device is this machine" }
        guard let status, case .success(let peers) = peers(status: status, now: now), peers.userID == own.userID,
              peers.peers.contains(where: { $0.id == peer.stableID }) else { return "the device isn't one of this account's own in this machine's status" }
        return nil
    }

    /// Where the Mac dials a pinned node (the two-node design, "The Mac accepts"): in this machine's own `status`, the
    /// pinned name belongs to the pinned stable id and to no other peer, that peer is one of the owner's own eligible
    /// devices, and the answer is the first Tailscale IPv4 address `status` lists for it. A name that moved to another
    /// stable id isn't dialled.
    static func dialAddress(status: NodeWire.Value?, pin: NodePin, now: Date) -> Result<String, WebTokens.Refusal> {
        guard let status, case .success(let peers) = peers(status: status, now: now), let table = status["Peer"]?.object else {
            return .failure(unverified)
        }
        let named = table.values.filter { name($0["DNSName"]?.string) == pin.name }
        let withID = table.values.filter { $0["ID"]?.string == pin.stableID }
        guard named.count == 1, withID.count == 1, let device = named.first, device["ID"]?.string == pin.stableID,
              peers.peers.contains(where: { $0.id == pin.stableID && $0.name == pin.name }) else {
            return .failure(.init("The pinned name no longer belongs to the pinned device in this computer's Tailscale status: nothing is dialled."))
        }
        guard case .array(let addresses)? = device["TailscaleIPs"],
              let address = addresses.compactMap(\.string).first(where: { $0.contains(".") && Platform.TCP.isTailscaleAddress($0) }) else {
            return .failure(.init("Tailscale lists no IPv4 address for the pinned device."))
        }
        return .success(address)
    }
}
