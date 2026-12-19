import Foundation

extension Platform {
    /// The terminal CLI's ephemeral rendezvous. The name supplies routing only.
    public enum RecordPort {
        public enum Route: Sendable {
            case start, handover
            var name: String {
                switch self {
                case .start: return "dev.vibeswitcher.node.record.start.v1"
                case .handover: return "dev.vibeswitcher.node.record.handover.v1"
                }
            }
        }
        public struct Packet {
            public let bytes: Data
            public let sender: PeerToken
        }
        public typealias Release = @Sendable (UInt8, PeerToken) -> Data?
        /// Returns a lifetime token. Releasing it closes the receive port.
        public static func publish(_ route: Route, _ release: @escaping Release) -> (any Cancellable)? {
            #if canImport(Darwin)
            return serve(route, release)
            #else
            return nil
            #endif
        }
        public static func request(_ binding: Data, route: Route) -> Packet? {
            #if canImport(Darwin)
            return exchange(binding, route: route)
            #else
            return nil
            #endif
        }
        public static func sameUser(_ token: PeerToken) -> Bool {
            #if canImport(Darwin)
            return token.val.1 == geteuid()
            #else
            return false
            #endif
        }
        /// Subscribe before the first lookup so a CLI appearing during a cold start cannot be missed.
        public static func watch(_ wake: DispatchSemaphore) -> (any Cancellable)? {
            #if canImport(Darwin)
            return watchPublication(wake)
            #else
            return nil
            #endif
        }
    }
}
