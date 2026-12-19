import Foundation
import VibeCore

extension SwitchSealCheck {
    /// (a) for every vault record that seals the builds folder: the home's, then each of `roots` (each project's record
    /// watches `~/.vibeswitcher/v2/builds` too, 2026-12-05: an install held the builds folder's card, then the project's,
    /// and the project's held its workers). A root's record is sealed only on the same checks as the home's (its builds
    /// folder before the install the one it accepted); a root with no record, or one that never saw the folder, is left.
    /// `files`: as `sealBuilds`' (root's list of the build's files, checked once, before any record is sealed).
    public static func sealBuildsEverywhere(prefix: String, commit: String, seen: InstallSeen, home: String, roots: [String], vault: LeadVault,
                                            files: (() -> String?)? = nil) -> Sealed {
        var all = sealBuilds(prefix: prefix, commit: commit, seen: seen, home: home, vault: vault, files: files)
        guard !all.sealed.isEmpty else { return all }
        for root in Set(roots).subtracting([home]).sorted() {
            guard let record = try? vault.guardedRecord(root: root), let hash = record[SwitchSeal.buildsKey] else { continue }
            // Sealed already by the home's (a vault with the Mac-wide seal keeps the home's rows once for every root).
            if hash == seen.after, !ConfigSeal.held(in: record).contains(SwitchSeal.buildsName) { continue }
            let one = sealBuilds(prefix: prefix, commit: commit, seen: seen, home: root, vault: vault, account: home)
            all.held += one.held.map { "\(ConfigSeal.inert(root, limit: 200)): \($0)" }
            all.refusals += one.refusals.map { "\(ConfigSeal.inert(root, limit: 200)): \($0)" }
        }
        return all
    }
}
