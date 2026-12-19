#if os(Linux)
import Foundation

// Linux: no power assertions and no power source read. A node there runs on a server or WSL, on mains (the parity
// table of 2026-11-19): keep-awake is the Mac's.
extension Platform.Power {
    enum System {
        static let isAvailable = false

        static func hold(_ name: String) -> UInt32? { nil }

        static func release(_ id: UInt32) {}

        static func providingAC() -> Bool? { nil }
    }
}
#endif
