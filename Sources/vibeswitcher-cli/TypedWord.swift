import Foundation
import VibeCore
import VibeNode

/// The typed word (the engine plan's EN-D5): every state-changing request asks, on the command line's controlling
/// terminal (`/dev/tty`), for a four-letter code printed with what the request will do. No controlling terminal:
/// refused, saying why, even with a terminal on stdin (a process `setsid` started, or given a pty it doesn't control),
/// since the server's weaker rule refuses a state change from a peer with no controlling terminal (S3) and the code
/// would be typed for nothing. A guard rail against a request run without the user's hands (an agent's Bash tool has
/// no terminal; `script` gives it one), not a lock.
/// What only `TypedWord.said` makes, once its prompt was answered (the code typed, or, under the Mac's rule, what the
/// request does shown with the dialog's word): the words it showed. `NodeClient.change`, the one way a state change is
/// sent, takes it, and sends only an action whose word (`NodeIds.code(action:)`) it showed, so no command can send a
/// state change without the prompt (the architecture review's row 5, 2026-11-22). A guard rail, as the prompt is: the
/// server checks the terminal and the vault records the action either way.
struct Typed: Sendable {
    /// The codes the prompt showed (the one typed, the action's, a card's or a batch's, and the word the Mac's dialog
    /// starts with), and the one follow-up a switch's prompt accepts too (`build.seal`, `TypedWord.said`'s `also`).
    fileprivate let vouch: TypedVouch

    fileprivate init(words: Set<String>, seal: TypedVouch.Seal? = nil, pending: TypedVouch.Pending? = nil) {
        vouch = TypedVouch(words: words, seal: seal, pending: pending)
    }

    /// The pending switch's follow-ups alone (`TypedVouch.Pending`), for the command line `update` hands the switch's
    /// wait to (`WhenQuiet.handedOver`): the prompt was `update`'s, and the server binds each to its approval.
    static func pendingOnly(action: String, commit: String) -> Typed { Typed(words: [], pending: .init(action: action, commit: commit)) }

    /// Whether `kind` with `args` may go out under `action` (`TypedVouch.vouches`): the prompt showed `action`'s word,
    /// or it is the seal the prompt named, for its commit and its switch alone.
    func vouches(kind: String, args: [String: NodeWire.Value]?, action: String) -> Bool { vouch.vouches(kind: kind, args: args, action: action) }
}

/// The prompt answered otherwise than with the code (`TypedOutcome`'s other outcomes): what the command says, refused.
struct NotTyped: Error {
    let outcome: TypedOutcome
    var refusal: String { outcome.refusal }
}

enum TypedWord {
    /// Asks as `ask` does, for `action` (its code, `NodeIds.code(action:)`, unless `code` names another: a card's or a
    /// batch's, the action's then the Mac's dialog's `word`), and gives the token `NodeClient.change` takes.
    /// `also`: a switch's or an update's prompt (`what` names the target), the seal its follow-up sends with the same code
    /// (`build.seal` under an action of its own, sealing the prompt's target for this switch, `action`): that request and
    /// no other (`TypedVouch.Seal`). Only `switch` and `update` pass it (`CLIChangeLintTests`).
    static func said(approval: Bool, action: String, code: String? = nil, also seal: AlsoSeal? = nil, pending: Bool = false, commit: String? = nil,
                     what: String) -> Result<Typed, NotTyped> {
        let word = NodeIds.code(action: action)
        let shown = code ?? word
        let outcome = ask(approval: approval, code: shown, what: what, word: code == nil ? nil : word)
        guard outcome == .typed else { return .failure(NotTyped(outcome: outcome)) }
        // `pending`: a pending switch's prompt (`build.pending` under `action`, of `commit`) vouches for its follow-ups.
        let follows = pending ? commit.map { TypedVouch.Pending(action: action, commit: $0) } : nil
        return .success(Typed(words: [shown, word], seal: seal.map { TypedVouch.Seal(action: $0.action, commit: $0.commit, switchAction: action) },
                              pending: follows))
    }

    /// The seal a switch's prompt vouches for too (`said`'s `also`): `build.seal` under `action`, of `commit`, the target
    /// the prompt named.
    struct AlsoSeal {
        let action: String
        let commit: String
        static func seal(action: String, commit: String) -> AlsoSeal { AlsoSeal(action: action, commit: commit) }
    }

    /// The token for a code a sequence of `VibeNode`'s asked through `ask` and was typed (`StopSequence`'s `typed`
    /// step, which hands the action to the stop after): `ask` itself, then the token for `code`.
    static func asked(code: String, what: String) -> (TypedOutcome, Typed?) {
        let outcome = ask(code: code, what: what)
        return (outcome, outcome == .typed ? Typed(words: [code]) : nil)
    }

