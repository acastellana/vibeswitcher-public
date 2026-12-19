import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// A verifier that submitted its audit has no job left (2026-10-20: two of project-c's ran on idle 14.7 h and 20.6 h):
/// the host ends its session `submittedGrace` after its tool server says its submit_audit is done, or `submittedBound`
/// after the vault stored its verdict whatever it does, through its own logged end, as any kill. Sessions here are
/// scratch shells, never Claude.
struct SubmittedVerifierEndsTests {
    let root = "/Users/you/dev/submitted-verifier-repo"
    let temp = Scratch()

    /// The host's defaults leave the verifier within the minute (the housekeeping's 30 s on top after a handover), and
    /// its tool server's follow-up longer than its longest single wait (the lead's tell typing in, `HostCall.type`'s
    /// 40 s); its grace after the follow-up is shorter than that bound.
    @Test func theGraceIsWithinTheMinute() {
        #expect(HostServer.submittedBound <= 60 && HostServer.submittedBound >= 40 + 15)
        #expect(HostServer.submittedGrace >= 1 && HostServer.submittedGrace + 30 <= 60 && HostServer.submittedGrace < HostServer.submittedBound)
    }

    /// Teams as the lead starts them: a lead, a worker and a verifier, each in a session of its own; the worker and
    /// verifier send what the test gives them from inside their sessions.
    func team(_ book: LeadVault.Book, _ app: TestClient, socket: String) async throws
        -> (lead: HostSession, worker: (HostSession, Courier), verifier: (HostSession, Courier)) {
        let workerCourier = try Courier(temp.url("worker").path, socket: socket)
        let verifierCourier = try Courier(temp.url("verifier").path, socket: socket)
        let lead = try await app.spawn("sleep 60"), worker = try await app.spawn(workerCourier.command), verifier = try await app.spawn(verifierCourier.command)
        guard case .grant(let leadGrant) = book.answer(.issue(role: .lead, root: root, task: nil, auditing: nil), from: .app) else { throw CancellationError() }
        #expect(book.answer(.bind(grant: leadGrant, root: root, session: lead.id.uuidString), from: .app) == .ok)
        let asLead = LeadVault.Caller.session(lead.id.uuidString)
        for (role, session) in [(LeadLaunch.Role.worker, worker), (.verifier, verifier)] {
            guard case .grant(let grant) = book.answer(.issue(role: role, root: root, task: "t", auditing: role == .verifier ? "c0ffee" : nil), from: asLead) else {
                throw CancellationError()
            }
            #expect(book.answer(.bind(grant: grant, root: root, session: session.id.uuidString), from: asLead) == .ok)
        }
        return (lead, (worker, workerCourier), (verifier, verifierCourier))
    }

