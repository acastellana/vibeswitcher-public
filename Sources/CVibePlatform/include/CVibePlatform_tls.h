// A TLS client over a connected TCP socket, by the distribution's OpenSSL 3 (libssl.so.3, libcrypto.so.3): Linux's
// `Platform.TLS.connect` (TLS+Linux.swift), the dial to a pinned node. Included by CVibePlatform.h; the body is
// shim_tls.c's, the one file that includes OpenSSL's headers (this one names none of OpenSSL's types: Swift sees an
// opaque handle and C's own types).
//
// The whole surface: connect, read, write, wants_write, shutdown, and the error text. Verification is always on: the
// peer's chain must reach an anchor (the system's, from OpenSSL's compiled-in default file and folder, which no
// environment variable changes; or, for a test, the DER certificates given, those alone), be valid now, and be for
// `server_name` (sent as SNI, and checked as the certificate's DNS SAN alone — never the subject CN, no partial
// wildcard); TLS 1.2 at least; no session is resumed; no renegotiation; no OpenSSL configuration file is read
// (OPENSSL_CONF names none that counts), and the security level is 2. Nothing here can turn any of it off
// (`TLSShimRulesTests` reads this file and shim_tls.c).
#ifndef CVIBEPLATFORM_TLS_H
#define CVIBEPLATFORM_TLS_H
#ifdef __linux__

#include <stddef.h>
#include <sys/types.h>

// One TLS connection; the TCP socket stays the caller's (to close after vibe_tls_shutdown).
typedef struct vibe_tls vibe_tls;

// What vibe_tls_read returns when nothing can be read until the socket is readable.
#define VIBE_TLS_AGAIN (-2)

// Completes TLS for `server_name` on `fd`, a connected TCP socket, within `timeout_ms` (the handshake waits for no
// more). `anchors` and `anchor_lengths` (`anchor_count` of them): DER certificates trusted in place of the system's;
// NULL for the system's (`anchor_count` must then be 0). The socket is made non-blocking. 0 and `*made` set; -1 and
// `why` (at most `why_length` bytes, NUL-ended) in plain words: what OpenSSL or the certificate check said.
int vibe_tls_connect(int fd, const char *server_name, const unsigned char *const *anchors, const size_t *anchor_lengths,
                     size_t anchor_count, int timeout_ms, vibe_tls **made, char *why, size_t why_length);

// Up to `length` bytes of plaintext: their count; 0 when the peer has cleanly ended the stream (its close_notify);
// VIBE_TLS_AGAIN when `length` is 0 or none can be read until the socket is readable; -1 on an error, including an
// abrupt socket end without close_notify (vibe_tls_why says what).
ssize_t vibe_tls_read(vibe_tls *tls, void *buffer, size_t length);

// Takes all `length` bytes of plaintext (0 to only send what waits), encrypts them, and sends what the socket takes
// now: the count of encrypted bytes still waiting for it (send them with a later call once it is writable), or -1 on
// an error (vibe_tls_why says what).
ssize_t vibe_tls_write(vibe_tls *tls, const void *bytes, size_t length);

// Whether encrypted bytes wait in `tls` for the socket (from a write, or from a read that answered a TLS 1.3
// KeyUpdate): 1 when the caller should wait for writability and call vibe_tls_write(tls, NULL, 0), else 0.
int vibe_tls_wants_write(const vibe_tls *tls);

// Sends the end of the stream (close_notify) if the socket takes it now, and frees `tls`. The socket isn't closed.
void vibe_tls_shutdown(vibe_tls *tls);

// The last read's or write's error in plain words (NUL-ended, owned by `tls`).
const char *vibe_tls_why(const vibe_tls *tls);

#endif
#endif
