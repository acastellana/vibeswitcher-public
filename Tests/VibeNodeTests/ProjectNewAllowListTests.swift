import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// `project.new` on a node with a project allow-list (the user's node on Linux, `NodeAllowList.file`): the session host
/// refuses a spawn outside a listed repository, so a project whose folder wouldn't be on the list is refused before
/// anything is made (no folder, no repository, no lead asked for, so no hooks baseline), in words that name the list
/// and the terminal's command that makes the project with the line added (`lead`'s rule: a page never adds a line, the
/// security document's S13). A folder the list already holds (the projects folder listed by hand) is made as before, and
/// a node with no list (the Mac, a scratch node) is as before. Run in this process, in a scratch home.
@Suite(.serialized, .timeLimit(.minutes(5)))
struct ProjectNewAllowListTests {
    private let scratch = Scratch()

    /// A scratch home whose global git config names the user, its projects folder `~/dev` (made), the node's list
    /// (`~/.vibeswitcher/v2/projects`, holding `lines`, or absent when `lines` is nil) and the node's scratch folder.
    private struct World {
        var home: String
        var projects: String
        var list: URL
        var nodeScratch: URL
    }

    private func world(_ name: String, lines: [String]?) throws -> World {
        let base = scratch.url(name)
        let home = base.appendingPathComponent("home").path
        try FileManager.default.createDirectory(atPath: home + "/.vibeswitcher/v2", withIntermediateDirectories: true)
        try "[user]\n\tname = The User\n\temail = user@example.invalid\n".write(toFile: home + "/.gitconfig", atomically: true, encoding: .utf8)
        let projects = home + "/dev"
        try FileManager.default.createDirectory(atPath: projects, withIntermediateDirectories: true)
        let list = URL(fileURLWithPath: home + "/" + NodeAllowList.relative)
        if let lines { try (lines.map { $0 + "\n" }.joined()).write(to: list, atomically: true, encoding: .utf8) }
        let nodeScratch = base.appendingPathComponent("node-scratch")
        try FileManager.default.createDirectory(at: nodeScratch, withIntermediateDirectories: true)
        return World(home: home, projects: projects, list: list, nodeScratch: nodeScratch)
    }

