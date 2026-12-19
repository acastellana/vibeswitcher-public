import Foundation
import VibeCore

extension Requests {
    /// `web.lasting` `{publicKey}` (`web_pairing lasting`): the key a page confirmed in a terminal with lasting words
    /// made (P-256, X9.63, base64url; the page keeps its private half non-extractable in its own browser), kept in the
    /// vault for the origin it came on. The screen let it through only on the connection that confirmation offered it
    /// to, once (`WebRequestScreen.takeLastingOffer`); here its pairing must still watch and the setting be lasting. From
    /// then on the page's proof by that key pairs it again at each load (`WebAccess.admit`). On `queue`; the vault's
    /// write off it.
    func lastingKeep(_ request: NodeWire.Request, credentials: PageCredentials, reply: @escaping (NodeWire.Reply) -> Void) {
        let refuse = { (code: NodeWire.Code, why: String) in reply(.init(re: request.id, error: .init(code, why))) }
        guard let acting = actingPages else { return refuse(.refused, "this server keeps no page") }
        guard acting.watches(token: credentials.token, secret: credentials.act) else { return refuse(.actsEnded, WebRequestScreen.notActing) }
        guard let origin = credentials.origin, WebRequestScreen.loopbackName(origin) else {
            return refuse(.voice, "a lasting key is kept for this machine's own page alone")
        }
        guard let given = request.args?["publicKey"]?.string, given.utf8.count <= 200, let key = LeadVaultV2.base64urlBytes(given),
              (try? P256.Signing.PublicKey(x963Representation: key)) != nil else {
            return refuse(.badArgs, "web.lasting needs publicKey: a P-256 public key, X9.63, base64url")
        }
        guard acting.pairing == "lasting" else { return refuse(.refused, "web_pairing is off now: this page isn't kept") }
        let (queue, note) = (self.queue, self.note)
        DispatchQueue.global(qos: .userInitiated).async {
            // The confirmation's own pairing is the lasting browser's from here (its typing: `ActingPages.typesNow`).
            let pairing = credentials.act.map { ActingPages.key(token: credentials.token, secret: $0) }
            let kept = Result { try acting.keepLasting(publicKey: key, origin: origin, keptBy: pairing) }
            queue.async {
                switch kept {
                case .failure(let error):
                    note("web.lasting: a page's key wasn't kept: \(error)")
                    refuse(.refused, ConfigSeal.inert("\(error)", limit: 300))
                case .success(let id):
                    reply(.init(re: request.id, result: .object(["id": .string(id)])))
                }
            }
        }
    }
}
