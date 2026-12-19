import Foundation

extension TwoNodeTranscript {
    /// The fields of `message`, each after its 4-byte length; nil unless `message` is exactly whole fields.
    static func fields(of message: Data) -> [Data]? {
        var fields: [Data] = []
        var rest = message[...]
        while !rest.isEmpty {
            guard rest.count >= 4 else { return nil }
            let count = rest.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            rest = rest.dropFirst(4)
            guard count <= rest.count, fields.count < 16 else { return nil }
            fields.append(Data(rest.prefix(count)))
            rest = rest.dropFirst(count)
        }
        return fields
    }

    /// Whether `message` is exactly what the Mac signs in a link's handshake with the key `spki` (`signed(by: .mac, …)`):
    /// the role's field, then the transcript's nine, each in its form, this key as the Mac's and another as the peer's.
    /// What the checked host signs with the node key, and nothing else: the key is no signing service for other bytes.
    public static func isMacProof(_ message: Data, spki: Data) -> Bool {
        guard message.count <= 2048, let fields = fields(of: message), fields.count == 10 else { return false }
        func text(_ index: Int) -> String? { String(data: fields[index], encoding: .utf8) }
        guard text(0) == Role.mac.rawValue, text(1) == NodeLinks.transcriptLabel, text(2) == "link",
              let origin = text(3), origin.hasPrefix("https://"), origin.utf8.count <= 280,
              fields[4].count == challengeBytes, fields[5].count == challengeBytes,
              fields[6] == spki, NodeKey.canonical(spki: fields[7]), fields[7] != spki,
              let own = text(8), TrustFile.isStableID(own), let peer = text(9), TrustFile.isStableID(peer) else { return false }
        return true
    }
}

extension LeadVaultV2 {
    /// The vault's answers about the Mac's node key (`Request.nodeKey`, `.nodeSign`; the two-node design, "Node
    /// identity"): **only the checked host has the key**; the node's server, through its connector, is given its public
    /// half and a signature over a link's proof, never the key.
    ///
    /// - Off (`links`: the kill switch), or not a Mac's host (linuxhost's key is its endpoint's): refused, and nothing is
    ///   made.
    /// - `nodeKey`: the record's key, **made at this first ask of a record that holds none**: the server asks at its
    ///   start, so at the record's first open under a build with links on. Not made while `gate` refuses (the pins
    ///   record names a build from before `4040373f`: `NodeKeyGate`), nor over a field this build can't read. Answered
    ///   `nodeKey` with its SPKI (base64url).
    /// - `nodeSign`: a signature (raw `r ‖ s`, base64url) over exactly a Mac's proof under this key
    ///   (`TwoNodeTranscript.isMacProof`); any other bytes are refused. Never makes a key.
    static func nodeAnswer(_ request: Request, record: inout Book, links: Bool = NodeLinks.usersNode,
                           mac: Bool = Platform.Service.manager == .launchd,
                           gate: () -> String? = { NodeKeyGate.refusal(pins: NodePins.read()) }) -> Reply {
        guard links else { return .refused(nodeLinksOff) }
        guard mac else { return .refused("Only a Mac's checked host holds a node key: linuxhost's is its endpoint's.") }
        switch request {
        case .nodeKey:
            if record.plugin[Book.nodeKeyField] == nil, let why = gate() { return .refused(why) }
            guard let key = record.nodeKeyMadeAtFirstOpen() else {
                return .refused("This record's node key isn't one this build can read: nothing was made over it.")
            }
            return .nodeKey(spki: Base64URL.encode(key.spki))
        case .nodeSign(let message):
            guard let key = record.nodeKey else { return .refused("This record holds no node key yet.") }
            guard let bytes = Base64URL.decode(message), TwoNodeTranscript.isMacProof(bytes, spki: key.spki), let signature = key.sign(bytes) else {
                return .refused("The node key signs a link's proof and nothing else.")
            }
            return .nodeSignature(Base64URL.encode(signature))
        default:
            return .refused("Not a node key request.")
        }
    }

    public static let nodeLinksOff = "Node links are off in this build."
}

extension LeadVaultV2Client {
    private func nodeCall(_ request: LeadVaultV2.Request) throws -> LeadVaultV2.Reply {
        let reply: LeadVaultV2.Reply
        do { reply = try ask(request) } catch let refused as Refused { throw refused } catch { throw Refused("The session host didn't answer (\(error)).") }
        if case .refused(let why) = reply { throw Refused(why) }
        return reply
    }

    /// The Mac's node key's SPKI, from the checked host, which makes the key at this first ask (`LeadVaultV2.nodeAnswer`).
    public func nodeKey() throws -> Data {
        guard case .nodeKey(let text) = try nodeCall(.nodeKey), let spki = Base64URL.decode(text), NodeKey.canonical(spki: spki) else {
            throw Refused("The session host answered something else.")
        }
        return spki
    }

    /// The node key's signature over a link's proof (`message`), by the checked host.
    public func nodeSign(_ message: Data) throws -> Data {
        guard case .nodeSignature(let text) = try nodeCall(.nodeSign(message: Base64URL.encode(message))), let signature = Base64URL.decode(text) else {
            throw Refused("The session host answered something else.")
        }
        return signature
    }
}
