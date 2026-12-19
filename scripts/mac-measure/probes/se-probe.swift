// Measurement SE-1: whether this code identity can use a CryptoKit Secure Enclave key whose use requires the person's
// presence (docs/superpowers/specs/2026-12-08-v2-mac-window.md, Rule 3).
//
// NO keychain call of any kind: nothing here calls SecItem or SecKeychain; the key's blob stays in memory and is dropped
// at exit. Steps, each printed as it ends:
//   1. SecureEnclave.isAvailable, and how the running binary is signed (SecCode: identifier, flags, team, designated requirement).
//   2. Makes a key with access control [.privateKeyUsage, .userPresence]. A failure here is the answer: NO <domain code text>.
//   3. Silent use: signs with an LAContext that may not interact. It must FAIL (presence is enforced by the Enclave,
//      not by us); if it signs, the line is NO ... presence not enforced. No dialog appears in this step.
//   4. The one Touch ID: signs one fixed message with reason text "VibeSwitcher probe: test the Secure Enclave key", then
//      verifies the signature with the public key.
// Last line, exactly one of:
//   OK enclave key, user presence enforced
//   NO <the error's domain, code and text>
//
// Run (the owner, at the keyboard; one Touch ID, and Cancel is a valid answer: it prints NO with the error):
//   swift scripts/mac-measure/probes/se-probe.swift                       (a plain script: the interpreter's own signature)
//   swiftc -O scripts/mac-measure/probes/se-probe.swift -o "$TMPDIR/se-probe" && "$TMPDIR/se-probe"      (an ad hoc / linker-signed binary)
//   the same binary signed with the local identity: see the block at the end of this file.
import CryptoKit
import Foundation
import LocalAuthentication
import Security

func line(_ text: String) { print(text); fflush(stdout) }

func describe(_ error: Error) -> String {
    let e = error as NSError
    return "\(e.domain) \(e.code) \(e.localizedDescription)"
}

func fail(_ error: Error) -> Never {
    line("NO \(describe(error))")
    exit(1)
}

func failText(_ text: String) -> Never {
    line("NO \(text)")
    exit(1)
}

// 1. The Enclave and how this binary is signed.
line("SecureEnclave.isAvailable: \(SecureEnclave.isAvailable)")
guard SecureEnclave.isAvailable else { failText("no Secure Enclave on this Mac") }
var me: SecCode?
if SecCodeCopySelf([], &me) == errSecSuccess, let me {
    var staticCode: SecStaticCode?
    if SecCodeCopyStaticCode(me, [], &staticCode) == errSecSuccess, let staticCode {
        var info: CFDictionary?
        if SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
           let info = info as? [String: Any] {
            let flags = (info[kSecCodeInfoFlags as String] as? UInt32).map { String($0, radix: 16) } ?? "none"
            line("signed: identifier=\(info[kSecCodeInfoIdentifier as String] ?? "none") flags=0x\(flags) team=\(info[kSecCodeInfoTeamIdentifier as String] ?? "none")")
        }
        var requirement: SecRequirement?
        var text: CFString?
        if SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess, let requirement,
           SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text {
            line("designated requirement: \(text)")
        } else {
            line("designated requirement: none")
        }
    } else {
        line("signed: not readable")
    }
}

// 2. The key.
let access: SecAccessControl
do {
    var cfError: Unmanaged<CFError>?
    guard let made = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], &cfError) else {
        fail(cfError!.takeRetainedValue() as Error)
    }
    access = made
}
let maker = LAContext()
maker.localizedReason = "VibeSwitcher probe: test the Secure Enclave key"
let key: SecureEnclave.P256.Signing.PrivateKey
do {
    key = try SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: true, accessControl: access, authenticationContext: maker)
} catch {
    fail(error)
}
line("made: a Secure Enclave key (blob \(key.dataRepresentation.count) bytes, held in memory only)")
let message = Data("vibeswitcher-se-probe-v1".utf8)

// 3. Silent use must fail.
let silent = LAContext()
silent.interactionNotAllowed = true
do {
    let quiet = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: key.dataRepresentation, authenticationContext: silent)
    _ = try quiet.signature(for: message)
    failText("a silent signature succeeded: presence is not enforced by the Enclave")
} catch {
    line("silent use refused, as it must be: \(describe(error))")
}

// 4. The one Touch ID.
let touch = LAContext()
touch.localizedReason = "VibeSwitcher probe: test the Secure Enclave key"
do {
    let live = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: key.dataRepresentation, authenticationContext: touch)
    let started = Date()
    let signature = try live.signature(for: message)
    guard key.publicKey.isValidSignature(signature, for: message) else { failText("the signature didn't verify with the public key") }
    line("signed after \(String(format: "%.1f", Date().timeIntervalSince(started))) s and verified")
} catch {
    fail(error)
}
line("OK enclave key, user presence enforced")

// Signed with the local identity (the owner's call: codesign may ask for the signing keychain's password, as build-app.sh does):
//   swiftc -O scripts/mac-measure/probes/se-probe.swift -o "$TMPDIR/se-probe-signed"
//   codesign --force --options runtime --sign "<the identity's hash from `security find-identity -p codesigning ~/.vibeswitcher/signing/vibeswitcher.keychain-db`>" "$TMPDIR/se-probe-signed"
//   "$TMPDIR/se-probe-signed"
