import Foundation
import VibeCore
import VibeNode

/// `vibeswitcher web [--tailnet | --revoke]` (the live plan's F1; the live wire contract's §2; the remote access note):
/// the node's web page opened for one browser, on this machine's loopback or (`--tailnet`) on the user's tailnet, or
/// every web token dropped, the tailnet's too. Each is the server's `web.open` or `web.revoke` in the user's voice, after the
/// command line's own typed code (EN-D5), and the accepted request is written to the journal (ids only: never the
/// address, which holds the code).
///
/// In this order: the server checked (`NodeClient.connect`), what the request will do said, the code typed on the
/// controlling terminal (none: refused before any request), the request, then the address alone on its own line of
/// stdout, its explanation on stderr. The address holds a one-time pairing code in its fragment, good for 120 s: once a
/// browser has taken it, nothing in the scrollback or the browser's history opens anything.
enum WebCommand {
    static let usage = "usage: vibeswitcher web [--localhost | --tailnet | --revoke | --passkey [--forget ID|all] | --typing on|off]"

    static func run(_ arguments: [String]) -> Int32 {
        let revoke: Bool, tailnet: Bool, localhost: Bool
        switch arguments {
        case []: (revoke, tailnet, localhost) = (false, false, false)
        case ["--localhost"]: (revoke, tailnet, localhost) = (false, false, true)
        case ["--revoke"]: (revoke, tailnet, localhost) = (true, false, false)
        case ["--tailnet"]: (revoke, tailnet, localhost) = (false, true, false)
        case ["--passkey"]: return PasskeyCommand.add()
        case ["--typing", "on"]: return typing(on: true)
        case ["--typing", "off"]: return typing(on: false)
        default:
            if arguments.count == 3, arguments[0] == "--passkey", arguments[1] == "--forget" { return PasskeyCommand.forget(arguments[2]) }
            return Say.usage(usage)
        }
        let context = NodeContext.current()
        context.sayScratch()
        let client: NodeClient
        switch NodeClient.connect(context) {
        case .failure(let failure): return Say.failed(failure)
        case .success(let connected): client = connected
        }
        let kind = revoke ? "web.revoke" : "web.open"
        let what = revoke
            ? "This drops every web token, the tailnet's too: each page open on this node, here or on another device, is closed, "
                + "and a browser needs `vibeswitcher web` again (or, until the endpoint's https entry is published, `web --tailnet`). "
                + "Your other devices reading the hub's endpoint aren't web tokens: Turn off, or root's `--reads off` line, closes them."
            : tailnet ? tailnetWhat
            : "This opens the node's web page on this machine's loopback (127.0.0.1) for one browser: the address printed works once, "
                + "within 120 s, and gives that browser a token that reads the node and leaves draft answers for 24 hours. "
                + "Then this asks you to confirm the page by the phrase it shows; confirmed, it also watches the terminals, and acts "
                + "as you as `web_acts` allows. Under WSL's mirrored networking Windows' processes reach "
                + "the port too: the token is what keeps them out. `vibeswitcher web --revoke` drops every token."
        let id = UUID().uuidString.lowercased()
        let said = TypedWord.said(approval: client.approvalRule, action: id, what: what)
        guard case .success(let typed) = said else { return Say.refused(said.refusal) }
        _ = kind
        if revoke {
            switch client.change(WireKinds.WebRevoke.self, WireNoArgs(), action: id, typed: typed, timeout: 30) {
            case .failure(let failure): return Say.failed(failure)
            case .refused(let reply): return Say.replyError(reply)
            case .success(let result, _):
                let remote = result.tailnetRevoked.map { "; on the tailnet: \($0)" } ?? ""
                Say.out("web tokens dropped: \(result.revoked ?? 0)\(remote); every page open on this node was closed")
                return 0
            }
        }
        switch client.change(WireKinds.WebOpen.self, .init(tailnet: tailnet ? true : nil, localhost: localhost ? true : nil), action: id, typed: typed, timeout: 30) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply):
            if tailnet { Say.err(tailnetRetired) }
            return Say.replyError(reply)
        case .success(let result, _):
            guard let url = result.url, tailnet ? isTailnetAddress(url) : isPageAddress(url) else {
                return Say.refused("the server's reply holds no address of this node's page")
            }
            if tailnet {
                Say.err("Open this address in the phone's browser, with Tailscale on, within \(result.expiresIn ?? 120) s; it works once:")
                Say.out(url)
                return 0
            }
            Say.err("Open this address in a browser within \(result.expiresIn ?? 120) s; it works once:")
            Say.out(url)
            guard let code = result.code else { return 0 }
            return confirm(code, expiresIn: result.expiresIn ?? 120, lasting: result.lasting == true, address: url, client: client)
        }
    }

    /// The page that takes the address, confirmed here (the acting review's fix A, and the re-read's R3): this waits for
    /// a page to take it, then asks the user to TYPE the three words their own page shows (never shown here first: a
    /// page that won the race can't be confirmed by a user whose browser shows nothing), then the typed code (the
    /// user's voice). The node compares the words with the page that took the address. Until then, and if it is never
    /// confirmed, the page reads and drafts; confirmed, it watches the terminals, and acts as `web_acts` allows. Another
    /// page trying the same address is said, and nothing is confirmed. Ctrl-C leaves the page reading.
    /// `lasting` (`web_pairing lasting`, as `web.open` answered): the words say the page stays the user's in its browser
    /// until revoked, and the request asks for it.
    static func confirm(_ code: String, expiresIn: Int, lasting: Bool = false, address: String = "", client: NodeClient) -> Int32 {
        // A Ctrl-C from here until the confirmation is sent says what the page can do and the line that confirms one
        // (the user guide's dead end 13, 2026-12-04: it ended silently); the default comes back before it is sent.
        // Armed before the line that offers the Ctrl-C: one right after it said nothing.
        StopNote.arm(stoppedUnconfirmed + "\n" + CLIOutcome.headline("Needs you: Pair the page again.", color: 33) + "\nvibeswitcher web")
        defer { StopNote.disarm() }
        Say.err("Waiting for your browser to open it, to confirm it here (Ctrl-C leaves it reading and drafting only)…")
        // On the awake clock: a wall clock that jumps neither ends the wait early nor holds it.
        let started = MacTime.real.awake(), waits = TimeInterval(expiresIn) + 5
        var taken: WireKinds.WebPairing.Result?
        while MacTime.real.awake() - started < waits {
            switch client.read(WireKinds.WebPairing.self, .init(code: code), timeout: 30) {
            case .failure(let failure): return Say.failed(failure)
            case .refused(let reply): return Say.replyError(reply)
            case .success(let state, _):
                if state.state != "waiting" { taken = state }
            }
            if taken != nil { break }
            usleep(500_000)
        }
        guard let taken else {
            CLIOutcome.needs("Open a new pairing address.", "vibeswitcher web", onFailure: true)
            Say.err("No page opened the address in time: it reads nothing. Run `vibeswitcher web` again.")
            return 1
        }
        let revoke = "If your browser said it wasn't admitted, another process took the address: run `vibeswitcher web --revoke`."
        if taken.contested == true { return Say.refused("This address was used by another page too: not confirmed. " + revoke) }
        if taken.state == "gone" {
            CLIOutcome.needs("Pair the page again.", "vibeswitcher web", onFailure: true)
            return Say.refused("The page that opened the address closed before it was confirmed: run `vibeswitcher web` again.")
        }
        // F5 of 2026-11-29: a blank line stopped it silently. A blank line asks again (up to `PairingPrompt.tries`), and
        // each stop says why; what was typed before the question is ignored (`TypedWord.line` drops it).
        var phrase = ""
        var tries = 0
        asking: while true {
            tries += 1
            let typed = TypedWord.line(tries == 1 ? "A page opened the address. Type the three words YOUR page shows, then Enter (Ctrl-C stops; what you typed before this line is ignored): "
                                                  : "Type the three words your page shows (Ctrl-C stops): ")
            switch PairingPrompt.decide(typed, tries: tries) {
            case .take(let words): phrase = words; break asking
            case .again(let said): Say.err(said)
            case .stop(let said): return Say.refused(said + " " + revoke)
            }
        }
        let id = UUID().uuidString.lowercased()
        let what = lasting ? lastingWhat(phrase)
            : "This confirms the page showing “\(ConfigSeal.inert(phrase, limit: 80))” as yours: it watches this node's terminals, and acts "
                + "as you as `web_acts` allows (`vibeswitcher settings` says the level), until it is reloaded or 12 hours pass."
        let said = TypedWord.said(approval: client.approvalRule, action: id, what: what)
        guard case .success(let typed) = said else { return Say.refused(said.refusal) }
        // Sent now: a stop from here may leave the page confirmed, so the note no longer holds.
        StopNote.disarm()
        switch client.change(WireKinds.WebConfirm.self, .init(code: code, phrase: phrase, lasting: lasting ? true : nil), action: id, typed: typed, timeout: 30) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply):
            if reply.error?.code == NodeWire.Code.voice.rawValue { Say.err(revoke) }
            return Say.replyError(reply)
        case .success(let result, _):
            let acts = result.rights?.contains("act") == true
            Say.out("Paired: the page showing “\(ConfigSeal.inert(phrase, limit: 80))” \(acts ? "watches the terminals and acts as you (web_acts \(result.level ?? "?"))" : "watches the terminals; it acts only when web_acts is above off")")
            if result.lasting == true {
                Say.out("Lasting: \(pageHome(address)) opens already paired in that browser, until `vibeswitcher web --revoke`.")
            } else if lasting {
                Say.out("Not lasting: web_pairing was turned off meanwhile, so a reload or 12 hours ends this pairing.")
            } else {
                Say.out(untilClosed)
            }
            return 0
        }
    }

    /// What a confirmation that isn't lasting (`web_pairing off`, the default) says once paired: the page's own words when
    /// the browser closed (`frWhyBrowserClosed`, `frLastingChoice`, `frLastingTrade`), as one line: the pairing ends with
    /// the browser, the one-time choice that keeps it, and what that trades (2026-12-06: the user lost the page to a
    /// Chrome restart and couldn't tell why).
    static let untilClosed = "This browser stays paired until it closes (or 12 hours): to keep it paired across browser restarts, run "
        + "`vibeswitcher set web_pairing lasting` once and pair it once more; what it trades: anything that can drive that browser "
        + "profile acts as you on this node, as web_acts allows, until `vibeswitcher web --revoke`."

    /// What a lasting confirmation says before the user's voice is asked (the Mac's dialog says it in its own words).
    static func lastingWhat(_ phrase: String) -> String {
        "This confirms the page showing “\(ConfigSeal.inert(phrase, limit: 80))” as yours in that browser until you revoke it "
            + "(`vibeswitcher web --revoke`, or `vibeswitcher set web_pairing off`): it watches this node's terminals, and acts as you as "
            + "`web_acts` allows, after reloads, browser restarts and days, with no step here. The browser keeps a key for it: whatever "
            + "holds that key acts as you while `web_acts` allows."
    }

    /// The page's own address, no code: what opens it again in a lasting pairing's browser.
    static func pageHome(_ address: String) -> String {
        guard let range = address.range(of: "/#pair=") else { return "the node's address" }
        return String(address[..<range.lowerBound]) + "/"
    }

    /// What a Ctrl-C before the page is confirmed says (`confirm`): what the page can do now, and the one line that
    /// gives a confirmed page.
    static let stoppedUnconfirmed = "\nStopped before the page was confirmed: the page that opened the address reads and drafts only "
        + "(it shows everything, and an answer drafted there is sent from a terminal with the line it shows). To confirm a page, "
        + "run `vibeswitcher web` again and type the words of the page it opens."

    /// `web --typing on|off` (the v2 design's "Typing from the page, phase 1"): the switch in the node's memory, off at
    /// its every start. On is a state change, after the typed code (the Mac's dialog there); off is the voice alone, and
    /// can only turn off. Neither is recorded in the vault nor journaled.
    static func typing(on: Bool) -> Int32 {
        let context = NodeContext.current()
        context.sayScratch()
        let client: NodeClient
        switch NodeClient.connect(context) {
        case .failure(let failure): return Say.failed(failure)
        case .success(let connected): client = connected
        }
        let answer: NodeClient.Read<WireKinds.WebTypingOff.Result>
        if on {
            let id = UUID().uuidString.lowercased()
            let what = "This lets a page on this machine, paired with `vibeswitcher web` and confirmed here, type into the terminals it "
                + "watches while web_acts is trust, its keys going in as yours, until `vibeswitcher web --typing off` or the node's "
                + "next start. It is kept in the node's memory only, never on disk."
            let said = TypedWord.said(approval: client.approvalRule, action: id, what: what)
            guard case .success(let typed) = said else { return Say.refused(said.refusal) }
            answer = client.change(WireKinds.WebTypingOn.self, WireNoArgs(), action: id, typed: typed, timeout: 30)
        } else {
            answer = client.read(WireKinds.WebTypingOff.self, WireNoArgs(), timeout: 30)
        }
        switch answer {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply): return Say.replyError(reply)
        case .success(let result, _):
            for line in result.say { Say.out(ConfigSeal.inert(line, limit: .max)) }
            if result.on != on { CLIOutcome.diagnostic(result.say.first ?? "The node did not change web typing to the requested setting.") }
            return result.on == on ? 0 : 1
        }
    }

    /// Way A's retirement (the seamless design's slice 7): said first by `web --tailnet`, and again beside any refusal
    /// of it. The host itself refuses the plain tailnet listener once serve reads are switched on
    /// (`HostWebListen.refusal`'s `serveOn`, `SeamlessReads.on`: the switch-on commit, which the runbook's sitting 4
    /// installs after the endpoint's entry is published).
    static let tailnetRetired = "`web --tailnet` (way A: plain http on your tailnet, with a code) is retired once this node's endpoint "
        + "publishes its https entry (RUNBOOK-two-nodes-live.md, sitting 4). From then on your devices read "
        + "https://<this machine's MagicDNS name>:<the endpoint's port>/ with nothing typed (port 47832 unless this machine's "
        + "Serve history had it; `tailscale serve status` lists it), and this command is refused. Reads go on and off with "
        + "root's line, which `vibeswitcher serve-setup` prints."

    /// What `web --tailnet` says before the typed code: the retirement, then what it does until then.
    static let tailnetWhat = tailnetRetired + " Until then: this opens the node's web page on your tailnet, for one browser on another of your devices (a phone): "
        + "this machine's Tailscale address is bound (never every address), under its MagicDNS name only. The address printed "
        + "works once, within 120 s, and gives that browser a token that reads the node and leaves draft answers for 8 hours. "
        + "It never answers, holds, starts or stops anything. Any device on your tailnet reaches the port; the code and the "
        + "token are what keep them out, so a tailnet ACL that lets only your own devices reach port \(NodeWeb.port) is a good "
        + "second lock. `vibeswitcher web --revoke` drops every token, the tailnet's too. Nothing is installed or changed in "
        + "Tailscale."

    /// `http://127.0.0.1:<port>/#pair=<base64url>` and nothing else: what is printed is never the listener's choice of
    /// text.
    static func isPageAddress(_ url: String) -> Bool {
        isAddress(url, host: "127.0.0.1") || isAddress(url, host: WebAuthn.rpID)
    }

    /// `http://<machine>.<tailnet>.ts.net:<port>/#pair=<base64url>` (a MagicDNS name as `Tailnet.name` takes it) and
    /// nothing else.
    static func isTailnetAddress(_ url: String) -> Bool {
        let scheme = "http://"
        guard url.hasPrefix(scheme) else { return false }
        let rest = url.dropFirst(scheme.count)
        guard let colon = rest.firstIndex(of: ":") else { return false }
        let host = String(rest[..<colon])
        guard Tailnet.name(host) == host else { return false }
        return isAddress(url, host: host)
    }

    private static func isAddress(_ url: String, host: String) -> Bool {
        let prefix = "http://\(host):"
        guard url.hasPrefix(prefix), let slash = url.dropFirst(prefix.count).firstIndex(of: "/") else { return false }
        let port = url[url.index(url.startIndex, offsetBy: prefix.count)..<slash]
        guard let number = UInt16(port), number > 0 else { return false }
        let rest = url[slash...]
        guard rest.hasPrefix("/#pair=") else { return false }
        let code = rest.dropFirst("/#pair=".count)
        return !code.isEmpty && code.count <= 64 && code.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}

