import Foundation

extension RefusedGit {
    /// The node's own installed command line (the v2 node's pinned build, `<account home>/.vibeswitcher/v2/builds/
    /// <commit>/bin/vibeswitcher`), which a role's guard lets run for the reads the node itself doesn't voice-gate, and
    /// nothing else: every other copy of a `vibeswitcher` binary by its path stays refused (`devApp`), as does every
    /// subcommand not in `reads`. Once v1's app is retired, a node's lead and workers read the node's status and
    /// settings with it themselves, instead of putting each read on a card for the user (the retire-v1 runbook).
    ///
    /// The path is the anchor, as written and as resolved, and fails closed on anything unusual:
    /// - as written: absolute, plain text (no variable, substitution, pattern or `~`: the shell's HOME and current
    ///   folder are a session's to move), exactly `<account home>/.vibeswitcher/v2/builds/<commit or current>/bin/
    ///   vibeswitcher` (the home from the user database), no `.`, `..` or empty name;
    /// - as resolved (`realpath`): exactly `<the builds folder, resolved>/<40 hex>/bin/vibeswitcher`, so a link that
    ///   leaves the builds folder, or a `current` naming anything but a build folder, is refused;
    /// - that commit is one of the root-owned record's builds (`NodePins`), and the file's code is that build's command
    ///   line (its cdhash as signed, `Platform.CodeIdentity.cdhash(atPath:)`, read when the hook asks), so a file put in
    ///   the folder isn't it then. The check is the hook's, before the shell runs the line: the folder is the account's
    ///   own (sealed by the node, `SwitchSeal`), so a process of the account racing it between the two isn't stopped
    ///   here, as a copy under another name never was (the guard reads programs by name). Linux keeps no
    ///   record and reads no cdhash: the path form is refused there. A Linux node's sessions have no build's `bin` on
    ///   their PATH (the unit's, `NodeUnit.path`); there a role runs these reads through `vs-node` (`entry`), in the
    ///   host's `vs-*` folder (`HostImages.sessionEnvironment`), which runs its own build's command line with
    ///   `entryFlag`, and that checks its words against `reads` itself (`entryRefusal`).
    /// - the command: the program first (no assignment, wrapper, `find -exec` or `xargs` before it), the line's only
    ///   command (none before it can change the file it checked), every word plain text, its words one of `reads`.
    public struct NodeCLI: Sendable {
        /// One read the installed command line answers to a role: its subcommand words, the options it may take (bare,
        /// or with one value after them), how many operands (a folder, a range), and the node's request kinds it asks.
        /// A read is a closed form: any other word, an option twice, or a value or operand that starts with `-` or `~`
        /// (the shell's HOME, which `ShellWords` doesn't mark as made) isn't it.
        public struct Read: Sendable, Equatable {
            public let command: [String]
            public let flags: Set<String>
            public let valued: Set<String>
            public let operands: Int
            /// The kinds it sends the node (`KindSpec`): each one the node answers any process of the uid without the
            /// user's voice (VibeNodeTests' `RefusedNodeCLIKindsTests` checks them against `KindSpec` and `Principal`).
            /// Empty: it reads local files only.
            public let kinds: Set<String>
        }

        /// The reads, one table: what the node itself doesn't voice-gate, by `KindSpec`'s `.anyone` read kinds, and the
        /// command line's local reads. Left out on purpose: `status --ack` (`journal.ack`) and `status --check-updates`
        /// (`update.check`), the user's; `nodes show`/`nodes reload` (`network.peer`) and the readers' state
        /// (`readers.state`), private reads the node takes only in the user's voice; `config held` (`config.held`), the
        /// user's (refused from a session on the Mac node, status 77); every other subcommand, read or not.
        public static let reads: [Read] = [
            Read(command: ["status"], flags: ["--json", "--long", "--health", "--probe"], valued: [], operands: 0, kinds: ["status"]),
            Read(command: ["settings"], flags: ["--json"], valued: ["--find"], operands: 1, kinds: ["settings"]),
            Read(command: ["logs"], flags: ["--sessions"], valued: ["--lines"], operands: 0, kinds: []),
            Read(command: ["questions"], flags: ["--all", "--wait", "--json"], valued: [], operands: 1, kinds: ["questions"]),
            Read(command: ["board"], flags: ["--json"], valued: [], operands: 1, kinds: ["board"]),
            Read(command: ["stats"], flags: ["--json"], valued: [], operands: 1, kinds: ["stats"]),
            Read(command: ["doctor"], flags: [], valued: [], operands: 0, kinds: []),
            Read(command: ["nodes", "build-commit"], flags: [], valued: [], operands: 0, kinds: []),
            Read(command: ["nodes", "helper-digest"], flags: [], valued: [], operands: 0, kinds: []),
        ]

