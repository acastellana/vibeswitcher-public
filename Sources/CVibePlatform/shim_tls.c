// CVibePlatform_tls.h's calls: a TLS client by the distribution's OpenSSL 3, the only file that includes its headers.
// OpenSSL never touches the socket: it reads and writes two memory buffers (BIO_s_mem), and this file moves their
// bytes with recv and send(MSG_NOSIGNAL), so a peer that has gone is an error here, never a SIGPIPE, and every wait is
// this file's own poll, under the caller's deadline.
//
// What may be called is pinned by `TLSShimRulesTests` (every OpenSSL name this file uses is on its list; none that
// turns verification off, or swaps its anchors, is).
#ifdef __linux__
#define _GNU_SOURCE
#include "CVibePlatform.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include <openssl/bio.h>
#include <openssl/crypto.h>
#include <openssl/err.h>
#include <openssl/opensslv.h>
#include <openssl/ssl.h>
#include <openssl/x509.h>
#include <openssl/x509_vfy.h>
#include <openssl/x509v3.h>

#if !defined(OPENSSL_VERSION_MAJOR) || OPENSSL_VERSION_MAJOR != 3
#error "the TLS shim is written for OpenSSL 3 (libssl.so.3): install the distribution's libssl-dev"
#endif

struct vibe_tls {
    int fd;
    SSL_CTX *context;
    SSL *ssl;
    BIO *incoming;  // what came from the socket, for OpenSSL to read
    BIO *outgoing;  // what OpenSSL wrote, for the socket
    int ended;      // the socket's end was read
    int broken;     // a fatal error: no close_notify may follow
    char why[256];
};

static void say(char *why, size_t length, const char *format, const char *detail) {
    if (why != NULL && length > 0) snprintf(why, length, format, detail);
}

// What OpenSSL's error queue says last, in its words ("certificate verify failed"), and the queue emptied.
static const char *openssl_words(void) {
    unsigned long code = ERR_peek_last_error();
    const char *reason = code != 0 ? ERR_reason_error_string(code) : NULL;
    ERR_clear_error();
    return reason != NULL ? reason : "no reason given";
}

// Why a handshake (or a read or write) failed: the certificate check's own words when it failed, else OpenSSL's.
static void failure_words(vibe_tls *tls, int error, char *why, size_t length) {
    long verified = SSL_get_verify_result(tls->ssl);
    if (verified != X509_V_OK) {
        ERR_clear_error();
        say(why, length, "the certificate was refused: %s", X509_verify_cert_error_string(verified));
    } else if (error == SSL_ERROR_SYSCALL) {
        ERR_clear_error();
        say(why, length, "the connection failed: %s", errno != 0 ? strerror(errno) : "it ended");
    } else {
        say(why, length, "TLS refused it: %s", openssl_words());
    }
}

static long long now_ms(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (long long)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

// Sends what waits in `outgoing` as far as the socket takes it now: the count still waiting, or -1 (errno set).
static ssize_t send_waiting(vibe_tls *tls) {
    char *data = NULL;
    long waiting = BIO_get_mem_data(tls->outgoing, &data);
    char discard[4096];
    while (waiting > 0) {
        ssize_t sent = send(tls->fd, data, (size_t)waiting, MSG_NOSIGNAL);
        if (sent < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) break;
            return -1;
        }
        // The sent bytes leave the buffer (read out of it, into nothing).
        for (ssize_t left = sent; left > 0;) {
            int taken = BIO_read(tls->outgoing, discard, left < (ssize_t)sizeof discard ? (int)left : (int)sizeof discard);
            if (taken <= 0) return -1;
            left -= taken;
        }
        waiting = BIO_get_mem_data(tls->outgoing, &data);
    }
    return waiting;
}

// One recv into `incoming`: 1 bytes came, 0 the socket's end, VIBE_TLS_AGAIN none yet, -1 an error (errno set).
static int receive(vibe_tls *tls) {
    char buffer[16384];
    for (;;) {
        ssize_t got = recv(tls->fd, buffer, sizeof buffer, 0);
        if (got < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) return VIBE_TLS_AGAIN;
            return -1;
        }
        if (got == 0) return 0;
        if (BIO_write(tls->incoming, buffer, (int)got) != (int)got) {
            errno = ENOMEM;
            return -1;
        }
        return 1;
    }
}

// Waits for `events` on the socket until `deadline` (now_ms's): 1 ready, 0 the deadline passed, -1 an error.
static int wait_for(int fd, short events, long long deadline) {
    for (;;) {
        long long left = deadline - now_ms();
        if (left <= 0) return 0;
        struct pollfd one = {.fd = fd, .events = events, .revents = 0};
        int ready = poll(&one, 1, left > INT_MAX ? INT_MAX : (int)left);
        if (ready < 0 && errno == EINTR) continue;
        return ready < 0 ? -1 : (ready > 0 ? 1 : 0);
    }
}