/// `vibeswitcher web --passkey [--forget ID|all]` (the level `confirm`): a passkey registered by a page confirmed at
/// `http://localhost:PORT`, kept once the terminal shows its id and the user types the code; or forgotten.
enum PasskeyCommand {
    static func connected() -> NodeClient? {
        let context = NodeContext.current()
        context.sayScratch()
        switch NodeClient.connect(context) {
        case .failure(let failure):
            _ = Say.failed(failure)
            return nil
        case .success(let client): return client
        }
    }

    static func add() -> Int32 {
        guard let client = connected() else { return 1 }
        // The one page to register on, named by the words it shows (This node, at http://localhost): an offer to any page
        // would let any confirmed page (or whatever drives one) answer with its own key.
        guard let typedPhrase = TypedWord.line("Type the three words of the page to add a passkey on (it shows them on This node, at http://localhost): "),
              !typedPhrase.isEmpty else {
            return Say.refused("No page named: nothing was asked.")
        }
        let phrase = typedPhrase.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let register: String
        switch client.read(WireKinds.WebPasskey.self, .init(phrase: phrase), timeout: 30) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply): return Say.replyError(reply)
        case .success(let asked, _):
            guard let id = asked.register else { return Say.refused("The node asked no page.") }
            register = id
            Say.err("Asked the page showing “\(ConfigSeal.inert(phrase, limit: 80))”: press \"Add a passkey\" there and follow your device (Ctrl-C stops)…")
        }
        let started = MacTime.real.awake()
        var received = false
        while MacTime.real.awake() - started < Requests.registrationWait {
            switch client.read(WireKinds.WebPasskey.self, .init(register: register), timeout: 30) {
            case .failure(let failure): return Say.failed(failure)
            case .refused(let reply): return Say.replyError(reply)
            case .success(let state, _):
                if state.state == "gone" { return Say.refused("The registration ran out: run `vibeswitcher web --passkey` again.") }
                if state.state == "contested" {
                    return Say.refused("Not kept: \(ConfigSeal.inert(state.why ?? "another page answered", limit: 120)). If that wasn't you, run `vibeswitcher web --revoke`.")
                }
                received = state.state == "received"
            }
            if received { break }
            usleep(500_000)
        }
        guard received else { return Say.refused("The page registered no passkey in time.") }
        // The passkey's id as the page that made it shows it (from its own browser's answer), typed: the terminal never
        // shows the node's, so a key another client slipped in can't be confirmed by comparing.
        guard let typedID = TypedWord.line("Type the first \(Requests.typedIDLength) characters of the new passkey's id, as your page shows them "
            + "(a page that made none shows none): "), !typedID.isEmpty else {
            return Say.refused("No id typed: nothing was kept.")
        }
        let action = UUID().uuidString.lowercased()
        let what = "This keeps the passkey your page showing “\(ConfigSeal.inert(phrase, limit: 80))” just made: at `web_acts confirm` each act from "
            + "a page needs a touch of it. Keep it only if YOUR device just asked you to make one there."
        let said = TypedWord.said(approval: client.approvalRule, action: action, what: what)
        guard case .success(let typed) = said else { return Say.refused(said.refusal) }
        switch client.change(WireKinds.WebPasskeyAdd.self, .init(register: register, typed: typedID), action: action, typed: typed, timeout: 30) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply): return Say.replyError(reply)
        case .success(let result, _):
            Say.out("Passkey \(result.id ?? typedID) kept (\(result.keys ?? 1) in all). `vibeswitcher set web_acts confirm` asks for it at each act.")
            return 0
        }
    }

    static func forget(_ id: String) -> Int32 {
        guard let client = connected() else { return 1 }
        let action = UUID().uuidString.lowercased()
        let what = "This forgets the passkey\(id == "all" ? "s, every one" : " whose id starts with \(ConfigSeal.inert(id, limit: 40))"): it approves no act any more."
        let said = TypedWord.said(approval: client.approvalRule, action: action, what: what)
        guard case .success(let typed) = said else { return Say.refused(said.refusal) }
        switch client.change(WireKinds.WebPasskeyForget.self, .init(id: id), action: action, typed: typed, timeout: 30) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply): return Say.replyError(reply)
        case .success(let result, _):
            Say.out("Forgotten: \((result.forgotten ?? []).joined(separator: ", ")); \(result.keys ?? 0) left.")
            return 0
        }
    }
}