    /// What the command line says under the Mac's rule, in place of asking the code: the word the dialog will start with.
    static func approvalNote(_ word: String) -> String {
        "The Mac now asks for Touch ID or your login password. Its dialog starts with \(word): approve only a dialog that does "
            + "and names what is shown above. A dialog with another word isn't this request: cancel it."
    }

    /// What `refused` says for each outcome but `typed` (`TypedOutcome.refusal`, in `VibeNode` since the start plan's
    /// S2, so `StartSequence` takes the asker's answer).
    static func refusal(_ outcome: TypedOutcome) -> String { outcome.refusal }

    /// Shows `what` and `code` on the controlling terminal (`/dev/tty` alone) and reads one line there. Under the Mac's
    /// rule (`NodeClient.approvalRule`: the server asks Touch ID or the login password for each state change, its dialog
    /// naming what the server built of the request) it shows `what` and that the Mac will ask, and asks no code.
    /// `approval`: the request goes to a server on the Mac's rule (`NodeClient.approvalRule`), which asks the person at the
    /// Mac: `what` is shown with the word the dialog will start with (`word`, else `code`: `NodeIds.code(action:)` of the
    /// request's action id, which the server puts first in the dialog), and no code is asked.
    static func ask(approval: Bool = false, code: String, what: String, word: String? = nil) -> TypedOutcome {
        if approval {
            Say.err("\(what)\n\(approvalNote(word ?? code))")
            return .typed
        }
        let fd = open("/dev/tty", O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard fd >= 0 else {
            CLIOutcome.needs("Run this " + CLIOutcome.terminal + " to enter the code.", CLIOutcome.retry, onFailure: true)
            return .noTerminal
        }
        defer { Sys.close(fd) }
        // What was typed before this prompt is never read as its answer (F5 of 2026-11-29: words typed ahead were taken):
        // a flush that fails asks nothing.
        guard flushTypedAhead(fd) else { return .unflushed }
        let prompt = "\(what)\nType \(code) and Enter to go on (anything else stops; what you typed before this line is ignored): "
        _ = prompt.withCString { Sys.write(fd, $0, strlen($0)) }
        // A line past what any code is (64 bytes kept) is wrong whatever its first bytes trim to.
        let (line, overflowed) = readLine(fd: fd, keepAtMost: 64)
        let typed = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces).uppercased()
        return !overflowed && typed == code ? .typed : .wrong
    }

    /// One line from `fd`, read through its end (`\n`, `\r`, or the end of input): its first `limit` bytes, and whether
    /// it had more. The rest of the line is read and dropped, however long, so the tail of a pasted line never reaches
    /// the shell after the command exits (a terminal in its canonical mode bounds a line itself).
    private static func readLine(fd: Int32, keepAtMost limit: Int) -> (line: [UInt8], overflowed: Bool) {
        var line: [UInt8] = []
        var overflowed = false
        var byte: UInt8 = 0
        while true {
            let got = Sys.read(fd, &byte, 1)
            if got < 0, errno == EINTR { continue }
            guard got == 1 else { break }
            if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") { break }
            if line.count < limit { line.append(byte) } else { overflowed = true }
        }
        return (line, overflowed)
    }
}

extension TypedWord {
    /// What was typed on `fd` before now set aside (`PairingPrompt.flushTypedAhead`): false when it failed.
    static func flushTypedAhead(_ fd: Int32) -> Bool {
        PairingPrompt.flushTypedAhead { tcflush(fd, TCIFLUSH) == 0 ? 0 : errno }
    }

    /// Asks `question` on the controlling terminal (`/dev/tty` alone) and reads one line there, at most 120 bytes: what
    /// was typed, trimmed; nil with no terminal.
    static func line(_ question: String) -> String? {
        let fd = open("/dev/tty", O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard fd >= 0 else {
            CLIOutcome.needs("Run this " + CLIOutcome.terminal + " to answer the prompt.", CLIOutcome.retry, onFailure: true)
            return nil
        }
        defer { Sys.close(fd) }
        // Type-ahead dropped: only what is typed after the question answers it (F5); a flush that fails asks nothing.
        guard flushTypedAhead(fd) else { return nil }
        _ = question.withCString { Sys.write(fd, $0, strlen($0)) }
        let line = readLine(fd: fd, keepAtMost: 120).line
        return String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
}

extension Result where Success == Typed, Failure == NotTyped {
    /// What the command says when the prompt wasn't answered with the code (empty once it was).
    var refusal: String {
        if case .failure(let not) = self { return not.refusal }
        return ""
    }
}