    /// `project.new`'s work (`Requests.makeProject`) with `list` as the node's allow-list: its result, and the lead's
    /// starts it asked for (the folder each).
    private func run(_ world: World, _ name: String, in location: String? = nil, projectsFolder: String? = nil, list: URL?) async throws
        -> (result: WireKinds.ProjectNew.Result, starts: [String]) {
        let answered = Locked<WireKinds.ProjectNew.Result?>(nil)
        let starts = Locked<[String]>([])
        Requests.makeProject(name: name, location: location, goal: "ship it", claudeMissing: nil, projectsFolder: projectsFolder ?? world.projects,
                             home: world.home, scratch: world.nodeScratch, allowList: list, note: { _ in },
                             startLead: { folder, _, _, _, done in
                                 starts.mutate { $0.append(folder) }
                                 done(.started(session: UUID(), program: "/bin/claude", notes: []))
                             }) { answered.value = $0 }
        _ = await eventually(timeout: 60) { answered.value != nil }
        return (try #require(answered.value), starts.value)
    }

    private func listing(_ path: String) -> [String] { (FileManager.default.subpaths(atPath: path) ?? []).sorted() }

    /// A home reached through a link (the Mac's /tmp and /var are links; a Linux home can be one): the refusal shows the
    /// list from `~` too, as it shows the folder, not by its full path (the v2 macos run of 2026-12-01).
    @Test func aHomeBehindALinkShowsTheListFromTheHomeToo() async throws {
        let real = try world("linked", lines: ["# nothing listed yet"])
        let door = scratch.url("linked-door").path
        try FileManager.default.createSymbolicLink(atPath: door, withDestinationPath: (real.home as NSString).deletingLastPathComponent)
        let home = door + "/home"
        let world = World(home: home, projects: home + "/dev", list: URL(fileURLWithPath: home + "/" + NodeAllowList.relative), nodeScratch: real.nodeScratch)
        let (refused, starts) = try await run(world, "Shop", list: world.list)
        let said = refused.said ?? ""
        #expect(refused.refused == "allowList" && starts.isEmpty, "\(refused)")
        #expect(said.contains("project allow-list (~/.vibeswitcher/v2/projects)"), "\(said)")
        #expect(said.contains("makes ~/dev/shop with its first commit"), "\(said)")
        #expect(listing(real.projects).isEmpty, "nothing made: \(listing(real.projects))")
    }

    /// A list that doesn't hold the projects folder: refused as `allowList` before anything is made, in words naming the
    /// list and `vibeswitcher new-project NAME --allow` (with `--in` when Where was typed), and no lead asked for.
    @Test func aFolderOffTheListIsRefusedBeforeAnythingIsMadeWithTheTerminalsCommand() async throws {
        let world = try world("off", lines: ["# nothing listed yet"])
        let (refused, starts) = try await run(world, "Shop", list: world.list)
        #expect(refused.made == false && refused.refused == "allowList" && refused.folder == nil && refused.lead == nil, "\(refused)")
        let said = refused.said ?? ""
        #expect(said.contains("project allow-list (~/.vibeswitcher/v2/projects)"), "\(said)")
        #expect(said.contains("`vibeswitcher new-project Shop --allow` makes ~/dev/shop with its first commit, adds it to the allow-list and starts the lead"), "\(said)")
        #expect(starts.isEmpty, "no lead asked for")
        #expect(listing(world.projects).isEmpty, "nothing made: \(listing(world.projects))")
        #expect(try String(contentsOf: world.list, encoding: .utf8) == "# nothing listed yet\n", "the list is left as it was")

        // Where typed: the command names it; a name with a space is one shell word.
        try FileManager.default.createDirectory(atPath: world.projects + "/clients", withIntermediateDirectories: true)
        let (placed, placedStarts) = try await run(world, "Acme Site", in: "~/dev/clients", list: world.list)
        #expect(placed.refused == "allowList" && placed.said?.contains("`vibeswitcher new-project 'Acme Site' --in ~/dev/clients --allow`") == true, "\(placed)")
        #expect(placedStarts.isEmpty && listing(world.projects) == ["clients"], "\(listing(world.projects))")

        // No list file at all on the user's node: nothing is allowed, so the same.
        let bare = try self.world("bare", lines: nil)
        let (none, noneStarts) = try await run(bare, "Shop", list: bare.list)
        #expect(none.refused == "allowList" && noneStarts.isEmpty && listing(bare.projects).isEmpty, "\(none)")
    }

    /// A folder the node would never add (outside the home): refused before anything is made, saying the node won't add it.
    @Test func aFolderTheNodeWontAddIsRefusedBeforeAnythingIsMade() async throws {
        let world = try world("outside", lines: [])
        let outside = scratch.url("outside").appendingPathComponent("elsewhere").path
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        let (refused, starts) = try await run(world, "Shop", projectsFolder: outside, list: world.list)
        #expect(refused.made == false && refused.refused == "allowList" && refused.said?.contains("the node won't add it") == true, "\(refused)")
        #expect(starts.isEmpty && listing(outside).isEmpty, "\(listing(outside))")
    }

    /// The projects folder on the list (a line the user wrote by hand): the project is made and its lead started, as
    /// before; a projects folder not made yet inside a listed folder too (the folder judged as it will be made).
    @Test func aFolderInsideAListedOneIsMadeAsBefore() async throws {
        let world = try world("listed", lines: [])
        try (NodeAllowList.realPath(world.projects)! + "\n").write(to: world.list, atomically: true, encoding: .utf8)
        let (made, starts) = try await run(world, "Shop", list: world.list)
        let folder = LeadInit.resolved(world.projects + "/shop")
        #expect(made.made == true && made.folder == folder && made.lead == "started", "\(made)")
        #expect(starts == [folder])

        let fresh = world.projects + "/fresh"
        let (first, firstStarts) = try await run(world, "First", projectsFolder: fresh, list: world.list)
        #expect(first.made == true && firstStarts == [LeadInit.resolved(fresh + "/first")], "\(first)")
    }

    /// The terminal's `new-project` asks the same rule (`newProjectAllowRefusal`): off the list it names `--allow`; with
    /// `--allow` it goes on (its lead's start adds the line once the folder is made); a line the node won't add refuses
    /// either way; no list, nothing. The folder isn't made by asking.
    @Test func theTerminalsNewProjectAsksTheSameRule() throws {
        let world = try world("terminal", lines: [])
        let folder = world.projects + "/shop"
        func ask(_ folder: String, allow: Bool, list: URL?) -> String? {
            Requests.newProjectAllowRefusal(folder: folder, name: "Shop", in: nil, allow: allow, list: list, home: world.home, scratch: world.nodeScratch)
        }
        #expect(ask(folder, allow: false, list: world.list)?.contains("`vibeswitcher new-project Shop --allow`") == true)
        #expect(ask(folder, allow: true, list: world.list) == nil)
        #expect(ask(folder, allow: false, list: nil) == nil)
        let setup = world.home + "/.claude/shop"
        for allow in [false, true] {
            #expect(ask(setup, allow: allow, list: world.list)?.contains("the node won't add it") == true, "\(allow)")
        }
        #expect(!FileManager.default.fileExists(atPath: folder) && !FileManager.default.fileExists(atPath: setup))
        // The rule's own: a folder not made yet is never added to the list by the start itself.
        let added = Requests.leadNeeds(folder, initialized: true, allow: true, list: world.list, home: world.home, scratch: world.nodeScratch,
                                       toBeMade: true, appWrite: { _, _ in Issue.record("written") })
        guard case .refused = added else { Issue.record("\(added)"); return }
    }

    /// No list (the Mac, a scratch node): made as before, wherever the projects folder is.
    @Test func noListChangesNothing() async throws {
        let world = try world("none", lines: ["# not read"])
        let (made, starts) = try await run(world, "Shop", list: nil)
        #expect(made.made == true && made.lead == "started" && starts == [LeadInit.resolved(world.projects + "/shop")], "\(made)")
    }
}
