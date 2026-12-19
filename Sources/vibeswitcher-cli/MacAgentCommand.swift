import Foundation
import VibeCore
import VibeNode

/// The Mac's `start`, `stop` and `status` for the user's node, as its LaunchAgent (`MacAgent`; the node on the Mac's
/// design, "The LaunchAgent: start, stop and status"). Reached only past `NodeContext.usersNodeRefusal`, which on the
/// Mac refuses the user's node (`NodeSystem.macUnbuilt`) until the switch-on review lifts it: every value here is the
/// user's node's (`NodeAgent.Place.user`: the label `dev.vibeswitcher.node`, `~/Library/LaunchAgents`, the node's data
/// root, the home from the user database), the build the command line's own row in the root's record (`NodePins.read`,
/// `Platform.CodeIdentity.ownCdhash`), and nothing a flag, file or variable chooses. A scratch node is never started
/// or stopped here (its harness's, 69, as on Linux).
enum MacAgentCommand {
    /// The user's node's place, or nil where there is no launchctl.
    /// The user's node's job for a build (`NodeAgent.Job.node`: a checked node's command line), as `start` writes it.
    static func job(_ build: NodePins.Build) -> NodeAgent.Job? {
        let home = VibePaths.accountHome
        return try? NodeAgent.Job.node(prefix: NodeFolders.defaultPrefix(accountHome: home), commit: build.commit, home: home,
                                       dataRoot: NodeFolders.nodeRoot(accountHome: home), atLogin: false).get()
    }

    static func place() -> NodeAgent.Place? {
        guard let launchctl = Platform.Service.launchctl else { return nil }
        return .user(home: VibePaths.accountHome, uid: getuid(), launchctl: launchctl)
    }

    /// Whether the node's agent starts it at login: `--at-login` on, `--no-at-login` off, neither what its file says now
    /// (off for a first start).
    static func atLogin(_ parsed: StartArguments, place: NodeAgent.Place) -> Bool {
        if parsed.atLogin { return true }
        if parsed.notAtLogin { return false }
        return MacAgent.atLogin(plistAt: place.plistPath, label: place.label)
    }

    static func start(_ parsed: StartArguments, context: NodeContext) -> Int32 {
        guard !context.isScratch else { return Say.unbuilt(StartSequence.scratchNotStarted) }
        guard let place = place() else { return Say.unbuilt("this system has no launchctl") }
        let home = VibePaths.accountHome
        let pins = NodePins.read()
        let own: (build: NodePins.Build, folder: String)
        switch MacAgent.ownBuild(own: Platform.CodeIdentity.ownCdhash(), pins: pins, prefix: NodeFolders.defaultPrefix(accountHome: home)) {
        case .failure(let why): return said(why)
        case .success(let found): own = found
        }
        // The setting turned on, said in one sentence before anything is asked (`LoginWait` does it at each login).
        if parsed.atLogin {
            Say.out("With --at-login the node starts when you log in, locked, and about 10 s later asks for your Touch ID itself "
                    + "to open the node's record: no Terminal window (`vibeswitcher start --no-at-login` turns it off).")
        }
        let job: NodeAgent.Job
        switch NodeAgent.Job.node(prefix: NodeFolders.defaultPrefix(accountHome: home), commit: own.build.commit, home: home,
                                  dataRoot: place.dataRoot, atLogin: atLogin(parsed, place: place)) {
        case .failure(let why): return said(why)
        case .success(let made): job = made
        }
        let agent = MacAgent(place: place, steps: .system(place: place, pins: { pins }, say: { Say.out($0) },
                                                          confirm: { _ in .success(()) }, serverStop: { _ in .none("no server is asked") }, job: MacAgentCommand.job))
        if MacRecordKey.isCheckedMacNode, case .success(let current) = agent.runningHost(afterASwitch: true),
           current.commit != own.build.commit { return SwitchCommand.run([own.build.commit], rollback: false) }
        var offer: (any Platform.Cancellable)?
        var opened: NodePins.Build?
        var cached: MacRecordKey.Item?
        // This start's claim on the ask (`LoginAsk`), released when it ends.
        var claimed: Platform.Processes.Link?
        defer { if let claimed { LoginAsk.release(root: place.dataRoot, me: claimed) } }
        let unlock: (NodePins.Build, pid_t) -> StartRefusal? = { target, pid in
            guard let process = Platform.Processes.link(pid) else { return StartRefusal("the waiting node host exited", exitCode: 77) }
            // One Touch ID dialog at a time, a typed start's first (`LoginAsk`): this start claims the ask. A typed start
            // makes the host's own ask at login give way (which may have opened the record meanwhile: nothing to ask then);
            // the host's own start (a child of the job) doesn't ask while a typed one does.
            let me = Platform.Processes.link(getpid())
            let hostsOwn = me?.parent == pid
            if let me, case .success(let read) = pins {
                switch LoginAsk.take(root: place.dataRoot, me: me, job: pid, pinned: read.builds.map(\.cli), hostsOwn: hostsOwn) {
                case .held where hostsOwn:
                    Say.out(LoginAsk.yieldedLine)
                    return StartRefusal("a vibeswitcher start typed meanwhile asks for the node's Touch ID: this one gave way", exitCode: LoginAsk.yieldedExit)
                case .held:
                    break
                case .claimed(let gaveWay):
                    claimed = me
                    if gaveWay {
                        Say.out("The node's own Touch ID ask at login gave way to this start.")
                        if agent.recordWaiting() == nil { return nil }
                    }
                }
            }
            switch recordOffer(build: target, agent: agent, process: process, switching: false, place: place, cached: &cached) {
            case .failure(let why): return why
            case .success(let serving): offer = serving; opened = target; return nil
            }
        }
        let result = agent.start(job, build: own.build, folder: own.folder, unlock: MacRecordKey.isCheckedMacNode ? unlock : nil)
        offer?.cancel()
        switch result {
        case .success:
            if let opened, opened != own.build { return SwitchCommand.run([own.build.commit], rollback: false, recordItem: cached) }
            return 0
        case .failure(let why): return said(why)
        }
    }

