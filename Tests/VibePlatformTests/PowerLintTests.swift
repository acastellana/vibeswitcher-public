import Foundation
import Testing
import VibePlatform

/// No test holds a power assertion (the task's rule: keep-awake is tested through a fake power, never the user's Mac):
/// no test calls `Platform.Power.holdIdleSleep` or IOKit's assertions, makes a `NodeKeepAwake` without a power of its
/// own (its default is the system's), or asks the system's power for more than whether it has assertions at all.
struct PowerLintTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Whether `line` of a test could hold a real assertion.
    static func holds(_ line: String) -> Bool {
        let code = line.trimmingCharacters(in: .whitespaces)
        if code.hasPrefix("//") { return false }
        if code.contains("holdIdleSleep(") || code.contains("IOPMAssertionCreate") { return true }
        if code.contains("NodeKeepAwake("), !code.contains("power:") { return true }
        if code.contains("SystemKeepAwakePower()"), !code.contains("SystemKeepAwakePower().isAvailable") { return true }
        return false
    }

    @Test func theRuleSeesAHold() {
        #expect(Self.holds("let awake = NodeKeepAwake(note: { _ in })"))
        #expect(Self.holds("_ = Platform.Power.holdIdleSleep(\"x\")"))
        #expect(Self.holds("let power = SystemKeepAwakePower()"))
        #expect(!Self.holds("let awake = NodeKeepAwake(power: power, acMaxAge: 0)"))
        #expect(!Self.holds("#expect(SystemKeepAwakePower().isAvailable == true)"))
    }

    @Test func noTestHoldsARealAssertion() throws {
        let tests = Self.repo.appendingPathComponent("Tests")
        let files = FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "PowerLintTests.swift"
                // The app's own (v1), which holds one real assertion for the length of one test, under its own rule.
                && !$0.path.contains("/VibeSwitcherTests/") } ?? []
        #expect(!files.isEmpty)
        var holding: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for line in text.components(separatedBy: "\n") where Self.holds(line) {
                holding.append("\(file.lastPathComponent): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        #expect(holding.isEmpty, "\(holding)")
    }
}