// Every waiting byte sent, waiting for the socket until `deadline`: 0, or -1 with `why` said.
static int send_all_by(vibe_tls *tls, long long deadline, char *why, size_t length) {
    for (;;) {
        ssize_t waiting = send_waiting(tls);
        if (waiting < 0) {
            say(why, length, "the connection failed: %s", strerror(errno));
            return -1;
        }
        if (waiting == 0) return 0;
        int ready = wait_for(tls->fd, POLLOUT, deadline);
        if (ready <= 0) {
            say(why, length, "%s", ready == 0 ? "no TLS connection in the time given" : strerror(errno));
            return -1;
        }
    }
}

// OpenSSL started once, and the library loaded is OpenSSL 3: 1, or 0 with `why` said.
static int openssl_ready(char *why, size_t length) {
    if (OPENSSL_version_major() != 3) {
        say(why, length, "the OpenSSL loaded is %s, not OpenSSL 3", OpenSSL_version(OPENSSL_VERSION));
        return 0;
    }
    // No configuration file is read: OPENSSL_CONF (the environment's) could name one that loads a provider's code.
    if (OPENSSL_init_ssl(OPENSSL_INIT_NO_LOAD_CONFIG, NULL) != 1) {
        say(why, length, "OpenSSL couldn't start: %s", openssl_words());
        return 0;
    }
    return 1;
}

// The context every connection is made under: security level 2, TLS 1.2 at least, the peer verified against `anchors` alone (DER), or
// the system's (OpenSSL's compiled-in default file and folder: SSL_CERT_FILE and SSL_CERT_DIR aren't read), no session
// kept or resumed, no renegotiation. NULL with `why` said.
static SSL_CTX *make_context(const unsigned char *const *anchors, const size_t *anchor_lengths, size_t anchor_count,
                             char *why, size_t length) {
    SSL_CTX *context = SSL_CTX_new(TLS_client_method());
    if (context == NULL) {
        say(why, length, "OpenSSL couldn't make a TLS context: %s", openssl_words());
        return NULL;
    }
    SSL_CTX_set_verify(context, SSL_VERIFY_PEER, NULL);
    // The distribution's own level (Ubuntu's configuration says 2), set here since no configuration is read.
    SSL_CTX_set_security_level(context, 2);
    SSL_CTX_set_options(context, SSL_OP_NO_TICKET | SSL_OP_NO_RENEGOTIATION | SSL_OP_NO_COMPRESSION);
    SSL_CTX_set_session_cache_mode(context, SSL_SESS_CACHE_OFF);
    if (SSL_CTX_set_min_proto_version(context, TLS1_2_VERSION) != 1) {
        say(why, length, "OpenSSL refused TLS 1.2 as the least version: %s", openssl_words());
        SSL_CTX_free(context);
        return NULL;
    }
    if (anchors != NULL) {
        X509_STORE *store = SSL_CTX_get_cert_store(context);
        if (anchor_count == 0) {
            say(why, length, "%s", "no anchor was given: an empty set trusts nothing");
            SSL_CTX_free(context);
            return NULL;
        }
        if (anchor_lengths == NULL) {
            say(why, length, "%s", "anchor lengths were missing: nothing is trusted");
            SSL_CTX_free(context);
            return NULL;
        }
        for (size_t index = 0; index < anchor_count; index++) {
            const unsigned char *read = anchors[index];
            X509 *anchor = read != NULL && anchor_lengths[index] > 0 && anchor_lengths[index] <= LONG_MAX
                ? d2i_X509(NULL, &read, (long)anchor_lengths[index]) : NULL;
            int whole = anchor != NULL && read == anchors[index] + anchor_lengths[index];
            if (!whole || X509_STORE_add_cert(store, anchor) != 1) {
                X509_free(anchor);
                ERR_clear_error();
                say(why, length, "%s", "an anchor isn't a DER certificate: nothing is trusted");
                SSL_CTX_free(context);
                return NULL;
            }
            X509_free(anchor);
        }
    } else if (anchor_count != 0) {
        say(why, length, "%s", "anchors were counted but none given");
        SSL_CTX_free(context);
        return NULL;
    } else {
        // Each may be missing on a given system (a file of every anchor, or a folder of them by hash): one is needed.
        int file = SSL_CTX_load_verify_file(context, X509_get_default_cert_file());
        int folder = SSL_CTX_load_verify_dir(context, X509_get_default_cert_dir());
        ERR_clear_error();
        if (file != 1 && folder != 1) {
            say(why, length, "the system's trust anchors can't be read (%s)", X509_get_default_cert_file());
            SSL_CTX_free(context);
            return NULL;
        }
    }
    return context;
}

