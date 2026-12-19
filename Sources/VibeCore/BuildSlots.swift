import Foundation

/// A project's shared warm build slots (`scripts/v2-clone.sh`): a task's clone inside its worktree
/// (`<worktree>/.vibeswitcher/NAME`) edits there and builds in a slot at a fixed path outside it, so each worker doesn't
/// compile the whole package in its own clone. A clone claims its slot by two files the script writes: the clone's
/// `.git/v2-slot` names the slot's folder, and the slot's `<slot>.owner` names the clone; the slot is the clone's only
/// while both say so. The user's node, 2026-12-05 (relayed by the lead): six workers built v2 in their own clones,
/// about 5 GB each, while the slots sat claimed by finished tasks or unused, and the Mac ran out of disk four times in an
/// afternoon. So a task's claims are given back as its worker reports done (`--run` claims a free slot again if it
/// builds once more) and whenever a task is found finished, and a worker's brief makes the slots its builds' way.
public enum BuildSlots {
    /// The script, from the project's root.
    public static let script = "scripts/v2-clone.sh"

    /// Whether the project builds its clones in slots: it has the script.
    public static func used(root: String) -> Bool {
        FileManager.default.isReadableFile(atPath: (root as NSString).appendingPathComponent(script))
    }

    /// One clone's claim on a slot.
    public struct Claim: Equatable, Sendable {
        /// The clone's folder (`<worktree>/.vibeswitcher/NAME`) and the slot's.
        public var clone: String
        public var slot: String
    }

    /// The claims of the clones inside `worktree` that still hold their slot (both files agree). Links aren't followed.
    public static func claims(worktree: String) -> [Claim] {
        let clones = (worktree as NSString).appendingPathComponent(".vibeswitcher")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: clones)) ?? []).sorted()
        return names.compactMap { name in
            let clone = (clones as NSString).appendingPathComponent(name)
            var info = stat()
            guard lstat(clone, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  let slot = firstLine(of: clone + "/.git/v2-slot"), !slot.isEmpty,
                  let owner = firstLine(of: slot + ".owner"), same(owner, clone) else { return nil }
            return Claim(clone: clone, slot: slot)
        }
    }

    /// Gives back each slot a clone in `worktree` claims, as `v2-clone.sh --release` does (its owner file and the
    /// clone's claim removed; a run under way keeps it busy by its lock until it ends). The slots given back.
    @discardableResult
    public static func release(worktree: String) -> [Claim] {
        let held = claims(worktree: worktree)
        for claim in held {
            try? FileManager.default.removeItem(atPath: claim.slot + ".owner")
            try? FileManager.default.removeItem(atPath: claim.clone + "/.git/v2-slot")
        }
        return held
    }

    /// Whether two paths name one folder (the script writes real paths; a worktree's may go through a link).
    static func same(_ one: String, _ other: String) -> Bool {
        one == other || URL(fileURLWithPath: one).resolvingSymlinksInPath().path == URL(fileURLWithPath: other).resolvingSymlinksInPath().path
    }

    /// The first line of a small file, without its newline; nil when it can't be read.
    static func firstLine(of path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path), data.count <= 4096 else { return nil }
        return String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init)
    }

    /// What a worker of a project with slots is told (nil without the script).
    public static func workerText(root: String) -> String? {
        guard used(root: root) else { return nil }
        return "Builds of a clone go through the shared warm build slots: `bash \(script) NAME [BRANCH]` makes the clone in "
            + "your worktree (`.vibeswitcher/NAME`, edit and commit there), and `bash \(script) --run NAME -- <command>` runs every "
            + "build and test of it in a warm slot. Never `git clone` and build inside your worktree: a cold build there takes about "
            + "5 GB, and six at once filled the disk. Your slot is given back when you report done (`--run` takes one again)."
    }
}
