import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// The target's key comes from this side of the socket. Both builds use the same framing throughout.
struct CheckedTargetReadinessTests {
    typealias Readiness = MacHandoverProof.Readiness
    let key = SymmetricKey(size: .bits256)
    let target = Data(repeating: 5, count: 20)

    enum Target { case same, unavailable, differentKey, differentScheme }

    @Test(arguments: [Target.same, .unavailable, .differentKey, .differentScheme])
    func onlyTheCompatibleTargetConfirmsBeforeParking(_ variant: Target) throws {
        let challenge = Readiness(target: target)
        let (host, keeper) = try #require(Platform.Sockets.pair(type: Platform.Sockets.stream))
        defer { Sys.close(host) }
        MacHandoverKeeper.limitIO(host, MacHandoverKeeper.parkLimit)
        let finished = DispatchGroup()
        finished.enter()
        DispatchQueue.global().async {
            defer { Sys.close(keeper); finished.leave() }
            guard MacHandoverKeeper.read(8, from: keeper) == Readiness.marker else { Issue.record("missing readiness marker"); return }
            if variant == .differentScheme {
                // A complete, keyed 32-byte reply from a target that speaks the framing but implements
                // another proof domain. The sender must check the tag even when this target says yes.
                guard let request = MacHandoverKeeper.read(96, from: keeper) else { Issue.record("short proposal"); return }
                let other = Data("incompatible checked proof".utf8) + request + target
                let tag = Data(HMAC<SHA256>.authenticationCode(for: other, using: MacHandoverProof.key(from: key)))
                let sent = tag.withUnsafeBytes { Sys.write(keeper, $0.baseAddress!, $0.count) }
                #expect(sent == tag.count)
                return
            }
            let result = MacHandoverKeeper.answerReadiness(over: keeper, target: target, stage: .beforeParking) {
                switch variant {
                case .unavailable: return nil
                case .differentKey: return SymmetricKey(size: .bits256)
                default: return key
                }
            }
            #expect((result == challenge.nonce) == (variant == .same))
        }
        let receipt = try? MacHandoverKeeper.confirm(challenge, at: .beforeParking, key: key, over: host)
        finished.wait()
        #expect((receipt != nil) == (variant == .same))
    }

    @Test(arguments: [true, false]) func theFinalDecisionRequiresAFreshTargetConfirmationForThisSwitch(keyStillAvailable: Bool) throws {
        let challenge = Readiness(target: target)
        let (host, keeper) = try #require(Platform.Sockets.pair(type: Platform.Sockets.stream))
        defer { Sys.close(host) }
        MacHandoverKeeper.limitIO(host, MacHandoverKeeper.parkLimit)
        let finished = DispatchGroup()
        finished.enter()
        DispatchQueue.global().async {
            defer { Sys.close(keeper); finished.leave() }
            guard MacHandoverKeeper.read(8, from: keeper) == Readiness.marker,
                  let nonce = MacHandoverKeeper.answerReadiness(over: keeper, target: target, stage: .beforeParking, key: { key }),
                  MacHandoverKeeper.read(8, from: keeper) == Readiness.marker else { Issue.record("preflight didn't complete"); return }
            let confirmed = MacHandoverKeeper.answerReadiness(over: keeper, target: target, stage: .beforeExec, previousNonce: nonce) {
                keyStillAvailable ? key : nil
            }
            #expect((confirmed == nonce) == keyStillAvailable)
        }
        let receipt = try MacHandoverKeeper.confirm(challenge, at: .beforeParking, key: key, over: host)
        #expect(!challenge.accepts(receipt, from: .target, at: .beforeExec, key: key))
        #expect(!Readiness(target: target).accepts(receipt, from: .target, at: .beforeParking, key: key))
        #expect(!Readiness(target: Data(repeating: 4, count: 20), nonce: challenge.nonce)
            .accepts(receipt, from: .target, at: .beforeParking, key: key))
        #expect(!challenge.accepts(receipt, from: .sender, at: .beforeParking, key: key))
        let final = try? MacHandoverKeeper.confirm(challenge, at: .beforeExec, key: key, over: host)
        #expect((final != nil) == keyStillAvailable)
        if let final { #expect(final != receipt) }
        finished.wait()
    }
}
