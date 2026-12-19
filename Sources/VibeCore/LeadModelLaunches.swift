import Foundation

/// Verifier launches recorded by the tool server. A transcript can request a check only for its own launch.
/// The check uses the provider's independent reply. These files are outside a Linux worker's box; on the
/// Mac they still share the worker's uid.
public struct LeadModelLaunches {
    struct File: Codable {
        var launches: [String: String] = [:]
        /// Oldest first. Files from before this field first evict an older, already-recorded launch.
        var order: [String]?
        /// Sessions whose provider check has already finished.
        var kept: [String] = []
        /// Notices told once, by key.
        var told: [String] = []
    }

    public let root: String
    /// How many sessions are remembered.
    static let limit = 400

    public init(root: String) { self.root = root }

    var folder: String { (root as NSString).appendingPathComponent(".vibeswitcher") }
    var file: URL { URL(fileURLWithPath: folder).appendingPathComponent("model-launches.json") }

    func edit<T>(_ body: (inout File) -> T) -> T? {
        guard let lock = FileLock.waitForExclusive((folder as NSString).appendingPathComponent("run/model-launches.lock"), within: 5) else { return nil }
        defer { lock.release() }
        let original = FileManager.default.fileExists(atPath: file.path) ? try? Data(contentsOf: file) : nil
        var kept = original.flatMap { try? JSONDecoder().decode(File.self, from: $0) } ?? File()
        let result = body(&kept)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if let data = try? encoder.encode(kept), data != original { try? VibePaths.writePrivate(data, to: file) }
        return result
    }

    /// A verifier or finder started on `model`.
    public func record(session: String, model: String?) {
        guard let model, !model.isEmpty else { return }
        _ = edit { file in
            let key = session.lowercased()
            var order = file.order ?? file.launches.keys.sorted()
            order.removeAll { $0 == key }
            order.append(key)
            file.launches[key] = model
            for old in order.dropLast(Self.limit) { file.launches[old] = nil }
            file.kept.removeAll { file.launches[$0] == nil }
            file.order = Array(order.suffix(Self.limit))
        }
    }

    /// One provider check per reported session. The witness and the lead may see the same reply together.
    /// Wait for the first check to publish its result before a restart can choose a model.
    public func accepted(error: String?, session: String, confirm: (String) throws -> Bool) rethrows -> String? {
        guard let error, let refused = AccountUsage.refusedModel(error), let family = WorkerLaunch.family(of: refused) else { return nil }
        let key = session.lowercased()
        let lockPath = (folder as NSString).appendingPathComponent("run/model-confirmation.lock")
        guard let lock = FileLock.waitForExclusive(lockPath, within: ClaudeHeadless.timeout + 5) else { return nil }
        defer { lock.release() }
        let model = edit { file in file.kept.contains(key) ? nil : file.launches[key] } ?? nil
        guard let model, WorkerLaunch.family(of: model) == family else { return nil }
        let refusedByProvider = try confirm(model)
        _ = edit { $0.kept.append(key) }
        return refusedByProvider ? family : nil
    }

    /// The independent check and its account-scoped result are published under the same confirmation lock.
    public func recordRefusal(error: String?, session: String, store: AccountUsageStore, now: Date, confirm: (String) -> Bool) {
        _ = try? accepted(error: error, session: session) { model in
            let active = store.activeAccount()?.id
            guard confirm(model) else { return false }
            guard active == store.activeAccount()?.id,
                  store.record([AccountUsage.unavailable(model, at: now.timeIntervalSince1970, account: active)], now: now, observe: { _ in }) else {
                throw CocoaError(.fileWriteUnknown)
            }
            return true
        }
    }

    /// The provider's reply to a fixed prompt outside the project. Network errors, timeouts and successful
    /// model output do not establish a model refusal.
    public enum Access: String, Sendable { case usable, refused, limited, inconclusive }

    static func response(model: String, root: URL = VibePaths.root) -> Git.Result? {
        guard WorkerLaunch.namesOne(model) else { return nil }
        let folder = root.appendingPathComponent("model-check")
        guard (try? VibePaths.ensurePrivate(folder)) != nil else { return nil }
        // Scratch nodes have their own provider stand-in. A missing stand-in is inconclusive.
        if !VibePaths.isUsersRoot(root, accountHome: VibePaths.accountHome) {
            let standIn = root.appendingPathComponent("v2/test/audit-model-check").path
            guard FileManager.default.isExecutableFile(atPath: standIn) else { return nil }
            return Shell.run(executable: standIn, args: [model], in: folder.path, timeout: ClaudeHeadless.timeout, grace: 1)
        }
        let command = ClaudeHeadless.command(prompt: "Reply OK.", system: "Reply OK.", model: model)
        var args = command.args
        args.insert(contentsOf: ["--output-format", "json"], at: args.count - 1)
        return Shell.run(executable: command.executable, args: args, in: folder.path,
                               timeout: ClaudeHeadless.timeout, grace: 1)
    }