// Shared immutable context for the system's compiled-in trust anchors, built once and retained per connection via
// SSL_CTX_up_ref so dials don't re-parse the system CA bundle on every handshake.
static pthread_once_t default_context_once = PTHREAD_ONCE_INIT;
static SSL_CTX *default_context = NULL;
static char default_context_why[256];

static void init_default_context(void) {
    default_context = make_context(NULL, NULL, 0, default_context_why, sizeof default_context_why);
}

static SSL_CTX *get_default_context(char *why, size_t length) {
    pthread_once(&default_context_once, init_default_context);
    if (default_context == NULL) {
        say(why, length, "%s", default_context_why[0] != '\0' ? default_context_why : "OpenSSL couldn't make a TLS context");
        return NULL;
    }
    if (SSL_CTX_up_ref(default_context) != 1) {
        say(why, length, "OpenSSL couldn't retain the TLS context: %s", openssl_words());
        return NULL;
    }
    return default_context;
}

int vibe_tls_connect(int fd, const char *server_name, const unsigned char *const *anchors, const size_t *anchor_lengths,
                     size_t anchor_count, int timeout_ms, vibe_tls **made, char *why, size_t why_length) {
    long long deadline = now_ms() + (timeout_ms > 0 ? timeout_ms : 0);
    if (made == NULL) return -1;
    *made = NULL;
    if (server_name == NULL || server_name[0] == '\0' || strlen(server_name) > 253) {
        say(why, why_length, "%s", "no server name to check the certificate against");
        return -1;
    }
    if (!openssl_ready(why, why_length)) return -1;
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) != 0) {
        say(why, why_length, "the socket can't be read without waiting: %s", strerror(errno));
        return -1;
    }
    vibe_tls *tls = calloc(1, sizeof *tls);
    if (tls == NULL) {
        say(why, why_length, "%s", "no memory");
        return -1;
    }
    tls->fd = fd;
    tls->context = anchors == NULL && anchor_count == 0
        ? get_default_context(why, why_length)
        : make_context(anchors, anchor_lengths, anchor_count, why, why_length);
    if (tls->context == NULL) {
        free(tls);
        return -1;
    }
    tls->ssl = SSL_new(tls->context);
    tls->incoming = BIO_new(BIO_s_mem());
    tls->outgoing = BIO_new(BIO_s_mem());
    if (tls->ssl == NULL || tls->incoming == NULL || tls->outgoing == NULL) {
        say(why, why_length, "OpenSSL couldn't make a connection: %s", openssl_words());
        BIO_free(tls->incoming);
        BIO_free(tls->outgoing);
        tls->incoming = tls->outgoing = NULL;
        tls->broken = 1;
        vibe_tls_shutdown(tls);
        return -1;
    }
    SSL_set_bio(tls->ssl, tls->incoming, tls->outgoing);
    // The name: sent (SNI), and the one the certificate must be for, as a DNS SAN alone (never subject CN), no partial wildcard.
    SSL_set_hostflags(tls->ssl, X509_CHECK_FLAG_NO_PARTIAL_WILDCARDS | X509_CHECK_FLAG_NEVER_CHECK_SUBJECT);
    if (SSL_set_tlsext_host_name(tls->ssl, server_name) != 1 || SSL_set1_host(tls->ssl, server_name) != 1) {
        say(why, why_length, "OpenSSL refused the server name: %s", openssl_words());
        tls->broken = 1;
        vibe_tls_shutdown(tls);
        return -1;
    }
    for (;;) {
        ERR_clear_error();
        errno = 0;
        int done = SSL_connect(tls->ssl);
        int error = done == 1 ? SSL_ERROR_NONE : SSL_get_error(tls->ssl, done);
        if (done != 1 && error != SSL_ERROR_WANT_READ) {
            failure_words(tls, error, why, why_length);
            // Its alert to the peer, if the socket takes it now.
            (void)send_waiting(tls);
            tls->broken = 1;
            vibe_tls_shutdown(tls);
            return -1;
        }
        if (send_all_by(tls, deadline, why, why_length) != 0) {
            tls->broken = 1;
            vibe_tls_shutdown(tls);
            return -1;
        }
        if (done == 1) break;
        int got = receive(tls);
        if (got == VIBE_TLS_AGAIN) {
            int ready = wait_for(fd, POLLIN, deadline);
            if (ready > 0) continue;
            say(why, why_length, "%s", ready == 0 ? "no TLS connection in the time given" : strerror(errno));
        } else if (got == 1) {
            continue;
        } else {
            say(why, why_length, "the connection failed: %s", got == 0 ? "the server ended it during the handshake" : strerror(errno));
        }
        tls->broken = 1;
        vibe_tls_shutdown(tls);
        return -1;
    }
    // What the handshake settled, checked again: a certificate, verified, and TLS 1.2 or 1.3.
    long verified = SSL_get_verify_result(tls->ssl);
    int version = SSL_version(tls->ssl);
    X509 *peer = SSL_get0_peer_certificate(tls->ssl);
    if (peer == NULL || verified != X509_V_OK || (version != TLS1_2_VERSION && version != TLS1_3_VERSION)) {
        say(why, why_length, "%s", peer == NULL ? "the server showed no certificate"
            : verified != X509_V_OK ? X509_verify_cert_error_string(verified) : "an unexpected TLS version");
        vibe_tls_shutdown(tls);
        return -1;
    }
    *made = tls;
    return 0;
}

