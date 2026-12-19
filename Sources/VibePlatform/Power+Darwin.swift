#if canImport(Darwin)
import Foundation
import IOKit.ps
import IOKit.pwr_mgt

// The Mac: IOKit's power assertions and power sources, as the app's `SystemPower` asks them (Sources/VibeSwitcher:
// KeepAwake.swift, PowerReading.swift).
extension Platform.Power {
    enum System {
        static let isAvailable = true

        static func hold(_ name: String) -> UInt32? {
            var id = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                     IOPMAssertionLevel(kIOPMAssertionLevelOn), name as CFString, &id)
            return result == kIOReturnSuccess ? id : nil
        }

        static func release(_ id: UInt32) {
            IOPMAssertionRelease(id)
        }

        /// The source providing power: neither the battery nor a UPS is AC.
        static func providingAC() -> Bool? {
            guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
                  let type = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() else { return nil }
            return (type as String) != kIOPMBatteryPowerKey && (type as String) != kIOPMUPSPowerKey
        }
    }
}
#endif
