import Foundation

extension Platform {
    /// A TLS connection this system makes and validates itself: the Mac's dial to its pinned node (the two-node
    /// design, "The Mac accepts": the TLS certificate for the pinned name by the platform's validation). The Mac's is
    /// Network.framework's with the system's trust evaluation (TLS+Darwin.swift); Linux's is the distribution's OpenSSL 3
    /// through a small C shim (TLS+Linux.swift, Sources/CVibePlatform/shim_tls.c), for a Linux node that dials linuxhost.
    public enum TLS {
        public struct Failure: Error, Equatable, Sendable {
            public let why: String
            public init(_ why: String) { self.why = why }
        }

        /// A connection made and validated. `fd` is one end of a socket pair that carries the connection's plaintext
        /// both ways (close-on-exec, no SIGPIPE): the caller's, to read, write and close; closing it ends the
        /// connection. `address` and `port` are the connected socket's own remote endpoint, as the system reports it
        /// for the connection it made (what `getpeername` gives on a descriptor of one's own).
        public struct Stream: Sendable {
            public var fd: Int32
            public var address: String
            public var port: UInt16
        }
    }
}
