import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// A scratch `tailscale` standing in for the root-only one (the seamless design's slice 2): it answers `status --json`,
/// `serve status --json` and `debug prefs` from files beside it, records each command it was asked and the environment
/// it ran with, and can fail (valid output, failing exit) or hang (its output closed, waiting on a fifo nobody writes).
/// Anything else it is asked fails, so a command that writes would show in `calls` and fail.
struct FakeTailscaleReads {
    static let name = "linuxhost.tail1234.ts.net"
    let folder: URL
    let program: String
    /// Ample for a loaded Mac; the hang test passes its own.
    static let patience: TimeInterval = 30

    init(_ scratch: Scratch) throws {
        let folder = try scratch.shortFolder("reads")
        self.folder = folder
        let script = #"""
        #!/bin/sh
        cd "${0%/*}" || exit 1
        /usr/bin/env > env.txt
        printf '%s\n' "$*" >> calls
        case "$*" in
          'status --json') answer=status.json ;;
          'serve status --json') answer=serve.json ;;
          'debug prefs') answer=prefs.json ;;
          *) exit 2 ;;
        esac
        case "$(cat mode)" in
          fail) /bin/cat "$answer"; exit 1 ;;
          slow) /bin/cat "$answer"; exec 1>&-; read -r line < wait-for-writer ;;
        esac
        exec /bin/cat "$answer"
        """#
        try writeClosedOnExec(script, to: folder.appendingPathComponent("tailscale"), mode: 0o700)
        program = try #require(Platform.Tools.find("tailscale", path: folder.path))
        try write("mode", "ok")
        for file in ["status.json", "serve.json", "prefs.json"] { try write(file, "{}") }
    }

    func write(_ file: String, _ value: String) throws {
        try value.write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
    }

    func read(_ file: String) -> String {
        (try? String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)) ?? ""
    }

    func hang() throws {
        try #require(mkfifo(folder.appendingPathComponent("wait-for-writer").path, 0o600) == 0)
        try write("mode", "slow")
    }

    func serve(_ json: String, _ mode: ServeMode, timeout: TimeInterval = patience) throws -> ServeCheck {
        try write("serve.json", json)
        return Tailnet.serveExact(program: program, timeout: timeout, mode: mode, name: Self.name)
    }

    /// Only the reads were asked, with the fixed environment alone.
    func expectOnlyReads(_ command: String) {
        let calls = read("calls").split(separator: "\n").map(String.init)
        #expect(!calls.isEmpty && calls.allSatisfy { $0 == command }, "asked: \(calls)")
        let environment = read("env.txt").split(separator: "\n").map(String.init)
        #expect(environment.contains("PATH=/usr/bin:/bin:/usr/sbin:/sbin") && environment.contains("LANG=C"))
        #expect(!environment.contains { $0.hasPrefix("HOME=") || $0.hasPrefix("USER=") || $0.hasPrefix("TMPDIR=") }, "\(environment)")
    }
}

/// `serve status --json` texts, as Tailscale's `ipn.ServeConfig` marshals them.
enum ServeFixture {
    static let name = FakeTailscaleReads.name
    static let target = "http://127.0.0.1:47831"

    /// The setup line's entry for `mode` on `port`: its TCP handler and, for the HTTPS proxy, its web handler.
    static func entry(_ mode: ServeMode, port: Int = 47830) -> (tcp: String, web: String?) {
        switch mode {
        case .httpsProxy:
            return (#""\#(port)":{"HTTPS":true}"#, #""\#(name):\#(port)":{"Handlers":{"/":{"Proxy":"\#(target)"}}}"#)
        case .tlsTerminatedTCP:
            return (#""\#(port)":{"TCPForward":"127.0.0.1:47831","TerminateTLS":"\#(name)","ProxyProtocol":2}"#, nil)
        }
    }

    /// Linuxhost's own https on 443, with Funnel on it: not the node's, left alone.
    static let linuxhost443 = (tcp: #""443":{"HTTPS":true}"#, web: #""\#(name):443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8443"}}}"#,
                              funnel: #""\#(name):443":true"#)

    static func config(tcp: [String] = [], web: [String] = [], funnel: [String] = [], more: [String] = []) -> String {
        var fields: [String] = []
        if !tcp.isEmpty { fields.append(#""TCP":{\#(tcp.joined(separator: ","))}"#) }
        if !web.isEmpty { fields.append(#""Web":{\#(web.joined(separator: ","))}"#) }
        if !funnel.isEmpty { fields.append(#""AllowFunnel":{\#(funnel.joined(separator: ","))}"#) }
        return "{" + (fields + more).joined(separator: ",") + "}"
    }

    /// The entry for `mode`, with more beside it.
    static func with(_ mode: ServeMode, tcp: [String] = [], web: [String] = [], funnel: [String] = [], more: [String] = []) -> String {
        let entry = entry(mode)
        return config(tcp: [entry.tcp] + tcp, web: (entry.web.map { [$0] } ?? []) + web, funnel: funnel, more: more)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ServeExactTests {
    private let scratch = Scratch()

    private func notExact(_ check: ServeCheck) -> Bool {
        if case .notExact = check { return true }
        return false
    }

    /// Slice 1 chose TLS-terminated TCP with PROXY v2 (docs/process/v2-serve-measured.md): its entry, alone, is exact. The
    /// HTTPS proxy mode is off (serve pools its backend connections across devices): its entry is never exact.
    @Test func theChosenModesEntryIsExact() throws {
        let fake = try FakeTailscaleReads(scratch)
        #expect(notExact(try fake.serve(ServeFixture.with(.httpsProxy), .httpsProxy)), "the HTTPS proxy mode is off")
        for mode in [ServeMode.tlsTerminatedTCP] {
            #expect(try fake.serve(ServeFixture.with(mode), mode) == .exact, "\(mode)")
            // Formatted as `tailscale` prints it (indented), still exact.
            let pretty = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: Data(ServeFixture.with(mode).utf8)),
                                                    options: [.prettyPrinted])
            #expect(try fake.serve(String(decoding: pretty, as: UTF8.self), mode) == .exact, "\(mode)")
        }
        fake.expectOnlyReads("serve status --json")
        // The entry missing, half of it, or with anything more in it: not exact.
        for mode in ServeMode.allCases {
            #expect(notExact(try fake.serve("{}", mode)))
            #expect(notExact(try fake.serve(ServeFixture.with(mode, more: [#""Services":{}"#]).replacingOccurrences(of: #""HTTPS":true"#, with: #""HTTPS":true,"HTTP":true"#)
                .replacingOccurrences(of: #""ProxyProtocol":2"#, with: #""ProxyProtocol":1"#), mode)))
            #expect(notExact(try fake.serve(ServeFixture.with(mode).replacingOccurrences(of: ServeFixture.name, with: "other.tail1234.ts.net"), mode)))
        }
        #expect(notExact(try fake.serve(ServeFixture.config(tcp: [ServeFixture.entry(.httpsProxy).tcp]), .httpsProxy)), "no web handler")
        #expect(notExact(try fake.serve(ServeFixture.config(web: [ServeFixture.entry(.httpsProxy).web!]), .httpsProxy)), "no TCP handler")
        let twoHandlers = ServeFixture.with(.httpsProxy).replacingOccurrences(of: #""/":{"#, with: #""/x":{"Text":"hi"},"/":{"#)
        #expect(notExact(try fake.serve(twoHandlers, .httpsProxy)), "another handler on the origin")
        let otherName = #""linuxhost:47830":{"Handlers":{"/":{"Text":"hi"}}}"#
        for mode in ServeMode.allCases {
            #expect(notExact(try fake.serve(ServeFixture.with(mode, web: [otherName]), mode)), "something else on the port")
            #expect(notExact(try fake.serve(ServeFixture.with(mode, tcp: [#""047830":{"HTTPS":true}"#]), mode)), "the port spelled twice")
        }
        // Only a valid name and port are checked against.
        #expect(notExact(Tailnet.serveExact(statusJSON: Data(ServeFixture.with(.httpsProxy).utf8), mode: .httpsProxy, name: "linuxhost")))
        #expect(notExact(Tailnet.serveExact(statusJSON: Data(ServeFixture.with(.httpsProxy).utf8), mode: .httpsProxy,
                                            name: ServeFixture.name, port: 47831)))
    }

    @Test func theOtherModesEntryIsForeign() throws {
        let fake = try FakeTailscaleReads(scratch)
        for (chosen, other) in [(ServeMode.httpsProxy, ServeMode.tlsTerminatedTCP), (.tlsTerminatedTCP, .httpsProxy)] {
            #expect(notExact(try fake.serve(ServeFixture.with(other), chosen)), "the other mode's entry on the node's port")
            let elsewhere = ServeFixture.entry(other, port: 47832)
            #expect(notExact(try fake.serve(ServeFixture.with(chosen, tcp: [elsewhere.tcp], web: elsewhere.web.map { [$0] } ?? []), chosen)),
                    "the other mode's entry on another port")
        }
        // Both kinds on the node's port at once: TCP-mode web handler beside the TCP forward.
        let both = ServeFixture.with(.tlsTerminatedTCP, web: [ServeFixture.entry(.httpsProxy).web!])
        #expect(notExact(try fake.serve(both, .tlsTerminatedTCP)))
    }

    @Test func anotherSpellingOfTheBackendIsARoute() throws {
        let fake = try FakeTailscaleReads(scratch)
        let spellings = ["http://127.0.0.1:47831", "http://localhost:47831", "http://[::1]:47831", "https+insecure://127.0.0.1:47831",
                         "https://localhost:47831/", "http://127.0.0.1:047831", "tcp://127.0.0.1:47831", "localhost:47831", "47831",
                         "http://0.0.0.0:47831/api", "http://127.0.0.2:47831"]
        for mode in ServeMode.allCases {
            for spelling in spellings {
                // On another port, and as a path handler on linuxhost's 443.
                let route = #""\#(ServeFixture.name):8080":{"Handlers":{"/":{"Proxy":"\#(spelling)"}}}"#
                #expect(notExact(try fake.serve(ServeFixture.with(mode, tcp: [#""8080":{"HTTP":true}"#], web: [route]), mode)), "\(mode) \(spelling)")
                let path = ServeFixture.linuxhost443.web.replacingOccurrences(of: #""/":{"#, with: #""/vs":{"Proxy":"\#(spelling)"},"/":{"#)
                #expect(notExact(try fake.serve(ServeFixture.with(mode, tcp: [ServeFixture.linuxhost443.tcp], web: [path]), mode)), "\(mode) \(spelling)")
            }
            // An escape hides the port from the text but not from the decoded configuration, and a duplicated key hides a
            // route from the decoded configuration but not from the text: both not exact.
            let escaped = #""\#(ServeFixture.name):8080":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:\u00347831"}}}"#
            #expect(escaped.contains(#":\u00347831"#))
            #expect(notExact(try fake.serve(ServeFixture.with(mode, tcp: [#""8080":{"HTTP":true}"#], web: [escaped]), mode)))
            let entry = ServeFixture.entry(mode)
            let duplicated = #"{"TCP":{"9000":{"TCPForward":"127.0.0.1:47831"}},"#
                + String(ServeFixture.config(tcp: [entry.tcp], web: entry.web.map { [$0] } ?? []).dropFirst())
            #expect(notExact(try fake.serve(duplicated, mode)))
        }
    }

    @Test func aTcpForwardToTheBackendIsARoute() throws {
        let fake = try FakeTailscaleReads(scratch)
        for mode in ServeMode.allCases {
            for forward in [#""5432":{"TCPForward":"127.0.0.1:47831"}"#, #""5433":{"TCPForward":"localhost:47831","TerminateTLS":"\#(ServeFixture.name)"}"#,
                            #""5434":{"TCPForward":"[::1]:47831","ProxyProtocol":2}"#,
                            // Go's port parser takes a leading `+`: a LocalAPI write could store it, and tailscaled would dial it.
                            #""5435":{"TCPForward":"127.0.0.1:+47831"}"#, #""5436":{"TCPForward":"127.0.0.1:+047831"}"#,
                            #""5437":{"TCPForward":"+47831"}"#] {
                #expect(notExact(try fake.serve(ServeFixture.with(mode, tcp: [forward]), mode)), "\(mode) \(forward)")
            }
            // In a service, or in a foreground serve (`tailscale serve` without --bg): a route all the same.
            let service = #""Services":{"svc:db":{"TCP":{"5432":{"TCPForward":"127.0.0.1:47831"}}}}"#
            #expect(notExact(try fake.serve(ServeFixture.with(mode, more: [service]), mode)))
            let foreground = #""Foreground":{"abc":{"TCP":{"6000":{"TCPForward":"127.0.0.1:47831"}}}}"#
            #expect(notExact(try fake.serve(ServeFixture.with(mode, more: [foreground]), mode)))
            // A foreground serve on the node's port, even to elsewhere.
            let onPort = #""Foreground":{"abc":{"TCP":{"47830":{"TCPForward":"127.0.0.1:9999"}}}}"#
            #expect(notExact(try fake.serve(ServeFixture.with(mode, more: [onPort]), mode)))
        }
    }

    @Test func funnelOnTheEntryIsNotExact() throws {
        let fake = try FakeTailscaleReads(scratch)
        for mode in ServeMode.allCases {
            #expect(notExact(try fake.serve(ServeFixture.with(mode, funnel: [#""\#(ServeFixture.name):47830":true"#]), mode)))
            #expect(notExact(try fake.serve(ServeFixture.with(mode, funnel: [#""linuxhost:47830":true"#]), mode)), "under another name")
            #expect(notExact(try fake.serve(ServeFixture.with(mode, funnel: [#""\#(ServeFixture.name):47830":"yes""#]), mode)), "not a flag")
            let foreground = #""Foreground":{"abc":{"AllowFunnel":{"\#(ServeFixture.name):47830":true}}}"#
            #expect(notExact(try fake.serve(ServeFixture.with(mode, more: [foreground]), mode)))
            // Funnel off for it is fine (in the chosen mode; the other is never exact).
            #expect(try fake.serve(ServeFixture.with(mode, funnel: [#""\#(ServeFixture.name):47830":false"#]), mode) == .exact || mode == .httpsProxy)
            #expect(notExact(try fake.serve(ServeFixture.with(mode, funnel: [#""\#(ServeFixture.name):47830":false"#]), mode)) == (mode == .httpsProxy))
        }
    }

    /// Linuxhost serves its own https on 443 (with Funnel), and other services; none reaches the backend, so the node's
    /// entry beside them is exact, and reading it changes nothing.
    @Test func linuxhosts443IsLeftAlone() throws {
        let fake = try FakeTailscaleReads(scratch)
        let base = ServeFixture.linuxhost443
        let services = #""Services":{"svc:web":{"TCP":{"443":{"HTTPS":true}},"Web":{"web.tail1234.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:3000"}}}}}}"#
        let foreground = #""Foreground":{"abc":{"TCP":{"8443":{"HTTPS":true}},"Web":{"\#(ServeFixture.name):8443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8000"}}}}}}"#
        for mode in ServeMode.allCases {
            let json = ServeFixture.with(mode, tcp: [base.tcp, #""2222":{"TCPForward":"127.0.0.1:22"}"#], web: [base.web], funnel: [base.funnel],
                                         more: [services, foreground])
            #expect(notExact(try fake.serve(json, mode)) == (mode == .httpsProxy), "\(mode)")
        }
        fake.expectOnlyReads("serve status --json")
    }

    @Test func unparsableIsNotExact() throws {
        let fake = try FakeTailscaleReads(scratch)
        for mode in ServeMode.allCases {
            let entry = ServeFixture.entry(mode)
            for answer in ["", "not JSON", "[]", "null", "\"\"", String(ServeFixture.with(mode).dropLast()),
                           ServeFixture.with(mode, more: [#""Mystery":{}"#]), ServeFixture.with(mode, more: [#""AllowFunnel":[]"#]),
                           ServeFixture.with(mode, tcp: [#""https":{"HTTPS":true}"#]), ServeFixture.with(mode, funnel: [#""nameless":true"#]),
                           ServeFixture.with(mode, more: [#""Foreground":{"abc":{"Mystery":1}}"#]),
                           #"{"TCP":[\#(entry.tcp)]}"#, "\u{FF}\u{FE}"] {
                #expect(notExact(try fake.serve(answer, mode)), "\(mode) \(answer)")
            }
            // A failing exit with the exact entry, no trusted program: not exact.
            try fake.write("mode", "fail")
            #expect(notExact(try fake.serve(ServeFixture.with(mode), mode)))
            try fake.write("mode", "ok")
            #expect(notExact(Tailnet.serveExact(program: nil, timeout: FakeTailscaleReads.patience, mode: mode, name: ServeFixture.name)))
        }
        // An answer that never ends is cut at the limit: not exact.
        try fake.hang()
        #expect(notExact(try fake.serve(ServeFixture.with(.httpsProxy), .httpsProxy, timeout: 1)))
    }
}

@Suite(.timeLimit(.minutes(1)))
struct TailnetPeersTests {
    private let scratch = Scratch()
    private static let now = Date(timeIntervalSince1970: 1_796_126_400) // 2026-12-01 12:00 UTC

    private static func peer(_ key: String, _ fields: String) -> String { #""\#(key)":{\#(fields)}"# }

    private static func status(self own: String = #""ID":"nSelf1CNTRL","UserID":42,"DNSName":"linuxhost.tail1234.ts.net.""#,
                               state: String = "Running", peers: [String]) -> String {
        #"{"BackendState":"\#(state)","Self":{\#(own)},"User":{"42":{"LoginName":"owner@example.test"},"7":{"LoginName":"other@example.test"}},"Peer":{\#(peers.joined(separator: ","))}}"#
    }

    @Test func onlyOwnUntaggedUnexpiredPeers() throws {
        let fake = try FakeTailscaleReads(scratch)
        let named = { (id: String) in #""ID":"\#(id)","DNSName":"\#(id.lowercased()).tail1234.ts.net.""# }
        let peers = [
            Self.peer("k1", #""ID":"nPhone1CNTRL","UserID":42,"DNSName":"Phone.tail1234.ts.net.","OS":"iOS","Online":true"#),
            Self.peer("k2", #""ID":"nMac1CNTRL","UserID":42,"DNSName":"mac.tail1234.ts.net.","OS":"macOS","Online":false,"KeyExpiry":"2027-06-01T00:00:00Z","Tags":null,"Expired":false,"ShareeNode":false"#),
            Self.peer("k3", named("nTagged") + #","UserID":42,"Tags":["tag:server"]"#),
            Self.peer("k4", named("nOther") + #","UserID":7"#),
            Self.peer("k5", named("nShared") + #","UserID":42,"ShareeNode":true"#),
            Self.peer("k6", named("nExpired") + #","UserID":42,"Expired":true"#),
            Self.peer("k7", named("nPast") + #","UserID":42,"KeyExpiry":"2026-11-30T23:59:59.5Z""#),
            Self.peer("k8", named("nGarbled") + #","UserID":42,"KeyExpiry":"soon""#),
            Self.peer("k9", #""UserID":42,"DNSName":"noid.tail1234.ts.net.""#),
            Self.peer("k10", #""ID":"nDup","UserID":42,"DNSName":"dup1.tail1234.ts.net.""#),
            Self.peer("k11", #""ID":"nDup","UserID":42,"DNSName":"dup2.tail1234.ts.net.""#),
            // The same id on an eligible peer and a tagged one: ambiguous, so neither.
            Self.peer("k18", #""ID":"nTwin","UserID":42,"DNSName":"twin1.tail1234.ts.net.""#),
            Self.peer("k19", #""ID":"nTwin","UserID":42,"DNSName":"twin2.tail1234.ts.net.","Tags":["tag:x"]"#),
            Self.peer("k12", #""ID":"nSelf1CNTRL","UserID":42,"DNSName":"twin.tail1234.ts.net.""#),
            Self.peer("k13", #""ID":"nEvil","UserID":42,"DNSName":"evil.example.com.""#),
            Self.peer("k14", named("nTextID") + #","UserID":"42""#),
            Self.peer("k15", named("nTagText") + #","UserID":42,"Tags":"tag:x""#),
            Self.peer("k16", named("nExpiredText") + #","UserID":42,"Expired":"no""#),
            Self.peer("k17", #""ID":"n bad id","UserID":42,"DNSName":"spaced.tail1234.ts.net.""#),
        ]
        try fake.write("status.json", Self.status(peers: peers))
        let found = try Tailnet.peers(program: fake.program, timeout: FakeTailscaleReads.patience, now: Self.now).get()
        #expect(found == TailnetPeers(userID: 42, selfID: "nSelf1CNTRL", peers: [
            TailnetPeer(id: "nMac1CNTRL", name: "mac.tail1234.ts.net", os: "macOS", online: false),
            TailnetPeer(id: "nPhone1CNTRL", name: "phone.tail1234.ts.net", os: "iOS", online: true),
        ], selfName: "linuxhost.tail1234.ts.net"))
        fake.expectOnlyReads("status --json")
        // No peers at all is an empty list.
        try fake.write("status.json", #"{"BackendState":"Running","Self":{"ID":"nSelf1CNTRL","UserID":42},"User":{"42":{"LoginName":"owner@example.test"}}}"#)
        #expect(try Tailnet.peers(program: fake.program, timeout: FakeTailscaleReads.patience, now: Self.now).get().peers == [])

        // This machine tagged, stopped, without a stable id or an owner; peers not a table; a failing or hanging answer;
        // no trusted program: no list at all.
        for status in [Self.status(self: #""ID":"nSelf1CNTRL","UserID":42,"Tags":["tag:server"]"#, peers: [peers[0]]),
                       Self.status(state: "Stopped", peers: [peers[0]]),
                       Self.status(self: #""UserID":42"#, peers: [peers[0]]),
                       Self.status(self: #""ID":"nSelf1CNTRL","UserID":99"#, peers: [peers[0]]),
                       #"{"BackendState":"Running","Self":{"ID":"nSelf1CNTRL","UserID":42},"User":{"42":{"LoginName":"owner@example.test"}},"Peer":[]}"#,
                       "not JSON"] {
            try fake.write("status.json", status)
            #expect(throws: WebTokens.Refusal.self) { try Tailnet.peers(program: fake.program, timeout: FakeTailscaleReads.patience, now: Self.now).get() }
        }
        try fake.write("status.json", Self.status(peers: peers))
        try fake.write("mode", "fail")
        #expect(throws: WebTokens.Refusal.self) { try Tailnet.peers(program: fake.program, timeout: FakeTailscaleReads.patience, now: Self.now).get() }
        #expect(throws: WebTokens.Refusal.self) { try Tailnet.peers(program: nil, timeout: FakeTailscaleReads.patience, now: Self.now).get() }
        try fake.hang()
        #expect(throws: WebTokens.Refusal.self) { try Tailnet.peers(program: fake.program, timeout: 1, now: Self.now).get() }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct OperatorTests {
    private let scratch = Scratch()

    @Test func anyOperatorOrUnreadableIsAnOperator() throws {
        let fake = try FakeTailscaleReads(scratch)
        func ask(_ prefs: String) throws -> TailscaleOperator {
            try fake.write("prefs.json", prefs)
            return Tailnet.anyOperator(program: fake.program, timeout: FakeTailscaleReads.patience)
        }
        #expect(try ask(#"{"ControlURL":"https://controlplane.tailscale.com","OperatorUser":""}"#) == TailscaleOperator.none)
        #expect(try ask(#"{"OperatorUser":""}"#).isAnOperator == false)
        #expect(try ask(#"{"OperatorUser":"user"}"#) == .named("user"))
        fake.expectOnlyReads("debug prefs")
        // A name that could pass for words of the page is made inert.
        #expect(try ask(#"{"OperatorUser":"bob\nrun this"}"#) == .named(ConfigSeal.inert("bob\nrun this", limit: 64)))
        // After `tailscale set --operator=` the key is absent (slice 1's §7: omitted when empty): no operator.
        #expect(try ask(#"{"ControlURL":"https://controlplane.tailscale.com","RouteAll":false,"Hostname":"linuxhost"}"#) == TailscaleOperator.none)
        #expect(try ask("{}") == TailscaleOperator.none)
        // Null, not text, not an object, not JSON: an operator, unnamed (fail closed).
        for prefs in [#"{"OperatorUser":null}"#, #"{"OperatorUser":5}"#, #"{"OperatorUser":["a"]}"#, #"[{"OperatorUser":""}]"#, "", "not JSON"] {
            let answer = try ask(prefs)
            #expect(answer == .named(nil) && answer.isAnOperator, "\(prefs)")
        }
        // A failing exit, no trusted program, an answer that never ends: unreadable, so an operator.
        try fake.write("prefs.json", #"{"OperatorUser":""}"#)
        try fake.write("mode", "fail")
        #expect(Tailnet.anyOperator(program: fake.program, timeout: FakeTailscaleReads.patience) == .named(nil))
        #expect(Tailnet.anyOperator(program: nil, timeout: FakeTailscaleReads.patience) == .named(nil))
        try fake.hang()
        #expect(Tailnet.anyOperator(program: fake.program, timeout: 1) == .named(nil))
    }
}
