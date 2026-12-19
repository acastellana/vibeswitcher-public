import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// Each test owns its PATH. Only the scratch executable can answer either command.
struct FakeTailnetLogin {
    static let address = "100.64.0.12"
    static let owner = "owner@example.test"
    let folder: URL
    let program: String

    init(_ scratch: Scratch) throws {
        let folder = try scratch.shortFolder("whois")
        self.folder = folder
        let file = folder.appendingPathComponent("tailscale")
        let script = #"""
        #!/bin/sh
        cd "${0%/*}" || exit 1
        case "$1 $2" in
          'status --json') exec /bin/cat status.json ;;
          'whois --json')
            case "$3" in $(cat endpoint)) ;; *) exit 2 ;; esac
            case "$(cat mode)" in
              fail) /bin/cat whois.json; exit 1 ;;
              slow) : > waiting; /bin/cat whois.json; exec 1>&-; read -r line < wait-for-writer ;;
            esac
            exec /bin/cat whois.json ;;
        esac
        exit 2
        """#
        try writeClosedOnExec(script, to: file, mode: 0o700)
        program = try #require(Platform.Tools.find("tailscale", path: folder.path))
        try write("status.json", #"{"BackendState":"Running","Self":{"UserID":42},"User":{"42":{"LoginName":"owner@example.test"},"7":{"LoginName":"other@example.test"}}}"#)
        try write("endpoint", "\(Self.address):12345")
        try write("mode", "ok")
        try whois(Self.owner)
    }

    func write(_ file: String, _ value: String) throws {
        try value.write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
    }

    func whois(_ login: String, id: Int = 42) throws {
        try write("whois.json", #"{"Node":{},"UserProfile":{"ID":\#(id),"LoginName":"\#(login)"}}"#)
    }

    func check(_ endpoint: String) -> Result<String, WebTokens.Refusal> {
        Tailnet.login(endpoint: endpoint, program: program, timeout: Tailnet.patience)
    }

    func refusal() -> String? {
        guard case .failure(let refusal) = check("\(Self.address):12345") else { return nil }
        return refusal.description
    }
}

@Suite(.timeLimit(.minutes(1)))
struct TailnetLoginTests {
    private let scratch = Scratch()

    @Test func onlyTheMachinesCurrentLoginIsAdmitted() throws {
        let fake = try FakeTailnetLogin(scratch)
        #expect(fake.refusal() == nil)
        try fake.whois("other@example.test")
        #expect(fake.refusal()?.contains("same Tailscale account") == true)
        try fake.whois(FakeTailnetLogin.owner)
        try fake.write("status.json", #"{"BackendState":"Running","Self":{"UserID":7},"User":{"42":{"LoginName":"owner@example.test"},"7":{"LoginName":"other@example.test"}}}"#)
        #expect(fake.refusal()?.contains("same Tailscale account") == true)
    }

    @Test func aFailedEmptyOrUnknownPeerIsRefused() throws {
        let fake = try FakeTailnetLogin(scratch)
        try fake.write("mode", "fail") // Valid output with a failing exit.
        #expect(fake.refusal()?.contains("verify") == true)
        try fake.write("mode", "ok")
        for answer in ["", "not JSON", "{}", #"{"Node":{},"UserProfile":{"LoginName":" "}}"#,
                       #"{"Node":{"Tags":["tag:server"]},"UserProfile":{"LoginName":"owner@example.test"}}"#] {
            try fake.write("whois.json", answer)
            #expect(fake.refusal()?.contains("verify") == true)
        }
        try fake.whois(FakeTailnetLogin.owner)
        try fake.write("status.json", #"{"BackendState":"Running","Self":{"UserID":42},"User":{"7":{"LoginName":"owner@example.test"}}}"#)
        #expect(fake.refusal()?.contains("verify") == true)
    }

    /// What a connection is verified under is the machine's numeric user id (the peer's login name the machine's): a token
    /// is kept with it. `own` asks the machine alone.
    @Test func theVerifiedLoginIsTheNumericUserID() throws {
        let fake = try FakeTailnetLogin(scratch)
        #expect(try fake.check("\(FakeTailnetLogin.address):12345").get() == "42")
        #expect(try Tailnet.own(program: fake.program, timeout: Tailnet.patience).get() == "42")
        try fake.whois("other@example.test", id: 7)
        try fake.write("status.json", #"{"BackendState":"Running","Self":{"UserID":7},"User":{"7":{"LoginName":"other@example.test"}}}"#)
        #expect(try fake.check("\(FakeTailnetLogin.address):12345").get() == "7", "the machine moved to another account")
        #expect(try Tailnet.own(program: fake.program, timeout: Tailnet.patience).get() == "7")
        // A tagged machine, one not running, or one whose user isn't named: no login of its own.
        for status in [#"{"BackendState":"Running","Self":{"UserID":7,"Tags":["tag:server"]},"User":{"7":{"LoginName":"other@example.test"}}}"#,
                       #"{"BackendState":"Stopped","Self":{"UserID":7},"User":{"7":{"LoginName":"other@example.test"}}}"#,
                       #"{"BackendState":"Running","Self":{"UserID":7},"User":{}}"#, "not JSON"] {
            try fake.write("status.json", status)
            #expect(throws: WebTokens.Refusal.self) { try Tailnet.own(program: fake.program, timeout: Tailnet.patience).get() }
            #expect(fake.refusal() != nil)
        }
    }

    @Test func aWhoisThatClosesItsOutputAndHangsIsRefused() throws {
        let fake = try FakeTailnetLogin(scratch)
        try #require(mkfifo(fake.folder.appendingPathComponent("wait-for-writer").path, 0o600) == 0)
        try fake.write("mode", "slow")
        #expect(fake.refusal()?.contains("verify") == true)
        #expect(FileManager.default.fileExists(atPath: fake.folder.appendingPathComponent("waiting").path))
    }
}
