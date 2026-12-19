// The Mac login sitting's unlock-signal probe (K-LA-12), built by scripts/mac-measure/lib.sh (mm_t4_build lockwatch).
// Shows nothing, reads no file of the user's.
//   lockwatch watch   (a scratch LaunchAgent's program) logs each com.apple.screenIsLocked / screenIsUnlocked /
//                     screensaver notice it is delivered, and the session dictionary's locked key at that moment; and,
//                     polling every 0.25 s, each change of that key: `t=<epoch s> kind=notify|poll name=… locked=true|
//                     false|absent|nil`. Runs until its job is booted out.
//   lockwatch post    posts one fake com.apple.screenIsUnlocked from this process (a second process, as a program of
//                     the user's could), and says so.
import CoreGraphics
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

func locked() -> String {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return "nil" }
    guard let value = session["CGSSessionScreenIsLocked"] else { return "absent" }
    return (value as? Bool).map { $0 ? "true" : "false" } ?? "other(\(value))"
}

func log(_ kind: String, _ name: String) {
    print(String(format: "t=%.3f", Date().timeIntervalSince1970) + " kind=\(kind) name=\(name) locked=\(locked())")
}

let names = ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked", "com.apple.screensaver.didstart",
             "com.apple.screensaver.didstop"]
switch CommandLine.arguments.dropFirst().first {
case "watch":
    let center = DistributedNotificationCenter.default()
    for name in names {
        center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { note in log("notify", note.name.rawValue) }
    }
    var last = locked()
    log("start", "-")
    Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
        let now = locked()
        if now != last { last = now; log("poll", "change") }
    }
    RunLoop.main.run()
case "post":
    DistributedNotificationCenter.default().postNotificationName(Notification.Name("com.apple.screenIsUnlocked"), object: nil,
                                                                  userInfo: nil, deliverImmediately: true)
    print(String(format: "t=%.3f", Date().timeIntervalSince1970) + " kind=posted name=com.apple.screenIsUnlocked (fake, by pid \(getpid()))")
default:
    FileHandle.standardError.write(Data("usage: lockwatch watch | lockwatch post\n".utf8))
    exit(64)
}
