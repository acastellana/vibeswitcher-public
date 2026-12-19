// The Mac login sitting's keychain probe (K-LA-14, 17, 18, 19, 21), built by scripts/mac-measure/lib.sh (mm_t4_build kc)
// twice: program A, and program B (-D PROGRAM_B: another binary, so not on an item A made). It touches only the
// keychain FILE it is given (a scratch keychain of scripts/lib/scratch-keychain.sh), opened by path; it never makes,
// deletes, locks or unlocks a keychain, never names an access list, and every SecItem query comes from query(), which
// names the keychain and asks with no UI, but `ask`'s first read (K-LA-18's one "Allow", the user's at the keyboard).
// Ctrl-C is ignored (as by the script that runs it): a keychain call is never interrupted.
//
//   kc-a add KEYCHAIN SERVICE ACCOUNT VALUE [GENERIC]    adds an item (VALUE as its data, GENERIC as its generic attribute)
//   kc-a read KEYCHAIN SERVICE ACCOUNT                   reads it, the keychain as the explicit search list
//   kc-a read-list SERVICE ACCOUNT                       reads it from the process's own search list (K-LA-19: run on a
//                                                        scratch keychain's HOME, whose search list is scratch keychains)
//   kc-a update KEYCHAIN SERVICE ACCOUNT NEW             sets its data
//   kc-a cas KEYCHAIN SERVICE ACCOUNT OLD NEW data|generic   sets data NEW (and generic NEW) only where the data (or the
//                                                        generic attribute) is OLD: compare-and-swap, if the store does it
//   kc-a race GO KEYCHAIN SERVICE ACCOUNT OLD NEW data|generic   cas, once the GO file is there (all racers at once)
//   kc-a delete KEYCHAIN SERVICE ACCOUNT                 deletes it
//   kc-a ask KEYCHAIN SERVICE ACCOUNT                    reads it with the UI allowed (MEASURE_ASK=yes only), then once
//                                                        more in the same process with no UI
// Each prints `status=<OSStatus> [value=<data>]` lines; one per call.
import Foundation
import Security

#if PROGRAM_B
let program = "B"
#else
let program = "A"
#endif

func line(_ text: String) { print("kc-\(program): \(text)"); fflush(stdout) }

func open(_ path: String) -> SecKeychain {
    var keychain: SecKeychain?
    // Opening by path reads nothing and asks nothing (the lock-state probe's call, KeychainCallLintTests).
    let opened = SecKeychainOpen(path, &keychain)
    guard opened == errSecSuccess, let keychain else { line("status=\(opened) open failed: \(path)"); exit(3) }
    return keychain
}

/// Every query: a generic password of SERVICE and ACCOUNT, in the keychain named (as the search list to look in, and
/// the keychain to add to), no UI unless `ui`. Only `read-list` passes no keychain (its search list is the scratch
/// HOME's).
func query(_ keychain: SecKeychain?, _ service: String, _ account: String, ui: Bool = false) -> [String: Any] {
    var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account,
                                kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
    if ui { query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIAllow }
    if let keychain { query[kSecMatchSearchList as String] = [keychain]; query[kSecUseKeychain as String] = keychain }
    return query
}

func read(_ keychain: SecKeychain?, _ service: String, _ account: String, what: String) {
    var q = query(keychain, service, account)
    q[kSecReturnData as String] = true
    q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
    var result: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    let value = (result as? Data).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    line("status=\(status) value=\(value) (\(what))")
}

func cas(_ keychain: SecKeychain, _ service: String, _ account: String, old: String, new: String, on: String) {
    var q = query(keychain, service, account)
    if on == "generic" { q[kSecAttrGeneric as String] = Data(old.utf8) } else { q[kSecValueData as String] = Data(old.utf8) }
    let change: [String: Any] = [kSecValueData as String: Data(new.utf8), kSecAttrGeneric as String: Data(new.utf8)]
    q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
    let status = SecItemUpdate(q as CFDictionary, change as CFDictionary)
    line("status=\(status) cas on=\(on) old=\(old) new=\(new) pid=\(getpid())")
}

signal(SIGINT, SIG_IGN)
signal(SIGQUIT, SIG_IGN)
signal(SIGTSTP, SIG_IGN)
signal(SIGHUP, SIG_IGN)
setvbuf(stdout, nil, _IOLBF, 0)
let a = Array(CommandLine.arguments.dropFirst())
func need(_ count: Int) { if a.count < count { line("status=usage arguments: \(a)"); exit(64) } }
need(1)
switch a[0] {
case "add":
    need(5)
    var q = query(open(a[1]), a[2], a[3])
    q[kSecValueData as String] = Data(a[4].utf8)
    if a.count > 5 { q[kSecAttrGeneric as String] = Data(a[5].utf8) }
    q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
    line("status=\(SecItemAdd(q as CFDictionary, nil)) add")
case "read":
    need(4)
    read(open(a[1]), a[2], a[3], what: "read, explicit list")
case "read-list":
    need(3)
    read(nil, a[1], a[2], what: "read, the process's search list")
case "update":
    need(5)
    let change: [String: Any] = [kSecValueData as String: Data(a[4].utf8)]
    var q = query(open(a[1]), a[2], a[3])
    q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
    line("status=\(SecItemUpdate(q as CFDictionary, change as CFDictionary)) update")
case "cas":
    need(7)
    cas(open(a[1]), a[2], a[3], old: a[4], new: a[5], on: a[6])
case "race":
    need(8)
    let keychain = open(a[2])
    // Every racer says it's ready, then waits for the script's GO file: they start their updates at once. Not there in
    // 120 s (the script stopped), it gives up before any keychain call.
    line("ready pid=\(getpid())")
    var waited = 0
    while access(a[1], F_OK) != 0 {
        if waited > 120_000 { line("status=gave-up no GO file in 120 s"); exit(2) }
        usleep(1000)
        waited += 1
    }
    cas(keychain, a[3], a[4], old: a[5], new: a[6], on: a[7])
case "delete":
    need(4)
    var q = query(open(a[1]), a[2], a[3])
    q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
    line("status=\(SecItemDelete(q as CFDictionary)) delete")
case "ask":
    need(4)
    guard ProcessInfo.processInfo.environment["MEASURE_ASK"] == "yes" else {
        line("status=refused ask: MEASURE_ASK=yes isn't set (only the user's measurement scripts set it)")
        exit(65)
    }
    let keychain = open(a[1])
    var ask = query(keychain, a[2], a[3], ui: true)
    ask[kSecReturnData as String] = true
    var result: CFTypeRef?
    let asked = SecItemCopyMatching(ask as CFDictionary, &result) // K-LA-18's one prompt, UI allowed: the user's "Allow"
    line("status=\(asked) (read with the UI allowed: the Keychain's prompt)")
    read(keychain, a[2], a[3], what: "the same process, no UI, right after")
default:
    line("status=usage unknown mode \(a[0])")
    exit(64)
}
