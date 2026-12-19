import Foundation

/// The errands' irreversible steps, each a named boundary (the errands design's slice 1, round 4: "The harness and the
/// properties"): the keep's partial file, the vault's digest, the rename, the engine's turn that applies a landed keep,
/// a record line, a delivery. Before each, `at` is asked whether it runs; the server's own answer
/// is always yes. A test's harness (`ErrandCrashHarness`) answers no from a chosen boundary on: the server stopped there,
/// so neither that step nor any later one of that server happens, on any of its queues.
public final class ErrandSteps: @unchecked Sendable {
    public enum Step: String, Sendable, CaseIterable {
        /// The keep's state written to its partial file.
        case keepPartial
        /// The partial file's digest given to the vault: the commit point.
        case keepVault
        /// The partial file renamed over the keep.
        case keepRename
        /// The engine's turn that takes a keep write's result (landed or not) and runs what follows from it.
        case keepLanded
        /// A line appended to the errands' record.
        case recordAppend
        /// An outcome posted to its asker.
        case deliveryPost
    }

    private let decide: @Sendable (Step) -> Bool
    private let tear: @Sendable (Step, Data) -> Data?

    /// `tear`: what a server stopped at a step managed to write of that step's bytes before it ended (a test's torn
    /// write: a record line cut short, or whole but for its line break); the server's own: nothing.
    public init(_ decide: @escaping @Sendable (Step) -> Bool = { _ in true }, tear: @escaping @Sendable (Step, Data) -> Data? = { _, _ in nil }) {
        self.decide = decide
        self.tear = tear
    }

    /// The bytes of `bytes` a server stopped at `step` wrote before it ended (nil: none).
    func torn(_ step: Step, _ bytes: Data) -> Data? { tear(step, bytes) }

    /// Whether `step` runs now (false: this server has stopped).
    func at(_ step: Step) -> Bool { decide(step) }
}