    /// The node's host as the command line's server check finds it (`MacAgent.runningHost(afterASwitch: true)`: launchd's
    /// job, the socket's audit token running a host the record pins, hardened, its welcome's pid; a host that switched in
    /// place before its plist was rewritten taken too): the build that runs, for a switch (the Mac spec's "S2").
    static func runningHost() -> Result<MacAgent.Host, StartRefusal> {
        guard let place = place() else { return .failure(StartRefusal("this system has no launchctl, so the node's host can't be found", exitCode: 69)) }
        let agent = MacAgent(place: place, steps: .system(place: place, pins: { NodePins.read() }, say: { _ in }, confirm: { _ in .success(()) },
                                                          serverStop: { _ in .none("no server is asked") }, job: MacAgentCommand.job))
        return agent.runningHost(afterASwitch: true)
    }

    static func recordOffer(build: NodePins.Build, agent: MacAgent, process: Platform.Processes.Link, switching: Bool,
                            place: NodeAgent.Place, cached: inout MacRecordKey.Item?) -> Result<any Platform.Cancellable, StartRefusal> {
        func refuse(_ text: String) -> Result<any Platform.Cancellable, StartRefusal> { .failure(StartRefusal(text, exitCode: 77)) }
        let tty = open("/dev/tty", O_RDWR | O_NOCTTY | O_CLOEXEC)
        defer { if tty >= 0 { Sys.close(tty) } }
        // The node's own ask at login was cancelled for a typed start (`LoginAsk`): said by its exit status too.
        var gaveWay = false
        func confirm(_ operation: String) -> Bool {
            let word = NodeIds.code(action: UUID().uuidString.lowercased())
            let prompt = "\(operation)\n\(TypedWord.approvalNote(word))\n"
            let written = prompt.withCString { Sys.write(tty, $0, strlen($0)) }
            guard written == prompt.utf8.count else { return false }
            // A start typed meanwhile cancels the node's own ask at login while its dialog is up (`LoginAsk`): it declines,
            // says so (the host reads it on its terminal) and reads nothing.
            let (outcome, cancelled) = LoginAsk.Cancelling.around { cancelling in
                Platform.Approval.ask("\(word) — \(operation)", timeout: 60, cancel: { hook in cancelling.onCancel(hook) })
            }
            if outcome != .approved, cancelled {
                gaveWay = true
                let said = LoginAsk.yieldedLine + "\n"
                _ = said.withCString { Sys.write(tty, $0, strlen($0)) }
            }
            return outcome == .approved
        }
        let operation = switching ? "keep the Mac node record during the switch" : "open the Mac node record"
        let reason = "\(operation) for build \(build.commit)"
        guard let item = MacRecordKey.authorize(checked: MacRecordKey.isCheckedMacNode, terminal: tty >= 0,
                                               consent: { confirm(reason) },
                                               read: { cached ?? Platform.Keychain.nodeRecord { SymmetricKey(size: .bits256).data }
                                                   .map { .init(bytes: $0.bytes, created: $0.created) } }) else {
            if gaveWay { return .failure(StartRefusal(LoginAsk.yieldedLine, exitCode: LoginAsk.yieldedExit)) }
            if tty < 0 { CLIOutcome.needs("Unlock the node record in Terminal.app on this Mac.", CLIOutcome.retry, onFailure: true) }
            return refuse("the record was not unlocked. Run this installed build's vibeswitcher start in Terminal and approve its key read")
        }
        cached = .init(bytes: item.bytes, created: false)
        var allowMissing = false
        if !item.created, !switching {
            let file = URL(fileURLWithPath: place.dataRoot).appendingPathComponent("lead/vault.sealed")
            var info = stat()
            if lstat(file.path, &info) != 0, errno == ENOENT {
                if agent.recordJobPID(for: .resume, build: build) == process.pid {
                    return refuse("The switched host is holding its sessions. Restore the missing record and run this build's vibeswitcher start in Terminal.")
                }
                let message = "create one empty Mac node record because the saved record is missing, losing its approvals, page pairings and seals"
                guard confirm(message) else { return refuse("empty record creation declined") }
                allowMissing = true
            }
        }
        guard let grant = MacRecordKey.Grant(item: item, build: build, switching: switching, allowMissing: allowMissing),
              let serving = MacRecordKey.Offer(grant).publish(job: { use in
                  guard let pid = agent.recordJobPID(for: use, build: build) else { return nil }
                  guard pid == process.pid, Platform.Processes.link(pid)?.startTicks == process.startTicks else { return nil }
                  return pid
              }) else { return refuse("the private record exchange could not be opened; another command may be using it") }
        return .success(serving)
    }

