import Foundation
import Testing
import VibeCore
@testable import VibeHost

/// A checked node's host waiting for its record's key with no `start` to bring it (the node loaded at login): at login
/// the host asks itself, about 10 s in, by running this build's `start` on a terminal of its own (no Terminal window, no
/// command file), then shows its own "locked" dialog while the wait lasts; otherwise a notification. The agent's file,
/// the ask, the dialog, the notification and the clock are the test's seams: nothing is run, shown or posted for real.
struct LoginWaitTests {
    let scratch = Scratch()

    /// What the seams saw, and the work the host put off (`after`), run when the test says.
    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var commands: [[String]] = []
        private var dialogs: [String] = []
        private var posted: [String] = []
        private var closes = 0
        private var later: [(TimeInterval, @Sendable () -> Void)] = []
        private var inFlight = 0
        private var most = 0
        private var panels: [String] = []
        private var panelUp = false
        func asked(_ command: [String]) { lock.withLock { commands.append(command) } }
        func showWord(_ text: String) { lock.withLock { panels.append(text); panelUp = true } }
        func hideWord() { lock.withLock { panelUp = false } }
        var wordPanels: [String] { lock.withLock { panels } }
        var panelIsUp: Bool { lock.withLock { panelUp } }
        func showed(_ text: String) { lock.withLock { dialogs.append(text) } }
        func post(_ text: String) { lock.withLock { posted.append(text) } }
        func closed() { lock.withLock { closes += 1 } }
        private var upDuringAsk: [Bool] = []
        func duringAsk(panelUp: Bool) { lock.withLock { upDuringAsk.append(panelUp) } }
        var panelDuringAsks: [Bool] { lock.withLock { upDuringAsk } }
        func put(_ seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) { lock.withLock { later.append((seconds, work)) } }
        /// Counts one ask or dialog under way, and the most at once.
        func enter() { lock.withLock { inFlight += 1; most = max(most, inFlight) } }
        func leave() { lock.withLock { inFlight -= 1 } }
        var asks: [[String]] { lock.withLock { commands } }
        var shown: [String] { lock.withLock { dialogs } }
        var notifications: [String] { lock.withLock { posted } }
        var closings: Int { lock.withLock { closes } }
        var atOnce: Int { lock.withLock { most } }
        var putOff: [TimeInterval] { lock.withLock { later.map(\.0) } }
        /// Runs the first put-off work (and forgets it).
        func runLater() {
            let work: (@Sendable () -> Void)? = lock.withLock { later.isEmpty ? nil : later.removeFirst().1 }
            work?()
        }
    }

    static let cli = "/Users/u/.vibeswitcher/v2/builds/" + String(repeating: "c", count: 40) + "/bin/vibeswitcher"

    /// A wait whose ask says `lines` then answers `asks` in turn (true: the start ended well), and whose dialog answers
    /// `answers` in turn; `during` runs inside each ask and dialog (the test's moment: a typed start's key, say).
    func waiting(atLogin: Bool, _ seen: Seen, asks: [Bool] = [false], answers: [LoginWait.Answer] = [.later],
                 lines: [String] = [], pinned: Bool = true, during: @escaping @Sendable (LoginWait) -> Void = { _ in }) -> LoginWait {
        let turns = Turns(asks: asks, answers: answers)
        let box = WaitBox()
        let wait = LoginWait(cli: Self.cli, commit: String(repeating: "c", count: 40),
                             steps: LoginWait.Steps(atLogin: { atLogin },
                                                    ask: { command, line in
                                                        seen.enter()
                                                        defer { seen.leave() }
                                                        seen.asked(command)
                                                        lines.forEach(line)
                                                        if let wait = box.wait { during(wait) }
                                                        seen.duringAsk(panelUp: seen.panelIsUp)
                                                        return turns.ask()
                                                    },
                                                    offer: { text in
                                                        seen.enter()
                                                        defer { seen.leave() }
                                                        seen.showed(text)
                                                        if let wait = box.wait { during(wait) }
                                                        return turns.answer()
                                                    },
                                                    close: { seen.closed() }, notify: { seen.post($0) }, log: { _ in },
                                                    after: { seen.put($0, $1) }, showWord: { seen.showWord($0) },
                                                    hideWord: { seen.hideWord() }, pinned: { pinned }))
        box.wait = wait
        return wait
    }

    final class Turns: @unchecked Sendable {
        private let lock = NSLock()
        private var asks: [Bool]
        private var answers: [LoginWait.Answer]
        init(asks: [Bool], answers: [LoginWait.Answer]) { self.asks = asks; self.answers = answers }
        func ask() -> Bool { lock.withLock { asks.count > 1 ? asks.removeFirst() : asks.first ?? false } }
        func answer() -> LoginWait.Answer { lock.withLock { answers.count > 1 ? answers.removeFirst() : answers.first ?? .later } }
    }

    final class WaitBox: @unchecked Sendable {
        var wait: LoginWait?
    }

    /// The owner, 2026-12-10 (~/v2-speed-causes.md J): after a restart "the login .command opened Terminal but nobody
    /// was there to Touch ID it". At login the host opens no Terminal and writes no command file: it runs this build's
    /// own `start` (whose Touch ID dialog it is) once, through its ask seam, and the key that start brings ends the wait.
    @Test func atLoginNoTerminalOpensAndNoCommandFileIsWritten() throws {
        let home = scratch.url("red").path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        let seen = Seen()
        let wait = waiting(atLogin: true, seen, asks: [true], lines: ["open the Mac node record for build cccc",
                                                                      TypedWordNote.sample("bevel-orbit")],
                           during: { $0.ended() })
        #expect(wait.tell() == "asked")
        #expect(wait.tell() == nil)
        #expect(seen.asks == [[Self.cli, "start"]], "\(seen.asks)")
        #expect(seen.shown.isEmpty && seen.putOff.isEmpty, "the dialog was shown though the key came: \(seen.shown)")
        // The word the Touch ID dialog starts with (what the terminal would have shown): on the host's panel, up while the
        // dialog is and down after it, and in one notification.
        #expect(seen.wordPanels == [LoginWait.wordPanel(word: "bevel-orbit", commit: String(repeating: "c", count: 40))], "\(seen.wordPanels)")
        #expect(seen.panelDuringAsks == [true] && !seen.panelIsUp)
        #expect(seen.notifications.count == 1 && seen.notifications[0].contains("starts with bevel-orbit"), "\(seen.notifications)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: home).isEmpty, "a file was written")
    }

    /// At login the one Touch ID ask comes within about 10 s, not 2 minutes; a host a `start` kickstarted (not at login)
    /// still waits 120 s, past that start's own ask. Armed on the real queue, the ask comes with no clock in the test.
    @Test func theAskComesWithinTenSecondsOfLogin() async throws {
        let seen = Seen()
        let wait = waiting(atLogin: true, seen, asks: [true], during: { $0.ended() })
        #expect(wait.delay() <= 10 && wait.delay() > 0, "\(wait.delay())")
        #expect(waiting(atLogin: false, Seen()).delay() == LoginWait.patienceAfterStart && LoginWait.patienceAfterStart == 120)
        wait.arm(after: wait.delay())
        #expect(seen.putOff == [LoginWait.patience] && seen.asks.isEmpty)
        seen.runLater()
        #expect(seen.asks == [[Self.cli, "start"]])

        let real = Seen()
        let armed = LoginWait(cli: Self.cli, commit: String(repeating: "c", count: 40),
                              steps: LoginWait.Steps(atLogin: { true }, ask: { command, _ in real.asked(command); return true },
                                                     offer: { _ in .later }, close: {}, notify: { _ in }, log: { _ in }, pinned: { true }))
        armed.arm(after: 0)
        #expect(await eventually { real.asks.count == 1 })
        armed.ended()
    }

    /// Cancelled or not answered: the host's own dialog, no time limit; Unlock asks again; Not now posts a notification and
    /// the dialog comes back `reminder` later (never into a state that needs a typed command).
    @Test func anUnansweredAskIsBroughtBack() {
        let seen = Seen()
        let wait = waiting(atLogin: true, seen, asks: [false, false, false], answers: [.unlock, .later, .unshown, .unlock, .later])
        #expect(wait.tell() == "asked")
        // ask, dialog (Unlock), ask, dialog (Not now).
        #expect(seen.asks.count == 2 && seen.shown.count == 2 && seen.shown.allSatisfy { $0 == LoginWait.locked }, "\(seen.asks) \(seen.shown)")
        #expect(seen.putOff == [LoginWait.reminder], "\(seen.putOff)")
        #expect(seen.notifications.last?.contains("stays locked") == true, "\(seen.notifications)")
        // The reminder: the dialog again (it couldn't be shown: it comes back once more), then again: Unlock asks, then Not now.
        seen.runLater()
        #expect(seen.shown.count == 3 && seen.asks.count == 2 && seen.putOff == [LoginWait.reminder])
        seen.runLater()
        #expect(seen.shown.count == 5 && seen.asks.count == 3, "\(seen.shown.count) \(seen.asks.count)")
        #expect(seen.atOnce == 1)
    }

    /// Never asked twice at once: while the ask (or the dialog) is under way, a reminder or a second tell starts nothing.
    @Test func neverAskedTwiceAtOnce() async {
        let seen = Seen()
        let gate = Gate()
        let wait = waiting(atLogin: true, seen, asks: [false], answers: [.later], during: { _ in gate.hold() })
        async let told = offPool { wait.tell() }
        #expect(await eventually { gate.held == 1 })
        #expect(wait.bringBack() == false && wait.tell() == nil)
        gate.open()
        // The dialog after it waits the same way: nothing starts beside it either.
        #expect(await eventually { gate.held == 2 })
        #expect(wait.bringBack() == false)
        gate.open()
        #expect(await told == "asked")
        #expect(seen.asks.count == 1 && seen.shown.count == 1 && seen.atOnce == 1, "\(seen.asks.count) \(seen.shown.count) \(seen.atOnce)")
    }

    /// A seam held until the test opens it: how many have been held so far.
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private let release = DispatchSemaphore(value: 0)
        private var count = 0
        func hold() {
            lock.withLock { count += 1 }
            release.wait()
        }
        func open() { release.signal() }
        var held: Int { lock.withLock { count } }
    }

    /// A `vibeswitcher start` typed meanwhile wins: its key ends the wait (`ended`). During the host's ask: no dialog
    /// after it, nothing asked again (the host's start isn't killed: it may be in its Keychain read). During the dialog:
    /// the dialog is closed, nothing comes back. Before the tell: nothing is asked at all.
    @Test func aTypedStartWinsAndEndsTheWait() {
        let duringAsk = Seen()
        let typedDuringAsk = waiting(atLogin: true, duringAsk, asks: [false], during: { $0.ended() })
        #expect(typedDuringAsk.tell() == "asked")
        #expect(duringAsk.asks.count == 1 && duringAsk.shown.isEmpty && duringAsk.putOff.isEmpty && duringAsk.closings == 0)
        #expect(typedDuringAsk.bringBack() == false)

        let duringDialog = Seen()
        let flag = Flag()
        let typedDuringDialog = waiting(atLogin: true, duringDialog, asks: [false], answers: [.unshown], during: { wait in
            if flag.second() { wait.ended() }
        })
        #expect(typedDuringDialog.tell() == "asked")
        #expect(duringDialog.asks.count == 1 && duringDialog.shown.count == 1 && duringDialog.closings == 1, "\(duringDialog.closings)")
        #expect(duringDialog.putOff.isEmpty && !duringDialog.notifications.contains { $0.contains("stays locked") })
        #expect(typedDuringDialog.bringBack() == false)

        let before = Seen()
        let typedFirst = waiting(atLogin: true, before)
        typedFirst.ended()
        #expect(typedFirst.tell() == nil && before.asks.isEmpty && before.shown.isEmpty && before.notifications.isEmpty)
    }

    /// The record stays locked until presence is given: what the host runs is this build's `start` alone (whose key read
    /// is `MacRecordKey.authorize`'s, after LocalAuthentication approves: MacRecordKeyTests), and nothing of the wait opens
    /// or ends it by itself: asks declined and dialogs put off, however many, never end the wait.
    @Test func theRecordStaysLockedUntilPresenceIsGiven() {
        let seen = Seen()
        let wait = waiting(atLogin: true, seen, asks: [false], answers: [.unlock, .unlock, .later])
        #expect(wait.tell() == "asked")
        for _ in 0..<3 { seen.runLater() }
        #expect(seen.asks.allSatisfy { $0 == [Self.cli, "start"] } && seen.asks.count >= 3)
        #expect(wait.bringBack() == true, "the wait ended though no key came")
    }

    /// A start typed meanwhile holds the ask (or cancelled the host's): the host's start says so and ends; the host shows
    /// no dialog over the typed start's, and brings its own back `afterYield` later only if that start's key never came.
    @Test func aStartThatGaveWayShowsNoDialogOverTheTypedOne() {
        let seen = Seen()
        let wait = waiting(atLogin: true, seen, asks: [false], answers: [.later], lines: [LoginAsk.yieldedLine])
        #expect(wait.tell() == "asked")
        #expect(seen.asks.count == 1 && seen.shown.isEmpty && seen.putOff == [LoginWait.afterYield], "\(seen.shown) \(seen.putOff)")
        seen.runLater()
        #expect(seen.shown.count == 1, "the dialog didn't come back after the typed start's ask")

        let typedWon = Seen()
        let won = waiting(atLogin: true, typedWon, asks: [false], lines: [LoginAsk.yieldedLine])
        #expect(won.tell() == "asked")
        won.ended()
        typedWon.runLater()
        #expect(typedWon.shown.isEmpty && typedWon.asks.count == 1)
    }

    /// The host's start's own end says it gave way when its line was lost: exit 75, or ended by SIGUSR1 before its
    /// dialog; any other end (approved, declined, killed otherwise) doesn't.
    @Test func aStartThatGaveWayIsKnownByItsEnd() {
        #expect(LoginWait.gaveWay(status: LoginAsk.yieldedExit << 8))
        #expect(LoginWait.gaveWay(status: LoginAsk.cancelSignal))
        #expect(!LoginWait.gaveWay(status: 0) && !LoginWait.gaveWay(status: 77 << 8) && !LoginWait.gaveWay(status: SIGTERM))
        #expect(!LoginWait.gaveWay(status: LoginAsk.cancelSignal << 8), "exit 30 isn't the signal")
    }

    /// A start that asks twice (a missing record's creation, with a word of its own): the panel shows each dialog's word.
    @Test func thePanelFollowsEachDialogsWord() {
        let seen = Seen()
        let wait = waiting(atLogin: true, seen, asks: [true], lines: [TypedWordNote.sample("first-word"), TypedWordNote.sample("second-word")],
                           during: { $0.ended() })
        #expect(wait.tell() == "asked")
        #expect(seen.wordPanels.map { $0.contains("second-word") } == [false, true], "\(seen.wordPanels)")
        #expect(seen.notifications.count == 1 && !seen.panelIsUp)
    }

    /// The host runs its build's command line only while that file is the pinned one: else nothing runs, a notification
    /// names the line to type.
    @Test func anUnpinnedCommandLineIsNotRun() {
        let seen = Seen()
        let wait = waiting(atLogin: true, seen, pinned: false)
        #expect(wait.tell() == "asked")
        #expect(seen.asks.isEmpty && seen.shown.isEmpty && seen.notifications.count == 1)
        #expect(seen.notifications[0].contains("bin/vibeswitcher' start in Terminal"), "\(seen.notifications)")
    }

    /// What the host passes its start is fixed: the command line and `start` alone, `/` (the seam's), and an environment
    /// of the account's home and name, a fixed PATH and TERM: no variable another process could steer, none of the job's.
    @Test func theStartGetsNothingToSteer() {
        let seen = Seen()
        _ = waiting(atLogin: true, seen, asks: [true], during: { $0.ended() }).tell()
        #expect(seen.asks == [[Self.cli, "start"]])
        let environment = LoginWait.environment(home: "/Users/u", user: "u")
        #expect(environment == ["HOME=/Users/u", "USER=u", "LOGNAME=u", "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "TERM=dumb"], "\(environment)")
    }

    /// Not set to start at login: the notification, naming the line; once; nothing asked, no dialog.
    @Test func notAtLoginTheNotificationSaysItWaitsForTouchID() {
        let off = Seen()
        let notAtLogin = waiting(atLogin: false, off)
        #expect(notAtLogin.tell() == "notification" && notAtLogin.tell() == nil)
        #expect(off.asks.isEmpty && off.shown.isEmpty && off.notifications.count == 1, "\(off.notifications)")
        #expect(off.notifications[0].hasPrefix(LoginWait.waiting) && off.notifications[0].contains("bin/vibeswitcher' start"))
    }

    /// The word is read from the start's own line (`TypedWord.approvalNote`), and nothing else is taken for it.
    @Test func theWordIsTheStartsOwn() {
        #expect(LoginWait.word(in: TypedWordNote.sample("bevel-orbit")) == "bevel-orbit")
        #expect(LoginWait.word(in: "open the Mac node record for build c") == nil)
    }

    /// The host ended by SIGTERM (launchd's, when the job is booted out: Login Items off) posts one "node was stopped"
    /// notification before it exits, through the notification seam; SIGINT says nothing; a second SIGTERM says nothing.
    @Test func aSigtermPostsOneNodeWasStoppedNotification() async {
        let seen = Seen()
        let notice = StopNotice(notify: { seen.post($0) })
        #expect(await offPool { notice.signalled(SIGINT, from: "pid 5") } == false && seen.notifications.isEmpty)
        #expect(await offPool { notice.signalled(SIGTERM, from: "pid 1 (launchd)") } == true)
        #expect(await offPool { notice.signalled(SIGTERM, from: "pid 1 (launchd)") } == false)
        #expect(seen.notifications.count == 1, "\(seen.notifications)")
        let text = seen.notifications.first ?? ""
        #expect(text.contains("node was stopped by pid 1 (launchd)") && text.contains("Login Items") && text.contains("start"), "\(text)")
    }

    /// The lead's stop marker: stop, start, switch and update mark the stop of the host they unload before launchd's
    /// SIGTERM (`StopMarker`, in the node's root, naming that host's pid): its notice says nothing, and takes the marker;
    /// a stop no one marked still posts once; a marker naming another host, a stale one, or a link counts for nothing; a
    /// SIGTERM while the host hands over to another build posts nothing.
    @Test func aMarkedStopPostsNothing() async throws {
        let root = scratch.url("marked").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let host: pid_t = 4242
        let seen = Seen()
        let notice = StopNotice(marked: { StopMarker.take(root: root, host: host) }, notify: { seen.post($0) })
        #expect(StopMarker.write(root: root, host: host))
        #expect(await offPool { notice.signalled(SIGTERM, from: "pid 1 (launchd)") } == false)
        #expect(seen.notifications.isEmpty && !FileManager.default.fileExists(atPath: root + "/" + StopMarker.name))

        let unmarked = Seen()
        let plain = StopNotice(marked: { StopMarker.take(root: root, host: host) }, notify: { unmarked.post($0) })
        #expect(await offPool { plain.signalled(SIGTERM, from: "pid 1 (launchd)") } == true && unmarked.notifications.count == 1)

        let other = Seen()
        let otherHost = StopNotice(marked: { StopMarker.take(root: root, host: host) }, notify: { other.post($0) })
        #expect(StopMarker.write(root: root, host: host + 1))
        #expect(await offPool { otherHost.signalled(SIGTERM, from: "pid 1 (launchd)") } == true && other.notifications.count == 1)

        let handover = Seen()
        let handing = StopNotice(marked: { StopMarker.take(root: root, host: host) }, notify: { handover.post($0) })
        #expect(await offPool { handing.signalled(SIGTERM, from: "pid 9", handingOver: true) } == false && handover.notifications.isEmpty)

        let now = Date()
        #expect(StopMarker.write(root: root, host: host, now: now.addingTimeInterval(-StopMarker.life - 5)))
        #expect(!StopMarker.take(root: root, host: host, now: now))
        #expect(symlink(root + "/elsewhere", root + "/" + StopMarker.name) == 0 && !StopMarker.take(root: root, host: host))
        #expect(!StopMarker.take(root: root, host: 0), "nothing is there")
        #expect(StopMarker.write(root: root, host: host, now: now) && StopMarker.take(root: root, host: host, now: now))
        #expect(!StopMarker.take(root: root, host: host, now: now))
    }

    /// The setting is read from the agent's file: its label's, `RunAtLoad` true; anything else is off.
    @Test func theSettingIsTheAgentsRunAtLoad() throws {
        let plist = scratch.url("la").path
        try FileManager.default.createDirectory(atPath: plist, withIntermediateDirectories: true)
        let path = plist + "/a.plist"
        #expect(!LoginWait.startsAtLogin(plist: path, label: LoginWait.label))
        for (label, runs, expected) in [(LoginWait.label, true, true), (LoginWait.label, false, false), ("other", true, false)] {
            let data = try PropertyListSerialization.data(fromPropertyList: ["Label": label, "RunAtLoad": runs], format: .xml, options: 0)
            try data.write(to: URL(fileURLWithPath: path))
            #expect(LoginWait.startsAtLogin(plist: path, label: LoginWait.label) == expected, "\(label) \(runs)")
        }
    }

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        /// True on the second call (the dialog, after the ask).
        func second() -> Bool { lock.withLock { calls += 1; return calls == 2 } }
    }
}

/// The command line's note under the Mac's rule (`TypedWord.approvalNote` in vibeswitcher-cli, which this target can't
/// import), as it reads.
enum TypedWordNote {
    static func sample(_ word: String) -> String {
        "The Mac now asks for Touch ID or your login password. Its dialog starts with \(word): approve only a dialog that does "
            + "and names what is shown above. A dialog with another word isn't this request: cancel it."
    }
}
