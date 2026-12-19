import Foundation
import Testing
@testable import VibeCore

/// What a difference says rendering altered (the review of the first-visible branch): a cut line, a masked value, a
/// permission change. The cases are `eachRenderingCase`'s (ConfigSealDisclosureTests.swift).
extension ConfigSealTests {
    /// The same cases, as the difference says them: `clipped` (the shown line ends at the limit; `full` keeps it whole
    /// for the terminal), `maskedChange`, and the mode's row.
    @Test func theDifferenceSaysWhatRenderingAltered() throws {
        try eachRenderingCase { name, file in
            let difference = ConfigSeal.difference(of: file, in: Self.skillsName, home: home)
            guard case .lines(let lines, _, let masked, let clipped, let mode) = difference else { Issue.record("\(name): \(difference)"); return }
            switch name {
            case "plain": #expect(difference.isWhole && !masked && !clipped && mode == nil, "\(difference)")
            case "cut":
                #expect(clipped && !difference.isWhole, "\(difference)")
                #expect(lines.filter { $0.kind == .added || $0.kind == .removed }.allSatisfy { $0.text.hasSuffix("…") && $0.full.count == 341 }, "\(lines)")
            case "masked": #expect(masked && !difference.isWhole, "\(difference)")
            case "respelled": #expect(clipped && !difference.isWhole && lines.filter { $0.kind == .removed || $0.kind == .added }.count == 4, "\(difference)")
            default: #expect(mode?.after == 0o755 && mode?.before != 0o755 && !difference.isWhole, "\(difference)")
            }
        }
    }

    /// The blind check of round 4: the terminal's long form (`whole`) said only "too long to compare" past 3000 compared
    /// lines. Now it gives the text last accepted whole, then the text now whole, after a line that says so; the card's
    /// form is as before.
    @Test func pastTheCompareLimitTheTerminalsFormGivesBothTextsWhole() {
        let before = (1...1600).map { "old \($0)" }.joined(separator: "\n") + "\n", after = (1...1600).map { "new \($0)" }.joined(separator: "\n") + "\n"
        guard case .lines(let lines, let more, _, _, _) = ConfigSeal.lines(before: before, after: after, whole: true) else {
            Issue.record("not lines")
            return
        }
        #expect(more == 0 && lines.first?.kind == .gap)
        #expect(lines.filter { $0.kind == .removed && !$0.full.isEmpty }.map(\.full) == (1...1600).map { "old \($0)" })
        #expect(lines.filter { $0.kind == .added && !$0.full.isEmpty }.map(\.full) == (1...1600).map { "new \($0)" })
        #expect(ConfigSeal.lines(before: before, after: after) == .unavailable("It's too long to compare (over \(ConfigSeal.comparedLines) changed lines)."),
                "the card's form as before")
    }
}