/// A line said when the user stops the command with Ctrl-C (SIGINT), then the Ctrl-C itself: made ready before
/// (`arm`), so the handler only writes it, puts the default back and raises the signal again (each async-signal-safe),
/// and the command ends killed by SIGINT, as it did before the line was said. `disarm` puts back the handler that was
/// there before `arm` (an ignored SIGINT stays ignored). One at a time.
enum StopNote {
    nonisolated(unsafe) private static var line: UnsafeMutablePointer<CChar>?
    nonisolated(unsafe) private static var length = 0
    // The handler before `arm`, as its address (a C function pointer's type differs between the Mac and Linux).
    nonisolated(unsafe) private static var before = 0
    nonisolated(unsafe) private static var armed = false

    static func arm(_ text: String) {
        disarm()
        line = strdup(text + "\n")
        length = line.map { strlen($0) } ?? 0
        let previous = signal(SIGINT) { _ in
            if let line = StopNote.line { _ = Sys.write(2, line, StopNote.length) }
            signal(SIGINT, SIG_DFL)
            raise(SIGINT)
        }
        // Ignored before (started with SIGINT ignored): it stays so, and nothing is said.
        before = unsafeBitCast(previous, to: Int.self)
        if before == unsafeBitCast(SIG_IGN, to: Int.self) { signal(SIGINT, SIG_IGN) }
        armed = true
    }

    static func disarm() {
        guard armed else { return }
        signal(SIGINT, unsafeBitCast(before, to: type(of: SIG_DFL)))
        if let line { free(line) }
        line = nil
        length = 0
        before = 0
        armed = false
    }
}
