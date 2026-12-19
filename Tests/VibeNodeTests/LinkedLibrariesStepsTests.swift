import Foundation
import Testing

/// scripts/install-node.sh's linked-library sets (ST-D12) against the build's linkage, here and along the history.
///
/// Once a build is installed, only its installer installs the next (ST-D9), and it takes a build whose every product
/// links exactly one of the sets it lists (`accepted_sets`). So a build that links a new set can be installed only by an
/// installer that already lists it: a change of the set takes two steps, first a build whose installer accepts both (and
/// links the old), then the build that links the new one (docs/process/v2-server-runbook.md, "2d"). 0c7c25c27 changed
/// the set in the same step as the linkage (OpenSSL 3, the Linux dial's TLS), and every node installed before it was
/// stuck (2026-12-03: linuxhost on 3188e974, the PC on a00cbf54; the runbook's 2c gets them across).
///
/// A step is a commit of HEAD's first-parent line (the line v2 moves along, merge by merge) against its first parent.
/// What a commit links is what its installer declares (`linked_set`), or before that declaration, the C and C++ runtime's
/// five and Package.swift's Linux `linkedLibrary` names by their sonames. What a commit's installer accepts is its
/// `accepted_sets`, or before them its one `allowed_needed`. Run on the Mac; a shallow checkout (CI's) has no line to
/// read, and the lead's merge, which runs the whole suite on the join's history, does.
@Suite struct LinkedLibrariesStepsTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// What swift_static's static-stdlib-args.lnk links dynamically (ST-D12; S4c's spike): every build links these.
    static let runtime: Set<String> = ["libc.so.6", "libm.so.6", "libstdc++.so.6", "libgcc_s.so.1", "ld-linux-x86-64.so.2"]
    /// Package.swift's Linux `linkedLibrary` names, by the soname the distribution's library has. A name not here fails
    /// the lint: add it with its soname (and to the installer's sets, a step before the build links it).
    static let sonames = ["ssl": "libssl.so.3", "crypto": "libcrypto.so.3"]
    /// The steps that changed the linkage outside what the step before accepted, before this lint: each stranded the nodes
    /// installed before it (the runbook's 2c). No other is allowed. Each is looked for on the line it is on: v2's
    /// first-parent line has the join's steps inside its promotions, and lists its own.
    static let strandedBefore: [String: String] = [
        "1a48113f6affe1fd8496349059d497313f7b2e65":
            "the join's merge of import/v2-linux-tls (2026-12-03): links OpenSSL 3 in the step whose installer (0c7c25c27) first accepts it",
        "d927798e3c10d0064d7ba23be836365f5ed13cee":
            "v2's fourth promotion (the join's round 35): brings the join's OpenSSL 3 to v2's own first-parent line in one step",
    ]

    /// An installer's sets, read from its text: `accepted_sets` (or before them, `allowed_needed` alone) and its declared
    /// `linked_set` (nil before the declaration); nil when it has neither form.
    static func installerSets(_ text: String) -> (accepted: [Set<String>], linked: Set<String>?)? {
        let lines = text.components(separatedBy: "\n")
        func words(_ quoted: String) -> Set<String> { Set(quoted.split(separator: " ").map(String.init)) }
        func value(_ line: String, after prefix: String) -> String? {
            guard line.hasPrefix(prefix), line.hasSuffix("\""), line.count > prefix.count else { return nil }
            return String(line.dropFirst(prefix.count).dropLast())
        }
        var accepted: [Set<String>] = []
        if let start = lines.firstIndex(of: "    local -r accepted_sets=(") {
            for line in lines[(start + 1)...] {
                if line == "    )" { break }
                guard let set = value(line, after: "        \"") else { return nil }
                accepted.append(words(set))
            }
        } else if let line = lines.first(where: { $0.hasPrefix("    local -r allowed_needed=\"") }),
                  let set = value(line, after: "    local -r allowed_needed=\"") {
            accepted = [words(set)]
        }
        guard !accepted.isEmpty else { return nil }
        let linked = lines.lazy.compactMap { value($0, after: "    local -r linked_set=\"") }.first.map(words)
        return (accepted, linked)
    }

    /// What Package.swift's Linux package links beyond the runtime, by soname; nil when it names a library `sonames`
    /// doesn't know. The Linux package is the text between its `#if os(Linux)` and the `#else` after it.
    static func packageLinkage(_ text: String) -> Set<String>? {
        guard let start = text.range(of: "#if os(Linux)"), let end = text.range(of: "\n#else", range: start.upperBound..<text.endIndex) else {
            return runtime
        }
        let linux = String(text[start.upperBound..<end.lowerBound])
        var linked = runtime
        var rest = linux[...]
        while let found = rest.range(of: ".linkedLibrary(\"") {
            rest = rest[found.upperBound...]
            guard let close = rest.firstIndex(of: "\"") else { return nil }
            guard let soname = sonames[String(rest[..<close])] else { return nil }
            linked.insert(soname)
        }
        return linked
    }

    static func git(_ arguments: [String]) async throws -> CommandRun {
        try await run(URL(fileURLWithPath: "/usr/bin/git"), ["-C", repo.path] + arguments,
                      environment: ["PATH": "/usr/bin:/bin", "HOME": "/nonexistent", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"])
    }

    /// This tree's installer declares what its build links, and that set is one it accepts (a first install installs
    /// the commit with its own installer) and the one Package.swift's Linux package links.
    @Test func theInstallerDeclaresWhatItsBuildLinksAndAcceptsIt() throws {
        let script = try String(contentsOf: Self.repo.appendingPathComponent("scripts/install-node.sh"), encoding: .utf8)
        let sets = try #require(Self.installerSets(script), "scripts/install-node.sh has no accepted_sets")
        let linked = try #require(sets.linked, "scripts/install-node.sh declares no linked_set: what this commit's build links")
        #expect(sets.accepted.contains(linked), "linked_set \(linked.sorted()) isn't one of accepted_sets \(sets.accepted.map { $0.sorted() })")
        let package = try String(contentsOf: Self.repo.appendingPathComponent("Package.swift"), encoding: .utf8)
        let links = try #require(Self.packageLinkage(package), "Package.swift's Linux package links a library LinkedLibrariesStepsTests.sonames doesn't name")
        #expect(links == linked, "Package.swift's Linux package links \(links.sorted()); install-node.sh's linked_set says \(linked.sorted())")
        // Every set lists the runtime's five: the static stdlib links them all.
        for set in sets.accepted { #expect(Self.runtime.isSubset(of: set), "\(set.sorted()) lacks the runtime's \(Self.runtime.subtracting(set).sorted())") }
    }

    /// No step of HEAD's first-parent line links a set its first parent's installer doesn't accept, but the ones listed
    /// (`strandedBefore`): an installed build always installs the next step.
    @Test func noStepLinksASetTheStepBeforeDoesntAccept() async throws {
        guard try await Self.git(["rev-parse", "--is-shallow-repository"]).output.trimmingCharacters(in: .whitespacesAndNewlines) == "false" else { return }
        let listed = try await Self.git(["rev-list", "--first-parent", "HEAD", "--", "Package.swift", "scripts/install-node.sh"])
        try #require(listed.status == 0, "\(listed.errors)")
        let steps = listed.output.split(separator: "\n").map(String.init)
        func blob(_ commit: String, _ path: String) async throws -> String? {
            let shown = try await Self.git(["cat-file", "blob", "\(commit):\(path)"])
            return shown.status == 0 ? shown.output : nil
        }
        /// What `commit` links, and the sets its installer accepts (nil: none, before the install script).
        func sets(_ commit: String) async throws -> (linked: Set<String>?, accepted: [Set<String>]?) {
            let installer = try await blob(commit, "scripts/install-node.sh").flatMap(Self.installerSets)
            if let declared = installer?.linked { return (declared, installer?.accepted) }
            let package = try await blob(commit, "Package.swift").flatMap(Self.packageLinkage)
            return (package, installer?.accepted)
        }
        var stranded: [String: String] = [:]
        for step in steps {
            let parent = try await Self.git(["rev-parse", "--verify", "-q", step + "^1"])
            guard parent.status == 0 else { continue }
            let before = try await sets(parent.output.trimmingCharacters(in: .whitespacesAndNewlines))
            let after = try await sets(step)
            guard let linked = after.linked else {
                Issue.record("\(step): its linkage can't be read (a Linux linkedLibrary LinkedLibrariesStepsTests.sonames doesn't name?)")
                continue
            }
            guard linked != before.linked, let accepted = before.accepted else { continue }
            if !accepted.contains(linked) {
                stranded[step] = "links \(linked.sorted().joined(separator: " ")); the step before accepts \(accepted.map { $0.sorted().joined(separator: " ") })"
            }
        }
        // A listed step is looked for on the line it is on alone: the other line has it as an ancestor or not at all.
        let line = try await Self.git(["rev-list", "--first-parent", "HEAD"])
        try #require(line.status == 0, "\(line.errors)")
        let onLine = Set(line.output.split(separator: "\n").map(String.init))
        for commit in Self.strandedBefore.keys where onLine.contains(commit) {
            #expect(stranded[commit] != nil, "\(commit) is listed as stranding nodes, but the lint finds no such step there")
        }
        let new = stranded.filter { Self.strandedBefore[$0.key] == nil }
        #expect(new.isEmpty, """
            these steps link a set the installer of the step before doesn't accept, so a node on it can't install them \
            (ST-D9, ST-D12): first land a step whose install-node.sh lists the new set in accepted_sets (linking the old), \
            then the one that links it (docs/process/v2-server-runbook.md, 2d): \(new)
            """)
    }
}
