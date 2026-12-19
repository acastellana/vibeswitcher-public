// The Mac login sitting's bootstrap-port probe (K-LA-20, the switch-on review's "the pinned CLI started with a
// bootstrap port that isn't launchd's"), built by scripts/mac-measure/lib.sh (mm_t4_build bport). Shows nothing,
// touches no keychain and starts no authentication: the child only looks a service name up.
//   bport parent SECONDS   spawns `bport child` with a port of its own as the child's bootstrap port
//                          (posix_spawnattr_setspecialport_np), logs every message that arrives on it for SECONDS
//                          (id, size, sender pid from its audit trailer), never answers, then destroys the port (the
//                          child's waiting lookup fails then) and waits for the child to end. The child's status too.
//   bport control          spawns `bport child` with launchd's port, as any process starts: the lookup's control.
//   bport child            looks up com.apple.SecurityServer on its bootstrap port and prints how that ended.
#include <bsm/libbsm.h>
#include <mach/mach.h>
#include <servers/bootstrap.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

static pid_t spawn_child(const char *self, mach_port_t port) {
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    if (port != MACH_PORT_NULL) posix_spawnattr_setspecialport_np(&attr, port, TASK_BOOTSTRAP_PORT);
    char *args[] = {(char *)self, "child", NULL};
    pid_t pid = 0;
    int failed = posix_spawn(&pid, self, NULL, &attr, args, environ);
    posix_spawnattr_destroy(&attr);
    if (failed) { printf("spawn failed: %s\n", strerror(failed)); exit(3); }
    printf("child pid=%d bootstrap=%s\n", pid, port != MACH_PORT_NULL ? "the parent's port" : "launchd's");
    fflush(stdout);
    return pid;
}

static void reap(pid_t pid) {
    int status = 0;
    waitpid(pid, &status, 0);
    printf("child ended: %s %d\n", WIFEXITED(status) ? "exit" : "signal", WIFEXITED(status) ? WEXITSTATUS(status) : WTERMSIG(status));
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    if (argc >= 2 && strcmp(argv[1], "child") == 0) {
        mach_port_t service = MACH_PORT_NULL;
        kern_return_t looked = bootstrap_look_up(bootstrap_port, "com.apple.SecurityServer", &service);
        printf("child: lookup of com.apple.SecurityServer: kr=0x%x (%s) port=%s\n", looked, looked == KERN_SUCCESS ? "found" : "refused or failed",
               service != MACH_PORT_NULL ? "yes" : "none");
        return looked == KERN_SUCCESS ? 0 : 1;
    }
    if (argc >= 2 && strcmp(argv[1], "control") == 0) {
        reap(spawn_child(argv[0], MACH_PORT_NULL));
        return 0;
    }
    if (argc >= 3 && strcmp(argv[1], "parent") == 0) {
        int seconds = atoi(argv[2]);
        mach_port_t port = MACH_PORT_NULL;
        mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port);
        mach_port_insert_right(mach_task_self(), port, port, MACH_MSG_TYPE_MAKE_SEND);
        pid_t child = spawn_child(argv[0], port);
        int count = 0;
        time_t until = time(NULL) + seconds;
        while (time(NULL) < until) {
            union { mach_msg_header_t header; char bytes[16384]; } box;
            kern_return_t got = mach_msg(&box.header, MACH_RCV_MSG | MACH_RCV_TIMEOUT | MACH_RCV_TRAILER_TYPE(MACH_MSG_TRAILER_FORMAT_0) |
                                         MACH_RCV_TRAILER_ELEMENTS(MACH_RCV_TRAILER_AUDIT), 0, sizeof box, port, 500, MACH_PORT_NULL);
            if (got == MACH_RCV_TIMED_OUT) continue;
            if (got != KERN_SUCCESS) { printf("receive: 0x%x\n", got); break; }
            mach_msg_audit_trailer_t *trailer = (mach_msg_audit_trailer_t *)((char *)&box + round_msg(box.header.msgh_size));
            count++;
            printf("parent received #%d: id=0x%x size=%u complex=%d from pid=%d\n", count, box.header.msgh_id, box.header.msgh_size,
                   (box.header.msgh_bits & MACH_MSGH_BITS_COMPLEX) != 0, audit_token_to_pid(trailer->msgh_audit));
            mach_msg_destroy(&box.header); // never answered: its reply right goes, and the child's call ends
        }
        printf("parent: %d message(s) in %d s; destroying its port\n", count, seconds);
        mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_RECEIVE, -1);
        reap(child);
        return 0;
    }
    fprintf(stderr, "usage: bport parent SECONDS | bport control | bport child\n");
    return 64;
}
