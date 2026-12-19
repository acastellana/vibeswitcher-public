import Foundation
import Testing
@testable import VibeCore

extension SandboxPlannerTests {
    /// A session whose PATH takes the node's tools through its builds folder's `current` (`NodeToolsFolder`) sees the
    /// whole builds folder read-only at its own path, the last mount over `current`: the link is there and follows a
    /// switch made outside, and nothing in the box can repoint it. No mount is at or under `current` (a bind through
    /// the link would pin the build the box started on), nothing at or under the builds folder is writable, and the
    /// entry is on the box's PATH. Without that entry, as before: the builds folder is no source, only the build.
    @Test func theBuildsFolderIsReadOnlyWhenThePathTakesTheToolsThroughCurrent() throws {
        let world = try world()
        let builds = (world.build as NSString).deletingLastPathComponent
        try FileManager.default.createSymbolicLink(atPath: builds + "/current", withDestinationPath: (world.build as NSString).lastPathComponent)
        let entry = NodeToolsFolder.entry(prefix: builds)
        for role in SandboxRole.allCases {
            var inputs = world.inputs(role)
            inputs.pathFolders = inputs.pathFolders.map { $0 == world.build + "/Resources/bin" ? entry : $0 }
            let plan = try plan(inputs)
            let over = try #require(Self.over(builds + "/current", plan), "\(role)")
            #expect(over.target == builds && over.kind == .readOnly(source: builds), "\(role): \(over)")
            #expect(!plan.mounts.contains { Self.within($0.target, builds + "/current") }, "\(role)")
            #expect(!plan.mounts.contains { $0.target != builds && Self.within($0.target, builds) && !Self.within($0.target, world.build) },
                    "\(role)")
            #expect(!Self.writable(plan).contains { Self.within($0, builds) }, "\(role)")
            let path = plan.environment.first { $0.hasPrefix("PATH=") } ?? ""
            #expect(path.hasPrefix("PATH=\(entry):"), "\(role): \(path)")
            for source in Self.sources(plan) where Self.within(source, world.home + "/.vibeswitcher") {
                #expect(Self.within(source, builds) || source == world.home + "/.vibeswitcher/bin" || Self.within(source, world.box),
                        "\(role): \(source)")
            }
        }
        let plain = try plan(world.inputs(.worker))
        #expect(!Self.sources(plain).contains(builds))
        #expect(SandboxPlanner.followedBuilds(world.inputs(.worker)) == nil)
    }
}
