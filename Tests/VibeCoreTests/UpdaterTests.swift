import Foundation
import Testing
@testable import VibeCore

/// The endpoint's updater (scripts/endpoint/vibeswitcher-endpoint-update; the two-nodes design, "Updates need sudo"; the
/// first review's F5), its own bytes on a scratch root (`FakeRoot`): the toolchain from the manifest inside the
/// updater, verified before it is unpacked; the commit's objects taken by git running as the caller, the root-only
/// clone's id compared with the typed one; the build as the separate build account in its own folders; a staged,
/// atomic publication. A wrong digest, a wrong commit or a failed build changes nothing installed.
struct UpdaterTests {
    private let scratch = Scratch()
    private let commit = FakeRoot.commit("b")

    /// A root with the endpoint installed and published, and the next commit to build.
    private func installed() throws -> FakeRoot {
        let root = try FakeRoot(scratch)
        root.installed()
        try root.commit(commit)
        return root
    }

    /// Nothing installed changed, nothing restarted, the mapping as it was.
    private func expectUnchanged(_ root: FakeRoot, _ before: [String?], sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(root.installedNow == before, sourceLocation: sourceLocation)
        #expect(!root.log.contains { $0.hasPrefix("systemctl") }, "\(root.log)", sourceLocation: sourceLocation)
        #expect(root.served == [443, 47832], sourceLocation: sourceLocation)
        #expect(!root.history.contains { $0.hasPrefix("withdrawn") || $0.hasPrefix("retired") }, "\(root.history)", sourceLocation: sourceLocation)
        #expect(!root.exists("usr/local/libexec/.vibeswitcher-staging"), "no staging left", sourceLocation: sourceLocation)
    }

    @Test func aWrongToolchainDigestChangesNothing() throws {
        let root = try installed()
        let before = root.installedNow
        let run = try root.update(commit, digest: String(repeating: "0", count: 64))
        #expect(run.status == 1, "\(run.stdout)")
        #expect(run.stderr.contains("stopped at toolchain") && run.stderr.contains("it wasn't unpacked, nothing changed"), "\(run.stderr)")
        expectUnchanged(root, before)
        // Never unpacked, never run.
        #expect(!root.exists("usr/local/lib/vibeswitcher-swift/9.9.9") && !root.exists("usr/local/lib/vibeswitcher-swift/.staging"))
        #expect(!root.log.contains { $0.hasPrefix("swift") }, "\(root.log)")
        // A manifest entry that isn't pinned (this build's own, until its digests are set), or no entry for the
        // platform: refused the same way.
        for extra in [["toolchains": ["test": ["version": "9.9.9", "url": "file:///nowhere", "sha256": "TO-PIN"]]], ["platform": "plan9-vax"]] as [[String: Any]] {
            let other = try installed()
            let refused = try other.update(commit, extra: extra)
            #expect(refused.status == 1 && refused.stderr.contains("stopped at toolchain"), "\(refused.stderr)")
            expectUnchanged(other, before)
        }
    }

    /// The repository's own manifest, read from the updater's text: each platform's version, URL and digest.
    static func manifest() throws -> [String: [String: String]] {
        let text = try String(contentsOfFile: FakeRoot.tool(FakeRoot.updater), encoding: .utf8)
        let entry = try NSRegularExpression(pattern: #"    "([a-z0-9._-]+)": \{\n        "version": "([^"]*)",\n        "url": "([^"]*)",\n        "sha256": "([^"]*)",\n    \},"#)
        var found: [String: [String: String]] = [:]
        for match in entry.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let part = { (index: Int) in String(text[Range(match.range(at: index), in: text)!]) }
            found[part(1)] = ["version": part(2), "url": part(3), "sha256": part(4)]
        }
        return found
    }

    static func isPinned(_ digest: String) -> Bool { digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }

    /// The updater's own manifest (the lead's item from part 1's audit): both platforms, swift.org's release archives
    /// over https, and each digest either pinned (64 lowercase hex) or the placeholder, never anything between. **Node
    /// links can't go on over a placeholder** (the kill switch is the flag that says "pinned"): with
    /// `NodeLinks.usersNode` on, every digest must be pinned. And as it stands, each entry does what its digest says:
    /// a placeholder refuses at the toolchain step with nothing changed; a pinned one is past that refusal.
    @Test func theRepositorysManifestIsPinnedBeforeLinksGoOn() throws {
        let manifest = try Self.manifest()
        #expect(Set(manifest.keys) == ["ubuntu24.04-x86_64", "ubuntu24.04-aarch64"], "\(manifest.keys.sorted())")
        for (platform, entry) in manifest.sorted(by: { $0.key < $1.key }) {
            let digest = entry["sha256"] ?? ""
            #expect(entry["url"]?.hasPrefix("https://download.swift.org/swift-\(entry["version"] ?? "?")-release/") == true, "\(platform): \(entry)")
            #expect(Self.isPinned(digest) || digest.hasPrefix("TO-PIN"), "\(platform): a digest is 64 lowercase hex digits or the placeholder")
            if NodeLinks.usersNode { #expect(Self.isPinned(digest), "\(platform): node links are on over an unpinned toolchain") }
            guard !Self.isPinned(digest) else { continue }
            // The placeholder as the repository holds it: refused, nothing downloaded, unpacked or changed.
            let root = try installed()
            let before = root.installedNow
            let refused = try root.update(commit, extra: ["toolchains": manifest, "platform": platform])
            #expect(refused.status == 1 && refused.stderr.contains("stopped at toolchain") && refused.stderr.contains("isn't pinned"), "\(platform): \(refused.stderr)")
            expectUnchanged(root, before)
            #expect(!root.exists("usr/local/lib/vibeswitcher-swift/\(entry["version"] ?? "")"))
        }
        // The two entries are pinned together or not at all.
        #expect(Set(manifest.values.map { Self.isPinned($0["sha256"] ?? "") }).count == 1, "one platform pinned and the other not")
    }

    /// A digest that is nearly one (63 digits, upper case, a space) is no pin: refused as unpinned, nothing changed.
    @Test func aDigestThatIsNotExactlyOneIsNoPin() throws {
        for digest in [String(repeating: "a", count: 63), String(repeating: "A", count: 64), String(repeating: "a", count: 63) + " ", ""] {
            let root = try installed()
            let before = root.installedNow
            let run = try root.update(commit, digest: digest)
            #expect(run.status == 1 && run.stderr.contains("stopped at toolchain") && run.stderr.contains("isn't pinned"), "\(digest): \(run.stderr)")
            expectUnchanged(root, before)
        }
    }

    @Test func aFailedBuildLeavesTheInstalledVersion() throws {
        for flag in ["build-fails", "product-is-link"] {
            let root = try installed()
            let before = root.installedNow
            root.flag(flag)
            let run = try root.update(commit)
            #expect(run.status == 1, "\(flag): \(run.stdout)")
            #expect(run.stderr.contains("stopped at build") && run.stderr.contains("the installed version is unchanged"), "\(flag): \(run.stderr)")
            expectUnchanged(root, before)
        }
        let said = try installed()
        said.flag("build-fails")
        #expect(try said.update(commit).stderr.contains("error: the compile failed"), "the build's last lines are shown")
    }

    @Test func aGoodRunPublishesTheStagedBuild() throws {
        let root = try installed()
        try root.commit(commit, files: ["Resources/endpoint-web/index.html": "<!doctype html>\n", "Resources/endpoint-web/js/page.js": "// page\n"])
        let run = try root.update(commit)
        #expect(run.status == 0, "\(run.stdout)\n\(run.stderr)")
        // The program, built from the typed commit, 0755, by a rename (nothing half-written left beside it).
        let program = root.path("usr/local/libexec/vibeswitcher-endpoint")
        #expect(root.read("usr/local/libexec/vibeswitcher-endpoint") == "endpoint built from \(commit)\n")
        #expect((try FileManager.default.attributesOfItem(atPath: program)[.posixPermissions] as? Int) == 0o755)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path("usr/local/libexec")) == ["vibeswitcher-endpoint"])
        // The units from the commit's templates, for the uid and the standing port; the page files from the commit.
        let service = try #require(root.read("etc/systemd/system/vibeswitcher-endpoint.service"))
        #expect(service.contains("\nEnvironment=VS_OWNER_UID=1000\n") && service.contains("\nEnvironment=VS_ORIGIN_PORT=47832\n") && !service.contains("@"))
        #expect(root.read("etc/systemd/system/vibeswitcher-endpoint.socket")?.contains("\nListenStream=127.0.0.1:847\n") == true)
        #expect(root.read("usr/local/share/vibeswitcher-endpoint/web/index.html") == "<!doctype html>\n")
        #expect(root.read("usr/local/share/vibeswitcher-endpoint/web/js/page.js") == "// page\n")
        // Git read the caller's checkout as the caller (uid 1000), never as root; root indexed the pack, every object
        // checked, and compared the checkout's id.
        let git = root.path("bin/git"), clone = root.path("usr/local/src/vibeswitcher")
        #expect(root.log.contains("setpriv --reuid=1000 --regid=1000 --clear-groups -- \(git) -C \(root.checkout) pack-objects --revs --stdout -q"), "\(root.log)")
        #expect(root.log.contains { $0.hasPrefix("git -C \(clone) ") && $0.hasSuffix("index-pack --stdin --strict") }, "\(root.log)")
        #expect(root.read("usr/local/src/vibeswitcher/.git/last-pack") == "PACK of \(commit) from \(root.checkout)")
        #expect(root.log.contains { $0.hasPrefix("git -C \(clone) ") && $0.hasSuffix("rev-parse HEAD") })
        #expect(!root.exists("usr/local/src/.vibeswitcher-staging"))
        // The build: the verified toolchain's swift, as the build account, static stdlib, the resolved pins only, its
        // home, caches and scratch in the build folder.
        let swift = root.path("usr/local/lib/vibeswitcher-swift/9.9.9/usr/bin/swift"), scratchPath = root.path("var/lib/vibeswitcher-build/scratch")
        #expect(root.log.contains("setpriv --reuid=\(root.uid) --regid=\(getgid()) --init-groups -- \(swift) build --package-path \(clone) --scratch-path \(scratchPath) -c release --product vibeswitcher-endpoint --static-swift-stdlib --only-use-versions-from-resolved-file"), "\(root.log)")
        let built = try #require(root.read("state/built-with"))
        #expect(built.contains(root.path("var/lib/vibeswitcher-build/home")) && built.contains(root.path("var/lib/vibeswitcher-build/cache")), "\(built)")
        #expect((try FileManager.default.attributesOfItem(atPath: root.path("var/lib/vibeswitcher-build"))[.posixPermissions] as? Int) == 0o700)
        // Then the reload and the restart; the mapping stays as it was, published once, by the earlier setup.
        let restart = try #require(root.at("systemctl restart vibeswitcher-endpoint.service")), reload = try #require(root.at("systemctl daemon-reload"))
        #expect(reload < restart)
        #expect(!root.log.contains { $0.hasPrefix("tailscale serve --bg") || $0.contains(" off") }, "\(root.log)")
        #expect(root.served == [443, 47832])

        // The next update finds the verified toolchain there: nothing is downloaded again.
        try FileManager.default.removeItem(atPath: root.path("state/toolchain.tar.gz"))
        let next = FakeRoot.commit("c")
        try root.commit(next)
        let config = try root.updaterConfig(extra: ["toolchains": ["test": ["version": "9.9.9", "url": "file://" + root.path("state/gone.tar.gz"),
                                                                           "sha256": try #require(root.read("usr/local/lib/vibeswitcher-swift/9.9.9/.vibeswitcher-sha256")).trimmingCharacters(in: .whitespacesAndNewlines)]]])
        let second = try root.run(FakeRoot.updater, config: config, [next, "--from", root.checkout])
        #expect(second.status == 0, "\(second.stderr)")
        #expect(root.read("usr/local/libexec/vibeswitcher-endpoint") == "endpoint built from \(next)\n")
        // The page files the commit no longer has are gone with the old folder: an empty one stands in its place.
        #expect(!root.exists("usr/local/share/vibeswitcher-endpoint/web/js/page.js") && !root.exists("usr/local/share/vibeswitcher-endpoint/web/index.html"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path("usr/local/share/vibeswitcher-endpoint/web")).isEmpty)
        // Root never read the product through the build account's folders: it was read as that account.
        let product = root.path("var/lib/vibeswitcher-build/scratch/release/vibeswitcher-endpoint")
        #expect(root.log.contains { $0.hasPrefix("setpriv --reuid=\(root.uid) --regid=\(getgid()) --clear-groups -- ") && $0.hasSuffix(" \(product)") }, "\(root.log)")
    }

    /// The root-only clone must be at exactly the 40 hex digits typed (the Mac's `nodes build-commit`).
    @Test func aCommitThatIsNotTheTypedOneRefuses() throws {
        for flag in ["wrong-head", "source-lacks-commit", "bad-pack"] {
            let root = try installed()
            let before = root.installedNow
            root.flag(flag)
            let run = try root.update(commit)
            #expect(run.status == 1, "\(flag): \(run.stdout)")
            #expect(run.stderr.contains("stopped at commit") && run.stderr.contains("nothing installed changed"), "\(flag): \(run.stderr)")
            expectUnchanged(root, before)
            #expect(!root.log.contains { $0.contains("swift build") }, "\(flag): never built")
        }
        // A commit the source doesn't hold; and anything but 40 lowercase hex digits and an absolute source is usage.
        let root = try installed()
        let before = root.installedNow
        #expect(try root.update(FakeRoot.commit("d")).status == 1)
        expectUnchanged(root, before)
        let fresh = try installed()
        for arguments in [["abc123", "--from", fresh.checkout], [commit.uppercased(), "--from", fresh.checkout], [commit], [commit, "--from", "checkout"],
                          ["--setup"], [commit, "--from", fresh.checkout, "--publish"]] {
            #expect(try fresh.run(FakeRoot.updater, config: try fresh.updaterConfig(), arguments).status == 64, "\(arguments)")
        }
        #expect(fresh.log.isEmpty, "\(fresh.log)")
    }

    /// The commit taking against the real git (every other test's git is a fake that only names things): a scratch
    /// repository of two commits stands for the caller's checkout. The root-only clone ends at exactly the typed
    /// commit's tree, whatever the checkout's working files hold; a commit the checkout doesn't have changes nothing.
    @Test func realGitTakesExactlyTheTypedCommit() throws {
        let root = try FakeRoot(scratch)
        root.installed()
        let identity = Git.environment.merging(["GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "t",
                                                "GIT_COMMITTER_EMAIL": "t@example.com", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]) { $1 }
        @discardableResult func git(_ args: [String], in folder: String) -> String {
            let result = Shell.run(executable: "/usr/bin/git", args: args, in: folder, env: identity, timeout: 60, grace: 1)
            #expect(result.status == 0, "git \(args.joined(separator: " ")): \(result.error)")
            return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        git(["init", "-q"], in: root.checkout)
        for unit in ["vibeswitcher-endpoint.socket", "vibeswitcher-endpoint.service"] {
            root.write("home/user/checkout/scripts/endpoint/units/\(unit)", try String(contentsOfFile: FakeRoot.tool("units/\(unit)"), encoding: .utf8))
        }
        root.write("home/user/checkout/first.txt", "one\n")
        git(["add", "."], in: root.checkout)
        git(["commit", "-qm", "one"], in: root.checkout)
        let first = git(["rev-parse", "HEAD"], in: root.checkout)
        root.write("home/user/checkout/first.txt", "changed\n")
        root.write("home/user/checkout/second.txt", "two\n")
        git(["add", "."], in: root.checkout)
        git(["commit", "-qm", "two"], in: root.checkout)
        let second = git(["rev-parse", "HEAD"], in: root.checkout)
        #expect(first.count == 40 && second.count == 40 && first != second)
        // The checkout's working files aren't the commit: neither reaches root's clone.
        root.write("home/user/checkout/second.txt", "edited and not committed\n")
        root.write("home/user/checkout/untracked.txt", "never added\n")

        let real: [String: Any] = ["git": "/usr/bin/git"]
        let clone = root.path("usr/local/src/vibeswitcher")
        let run = try root.update(second, extra: real)
        #expect(run.status == 0, "\(run.stdout)\n\(run.stderr)")
        #expect(git(["rev-parse", "HEAD"], in: clone) == second)
        #expect(root.read("usr/local/src/vibeswitcher/second.txt") == "two\n" && root.read("usr/local/src/vibeswitcher/first.txt") == "changed\n")
        #expect(!root.exists("usr/local/src/vibeswitcher/untracked.txt"))
        #expect(git(["status", "--porcelain", "--ignored"], in: clone).isEmpty)
        #expect(root.log.contains { $0.hasPrefix("swift build --package-path \(clone) ") }, "\(root.log)")
        #expect(!root.exists("usr/local/src/.vibeswitcher-staging"), "the staged pack is gone")

        // The earlier commit, typed: the clone's tree is exactly that one again (a file of the later commit is gone).
        let back = try root.update(first, extra: real)
        #expect(back.status == 0, "\(back.stderr)")
        #expect(git(["rev-parse", "HEAD"], in: clone) == first)
        #expect(root.read("usr/local/src/vibeswitcher/first.txt") == "one\n" && !root.exists("usr/local/src/vibeswitcher/second.txt"))

        // A commit the checkout doesn't hold: stopped, nothing installed changed, nothing built.
        let before = root.installedNow, builds = root.log.filter { $0.hasPrefix("swift build") }.count
        let missing = try root.update(String(repeating: "1", count: 40), extra: real)
        #expect(missing.status == 1 && missing.stderr.contains("stopped at commit") && missing.stderr.contains("nothing installed changed"), "\(missing.stderr)")
        #expect(root.installedNow == before && root.log.filter { $0.hasPrefix("swift build") }.count == builds)
        #expect(git(["rev-parse", "HEAD"], in: clone) == first)
    }

    /// The updated endpoint doesn't come back holding the backend as it must: the standing mapping comes off (read
    /// back, recorded), and nothing is published.
    @Test func anEndpointThatDoesNotVerifyAfterTheRestartLosesItsMapping() throws {
        let root = try installed()
        try FileManager.default.removeItem(atPath: root.path("run/vibeswitcher-endpoint/pin"))
        root.flag("no-pin")
        let run = try root.update(commit)
        #expect(run.status == 1 && run.stderr.contains("stopped at restart"), "\(run.stderr)")
        #expect(root.served == [443])
        #expect(root.history.last?.hasPrefix("withdrawn 47832 verified") == true, "\(root.history)")
        #expect(!root.log.contains { $0.hasPrefix("tailscale serve --bg") })
    }

    /// The pin the running endpoint wrote before the update isn't the updated endpoint's: it's cleared before the
    /// restart, so an updated endpoint that writes none doesn't verify (the blind check: the old pin passed).
    @Test func theOldPinDoesNotVerifyTheUpdatedEndpoint() throws {
        let root = try installed()
        root.flag("no-pin")
        let run = try root.update(commit)
        #expect(run.status == 1 && run.stderr.contains("stopped at restart") && run.stderr.contains("hasn't written"), "\(run.stderr)")
        #expect(root.served == [443])
        #expect(root.history.last?.hasPrefix("withdrawn 47832 verified") == true, "\(root.history)")
    }

    /// The setup line run again over a published origin, its endpoint then not verifying: the standing mapping comes
    /// off as it does for an update (the blind check: it stayed up while the run said nothing was published). A
    /// withdrawal that doesn't verify is never "nothing is published": it says so, and is recorded for the guard.
    @Test func aSetupRunAgainWhoseEndpointFailsTakesTheStandingMappingOff() throws {
        let root = try installed()
        root.flag("no-pin")
        let run = try root.setup(commit)
        #expect(run.status == 1 && run.stderr.contains("stopped at migration step 3"), "\(run.stderr)")
        #expect(run.stderr.contains("nothing is published (port 47832 taken off and read back)"), "\(run.stderr)")
        #expect(root.served == [443])
        #expect(root.history.last?.hasPrefix("withdrawn 47832 verified the setup's endpoint didn't verify") == true, "\(root.history)")

        let stuck = try installed()
        stuck.flag("no-pin")
        stuck.flag("off-ignored")
        let again = try stuck.setup(commit)
        #expect(again.status == 1 && again.stderr.contains("port 47832 may still be published") && !again.stderr.contains("nothing is published"), "\(again.stderr)")
        #expect(stuck.served == [443, 47832])
        #expect(stuck.history.last?.hasPrefix("withdrawn 47832 unverified") == true, "\(stuck.history)")
    }

    /// Republication reads the record, never the journal. Withdrawn by the guard for a cause that left custody sure
    /// (a lowered sysctl, verified): the same port again, nothing asked. Custody in doubt since the publication (the
    /// socket unit lost while the mapping stood, or a withdrawal that didn't verify): that origin is retired and a
    /// never-used port confirmed and published instead.
    @Test func custodyDoubtRetiresTheOrigin() throws {
        let sure = try installed()
        sure.serve([443: "127.0.0.1:8443"])
        sure.record(["unhealthy sysctl: ip_unprivileged_port_start is 80, so an account could bind port 847", "withdrawn 47832 verified read back: gone", "healthy"])
        let again = try sure.update(commit)
        #expect(again.status == 0, "\(again.stdout)\n\(again.stderr)")
        #expect(sure.history.suffix(1) == ["published 47832 127.0.0.1:847"] && sure.read("state/tty-out") == nil, "\(sure.history)")
        #expect(sure.served == [443, 47832])

        let doubts: [[String]] = [
            ["unhealthy socket-unit: no uid-0 LISTEN row on 127.0.0.1:847 (the socket unit isn't listening)", "withdrawn 47832 verified read back: gone", "healthy"],
            ["unhealthy sysctl: ip_unprivileged_port_start is 80; socket-unit: unknown: no answer within 5 s", "withdrawn 47832 verified read back: gone"],
            ["unhealthy rootlesskit: /usr/bin/rootlesskit carries a bind capability (=ep)", "withdrawn 47832 unverified port 47832 is still served"],
        ]
        for (index, events) in doubts.enumerated() {
            let root = try installed()
            // The last case's mapping still stands: the updater takes it off itself before it retires the port.
            if index < 2 { root.serve([443: "127.0.0.1:8443"]) }
            root.record(events)
            root.write("state/tty-in", "yes\n")
            let run = try root.update(commit)
            #expect(run.status == 0, "\(events): \(run.stdout)\n\(run.stderr)")
            #expect(root.served == [443, 47833], "\(events): \(root.served)")
            let retired = try #require(root.history.firstIndex { $0.hasPrefix("retired 47832 custody in doubt") }, "\(root.history)")
            #expect(root.history[retired...].contains("chosen 47833") && root.history.last == "published 47833 127.0.0.1:847", "\(root.history)")
            #expect(root.read("etc/systemd/system/vibeswitcher-endpoint.service")?.contains("VS_ORIGIN_PORT=47833\n") == true)
            #expect(root.read("state/tty-out")?.contains("will be port 47833") == true)
            if index == 2 { #expect(root.history.contains { $0.hasPrefix("withdrawn 47832 verified") }, "\(root.history)") }
            // Retired for good: a later update publishes nothing on it.
            let later = try root.update(commit)
            #expect(later.status == 0 && root.served == [443, 47833], "\(later.stderr)")
        }
        // In doubt, and the retiring isn't confirmed with a new port: nothing is published.
        let refused = try installed()
        refused.serve([443: "127.0.0.1:8443"])
        refused.record(doubts[0])
        refused.write("state/tty-in", "no\n")
        #expect(try refused.update(commit).status == 1)
        #expect(refused.served == [443] && !refused.log.contains { $0.hasPrefix("tailscale serve --bg") })
    }

    /// The guard's check stands between the updater and any publication.
    @Test func nothingIsPublishedWhileTheGuardsCheckFails() throws {
        let root = try installed()
        root.serve([443: "127.0.0.1:8443"])
        root.record(["unhealthy sysctl: ip_unprivileged_port_start is 80, so an account could bind port 847", "withdrawn 47832 verified read back: gone"])
        root.write("usr/bin/rootlesskit", "binary")
        root.write("state/getcap", "\(root.path("usr/bin/rootlesskit")) cap_net_bind_service=ep\n")
        let run = try root.update(commit)
        #expect(run.status == 1 && run.stderr.contains("stopped at publish") && run.stderr.contains("carries a bind capability"), "\(run.stderr)")
        #expect(root.served == [443] && !root.log.contains { $0.hasPrefix("tailscale serve --bg") })
    }
}
