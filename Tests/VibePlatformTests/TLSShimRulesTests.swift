import Foundation
import Testing

/// Linux's TLS client (Sources/CVibePlatform/shim_tls.c, by the distribution's OpenSSL 3) can't be made to skip
/// verification: every OpenSSL name it uses is on the list below, which holds none that turns verification off, lowers
/// it, or swaps the anchors for what the environment names (`SSL_CTX_set_default_verify_paths` reads SSL_CERT_FILE
/// and SSL_CERT_DIR); the calls that set it up are there, once; and the header's surface is the five calls TLS+Linux.swift
/// needs. Read from the source tree, so the Mac's run checks it too. A change to this list is a security review's.
struct TLSShimRulesTests {
    static let repo = PlatformLintTests.repo
    static let shim = "Sources/CVibePlatform/shim_tls.c"
    static let header = "Sources/CVibePlatform/include/CVibePlatform_tls.h"

    /// Every OpenSSL name shim_tls.c may use.
    static let allowed: Set<String> = [
        // Starting OpenSSL, and which one is loaded.
        "OPENSSL_init_ssl", "OPENSSL_INIT_NO_LOAD_CONFIG", "OPENSSL_version_major", "OpenSSL_version", "OPENSSL_VERSION", "OPENSSL_VERSION_MAJOR",
        // The context: verification on, security level 2, TLS 1.2 at least, no tickets, no cache, no renegotiation, no compression.
        "SSL_CTX", "SSL_CTX_new", "SSL_CTX_up_ref", "SSL_CTX_free", "TLS_client_method", "SSL_CTX_set_verify", "SSL_VERIFY_PEER", "SSL_CTX_set_security_level",
        "SSL_CTX_set_min_proto_version", "TLS1_2_VERSION", "TLS1_3_VERSION", "SSL_CTX_set_options", "SSL_OP_NO_TICKET",
        "SSL_OP_NO_RENEGOTIATION", "SSL_OP_NO_COMPRESSION", "SSL_CTX_set_session_cache_mode", "SSL_SESS_CACHE_OFF",
        // The anchors: the given DER certificates alone, or the compiled-in default file and folder.
        "SSL_CTX_get_cert_store", "X509_STORE", "X509_STORE_add_cert", "d2i_X509", "X509_free", "SSL_CTX_load_verify_file",
        "SSL_CTX_load_verify_dir", "X509_get_default_cert_file", "X509_get_default_cert_dir",
        // The connection and its name: SNI and the certificate's DNS SAN alone, no partial wildcard.
        "SSL_new", "SSL_free", "SSL_set_bio", "SSL_set_tlsext_host_name", "SSL_set1_host", "SSL_set_hostflags",
        "X509_CHECK_FLAG_NO_PARTIAL_WILDCARDS", "X509_CHECK_FLAG_NEVER_CHECK_SUBJECT", "SSL_connect", "SSL_read", "SSL_write", "SSL_shutdown",
        "SSL_get_shutdown", "SSL_RECEIVED_SHUTDOWN", "SSL_get_error",
        "SSL_ERROR_NONE", "SSL_ERROR_WANT_READ", "SSL_ERROR_ZERO_RETURN", "SSL_ERROR_SYSCALL",
        // What the handshake settled, checked again, and the words for a refusal.
        "SSL_get_verify_result", "X509_V_OK", "X509_verify_cert_error_string", "SSL_get0_peer_certificate", "SSL_version",
        "ERR_peek_last_error", "ERR_reason_error_string", "ERR_clear_error",
        // The memory buffers OpenSSL reads and writes in place of the socket.
        "BIO_new", "BIO_free", "BIO_s_mem", "BIO_read", "BIO_write", "BIO_get_mem_data",
    ]

    /// Names that must never be used (none is on the list above; named here so a change to the list sees why).
    static let forbidden = ["SSL_VERIFY_NONE", "SSL_set_verify", "SSL_CTX_set_cert_verify_callback", "SSL_CTX_set_verify_depth",
                            "SSL_CTX_set_default_verify_paths", "SSL_CTX_load_verify_locations", "X509_STORE_set_flags",
                            "X509_VERIFY_PARAM_set_flags", "X509_V_FLAG_PARTIAL_CHAIN", "X509_V_FLAG_NO_CHECK_TIME",
                            "SSL_set_security_level", "SSL_OP_LEGACY_SERVER_CONNECT",
                            "SSL_CTX_set_max_proto_version", "SSL_CTX_sess_set_new_cb", "SSL_set_session"]

    /// The file's code: comments and string literals emptied (what they say isn't a call).
    static func code(_ path: String) throws -> String {
        let text = try String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)
        var out = ""
        var index = text.startIndex
        while index < text.endIndex {
            let rest = text[index...]
            if rest.hasPrefix("//") {
                index = rest.firstIndex(of: "\n") ?? text.endIndex
            } else if rest.hasPrefix("/*") {
                index = rest.range(of: "*/").map(\.upperBound) ?? text.endIndex
            } else if rest.first == "\"" {
                var at = text.index(after: index)
                while at < text.endIndex, text[at] != "\"" { at = text[at] == "\\" ? text.index(at, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex : text.index(after: at) }
                out += "\"\""
                index = at < text.endIndex ? text.index(after: at) : text.endIndex
            } else {
                out.append(text[index])
                index = text.index(after: index)
            }
        }
        return out
    }

