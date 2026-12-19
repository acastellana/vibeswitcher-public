import Foundation
import Testing
@testable import VibeCore

/// The Mac's setup lines (`MacNodeSetup`; the two-node design's T0): the copy's script run as it is under `/bin/sh`,
/// with every root path pointed at a scratch folder, an empty PATH (only a program named by absolute path can run)
/// and fakes that log each call, as `EndpointSetupTests` runs linuxhost's. The copy is published only after the staged
/// copy verified as Tailscale's; a copy that doesn't verify leaves what was there; a folder another account could
/// write stops the line before anything is copied.
struct MacNodeSetupTests {
    private let scratch = Scratch()

    struct Run {
        var status: Int32
        var stdout: String
        var stderr: String
        var log: [String]
        var root: URL

        func file(_ path: String) -> String? { try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        func at(_ prefix: String) -> Int? { log.firstIndex { $0.hasPrefix(prefix) } }
    }

    /// The fakes: each logs its name and arguments. `stat` answers root's 0755 but for FAKE_BAD_DIR; `ls` (the
    /// folder's listing with its access control list) one line, a list's line after it for a folder matching
    /// FAKE_ACL_DIR, nothing and a failure for one matching FAKE_UNREAD_DIR. `install` makes the folder with its `-m` mode, `ditto` copies the
    /// bundle for real and logs the mode of the folder it copies into as it is then, `codesign` answers
    /// FAKE_CODESIGN (0 when unset), `defaults` the version.
    static let fakes: [String: String] = [
        "stat": """
            #!/bin/sh
            echo "stat $*" >> "$FAKE_LOG"
            for last in "$@"; do :; done
            if [ "$last" = "${FAKE_BAD_DIR:-}" ]; then echo "$FAKE_BAD_MODE"; exit 0; fi
            echo 0:755
            """,
        "ls": """
            #!/bin/sh
            echo "ls $*" >> "$FAKE_LOG"
            for last in "$@"; do :; done
            case $last in ${FAKE_UNREAD_DIR:-//none}) exit 1;; esac
            echo "drwxr-xr-x  5 root  wheel  160 Oct 31 14:26 $last"
            case $last in ${FAKE_ACL_DIR:-//none}) echo " 0: group:everyone allow add_file,add_subdirectory,delete_child";; esac
            """,
        "install": """
            #!/bin/sh
            echo "install $*" >> "$FAKE_LOG"
            mode=755
            while [ $# -gt 1 ]; do if [ "$1" = -m ]; then mode=$2; fi; shift; done
            PATH=/usr/bin:/bin
            mkdir -p "$1" && chmod "$mode" "$1"
            """,
        "ditto": """
            #!/bin/sh
            PATH=/usr/bin:/bin
            for last in "$@"; do :; done
            echo "ditto $* (into a folder of mode $(ls -ld "$(dirname "$last")" | cut -c1-10))" >> "$FAKE_LOG"
            shift $(($# - 2))
            exec cp -R "$1" "$2"
            """,
        "chown": "#!/bin/sh\necho \"chown $*\" >> \"$FAKE_LOG\"\n",
        "chmod": "#!/bin/sh\necho \"chmod $*\" >> \"$FAKE_LOG\"\n",
        "codesign": """
            #!/bin/sh
            echo "codesign $*" >> "$FAKE_LOG"
            exit ${FAKE_CODESIGN:-0}
            """,
        "defaults": "#!/bin/sh\necho \"defaults $*\" >> \"$FAKE_LOG\"\necho 1.104.7\n",
        "rm": """
            #!/bin/sh
            echo "rm $*" >> "$FAKE_LOG"
            PATH=/usr/bin:/bin exec rm "$@"
            """,
        "mv": """
            #!/bin/sh
            echo "mv $*" >> "$FAKE_LOG"
            PATH=/usr/bin:/bin exec mv "$@"
            """,
    ]

    /// `script` with its root paths pointed into `root`: the app under `Applications`, the copy's folders under
    /// `local`, every program under `bin`.
    static func pointed(_ script: String, at root: URL) -> String {
        var pointed = script.replacingOccurrences(of: MacNodeSetup.tailscaleApp, with: root.appendingPathComponent("Applications/Tailscale.app").path)
            .replacingOccurrences(of: "/usr/local/libexec", with: root.appendingPathComponent("local/libexec").path)
        for program in MacNodeSetup.programs {
            pointed = pointed.replacingOccurrences(of: program + " ", with: root.appendingPathComponent("bin/" + (program as NSString).lastPathComponent).path + " ")
        }
        return pointed
    }

