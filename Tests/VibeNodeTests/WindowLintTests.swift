import Foundation
import Testing

/// The Mac window app's own rules, read from its source and its scripts (docs/superpowers/specs/2026-12-08-v2-mac-window.md):
/// it keeps its keys the one way and asks the Keychain no question that could put a dialog on the owner's screen, it never
/// starts or stops the node, it never touches the old app, and the signing keychain is locked again after anything that signs.
struct WindowLintTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func text(_ path: String) throws -> String { try String(contentsOf: Self.repo.appendingPathComponent(path), encoding: .utf8) }

    private func code(in folder: String) throws -> [(path: String, text: String)] {
        let root = Self.repo.appendingPathComponent(folder)
        let files = (FileManager.default.enumerator(atPath: root.path)?.compactMap { $0 as? String } ?? []).filter { $0.hasSuffix(".swift") }.sorted()
        return try files.map { file in
            let raw = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            return ("\(folder)/\(file)", raw.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n"))
        }
    }

    @Test func theAppAsksTheKeychainOnlyInOneFileEachCallNoUIAndNeverTouchesAnAccessList() throws {
        let files = try code(in: "Sources/vibe-node-window")
        #expect(files.contains { $0.path.hasSuffix("/WindowKeychain.swift") }, "the app's sources weren't read")
        for file in files {
            let calls = file.text.matches(of: #/\bSecItem(?:Add|CopyMatching|Update|Delete)\s*\(/#).count
            if file.path.hasSuffix("/WindowKeychain.swift") {
                #expect(calls == 3, "read, write, delete")
                // Every query the file builds carries the no-UI flag.
                #expect(file.text.contains("kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail"))
                #expect(file.text.contains("kSecAttrSynchronizable as String: false") && file.text.contains("kSecAttrAccessibleWhenUnlockedThisDeviceOnly"))
            } else {
                #expect(calls == 0, "\(file.path) calls SecItem")
            }
            #expect(file.text.matches(of: #/\bSec(?:Keychain|Access(?!Control)|ACL|TrustedApplication)[A-Za-z]*\s*\(/#).isEmpty, "\(file.path): a keychain or access-list call")
            #expect(!file.text.contains("kSecAttrAccessGroup") && !file.text.contains("SecKeyCreateRandomKey"), "\(file.path): the Enclave keys are CryptoKit's, held as blobs")
        }
    }

    @Test func theAppNeverStartsStopsOrRestartsTheNodeNorTouchesTheOldApp() throws {
        for file in try code(in: "Sources/vibe-node-window") + (try code(in: "Sources/VibeNode/Window")) {
            #expect(!file.text.contains("Process("), "\(file.path) starts a process")
            // (`ApprovalTiers` names the `stop` kind as a kind the owner's fingerprint isn't asked for; no window code sends it.)
            let sendsStop = file.path.hasSuffix("/ApprovalDescription.swift") ? false : file.text.contains("\"stop\"")
            #expect(!file.text.contains("launchctl") && !file.text.contains("NSWorkspace.shared.launchApplication") && !sendsStop, "\(file.path)")
            #expect(!file.text.contains("/Applications/VibeSwitcher") && !file.text.contains("VibeSwitcher" + ".app"), "\(file.path) names the old app")
            #expect(!file.text.contains("com.vibeswitcher.app"), "\(file.path)")
        }
        // The node never launches the app either.
        for file in try code(in: "Sources/VibeNode") where !file.path.contains("/Window/") {
            #expect(!file.text.contains("Vibe Node.app") && !file.text.contains("node-window"), "\(file.path) names the window app")
        }
    }

    /// The app's halves of review round 2's I3 and I5, which no test can drive (the app is an executable target): Return approves nothing,
    /// a cancelled Enclave dialog tells the node no (so its quiet time starts), and the shipped app reads no scratch home from its environment.
    @Test func theSheetHasNoDefaultApproveACancelledFingerprintDeclinesAndOnlyADebugBuildTakesAScratchHome() throws {
        let sheet = try code(in: "Sources/vibe-node-window").first { $0.path.hasSuffix("/ApprovalSheet.swift") }?.text ?? ""
        #expect(!sheet.isEmpty)
        #expect(!sheet.contains("keyEquivalent = \"\\r\"") && !sheet.contains("keyEquivalent = \"\\n\""), "Return or Enter approves on the sheet")
        let controller = try code(in: "Sources/vibe-node-window").first { $0.path.hasSuffix("/WindowController.swift") }?.text ?? ""
        let failure = try #require(controller.range(of: "switch signer.sign("), "the sheet signs through signer.sign")
        let afterSign = controller[failure.upperBound...]
        let cancelled = try #require(afterSign.range(of: "case .failure"), "a failed signing is handled")
        let success = try #require(afterSign.range(of: "case .success"), "a signature is handled")
        let failureArm = afterSign[cancelled.upperBound..<(success.lowerBound > cancelled.upperBound ? success.lowerBound : afterSign.endIndex)]
        #expect(failureArm.contains("signature: nil"), "a cancelled Enclave dialog doesn't tell the node no")
        let main = try code(in: "Sources/vibe-node-window").first { $0.path.hasSuffix("/main.swift") }?.text ?? ""
        let debug = try #require(main.range(of: "#if DEBUG"), "main.swift has no debug-only part")
        let end = try #require(main.range(of: "#endif", range: debug.upperBound..<main.endIndex))
        for use in main.ranges(of: "VIBESWITCHER_HOME") {
            #expect(use.lowerBound > debug.upperBound && use.upperBound < end.lowerBound, "the shipped app reads VIBESWITCHER_HOME")
        }
    }

    @Test func theSigningKeychainIsLockedAgainAfterEveryScriptThatSignsWithIt() throws {
        let scripts = ["scripts/build-app.sh", "scripts/build-node-window.sh"]
        for path in scripts {
            let lines = try text(path).components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
            let lastSign = try #require(lines.lastIndex { $0.contains("codesign --force") || $0.contains("sign()") || $0.contains("    sign\n") || $0.trimmingCharacters(in: .whitespaces) == "sign" }, "\(path)")
            let lock = try #require(lines.lastIndex { $0.contains("security " + "lock-keychain") }, "\(path) never locks the signing keychain again")
            #expect(lock > lastSign, "\(path): the lock comes after the last signing")
            // The 60 s auto-lock backstop (SIGSTOP and SIGKILL run no exit hook): setup-signing makes the keychain so, and a build sets an older one
            // right after its signing (never before: a locked keychain's settings ask for its password), and nothing removes it.
            let body = try text(path)
            let firstSign = try #require(lines.firstIndex { $0.trimmingCharacters(in: .whitespaces) == "sign" }, "\(path)")
            let autolock = try #require(lines.firstIndex { $0.trimmingCharacters(in: .whitespaces) == "set_short_autolock" }, "\(path) never sets the short auto-lock")
            #expect(autolock > firstSign && autolock < lock, "\(path): the auto-lock is set after the signing and before the lock")
            #expect(body.contains("set-keychain-settings -l -t 60"), "\(path)")
            #expect(!body.contains("set-keychain-settings -l \"$KEYCHAIN\""), "\(path) removes the timeout")
            // And on every way out (an error or Ctrl-C between the unlock and the lock leaves it unlocked otherwise): an exit hook.
            #expect(try text(path).contains("on_exit lock_signing_keychain_on_exit"), "\(path): no exit hook locks the signing keychain")
        }
        // The setup script locks what it made, too.
        #expect(try text("scripts/setup-signing.sh").contains("security " + "lock-keychain \"$KEYCHAIN\""))
        #expect(try text("scripts/setup-signing.sh").contains("set-keychain-settings -l -t 60"), "the keychain is made with the 60 s auto-lock")
    }
}