    public static func probe(model: String) -> Access {
        response(model: model).map { access($0, model: model) } ?? .inconclusive
    }

    /// The provider must itself report a usage limit for this request. A transcript only prompts this check.
    public static func confirmQuota(model: String, global: Bool) -> Bool {
        guard let result = response(model: model) else { return false }
        return quotaRefusal(result, model: model, global: global)
    }

    static func quotaRefusal(_ result: Git.Result, model: String, global: Bool) -> Bool {
        guard !result.timedOut, !result.cancelled, !result.signaled, result.status > 0,
              let object = (try? JSONSerialization.jsonObject(with: Data(result.output.utf8))) as? [String: Any],
              object["is_error"] as? Bool == true, let text = object["result"] as? String,
              let family = WorkerLaunch.family(of: model) else { return false }
        // Only a named family limit moves a Claude audit to another family. A global quota may justify
        // the project's separate-account Codex fallback. Network, login and other service failures establish neither.
        let kind = global ? "(?:weekly|session|5-hour)" : NSRegularExpression.escapedPattern(for: family)
        if text.range(of: #"^You['’]ve (?:hit|reached) your "# + kind + #" limit\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        return !global && text.lowercased().hasPrefix("you're out of usage credits.") &&
            text.range(of: "to keep using " + family + #"\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func access(_ result: Git.Result, model: String) -> Access {
        guard !result.timedOut, !result.cancelled, !result.signaled, let family = WorkerLaunch.family(of: model) else { return .inconclusive }
        let object = (try? JSONSerialization.jsonObject(with: Data(result.output.utf8))) as? [String: Any]
        if result.ok, object?["is_error"] as? Bool == false,
           let models = object?["modelUsage"] as? [String: [String: Any]],
           models.contains(where: { WorkerLaunch.family(of: $0.key) == family && ($0.value["outputTokens"] as? Int ?? 0) > 0 }) {
            return .usable
        }
        if quotaRefusal(result, model: model, global: false) { return .limited }
        guard result.status > 0 else { return .inconclusive }
        let messages = [object?["result"] as? String, result.error, object == nil ? result.output : nil].compactMap { $0 }
        for message in messages where message.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("There's an issue with the selected model (") {
            if AccountUsage.refusedModel(message).flatMap(WorkerLaunch.family(of:)) == family { return .refused }
        }
        return .inconclusive
    }

    public static func confirmRefusal(model: String) -> Bool {
        probe(model: model) == .refused
    }

    /// Whether `key` is told now (first time); marks it.
    public func tell(_ key: String) -> Bool {
        edit { file in
            guard !file.told.contains(key) else { return false }
            file.told.append(key)
            file.told = Array(file.told.suffix(Self.limit))
            return true
        } ?? false
    }
}

/// Provider evidence belongs to this tool server. Restarting it or changing logins requires another check.
final class AuditProviderEvidence {
    private let lock = NSLock()
    private var login: String?
    private var access: AccountUsage.AccessStamp?
    private var quota: [String: (at: Double, held: Bool)] = [:]

    private func select(_ account: String?) {
        if login != account { login = account; access = nil; quota = [:] }
    }

    func noteAccess(account: String, now: Date) {
        lock.lock()
        defer { lock.unlock() }
        select(account)
        access = .init(account: account, at: now.timeIntervalSince1970)
    }

    func positive(account: String?, now: Date) -> AccountUsage.AccessStamp? {
        lock.lock()
        defer { lock.unlock() }
        select(account)
        return access?.covers(account, now: now) == true ? access : nil
    }

    func forgetChecks() {
        lock.lock()
        defer { lock.unlock() }
        access = nil
        quota.removeAll()
    }

    func noteQuota(_ held: Bool, model: String, global: Bool = false, account: String?, now: Date) {
        lock.lock()
        defer { lock.unlock() }
        select(account)
        quota[global ? "global:" + model : model] = (now.timeIntervalSince1970, held)
    }

    func quotaHeld(_ model: String, global: Bool, account: String?, now: Date) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        select(account)
        guard let check = quota[global ? "global:" + model : model], (0..<300).contains(now.timeIntervalSince1970 - check.at) else { return nil }
        return check.held
    }
}
