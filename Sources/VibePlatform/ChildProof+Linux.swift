#if os(Linux)
import Foundation

// Linux has no Mach messages: its server child is proven by its sealed copy and non-dumpable state (ServerChild.swift).
// Each call here refuses, so shared code that reaches one on Linux starts nothing.
extension Platform.ChildProof {
    enum System {
        static let isAvailable = false

        static func code(of token: Platform.PeerToken) -> Platform.ChildProof.Code? { nil }
        static func makePort() -> UInt32? { nil }
        static func destroy(_ port: UInt32) {}
        static func release(_ name: UInt32) {}

        final class NoWait: Platform.Cancellable, @unchecked Sendable {
            private let lock = NSLock()
            private var cancelled = false
            func cancel() { lock.withLock { cancelled = true } }
            var isCancelled: Bool { lock.withLock { cancelled } }
        }

        static func awaitProof(on port: UInt32, queue: DispatchQueue, limit: TimeInterval,
                               _ done: @escaping @Sendable (Platform.ChildProof.Received) -> Void) -> any Platform.Cancellable {
            queue.async { done(.failed("Linux has no Mach messages")) }
            return NoWait()
        }

        static func handOut(_ fd: Int32, role: Platform.ChildProof.Role, to reply: UInt32) -> String? { "Linux has no Mach messages" }
        static func takeHostPort() -> Result<UInt32, Platform.ChildProofRefused> { .failure(.init("Linux has no Mach messages")) }
        static func holdsRegisteredPorts() -> Bool? { nil }
        static func clearStartPorts() -> Platform.ChildProofRefused? { .init("Linux has no Mach ports") }

        static func prove(role: Platform.ChildProof.Role, to host: UInt32, binding: Data,
                          limit: TimeInterval) -> Result<(token: Platform.PeerToken, fd: Int32), Platform.ChildProofRefused> {
            .failure(.init("Linux has no Mach messages"))
        }

        static func rawEnvironment() -> [String]? {
            var entries: [String] = []
            var at = environ
            while let entry = at.pointee {
                guard let text = String(validatingUTF8: entry) else { return nil }
                entries.append(text)
                at += 1
            }
            return entries
        }

        static func clearExceptionPorts() -> Bool { true }
    }
}
#endif