    /// Runs the copy's script as sudo would from uid 501.
    func run(uid: String? = "501", env: [String: String] = [:], prepare: (URL) throws -> Void = { _ in }) throws -> Run {
        let root = scratch.url("mac-setup")
        for folder in ["bin", "local", "Applications/Tailscale.app/Contents/MacOS"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for (name, text) in Self.fakes { try installScript(text, at: root.appendingPathComponent("bin/\(name)")) }
        try "the app's program\n".write(to: root.appendingPathComponent("Applications/Tailscale.app/Contents/MacOS/Tailscale"), atomically: true, encoding: .utf8)
        try prepare(root)
        let log = root.appendingPathComponent("log"), out = root.appendingPathComponent("stdout"), errors = root.appendingPathComponent("stderr")
        for file in [log, out, errors] { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", Self.pointed(MacNodeSetup.tailscaleCopyScript, at: root)]
        var environment = ["PATH": "/nonexistent", "FAKE_LOG": log.path].merging(env) { $1 }
        if let uid { environment["SUDO_UID"] = uid }
        process.environment = environment
        process.standardInput = FileHandle(forReadingAtPath: "/dev/null")
        process.standardOutput = try FileHandle(forWritingTo: out)
        process.standardError = try FileHandle(forWritingTo: errors)
        try process.run()
        guard waitForEnd(process) else { throw CocoaError(.executableLoad) }
        return Run(status: process.terminationStatus, stdout: (try? String(contentsOf: out, encoding: .utf8)) ?? "",
                   stderr: (try? String(contentsOf: errors, encoding: .utf8)) ?? "",
                   log: ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init), root: root)
    }

    private static let copy = "local/libexec/vibeswitcher/Tailscale.app/Contents/MacOS/Tailscale"

    @Test func theCopyIsPublishedOnlyAfterTheStagedCopyVerified() throws {
        let run = try run()
        #expect(run.status == 0, "\(run.stderr)\n\(run.log)")
        #expect(run.file(Self.copy) == "the app's program\n")
        let folder = run.root.appendingPathComponent("local/libexec/vibeswitcher").path
        let staged = folder + "/.staging/Tailscale.app"
        // Copied into the staging folder, made root's alone, verified there against Tailscale's requirement, then renamed.
        let copied = try #require(run.at("ditto --noqtn --noacl \(run.root.path)/Applications/Tailscale.app \(staged)"), "\(run.log)")
        let owned = try #require(run.at("chown -R -h root:wheel \(staged)"), "\(run.log)")
        let closed = try #require(run.at("chmod -R ug-s,go-w \(staged)"), "\(run.log)")
        let verified = try #require(run.at("codesign --verify --deep --strict -R =\(MacNodeSetup.tailscaleRequirement) \(staged)"), "\(run.log)")
        let published = try #require(run.at("mv \(staged) \(folder)/Tailscale.app"), "\(run.log)")
        #expect(copied < owned && owned < closed && closed < verified && verified < published, "\(run.log)")
        #expect(!FileManager.default.fileExists(atPath: folder + "/.staging"))
        // Both folders made as root's, never through a link; the chain above them checked first.
        #expect(run.at("install -d -o root -g wheel -m 0755 \(run.root.path)/local/libexec") != nil && run.at("install -d -o root -g wheel -m 0755 \(folder)") != nil, "\(run.log)")
        #expect(["/", "/usr", "/usr/local"].allSatisfy { run.log.contains("stat -f %u:%Lp \($0)") }, "\(run.log)")
        #expect(run.stdout.contains("copied Tailscale 1.104.7") && run.stdout.contains("vibeswitcher nodes show"), "\(run.stdout)")
        // The requirement names Tailscale's standalone app and its team, by a Developer ID chain.
        #expect(MacNodeSetup.tailscaleRequirement.contains("identifier io.tailscale.ipn.macsys") && MacNodeSetup.tailscaleRequirement.contains("certificate leaf[subject.OU] = W5364U7YZB")
            && MacNodeSetup.tailscaleRequirement.hasPrefix("anchor apple generic and "))
    }

