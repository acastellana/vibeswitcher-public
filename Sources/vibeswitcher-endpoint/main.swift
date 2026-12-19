import Foundation
import VibeCore
import VibeNode

// `vibeswitcher-endpoint`: linuxhost's end of the two-node link, started by `vibeswitcher-endpoint.service` as the
// no-login account `vs-endpoint` with the one listener `vibeswitcher-endpoint.socket` holds (the two-node design,
// "Linuxhost's end"). It takes no arguments and reads nothing from its input. It refuses to start without exactly one
// inherited listening socket on 127.0.0.1:847, the owner's uid and a `tailscale` only root can change; once started
// it never exits on what a connection, a frame or a control message holds. Nothing secret goes to its journal.
// With `VS_ENDPOINT_MODE=dial` it is a spoke's end instead (`EndpointDial`): the same key file, pin line and control
// socket, and a link dialled to the one hub its trust file pins; it listens on no port and refuses any socket it is
// handed. `VS_ORIGIN_PORT` is then the hub's. Any other mode refuses to start.

signal(SIGPIPE, SIG_IGN)

func refuse(_ why: String) -> Never {
    Platform.Stdio.error("vibeswitcher-endpoint: \(why): not started\n")
    exit(78)
}

/// The last line said, so one repeated at every dial is said once.
final class LastWords: @unchecked Sendable {
    private let lock = NSLock()
    private var last = ""
    func isNew(_ words: String) -> Bool {
        lock.withLock {
            defer { last = words }
            return words != last
        }
    }
}

let environment = ProcessInfo.processInfo.environment
guard CommandLine.arguments.count == 1 else { refuse("it takes no arguments") }
let mode: EndpointMode
switch EndpointMode.named(in: environment) {
case .success(let named): mode = named
case .failure(let refusal): refuse(refusal.why)
}
if mode == .dial, let refusal = EndpointDial.inheritedRefusal(environment: environment) { refuse(refusal.why) }
guard let ownerText = environment["VS_OWNER_UID"], let owner = uid_t(ownerText), owner != 0, String(owner) == ownerText else {
    refuse("VS_OWNER_UID isn't a user's numeric id")
}
var originPort = NodeLinks.originPort
if let text = environment["VS_ORIGIN_PORT"] {
    guard let port = UInt16(text), port >= 1024, String(port) == text else { refuse("VS_ORIGIN_PORT isn't a port") }
    originPort = port
}
guard geteuid() != 0, geteuid() != owner else { refuse("it runs as its own account, neither root nor the owner") }
// systemd names both folders (`StateDirectory=`, `RuntimeDirectory=`).
let stateFolder = environment["STATE_DIRECTORY"] ?? "/var/lib/vibeswitcher-endpoint"
let runFolder = environment["RUNTIME_DIRECTORY"] ?? "/run/vibeswitcher-endpoint"

if mode == .dial {
    guard let facts = EndpointFacts.machine() else { refuse("no tailscale that only root can change") }
    var config = EndpointDial.Config(ownerUID: owner, stateFolder: stateFolder, runFolder: runFolder, facts: facts)
    config.originPort = originPort
    let last = LastWords()
    config.onOutcome = { outcome in
        // This build's own words, nothing the hub sent; a dial refused again for the same reason is said once.
        if last.isNew(outcome.words) { Platform.Stdio.error("\(outcome.words)\n") }
    }
    do {
        // Held by its own threads from here on.
        try EndpointDial(config).start()
    } catch let refusal as NodeEndpoint.Refusal {
        refuse(refusal.why)
    } catch {
        refuse("it couldn't start")
    }
    while true { pause() }
}

let listener: Int32
switch NodeEndpoint.inheritedListener() {
case .success(let fd): listener = fd
case .failure(let refusal): refuse(refusal.why)
}
guard let facts = EndpointFacts.machine() else { refuse("no tailscale that only root can change") }
var config = NodeEndpoint.Config(listener: listener, ownerUID: owner, stateFolder: stateFolder, runFolder: runFolder, facts: facts)
config.originPort = originPort
// The page readers get: root's files the updater installed, read once at the start.
config.web = .production
config.onOutcome = { outcome in
    // A step and this build's own words: nothing a client sent.
    Platform.Stdio.error("connection \(outcome.closedAt.map { "closed at \($0.rawValue)" } ?? "admitted"): \(outcome.why)\n")
}
do {
    let endpoint = try NodeEndpoint(config)
    if let why = endpoint.pageRefusal { Platform.Stdio.error("no page for readers: \(why)\n") }
    try endpoint.start()
} catch let refusal as NodeEndpoint.Refusal {
    refuse(refusal.why)
} catch {
    refuse("it couldn't start")
}
while true { pause() }