    static func names(in code: String) -> [String] {
        code.matches(of: #/\b(?:SSL|TLS1?|X509|BIO|ERR|OPENSSL|OpenSSL|d2i|EVP|PEM|CRYPTO|RAND)_[A-Za-z0-9_]*/#).map { String($0.output) }
    }

    @Test func everyOpenSSLNameTheShimUsesIsListed() throws {
        let used = Set(Self.names(in: try Self.code(Self.shim)))
        #expect(used.subtracting(Self.allowed).isEmpty, "not on the list: \(used.subtracting(Self.allowed).sorted())")
        #expect(Self.forbidden.allSatisfy { !Self.allowed.contains($0) })
        for name in Self.forbidden {
            #expect(!used.contains(name), "\(name) is used")
        }
    }

    @Test func verificationIsSetUpOnceAndNeverUndone() throws {
        let code = try Self.code(Self.shim)
        func count(_ text: String) -> Int { code.components(separatedBy: text).count - 1 }
        // Verification on, with no callback of its own (one could say yes to anything).
        #expect(count("SSL_CTX_set_verify(") == 1 && count("SSL_CTX_set_verify(context, SSL_VERIFY_PEER, NULL);") == 1)
        #expect(count("SSL_CTX_set_min_proto_version(context, TLS1_2_VERSION) != 1") == 1)
        #expect(count("SSL_CTX_set_security_level(") == 1 && count("SSL_CTX_set_security_level(context, 2);") == 1)
        // No configuration file: OPENSSL_CONF could name one that loads a provider's code into the process.
        #expect(count("OPENSSL_init_ssl(") == 1 && count("OPENSSL_init_ssl(OPENSSL_INIT_NO_LOAD_CONFIG, NULL)") == 1)
        // The name, sent and checked, both refused when OpenSSL refuses them.
        #expect(count("SSL_set_tlsext_host_name(tls->ssl, server_name) != 1") == 1)
        #expect(count("SSL_set1_host(tls->ssl, server_name) != 1") == 1)
        #expect(count("SSL_set_hostflags(tls->ssl, X509_CHECK_FLAG_NO_PARTIAL_WILDCARDS | X509_CHECK_FLAG_NEVER_CHECK_SUBJECT);") == 1)
        // The system's anchors by OpenSSL's compiled-in paths, which no environment variable changes.
        #expect(count("SSL_CTX_load_verify_file(context, X509_get_default_cert_file())") == 1)
        #expect(count("SSL_CTX_load_verify_dir(context, X509_get_default_cert_dir())") == 1)
        // After the handshake: verified, a certificate, TLS 1.2 or 1.3.
        #expect(count("verified != X509_V_OK") >= 2 && count("SSL_get0_peer_certificate(tls->ssl)") == 1)
        #expect(count("version != TLS1_2_VERSION && version != TLS1_3_VERSION") == 1)
        // OpenSSL never has the socket: its buffers are memory, and every send says no SIGPIPE.
        #expect(count("send(") == 1 && count("send(tls->fd, data, (size_t)waiting, MSG_NOSIGNAL)") == 1)
        #expect(!code.contains("SSL_set_fd") && !code.contains("BIO_new_socket"))
    }

    @Test func theHeadersSurfaceIsConnectReadWriteShutdownAndTheWords() throws {
        let header = try Self.code(Self.header)
        let declared = Set(header.matches(of: #/\b(vibe_tls_[a-z_]+)\(/#).map { String($0.output.1) })
        #expect(declared == ["vibe_tls_connect", "vibe_tls_read", "vibe_tls_write", "vibe_tls_wants_write", "vibe_tls_shutdown", "vibe_tls_why"], "\(declared.sorted())")
        // It names none of OpenSSL's types or headers: Swift sees an opaque handle and C's own types.
        #expect(Self.names(in: header).isEmpty && !header.contains("openssl/"))
        // Only the shim includes OpenSSL, and only TLS+Linux.swift calls it.
        let files = FileManager.default.enumerator(at: Self.repo.appendingPathComponent("Sources"), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? []
        for file in files where ["c", "h", "swift"].contains(file.pathExtension) {
            let relative = String(file.path.dropFirst(Self.repo.path.count + 1))
            let text = try String(contentsOf: file, encoding: .utf8)
            if relative != Self.shim { #expect(!text.contains("<openssl/"), "\(relative) includes OpenSSL") }
            if file.pathExtension == "swift", relative != "Sources/VibePlatform/TLS+Linux.swift" {
                #expect(!text.contains("vibe_tls_"), "\(relative) calls the TLS shim")
            }
        }
    }
}