    /// The blind check's finding: `ditto` as root keeps the source's owners, modes and ACLs, and the `chown` after it
    /// revokes neither a descriptor opened meanwhile nor an ACL. So the copy is made where only root can reach it (a
    /// folder made new, root's, 0700, before `ditto` runs), without the source's ACLs, and is stripped of any ACL and
    /// set-id bit before its signature is read and it is renamed out.
    @Test func theCopyIsStagedWhereOnlyRootCanReachItAndCarriesNoACL() throws {
        let run = try run { root in
            // A staging folder left by a run that stopped, open to all: never reused.
            let left = root.appendingPathComponent("local/libexec/vibeswitcher/.staging")
            try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: left.path)
            try "planted\n".write(to: left.appendingPathComponent("planted"), atomically: true, encoding: .utf8)
        }
        #expect(run.status == 0, "\(run.stderr)\n\(run.log)")
        let folder = run.root.appendingPathComponent("local/libexec/vibeswitcher").path
        let stage = folder + "/.staging", staged = stage + "/Tailscale.app"
        let cleared = try #require(run.log.firstIndex { $0.hasPrefix("rm ") && $0.contains(" \(stage) ") }, "\(run.log)")
        let made = try #require(run.at("install -d -o root -g wheel -m 0700 \(stage)"), "\(run.log)")
        let copied = try #require(run.at("ditto --noqtn --noacl "), "\(run.log)")
        #expect(run.log[copied] == "ditto --noqtn --noacl \(run.root.path)/Applications/Tailscale.app \(staged) (into a folder of mode drwx------)", "\(run.log[copied])")
        let owned = try #require(run.at("chown -R -h root:wheel \(staged)"), "\(run.log)")
        let noACL = try #require(run.at("chmod -R -N \(staged)"), "\(run.log)")
        let noSetID = try #require(run.at("chmod -R ug-s,go-w \(staged)"), "\(run.log)")
        let verified = try #require(run.at("codesign --verify "), "\(run.log)")
        let published = try #require(run.at("mv \(staged) \(folder)/Tailscale.app"), "\(run.log)")
        #expect(cleared < made && made < copied && copied < owned && owned < noACL && noACL < noSetID && noSetID < verified && verified < published, "\(run.log)")
        // Nothing of the bundle is ever written straight into the copy's own folder, which others can read.
        #expect(!run.log.contains { $0.hasPrefix("ditto") && !$0.contains(" \(stage)/") }, "\(run.log)")
        #expect(!FileManager.default.fileExists(atPath: stage) && run.file(Self.copy) == "the app's program\n")
    }

    @Test func aCopyThatDoesNotVerifyLeavesWhatWasThere() throws {
        let run = try run(env: ["FAKE_CODESIGN": "3"]) { root in
            let there = root.appendingPathComponent("local/libexec/vibeswitcher/Tailscale.app/Contents/MacOS")
            try FileManager.default.createDirectory(at: there, withIntermediateDirectories: true)
            try "the copy made before\n".write(to: there.appendingPathComponent("Tailscale"), atomically: true, encoding: .utf8)
        }
        #expect(run.status == 1 && run.stderr.contains("stopped, nothing installed"), "\(run.stderr)")
        #expect(run.file(Self.copy) == "the copy made before\n")
        #expect(!FileManager.default.fileExists(atPath: run.root.appendingPathComponent("local/libexec/vibeswitcher/.staging").path), "the staged copy is gone")
        #expect(!run.log.contains { $0.hasPrefix("mv ") }, "\(run.log)")
    }

    @Test func aNewCopyReplacesTheOldOne() throws {
        let run = try run { root in
            let there = root.appendingPathComponent("local/libexec/vibeswitcher/Tailscale.app/Contents/MacOS")
            try FileManager.default.createDirectory(at: there, withIntermediateDirectories: true)
            try "the copy made before\n".write(to: there.appendingPathComponent("Tailscale"), atomically: true, encoding: .utf8)
            try "left by an older Tailscale\n".write(to: there.appendingPathComponent("Gone"), atomically: true, encoding: .utf8)
        }
        #expect(run.status == 0, "\(run.stderr)\n\(run.log)")
        #expect(run.file(Self.copy) == "the app's program\n")
        #expect(run.file("local/libexec/vibeswitcher/Tailscale.app/Contents/MacOS/Gone") == nil, "the old copy is replaced whole, not merged into")
        #expect(!FileManager.default.fileExists(atPath: run.root.appendingPathComponent("local/libexec/vibeswitcher/.Tailscale.app.old").path))
    }

    @Test func aFolderAnotherAccountCouldWriteStopsItBeforeAnythingIsCopied() throws {
        for (folder, mode, words) in [("/usr/local", "0:775", "writable by others than root"), ("/usr", "501:755", "not owned by root")] {
            let run = try run(env: ["FAKE_BAD_DIR": folder, "FAKE_BAD_MODE": mode])
            #expect(run.status == 1 && run.stderr.contains("stopped: \(folder) is \(words)"), "\(run.stderr)")
            #expect(!run.log.contains { $0.hasPrefix("ditto") || $0.hasPrefix("install") }, "\(run.log)")
        }
        // The copy's own folder, a link: never written through.
        let linked = try run { root in
            try FileManager.default.createDirectory(at: root.appendingPathComponent("local/elsewhere"), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("local/libexec"), withDestinationURL: root.appendingPathComponent("local/elsewhere"))
        }
        #expect(linked.status == 1 && linked.stderr.contains("is a link"), "\(linked.stderr)")
        #expect(!linked.log.contains { $0.hasPrefix("ditto") })
    }

