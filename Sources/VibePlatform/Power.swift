import Foundation

extension Platform {
    /// Keeping the machine from idle sleep while a node's teams work (`NodeKeepAwake` in VibeNode, as the app's
    /// `KeepAwake`): on the Mac an IOKit power assertion, `PreventUserIdleSystemSleep` (the display may still sleep),
    /// which `pmset -g assertions` lists by its name and the system drops when this process ends; and the power source,
    /// for the rule that holds nothing on battery. Linux has neither (Power+Linux.swift): a node there runs on a server
    /// or WSL, on mains, and keeps nothing awake.
    ///
    /// Holding one keeps the user's Mac awake: tests never call `hold` (`PowerLintTests`), they give `NodeKeepAwake` a
    /// fake power.
    public enum Power {
        /// Whether this system has power assertions at all: the Mac yes, Linux no.
        public static var isAvailable: Bool { System.isAvailable }

        /// Holds an assertion named `name` that keeps the machine from idle sleep: its id, or nil when the system
        /// refused it (or has none, Linux). It asks the power daemon, which can keep it waiting around sleep and
        /// charging changes: never on a queue that must stay free.
        public static func holdIdleSleep(_ name: String) -> UInt32? { System.hold(name) }

        /// Lets go of the assertion `id` that `holdIdleSleep` gave. The power daemon too.
        public static func release(_ id: UInt32) { System.release(id) }

        /// Whether the machine runs on AC power now, as the system says; nil when it doesn't say (no power source
        /// information, or Linux). The power daemon too: it can take seconds.
        public static func providingAC() -> Bool? { System.providingAC() }
    }
}