    /// `stop`: with a server that answers, its own stop asked once, under its rule (`TypedWord.said(approval:)`: the typed
    /// code, or the Mac's dialog), its answer kept (refused or unreadable: nothing is stopped); with none, what ends and
    /// how said and the typed code asked, then the bootout; then the job unloaded and waited for.
    static func stop(context: NodeContext) -> Int32 {
        guard let place = place() else { return Say.unbuilt("this system has no launchctl") }
        let action = UUID().uuidString.lowercased()
        let connection = StopCommand.Connection()
        var steps = MacAgent.Steps.system(place: place, pins: { NodePins.read() }, say: { Say.out($0) },
                                          confirm: { what in
                                              let (outcome, typed) = TypedWord.asked(code: NodeIds.code(action: action), what: what)
                                              connection.typed = typed
                                              return outcome == .typed ? .success(()) : .failure(StartRefusal(outcome.refusal))
                                          },
                                          serverStop: { what in
                                              guard let client = connection.client else { return .none("no server answered") }
                                              switch TypedWord.said(approval: client.approvalRule, action: action, what: what) {
                                              case .failure(let not): return .refused(StartRefusal(not.refusal))
                                              case .success(let typed):
                                                  // Within the server's stop's own bound (`Requests.stopWait + 30`); an answer
                                                  // that can't be read is a refusal (`throughServer`).
                                                  switch StopCommand.throughServer(context, client, action: action, typed: typed) {
                                                  case .success: return .stopped
                                                  case .failure(let why): return .refused(why)
                                                  }
                                              }
                                          },
                                          job: MacAgentCommand.job,
                                          // The server asked for `status` (its count, `host.liveSessions`), before the
                                          // prompt; its connection kept for its stop. An answer refused or unreadable
                                          // is a refusal: no bootout then.
                                          server: {
                                              switch NodeClient.connect(context) {
                                              // Only nothing listening is no server (the re-check's note 6).
                                              case .failure(.notRunning(let why)): return MacAgent.serverSeen(.noListener(why))
                                              case .failure(.refused(let why)): return MacAgent.serverSeen(.notTheServer(why))
                                              case .failure(.broken(let why)): return MacAgent.serverSeen(.noHello(why))
                                              case .success(let client):
                                                  switch client.read(WireKinds.Status.self, WireNoArgs()) {
                                                  case .failure(let failure):
                                                      return .refused(StartRefusal("its answer to status couldn't be read: \(failure.message)", exitCode: 1))
                                                  case .refused(let reply):
                                                      let code = reply.error?.code ?? "internal"
                                                      return .refused(StartRefusal("\(code): \(ConfigSeal.inert(reply.error?.message ?? "no reason", limit: .max))", exitCode: Say.exitCode(replyCode: code)))
                                                  case .success(let status, _):
                                                      connection.client = client
                                                      // Its host's vault answers none of its calls: it can't record a stop.
                                                      if let why = status.host?.vaultUnanswered {
                                                          return .unrecording(sessions: status.host?.liveSessions ?? 0, why: ConfigSeal.inert(why, limit: 400))
                                                      }
                                                      return .answered(sessions: status.host?.liveSessions ?? 0)
                                                  }
                                              }
                                          })
        // A server that can't record the stop: the Mac's own ask, once, as for any stop on the Mac (Touch ID or the login
        // password), its dialog starting with the action's word and naming the unload.
        steps.unloadConfirm = { what in
            let word = NodeIds.code(action: action)
            Say.err("\(what)\n\(TypedWord.approvalNote(word))")
            return Platform.Approval.ask("\(word) — \(what)", timeout: 60) == .approved
                ? .success(()) : .failure(StartRefusal("the Mac's ask wasn't approved: nothing was stopped", exitCode: 77))
        }
        switch MacAgent(place: place, steps: steps).stop() {
        case .success: return 0
        case .failure(let why): return said(why)
        }
    }