    /// The audit's F2: owner and mode bits aren't all that lets another account write a folder: an access control list
    /// can too, and `stat` shows none. So each folder of the chain is also listed with its list (`ls -lde`: one line
    /// when it carries none), as the root helper refuses such a folder (`MacTrustHelper.rootsAlone`). A list, or a
    /// listing that fails, stops the line: nothing is copied.
    @Test func aFolderCarryingAnAccessControlListStopsItBeforeAnythingIsCopied() throws {
        for folder in ["/", "/usr", "/usr/local"] {
            let run = try run(env: ["FAKE_ACL_DIR": folder])
            #expect(run.status == 1 && run.stderr.contains("stopped: \(folder) carries an access control list"), "\(folder): \(run.stderr)")
            #expect(!run.log.contains { $0.hasPrefix("ditto") || $0.hasPrefix("install") }, "\(run.log)")
        }
        // The folders the line makes itself (or finds there): checked the same once made.
        for made in ["local/libexec", "local/libexec/vibeswitcher"] {
            let run = try run(env: ["FAKE_ACL_DIR": "*/" + made])
            #expect(run.status == 1 && run.stderr.contains("/\(made) carries an access control list"), "\(made): \(run.stderr)")
            #expect(!run.log.contains { $0.hasPrefix("ditto") }, "\(run.log)")
        }
        // A listing that can't be had is no proof there is none.
        let unread = try run(env: ["FAKE_UNREAD_DIR": "/usr"])
        #expect(unread.status == 1 && unread.stderr.contains("stopped: the access control list of /usr cannot be read"), "\(unread.stderr)")
        #expect(!unread.log.contains { $0.hasPrefix("ditto") || $0.hasPrefix("install") }, "\(unread.log)")
        // With none anywhere, every folder of the chain was listed.
        let clean = try run()
        let folder = clean.root.appendingPathComponent("local/libexec/vibeswitcher").path
        #expect(clean.status == 0, "\(clean.stderr)")
        for listed in ["/", "/usr", "/usr/local", clean.root.appendingPathComponent("local/libexec").path, folder] {
            #expect(clean.log.contains("ls -lde \(listed)"), "\(listed) isn't listed: \(clean.log)")
        }
    }

    @Test func onlyThroughSudoFromTheUsersAccountAndOnlyTheStandaloneApp() throws {
        for uid in [nil, "0", "5o1"] {
            let run = try run(uid: uid)
            #expect(run.status == 1 && run.stderr.contains("run it with sudo from your own account") && run.log.isEmpty, "\(uid ?? "none"): \(run.stderr) \(run.log)")
        }
        let none = try run { try FileManager.default.removeItem(at: $0.appendingPathComponent("Applications/Tailscale.app")) }
        #expect(none.status == 1 && none.stderr.contains("no Tailscale app at") && !none.log.contains { $0.hasPrefix("ditto") }, "\(none.stderr)")
    }

    /// The line is one paste: `sudo -k`, the system's shell, the script in single quotes with none inside it, every
    /// program by an absolute path of the system's.
    @Test func theLineIsOnePaste() {
        let line = MacNodeSetup.tailscaleCopyLine
        #expect(line.hasPrefix("sudo -k /bin/sh -c '") && line.hasSuffix("'") && !line.contains("\n"))
        #expect(!MacNodeSetup.tailscaleCopyScript.contains("'"))
        var rest = MacNodeSetup.tailscaleCopyScript
        for program in MacNodeSetup.programs {
            #expect(rest.contains(program + " "), "\(program) isn't used")
            rest = rest.replacingOccurrences(of: program + " ", with: "")
        }
        // Nothing else is run by a bare name: what is left names no other program before an argument.
        for word in ["ditto ", "codesign ", "chown ", "chmod ", "install ", "defaults ", "stat ", " rm ", " mv ", "cp ", " ls ", "(ls "] {
            #expect(!rest.contains(word), "\(word)is run by a bare name")
        }
        #expect(MacNodeSetup.addLine(node: "node \(String(repeating: "a", count: 64)) nAbC123CNTRL linuxhost.tail1234.ts.net", from: 0)
            == "sudo -k '/Library/Application Support/VibeSwitcher/vibeswitcher-trust' --add 'node \(String(repeating: "a", count: 64)) nAbC123CNTRL linuxhost.tail1234.ts.net' --from 0")
        #expect(MacNodeSetup.removeLine(stableID: "nAbC123CNTRL", from: 4) == "sudo -k '/Library/Application Support/VibeSwitcher/vibeswitcher-trust' --remove 'nAbC123CNTRL' --from 4")
    }
}