    @Test func aVerifierEndsOnceItsVerdictIsInAndNothingElseDoes() async throws {
        let book = LeadVault.Book()
        let log = temp.url("host.log").path
        let grace: TimeInterval = 2
        let host = try TestHost(vault: book, log: log, submittedGrace: grace)
        let app = try TestClient(host)
        let (lead, worker, verifier) = try await team(book, app, socket: host.socket)
        defer { for session in [lead, worker.0, verifier.0] { _ = app.send(.kill(id: session.id)) } }
        let submit = HostRequest.vault(.submitVerdict(root: root, completion: .complete, integrity: .clean, summary: "ok"))
        // Its tool server says it's done, from the process that gave the verdict (one nc here).
        let done = HostRequest.vault(.submitAnswered)

        // The worker's shell can't give a verdict: refused, and it isn't ended for trying.
        let refused = try await worker.1.send([submit])
        guard case .vault(.refused)? = refused[2] else { Issue.record("a worker's verdict: \(String(describing: refused[2]))"); return }

        let asked = Date()
        let answers = try await verifier.1.send([submit, done])
        guard case .vault(.verdict(let verdict?))? = answers[2] else { Issue.record("the verdict: \(String(describing: answers[2]))"); return }
        #expect(answers[3] == .vault(.ok), "its end: \(String(describing: answers[3]))")
        #expect(verdict.session == verifier.0.id.uuidString)
        // Not before its grace (its answer reaches its agent meanwhile).
        if Date().timeIntervalSince(asked) < grace - 0.5 { #expect(kill(verifier.0.childPID, 0) == 0) }
        #expect(await eventually { app.latest(verifier.0.id)?.isLive == false })
        #expect(Date().timeIntervalSince(asked) >= grace)
        // Ended as the host's own kill, said in its log.
        let said = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
        #expect(said.contains("kill \(HostServer.short(verifier.0.id))") && said.contains("its verifier submitted its audit"), "\(said)")
        // Its record stays: the roster still says it submitted (the witness reads it), and the vault still answers.
        guard case .roster(let roster) = book.answer(.roster(root: root), from: .app) else { Issue.record("no roster"); return }
        #expect(roster.first { $0.session == verifier.0.id.uuidString }?.submittedAt != nil)
        #expect(book.answer(.verdict(root: root, task: "t"), from: .app) == .verdict(verdict))

        // The lead and the worker run on.
        await pause(0.5)
        for session in [lead, worker.0] { #expect(app.latest(session.id)?.isLive != false && kill(session.childPID, 0) == 0) }
    }

    /// A verdict stored while no host scheduled its end (a handover in between): the housekeeping ends it.
    @Test func theHousekeepingEndsASubmittedVerifierTheHostDidntSchedule() async throws {
        let book = LeadVault.Book()
        let host = try TestHost(vault: book, submittedGrace: 0.5, submittedBound: 0.5, housekeeping: 0.5)
        let app = try TestClient(host)
        let (lead, worker, verifier) = try await team(book, app, socket: host.socket)
        defer { for session in [lead, worker.0, verifier.0] { _ = app.send(.kill(id: session.id)) } }
        let stored = book.answer(.submitVerdict(root: root, completion: .incomplete, integrity: .clean, summary: "no"),
                                 from: .session(verifier.0.id.uuidString))
        guard case .verdict(_?) = stored else { Issue.record("not stored: \(stored)"); return }
        #expect(await eventually { app.latest(verifier.0.id)?.isLive == false })
        #expect(app.latest(worker.0.id)?.isLive != false && kill(worker.0.childPID, 0) == 0)
    }

    /// Whether the host refused `event` (its error, or the vault's refusal).
    func refused(_ event: HostEvent?) -> Bool {
        switch event {
        case .error?, .vault(.refused)?: return true
        default: return false
        }
    }

    /// A session whose tool server never says it's done (it hangs, or isn't the one that gave the verdict) still ends,
    /// `submittedBound` after the vault's record: a done from another process of the session, or of another session,
    /// is refused and changes nothing.
    @Test func aVerifierThatNeverSaysItsDoneEndsAtTheBound() async throws {
        let book = LeadVault.Book()
        let log = temp.url("host.log").path
        let bound: TimeInterval = 4
        let host = try TestHost(vault: book, log: log, submittedGrace: 0.5, submittedBound: bound)
        let app = try TestClient(host)
        let (lead, worker, verifier) = try await team(book, app, socket: host.socket)
        defer { for session in [lead, worker.0, verifier.0] { _ = app.send(.kill(id: session.id)) } }
        let answers = try await verifier.1.send([.vault(.submitVerdict(root: root, completion: .complete, integrity: .clean, summary: "ok"))])
        guard case .vault(.verdict(let verdict?))? = answers[2] else { Issue.record("the verdict: \(String(describing: answers[2]))"); return }
        // Another process in the verifier's session (the next nc), and the worker's: neither is its tool server.
        let other = try await verifier.1.send([.vault(.submitAnswered)])
        #expect(refused(other[2]), "a done from another process of the session: \(String(describing: other[2]))")
        let workers = try await worker.1.send([.vault(.submitAnswered)])
        #expect(refused(workers[2]), "a done from the worker: \(String(describing: workers[2]))")

        #expect(await eventually { app.latest(verifier.0.id)?.isLive == false })
        // Ended by the host at the bound from the vault's record, not at the grace from a done it refused.
        let said = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
        let line = said.split(separator: "\n").first { $0.contains("kill \(HostServer.short(verifier.0.id))") && $0.contains("its verifier submitted its audit") }
        let ago = line.flatMap { $0.range(of: "its audit ") }.flatMap { range in Int(line![range.upperBound...].prefix { $0.isNumber }) }
        #expect(ago.map { $0 >= Int(bound) } == true, "\(said)")
        #expect(said.contains("refused a submit's end"), "\(said)")
        #expect(!said.contains("is done with its submit"), "\(said)")
        #expect(book.answer(.verdict(root: root, task: "t"), from: .app) == .verdict(verdict))
        #expect(app.latest(worker.0.id)?.isLive != false && kill(worker.0.childPID, 0) == 0)
    }

    /// Between the verdict and its end, the verifier's session gets no more from the host than before it, and no second
    /// verdict: every request refused before the verdict is refused after it.
    @Test func afterItsVerdictTheHostRefusesASecondAndWhatItRefusedBefore() async throws {
        let book = LeadVault.Book()
        let host = try TestHost(vault: book, submittedGrace: 0.5, submittedBound: 60)
        let app = try TestClient(host)
        let (lead, worker, verifier) = try await team(book, app, socket: host.socket)
        defer { for session in [lead, worker.0, verifier.0] { _ = app.send(.kill(id: session.id)) } }
        let others: [HostRequest] = [
            .kill(id: lead.id), .kill(id: worker.0.id),
            .input(id: lead.id, bytes: Data("x".utf8), reply: true),
            .vault(.issue(role: .worker, root: root, task: "t2", auditing: nil)),
            .vault(.retire(root: root, task: "t")),
            .vault(.clearVerdict(root: root, task: "t")),
            .vault(.setHead(root: root, branch: "main", commit: "c0ffee")),
            .vault(.dismissFinding(root: root, task: "t", id: "F1", reason: "no", followUp: nil)),
            .vault(.approve(root: root, task: "t", commit: "c0ffee")),
            .vault(.setReview(root: root, task: "t", review: .audit)),
            .vault(.reportDone(root: root, task: "t", commit: "c0ffee")),
            .vault(.submitAnswered),
            .shutdown,
        ]
        let before = try await verifier.1.send(others)
        let refusedBefore = others.indices.filter { refused(before[$0 + 2]) }
        #expect(refusedBefore == Array(others.indices), "accepted before the verdict: \(others.indices.filter { !refusedBefore.contains($0) }.map { others[$0] })")

        let answers = try await verifier.1.send([.vault(.submitVerdict(root: root, completion: .complete, integrity: .clean, summary: "ok"))])
        guard case .vault(.verdict(let verdict?))? = answers[2] else { Issue.record("the verdict: \(String(describing: answers[2]))"); return }
        let second = HostRequest.vault(.submitVerdict(root: root, completion: .incomplete, integrity: .violation, summary: "second"))
        let after = try await verifier.1.send([second] + others)
        #expect(refused(after[2]), "a second verdict: \(String(describing: after[2]))")
        for index in refusedBefore { #expect(refused(after[index + 3]), "\(others[index]) after the verdict: \(String(describing: after[index + 3]))") }
        // The first verdict stands, and the session still runs (no done from its tool server yet).
        #expect(book.answer(.verdict(root: root, task: "t"), from: .app) == .verdict(verdict))
        #expect(app.latest(verifier.0.id)?.isLive != false)
        for session in [lead, worker.0] { #expect(app.latest(session.id)?.isLive != false && kill(session.childPID, 0) == 0) }
    }
}