        /// A Linux node's entry to `reads` (`Resources/bin/vs-node`, in the host's `vs-*` folder, last on a session's
        /// PATH): `vs-node READ…` runs `<its build>/bin/vibeswitcher` (by the entry's own place: `$0`, never a
        /// variable) with `entryFlag` first, and the command line runs the read only when `entryRefusal` says nothing.
        /// The guard lets it through only as the line's one command, by this bare name, its words plain and one of
        /// `reads` (`allowsEntry`), and only where `entryOn` (Linux: on the Mac, the installed command line's full path,
        /// whose pinned build the guard checks, is the way; the entry refuses to run there).
        public static let entry = "vs-node"
        /// The command line's first word when `entry` runs it.
        public static let entryFlag = "--vs-node"

        /// Why the command line, run by `entry` with `arguments` after `entryFlag`, runs nothing: on the Mac always;
        /// elsewhere unless `arguments` is one of `reads`. The guard's words (`Refusal.nodeEntry`).
        public static func entryRefusal(_ arguments: [String], linux: Bool = !Platform.CodeIdentity.isAvailable) -> Refusal? {
            linux && read(arguments) != nil ? nil : .nodeEntry(([entry] + arguments).joined(separator: " "))
        }

        /// The builds folder below the account's home (`NodeFolders.defaultPrefix`), and a build's command line in it
        /// (`NodeFolders.installedCLI` in `bin/`).
        public static let buildsFolder = ".vibeswitcher/v2/builds"
        public static let program = "vibeswitcher"

        /// The account's home (the user database's); nil: nothing is the installed command line.
        public var home: String?
        /// A path resolved (`realpath`); nil when it can't be.
        public var resolve: @Sendable (String) -> String?
        /// The builds the root-owned record names; nil when there is none or it is refused.
        public var pinned: @Sendable () -> [NodePins.Build]?
        /// The cdhash of the regular file at a resolved path; nil when it isn't one or has none.
        public var cdhash: @Sendable (String) -> Data?
        /// Whether the guard lets `entry` run a read (`allowsEntry`): Linux's. A test's, to read either on any machine.
        public var entryOn: Bool = !Platform.CodeIdentity.isAvailable

        public init(home: String?, resolve: @escaping @Sendable (String) -> String?, pinned: @escaping @Sendable () -> [NodePins.Build]?,
                    cdhash: @escaping @Sendable (String) -> Data?) {
            self.home = home
            self.resolve = resolve
            self.pinned = pinned
            self.cdhash = cdhash
        }

