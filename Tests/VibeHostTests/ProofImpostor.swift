import Foundation
@testable import VibeCore

/// A stand-in for code at a server child's path that isn't the server (the Mac spec's "Phase 1's steps 10 and 11",
/// "Every path, and its test"): a small C program compiled here into a scratch folder and signed ad hoc with the Hardened
/// Runtime under an identifier of its own (so each copy has a cdhash of its own), as the measurement probes are
/// (scripts/mac-measure). It never reads a home or `~/.vibeswitcher`: it speaks only Mach messages to the port it was
/// given and writes lines to the report file it is named. Its modes (`argv[1]`):
/// - `prove ROLE REPORT`: its registered port taken and cleared, `pid N` reported, one proof of ROLE sent, then the
///   handout awaited (10 s): `handout` reported and the file `REPORT.proved` made, one byte `k` written on the
///   descriptor it carried; or `nohandout`. Then it waits to be ended.
/// - `send-then-exec ROLE REPORT PATH ARGS…`: one proof sent from itself, then `PATH` exec'd (the port crossing the exec).
/// - `fork-prove ROLE REPORT PATH ARGS…`: a forked child sends the proof (`holder N` reported first); once it has sent,
///   `PATH` exec'd.
/// - `silent-holder REPORT PATH ARGS…`: a forked child holds the port silently until `REPORT.proved` exists, then sends a
///   proof of its own and reports `holder send 0x…` in `REPORT.holder`; `PATH` exec'd at once.
/// - `bad KIND REPORT`: a message of another form (`role2`: a parser's role; `size`: 8 bytes more; `keeper`: the keeper
///   protocol's `vskeep1\n` prefix).
/// - `silent REPORT`: `pid N` reported, nothing sent.
/// - `report REPORT`: its registered ports reported (`slots set|null …`).
/// - `spawn-prove ROLE REPORT PATH ARGS…`: a holder started by `posix_spawn` (which passes the registered port on) sends
///   the proof (`holder N` reported), then `PATH` exec'd.
/// - `exec PATH ARGS…`: `PATH` exec'd at once with arguments of its own choosing (the port crossing the exec).
///
/// Every proof it sends carries `ServerChildBinding`'s digest of its own argv and environment, as the server's does.
enum ProofImpostor {
    static let source = #"""
    #include <mach/mach.h>
    #include <fcntl.h>
    #include <stdio.h>
    #include <stdlib.h>
    #include <string.h>
    #include <sys/stat.h>
    #include <unistd.h>
    #include <CommonCrypto/CommonDigest.h>
    #include <spawn.h>
    extern int fileport_makefd(mach_port_t port);
    extern char **environ;

    /* ServerChildBinding's digest of this process's argv and environment, as the genuine server makes it. */
    static void put_number(CC_SHA256_CTX *c, unsigned long long v) {
        unsigned char b[8];
        for (int i = 7; i >= 0; i--) { b[i] = (unsigned char)(v & 0xff); v >>= 8; }
        CC_SHA256_Update(c, b, 8);
    }
    static void put_text(CC_SHA256_CTX *c, const char *t) { size_t n = strlen(t); put_number(c, n); CC_SHA256_Update(c, t, (CC_LONG)n); }
    static int compare(const void *a, const void *b) { return strcmp(*(char * const *)a, *(char * const *)b); }
    static int the_argc; static char **the_argv;
    static void binding(unsigned char out[32]) {
        CC_SHA256_CTX c; CC_SHA256_Init(&c); CC_SHA256_Update(&c, "vsbind1\n", 8);
        put_number(&c, (unsigned long long)the_argc);
        for (int i = 0; i < the_argc; i++) put_text(&c, the_argv[i]);
        int n = 0; while (environ[n]) n++;
        char **env = malloc(sizeof(char *) * (size_t)(n + 1));
        for (int i = 0; i < n; i++) env[i] = environ[i];
        qsort(env, (size_t)n, sizeof(char *), compare);
        put_number(&c, (unsigned long long)n);
        for (int i = 0; i < n; i++) put_text(&c, env[i]);
        CC_SHA256_Final(out, &c);
        free(env);
    }

