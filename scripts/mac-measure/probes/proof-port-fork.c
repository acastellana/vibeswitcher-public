#include <mach/mach.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
static mach_port_t slot0(void) {
    mach_port_array_t p = NULL; mach_msg_type_number_t n = 0;
    if (mach_ports_lookup(mach_task_self(), &p, &n) != KERN_SUCCESS || n == 0) return MACH_PORT_NULL;
    return p[0];
}
static kern_return_t send_to(mach_port_t port, int id) {
    struct { mach_msg_header_t h; char b[16]; } m; memset(&m, 0, sizeof m);
    m.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0); m.h.msgh_size = sizeof m; m.h.msgh_remote_port = port; m.h.msgh_id = id;
    return mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 1000, MACH_PORT_NULL);
}
int main(int argc, char **argv) {
    int clear = argc > 1 && strcmp(argv[1], "clear") == 0;
    mach_port_t before = slot0();
    pid_t c = fork();
    if (c == 0) {
        mach_port_t mine = slot0();
        kern_return_t k = send_to(mine, 0x11);
        if (clear) mach_ports_register(mach_task_self(), NULL, 0);
        fprintf(stderr, "forked child: slot0 %s, its send 0x%x%s\n", MACH_PORT_VALID(mine) ? "set" : "null", k, clear ? ", then cleared its own" : "");
        _exit(0);
    }
    waitpid(c, NULL, 0);
    mach_port_t after = slot0();
    kern_return_t k = send_to(after, 0x22);
    fprintf(stderr, "parent: slot0 before the fork 0x%x, after 0x%x, its send 0x%x\n", before, after, k);
    return 0;
}