        /// This account's: the user database's home, `realpath`, the installed record, the file's own code.
        public static var live: NodeCLI {
            NodeCLI(home: VibePaths.accountHome, resolve: { path in
                guard let resolved = realpath(path, nil) else { return nil }
                defer { free(resolved) }
                return String(cString: resolved)
            }, pinned: {
                guard case .success(let pins) = NodePins.read() else { return nil }
                return pins.builds
            }, cdhash: { path in
                // A regular file only: a FIFO there would hold the hook on its open.
                guard (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeRegular else { return nil }
                return Platform.CodeIdentity.cdhash(atPath: path)
            })
        }

        /// Nothing is the installed command line (every path form refused, as before this rule).
        public static let none = NodeCLI(home: nil, resolve: { _ in nil }, pinned: { nil }, cdhash: { _ in nil })

        /// The read `arguments` (the words after the program) is, or nil.
        public static func read(_ arguments: [String]) -> Read? {
            reads.first { read in
                guard arguments.starts(with: read.command) else { return false }
                var rest = arguments.dropFirst(read.command.count)
                var seen = Set<String>()
                var operands = 0
                while let word = rest.popFirst() {
                    if read.flags.contains(word) || read.valued.contains(word) {
                        guard seen.insert(word).inserted else { return false }
                        if read.valued.contains(word) {
                            guard let value = rest.popFirst(), !value.isEmpty, !value.hasPrefix("-"), !value.hasPrefix("~") else { return false }
                        }
                    } else if !word.isEmpty, !word.hasPrefix("-"), !word.hasPrefix("~"), operands < read.operands {
                        operands += 1
                    } else {
                        return false
                    }
                }
                return true
            }
        }

        /// Whether `command`, a whole line's only command (its words as `ShellWords` read them), is one of `reads`
        /// run by the installed command line: its program word first, every word plain text.
        func allows(_ command: ShellWords.Command) -> Bool {
            guard Self.plain(command), Self.read(Array(command.words.dropFirst())) != nil else { return false }
            return installed(command.words[0])
        }

        /// Whether `command`, a whole line's only command, is `entry` running one of `reads`: its program word exactly
        /// `entry` (found on PATH: no folder), every word plain text, and the entry on here (`entryOn`).
        func allowsEntry(_ command: ShellWords.Command) -> Bool {
            entryOn && Self.plain(command) && command.words[0] == Self.entry && Self.read(Array(command.words.dropFirst())) != nil
        }

        /// A command of words alone, each plain text: no array, no group, nothing the shell makes or expands.
        static func plain(_ command: ShellWords.Command) -> Bool {
            !command.words.isEmpty && !command.array && !command.group
                && command.made.allSatisfy({ !$0.expanded }) && command.bare.allSatisfy({ !$0 })
        }

        /// Whether `word`, as written, is the installed command line: see the type's rules.
        func installed(_ word: String) -> Bool {
            guard let home, home.hasPrefix("/"), home.count > 1, !home.hasSuffix("/"), !Self.odd(home) else { return false }
            let builds = home + "/" + Self.buildsFolder
            guard Self.build(word, in: builds, current: true) != nil, !Self.odd(word) else { return false }
            // Resolved: the folder's own real path, then the program's, which must be a pinned build's in it.
            guard let realBuilds = resolve(builds), realBuilds.hasPrefix("/"), let real = resolve(word),
                  let commit = Self.build(real, in: realBuilds, current: false) else { return false }
            guard let pins = pinned(), let row = pins.first(where: { $0.commit == commit }), let code = cdhash(real) else { return false }
            return code == row.cli
        }

        /// The build folder's name `path` runs, when it is exactly `<builds>/<name>/bin/vibeswitcher` byte for byte, the
        /// name 40 lowercase hex digits (or `current`, when `current`).
        static func build(_ path: String, in builds: String, current: Bool) -> String? {
            guard RefusedGit.starts(path, with: builds + "/") else { return nil }
            let rest = String(decoding: path.utf8.dropFirst(builds.utf8.count + 1), as: UTF8.self)
            let parts = rest.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, parts[1] == "bin", parts[2] == program else { return nil }
            return isCommit(parts[0]) || (current && parts[0] == "current") ? parts[0] : nil
        }

        /// 40 lowercase hex digits.
        static func isCommit(_ name: String) -> Bool {
            name.utf8.count == 40 && name.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
        }

        /// A path with an empty, `.` or `..` name, or a byte the shell or a reader might take otherwise (a control
        /// character, a backslash): never the installed command line's.
        static func odd(_ path: String) -> Bool {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
            return parts.contains { $0.isEmpty || $0 == "." || $0 == ".." }
                || path.utf8.contains { $0 < 0x20 || $0 == 0x7f || $0 == UInt8(ascii: "\\") }
        }
    }
}