    /// `status`'s first line, from the host itself: nil when the node runs (the server's status follows), else the exit
    /// code once said.
    static func status(json: Bool) -> Int32? {
        guard let place = place() else { return Say.unbuilt("this system has no launchctl") }
        // With --json the line goes to stderr, so stdout stays the server's JSON.
        let agent = MacAgent(place: place, steps: .system(place: place, pins: { NodePins.read() }, say: { json ? Say.err($0) : Say.out($0) },
                                                          confirm: { _ in .success(()) }, serverStop: { _ in .none("no server is asked") }, job: MacAgentCommand.job))
        switch agent.status() {
        case .success: return nil
        case .failure(let why): return said(why)
        }
    }

    /// The switch's follow-up (`SwitchCommand.followUp`, once the host handed over to `commit`, or when it runs it
    /// already): the user's node's plist rewritten for that build (`MacAgent.switched`), the build the record's row of
    /// that commit, its folder under the user's builds. Says its line; the refusal otherwise.
    static func switched(commit: String) -> StartRefusal? {
        guard let place = place() else { return StartRefusal("this system has no launchctl: no plist was rewritten", exitCode: 69) }
        let home = VibePaths.accountHome
        let pins = NodePins.read()
        guard case .success(let record) = pins else {
            if case .failure(let why) = pins { return StartRefusal("the node's record can't be read: \(why.description); no plist was rewritten", exitCode: 1) }
            return StartRefusal("the node's record can't be read: no plist was rewritten", exitCode: 1)
        }
        guard let build = record.builds.first(where: { $0.commit == commit }) else {
            return StartRefusal("the node's record doesn't pin build \(commit): no plist was rewritten", exitCode: 1)
        }
        // Its steps' lines with --long (the switch's result is two lines); a refusal is said whatever.
        let agent = MacAgent(place: place, steps: .system(place: place, pins: { pins }, say: { Say.detail($0) }, confirm: { _ in .success(()) },
                                                          serverStop: { _ in .none("no server is asked") }, job: MacAgentCommand.job))
        if case .failure(let why) = agent.switched(to: build, folder: (NodeFolders.defaultPrefix(accountHome: home) as NSString).appendingPathComponent(commit)) { return why }
        return nil
    }

    static func said(_ why: StartRefusal) -> Int32 {
        if why.exitCode == 77 { return Say.refused(why.text) }
        Say.err("vibeswitcher: \(ConfigSeal.inert(why.text, limit: .max))")
        // The Mac's job loaded at login and its record never unlocked (and any refusal with a known remedy): the next step.
        Say.closing(why.text)
        return why.exitCode
    }

    /// The commit whose `vibeswitcher start` unlocks the node's record, while its job runs and its host waits for that
    /// (`MacAgent.recordWaiting`); nil off the Mac, on a scratch node, or when no host waits so. Reads only.
    static func recordLocked() -> String? {
        guard Platform.Service.manager == .launchd, !NodeContext.current().isScratch, let place = place() else { return nil }
        let agent = MacAgent(place: place, steps: .system(place: place, pins: { NodePins.read() }, say: { _ in }, confirm: { _ in .success(()) },
                                                          serverStop: { _ in .none("no server is asked") }, job: MacAgentCommand.job))
        return agent.recordWaiting()?.build.commit
    }
}
