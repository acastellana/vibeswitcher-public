import Foundation

/// The seamless design's switch (docs/superpowers/specs/2026-12-01-v2-seamless-tailnet.md, "Slices"): reading the
/// node's page from the user's own devices over `tailscale serve`, with no code. Until slice 7 everything it covers (the
/// serve gate, `ServeGate`; the host's C4 refusal of the tailnet place, `HostWebListen.refusal`) stays off on the
/// user's node: `usersNode` is false. It is Linux only (I2): a Mac node's uid can change serve, so a valid name
/// wouldn't authenticate its page.
public enum SeamlessReads {
    /// Serve reads on the user's node: false until slice 7 switches them on (linuxhost).
    public static let usersNode = false

    /// Whether this system can have serve reads at all: Linux only (the 4-tuple proof reads `/proc/net/tcp`; a Mac's
    /// uid can change what Tailscale serves).
    public static var systemAllows: Bool { Platform.systemName == "linux" }

    /// Serve reads on now: the user's node switched on, on a system that allows them.
    public static var on: Bool { usersNode && systemAllows }
}
