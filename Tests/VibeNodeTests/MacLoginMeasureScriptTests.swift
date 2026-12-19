#if os(macOS)
import Foundation
import Testing

/// The Mac login's keyboard sitting (docs/process/v2-mac-login-sitting.md): its measurement scripts,
/// scripts/mac-measure/t4-*.sh, in their dry-run mode only, on a scratch HOME (Tests/Tools/test-t4-measure.sh). None
/// of these loads a job, raises a dialog or calls the Keychain: a real run is the user's, at the keyboard.
struct MacLoginMeasureScriptTests {
    private func run(_ name: String, limit: TimeInterval = 300) throws -> Int32 {
        let scratch = Scratch()
        let folder = try scratch.shortFolder("vst4")
        return try runToEnd("/bin/bash", [
            packageFolder.appendingPathComponent("Tests/Tools/test-t4-measure.sh").path, name, packageFolder.path, folder.path
        ], limit: limit)
    }

    /// Every script is there and parses (bash -n).
    @Test func everyScriptParses() throws { #expect(try run("syntax") == 0) }

    /// Without a terminal, a dry run stops before it names or does anything, with one RESULT line saying so.
    @Test func aDryRunRefusesWithoutATerminal() throws { #expect(try run("notty") == 0) }

    /// A real run with no terminal, or from an agent's process, stops before it builds or loads anything.
    @Test func aRealRunRefusesWithoutATerminalOrFromAnAgent() throws { #expect(try run("live") == 0) }

    /// Anything but the typed `go` stops it before its first step.
    @Test func itRefusesWithoutTheTypedGoAhead() throws { #expect(try run("nogo") == 0) }

    /// Each dialog, lock, sleep or logout is named before the go-ahead and raised only by its own named step; exactly
    /// one RESULT line, also in the sitting's record; nothing written to HOME.
    @Test func itNamesEveryDialogFirstAndPrintsOneResult() throws { #expect(try run("go") == 0) }

    /// The Keychain ones name only their scratch keychain files and ignore Ctrl-C before a keychain call; no t4 file
    /// kills or times out a process or touches an access list.
    @Test func theKeychainOnesKeepToScratchKeychains() throws { #expect(try run("keychain") == 0) }

    /// K-LA-19 stops before it sets or reads anything when the scratch HOME's search list names a file outside its
    /// scratch folder.
    @Test func theSearchListStopsOnANonScratchFile() throws { #expect(try run("searchlist") == 0) }

    /// A real run reads the keychain probe's result lines (`kc-A: status=…`): its status and value, not "none".
    @Test func theKeychainProbesResultIsRead() throws { #expect(try run("parse") == 0) }

    /// The probes compile from this checkout.
    @Test func theProbesBuild() throws { #expect(try run("build", limit: 600) == 0) }
}
#endif