ssize_t vibe_tls_read(vibe_tls *tls, void *buffer, size_t length) {
    if (tls == NULL || tls->broken) return -1;
    if (length == 0) return VIBE_TLS_AGAIN;
    if (buffer == NULL) {
        say(tls->why, sizeof tls->why, "%s", "no buffer to read into");
        return -1;
    }
    if (tls->ended) return 0;
    int asked = length > INT_MAX ? INT_MAX : (int)length;
    for (;;) {
        ERR_clear_error();
        errno = 0;
        int got = SSL_read(tls->ssl, buffer, asked);
        int error = got > 0 ? SSL_ERROR_NONE : SSL_get_error(tls->ssl, got);
        // What reading made OpenSSL write (an answer to a key update), sent as the socket takes it.
        if (send_waiting(tls) < 0) {
            say(tls->why, sizeof tls->why, "the connection failed: %s", strerror(errno));
            tls->broken = 1;
            return -1;
        }
        if (got > 0) return got;
        if (error == SSL_ERROR_ZERO_RETURN) {
            tls->ended = 1;
            return 0;
        }
        if (error == SSL_ERROR_WANT_READ) {
            int came = receive(tls);
            if (came == 1) continue;
            if (came == VIBE_TLS_AGAIN) return VIBE_TLS_AGAIN;
            if (came == 0) {
                if (SSL_get_shutdown(tls->ssl) & SSL_RECEIVED_SHUTDOWN) {
                    tls->ended = 1;
                    return 0;
                }
                say(tls->why, sizeof tls->why, "%s", "the server ended the connection without closing TLS");
                tls->broken = 1;
                return -1;
            }
            say(tls->why, sizeof tls->why, "the connection failed: %s", strerror(errno));
            tls->broken = 1;
            return -1;
        }
        failure_words(tls, error, tls->why, sizeof tls->why);
        tls->broken = 1;
        return -1;
    }
}

ssize_t vibe_tls_write(vibe_tls *tls, const void *bytes, size_t length) {
    if (tls == NULL || tls->broken) return -1;
    if (length > 0 && bytes == NULL) {
        say(tls->why, sizeof tls->why, "%s", "no bytes to write");
        return -1;
    }
    const unsigned char *from = bytes;
    while (length > 0) {
        int chunk = length > 65536 ? 65536 : (int)length;
        ERR_clear_error();
        errno = 0;
        int wrote = SSL_write(tls->ssl, from, chunk);
        if (wrote <= 0) {
            failure_words(tls, SSL_get_error(tls->ssl, wrote), tls->why, sizeof tls->why);
            tls->broken = 1;
            return -1;
        }
        from += wrote;
        length -= (size_t)wrote;
    }
    ssize_t waiting = send_waiting(tls);
    if (waiting < 0) {
        say(tls->why, sizeof tls->why, "the connection failed: %s", strerror(errno));
        tls->broken = 1;
    }
    return waiting;
}

int vibe_tls_wants_write(const vibe_tls *tls) {
    if (tls == NULL || tls->broken || tls->outgoing == NULL) return 0;
    char *data = NULL;
    return BIO_get_mem_data(tls->outgoing, &data) > 0 ? 1 : 0;
}

void vibe_tls_shutdown(vibe_tls *tls) {
    if (tls == NULL) return;
    if (tls->ssl != NULL && !tls->broken) {
        ERR_clear_error();
        if (SSL_shutdown(tls->ssl) >= 0) (void)send_waiting(tls);
    }
    ERR_clear_error();
    // The connection frees its two buffers.
    SSL_free(tls->ssl);
    SSL_CTX_free(tls->context);
    free(tls);
}

const char *vibe_tls_why(const vibe_tls *tls) {
    return tls != NULL && tls->why[0] != '\0' ? tls->why : "the TLS connection failed";
}
#endif