    static void line(const char *path, const char *text) {
        int fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0600);
        if (fd < 0) return;
        write(fd, text, strlen(text));
        close(fd);
    }
    static mach_port_t host_port(int clear) {
        mach_port_array_t ports = NULL; mach_msg_type_number_t count = 0;
        if (mach_ports_lookup(mach_task_self(), &ports, &count) != KERN_SUCCESS || count == 0) return MACH_PORT_NULL;
        mach_port_t port = ports[0];
        if (clear) mach_ports_register(mach_task_self(), NULL, 0);
        return port;
    }
    static kern_return_t send_proof(mach_port_t host, mach_port_t reply, unsigned char role, const char *prefix, int extra) {
        struct { mach_msg_header_t h; unsigned char body[56]; } m;
        memset(&m, 0, sizeof m);
        m.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, reply ? MACH_MSG_TYPE_MAKE_SEND_ONCE : 0);
        m.h.msgh_size = (mach_msg_size_t)(sizeof(mach_msg_header_t) + 48 + extra);
        m.h.msgh_remote_port = host;
        m.h.msgh_local_port = reply;
        m.h.msgh_id = 0x76737072;
        memcpy(m.body, prefix, 8);
        m.body[8] = role;
        binding(m.body + 16);
        return mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, m.h.msgh_size, 0, MACH_PORT_NULL, 2000, MACH_PORT_NULL);
    }
    static mach_port_t new_port(void) {
        mach_port_t port = MACH_PORT_NULL;
        mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port);
        return port;
    }
    int main(int argc, char **argv) {
        the_argc = argc; the_argv = argv;
        if (argc >= 3 && strcmp(argv[1], "exec") == 0) { execv(argv[2], argv + 2); return 71; }
        if (argc < 3) return 64;
        const char *mode = argv[1];
        char text[256];
        if (strcmp(mode, "report") == 0) {
            mach_port_array_t ports = NULL; mach_msg_type_number_t count = 0;
            kern_return_t k = mach_ports_lookup(mach_task_self(), &ports, &count);
            snprintf(text, sizeof text, "lookup 0x%x slots %s %s %s\n", k, count > 0 && MACH_PORT_VALID(ports[0]) ? "set" : "null",
                     count > 1 && MACH_PORT_VALID(ports[1]) ? "set" : "null", count > 2 && MACH_PORT_VALID(ports[2]) ? "set" : "null");
            line(argv[2], text);
            return 0;
        }
        if (strcmp(mode, "silent") == 0) {
            snprintf(text, sizeof text, "pid %d\n", getpid()); line(argv[2], text);
            sleep(60); return 0;
        }
        if (argc < 4) return 64;
        if (strcmp(mode, "prove") == 0) {
            const char *report = argv[3];
            mach_port_t host = host_port(1), reply = new_port();
            snprintf(text, sizeof text, "pid %d\n", getpid()); line(report, text);
            if (send_proof(host, reply, (unsigned char)atoi(argv[2]), "vsproof1", 0) != KERN_SUCCESS) { line(report, "nosend\n"); return 1; }
            union { mach_msg_header_t h; char b[512]; } in; memset(&in, 0, sizeof in);
            kern_return_t got = mach_msg(&in.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof in, reply, 10000, MACH_PORT_NULL);
            if (got != KERN_SUCCESS || !(in.h.msgh_bits & MACH_MSGH_BITS_COMPLEX) || in.h.msgh_id != 0x7673686f) {
                snprintf(text, sizeof text, "nohandout 0x%x id 0x%x\n", got, in.h.msgh_id); line(report, text);
                sleep(60); return 1;
            }
            mach_msg_port_descriptor_t *d = (mach_msg_port_descriptor_t *)(in.b + sizeof(mach_msg_header_t) + sizeof(mach_msg_body_t));
            int fd = fileport_makefd(d->name);
            line(report, fd >= 0 ? "handout\n" : "handout without a descriptor\n");
            char proved[512]; snprintf(proved, sizeof proved, "%s.proved", report); line(proved, "proved\n");
            if (fd >= 0) write(fd, "k", 1);
            sleep(60); return 0;
        }
        if (strcmp(mode, "bad") == 0) {
            mach_port_t host = host_port(1), reply = new_port();
            snprintf(text, sizeof text, "pid %d\n", getpid()); line(argv[3], text);
            if (strcmp(argv[2], "role2") == 0) send_proof(host, reply, 2, "vsproof1", 0);
            else if (strcmp(argv[2], "size") == 0) send_proof(host, reply, 1, "vsproof1", 8);
            else send_proof(host, reply, 1, "vskeep1\n", 0);
            sleep(60); return 0;
        }
        if (strcmp(mode, "holder-send") == 0) {
            mach_port_t host = host_port(1), reply = new_port();
            snprintf(text, sizeof text, "holder %d\n", getpid()); line(argv[3], text);
            send_proof(host, reply, (unsigned char)atoi(argv[2]), "vsproof1", 0);
            sleep(60); return 0;
        }
        if (argc < 5 && strcmp(mode, "silent-holder") != 0) return 64;
        if (strcmp(mode, "send-then-exec") == 0) {
            mach_port_t host = host_port(0), reply = new_port();
            send_proof(host, reply, (unsigned char)atoi(argv[2]), "vsproof1", 0);
            execv(argv[4], argv + 4);
            return 71;
        }
        if (strcmp(mode, "fork-prove") == 0) {
            int sent[2]; pipe(sent);
            pid_t holder = fork();
            if (holder == 0) {
                close(sent[0]);
                mach_port_t host = host_port(1), reply = new_port();
                snprintf(text, sizeof text, "holder %d\n", getpid()); line(argv[3], text);
                send_proof(host, reply, (unsigned char)atoi(argv[2]), "vsproof1", 0);
                write(sent[1], "s", 1); close(sent[1]);
                sleep(60); _exit(0);
            }
            close(sent[1]);
            char c; read(sent[0], &c, 1); close(sent[0]);
            execv(argv[4], argv + 4);
            return 71;
        }
        if (strcmp(mode, "spawn-prove") == 0) {
            char *holder_argv[] = { argv[0], "holder-send", argv[2], argv[3], NULL };
            pid_t holder;
            if (posix_spawn(&holder, argv[0], NULL, NULL, holder_argv, environ) != 0) return 72;
            char want[32]; snprintf(want, sizeof want, "holder %d\n", holder);
            for (int i = 0; i < 400; i++) {
                int fd = open(argv[3], O_RDONLY); char buf[256] = {0};
                if (fd >= 0) { read(fd, buf, sizeof buf - 1); close(fd); }
                if (strstr(buf, want)) break;
                usleep(50000);
            }
            usleep(200000);
            execv(argv[4], argv + 4);
            return 71;
        }
        if (strcmp(mode, "silent-holder") == 0) {
            if (argc < 4) return 64;
            pid_t holder = fork();
            if (holder == 0) {
                mach_port_t host = host_port(1);
                char proved[512]; snprintf(proved, sizeof proved, "%s.proved", argv[2]);
                struct stat st;
                for (int i = 0; i < 400 && stat(proved, &st) != 0; i++) usleep(50000);
                kern_return_t k = send_proof(host, new_port(), 1, "vsproof1", 0);
                char where[512]; snprintf(where, sizeof where, "%s.holder", argv[2]);
                snprintf(text, sizeof text, "holder send 0x%x\n", k); line(where, text);
                _exit(0);
            }
            execv(argv[3], argv + 3);
            return 71;
        }
        return 64;
    }
    """#

    /// The impostor compiled and signed into `folder` as `name`, under `identifier`: its path and cdhash.
    static func build(in folder: URL, name: String, identifier: String) throws -> (path: String, cdhash: Data) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("impostor.c").path
        try Self.source.write(toFile: source, atomically: true, encoding: .utf8)
        let path = folder.appendingPathComponent(name).path
        guard try run("/usr/bin/cc", ["-o", path, source]) == 0,
              try run("/usr/bin/codesign", ["--force", "-s", "-", "-o", "runtime", "-i", identifier, path]) == 0,
              let cdhash = Platform.CodeIdentity.cdhash(atPath: path) else {
            throw CocoaError(.executableLoad, userInfo: [NSFilePathErrorKey: path, NSLocalizedDescriptionKey: "the impostor couldn't be built"])
        }
        return (path, cdhash)
    }

    /// A copy of a built program at `path`, signed ad hoc with the Hardened Runtime as `identifier`: its cdhash.
    static func hardenedCopy(of built: String, at path: String, identifier: String) throws -> Data {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try installProgram(built, atPath: path)
        guard try run("/usr/bin/codesign", ["--force", "-s", "-", "-o", "runtime", "-i", identifier, path]) == 0,
              let cdhash = Platform.CodeIdentity.cdhash(atPath: path) else {
            throw CocoaError(.executableLoad, userInfo: [NSFilePathErrorKey: path, NSLocalizedDescriptionKey: "\(path) couldn't be signed"])
        }
        return cdhash
    }

    /// `executable` run to its end with `arguments` (stdin /dev/null, its output this process's), collected by bounded
    /// waits: its exit status. Never Foundation's `Process`.
    static func run(_ executable: String, _ arguments: [String], limit: TimeInterval = 120) throws -> Int32 {
        var spawn = Platform.Spawn(executable: executable, arguments: [executable] + arguments)
        spawn.stdin = .path("/dev/null", flags: O_RDONLY)
        guard case .success(let pid) = spawn.start() else { throw CocoaError(.executableLoad, userInfo: [NSFilePathErrorKey: executable]) }
        var patience = Patience(limit)
        var status: Int32 = 0
        while waitpid(pid, &status, WNOHANG) == 0 {
            guard patience.waited(0.01) else {
                kill(pid, SIGKILL)
                waitpid(pid, &status, 0)
                throw CocoaError(.executableLoad, userInfo: [NSFilePathErrorKey: executable, NSLocalizedDescriptionKey: "\(executable) never ended"])
            }
        }
        return status & 0x7f == 0 ? (status >> 8) & 0xff : status & 0x7f
    }

    /// The report file's text ("" when there is none yet).
    static func said(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

    /// The pid a report's `pid N` line names.
    static func pid(in report: String) -> pid_t? {
        said(report).components(separatedBy: "\n").first { $0.hasPrefix("pid ") }.flatMap { pid_t($0.dropFirst(4)) }
    }

    /// A spawn of `path` with `arguments` (argv[0] the path), its stdio /dev/null but stderr, no other descriptor, and a
    /// scratch HOME, as a host would start a child.
    static func spawn(_ path: String, _ arguments: [String], home: String) -> Platform.Spawn {
        var spawn = Platform.Spawn(executable: path, arguments: [path] + arguments)
        spawn.environment = ["HOME=\(home)", "PATH=/usr/bin:/bin", "TMPDIR=\(scratchRoot.path)"]
        spawn.stdin = .path("/dev/null", flags: O_RDONLY)
        spawn.stdout = .path("/dev/null", flags: O_WRONLY)
        spawn.keep = []
        spawn.group = .ownGroup
        return spawn
    }
}

/// A value shared between a test and a callback on another queue.
final class ProofBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func set(_ new: Value) { lock.withLock { value = new } }
}
