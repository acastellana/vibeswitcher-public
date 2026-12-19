import Foundation
import Testing
@testable import VibeCore

/// The endpoint's unit texts (scripts/endpoint/units, rendered by the updater; the guard's two beside them), as the
/// two-nodes design's "What runs there" and "A backend the user's account can't take" fix them.
struct EndpointUnitTests {
    private func lines(_ name: String) throws -> [String] {
        try String(contentsOfFile: FakeRoot.tool(name), encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init).filter { !$0.hasPrefix("#") }
    }

    /// The lines of `section` (`[Socket]`, …).
    private func section(_ name: String, of lines: [String]) -> [String] {
        guard let start = lines.firstIndex(of: "[\(name)]") else { return [] }
        return Array(lines[(start + 1)...].prefix { !$0.hasPrefix("[") }).filter { !$0.isEmpty }
    }

    /// No crash loop and no trigger storm can put the socket unit into its failed state and free the port: neither
    /// unit is rate-limited, the service always restarts, and the socket holds 127.0.0.1:847 alone, bound before
    /// Tailscale can forward to it.
    @Test func theUnitsNeverGiveUpTheListener() throws {
        let socket = try lines("units/vibeswitcher-endpoint.socket")
        #expect(section("Socket", of: socket) == ["ListenStream=127.0.0.1:847", "Accept=no", "TriggerLimitIntervalSec=0"])
        #expect(section("Unit", of: socket).contains("Before=tailscaled.service"))
        #expect(section("Install", of: socket) == ["WantedBy=sockets.target"])
        // One address, IPv4 loopback by number: no IPv6, no `localhost`, no second listener.
        #expect(socket.filter { $0.hasPrefix("Listen") }.count == 1)
        #expect(!socket.joined().contains("localhost") && !socket.joined().contains("::1"))

        let service = try lines("units/vibeswitcher-endpoint.service")
        let unit = section("Unit", of: service), body = section("Service", of: service)
        #expect(unit.contains("StartLimitIntervalSec=0"))
        #expect(unit.contains("Requires=vibeswitcher-endpoint.socket") && unit.contains("After=vibeswitcher-endpoint.socket"))
        #expect(body == [
            "User=vs-endpoint", "Group=vs-endpoint", "ExecStart=/usr/local/libexec/vibeswitcher-endpoint",
            "Environment=VS_OWNER_UID=@UID@", "Environment=VS_ORIGIN_PORT=@PORT@",
            "StateDirectory=vibeswitcher-endpoint", "StateDirectoryMode=0700",
            "RuntimeDirectory=vibeswitcher-endpoint", "RuntimeDirectoryMode=0755", "RuntimeDirectoryPreserve=yes",
            "NoNewPrivileges=yes", "Restart=always", "RestartSec=1",
        ])
        #expect(section("Install", of: service) == ["WantedBy=multi-user.target"])
        // The updater's only fields.
        let fields = Set(service.joined(separator: "\n").split(separator: "@").enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) })
        #expect(fields == ["UID", "PORT"])
        #expect(!socket.joined().contains("@"))
    }

    /// The guard: one root pass, started every 30 s by the clock whatever the last pass's result, and ended when it hangs.
    @Test func theGuardRunsEveryThirtySecondsAsRoot() throws {
        let service = try lines("vibeswitcher-endpoint-guard.service")
        #expect(section("Service", of: service) == [
            "Type=oneshot", "ExecStart=/usr/bin/python3 -I -S /usr/local/libexec/vibeswitcher-endpoint-guard", "TimeoutStartSec=60",
        ])
        #expect(!service.contains { $0.hasPrefix("User=") }, "root")
        let timer = try lines("vibeswitcher-endpoint-guard.timer")
        #expect(section("Timer", of: timer) == ["OnBootSec=5", "OnCalendar=*:*:00,30", "AccuracySec=1"])
        #expect(section("Install", of: timer) == ["WantedBy=timers.target"])
    }
}
