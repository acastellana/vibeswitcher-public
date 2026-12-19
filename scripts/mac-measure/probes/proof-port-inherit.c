#include <mach/mach.h>
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
extern char **environ;
static void report(const char *who) {
    mach_port_array_t ports = NULL; mach_msg_type_number_t count = 0;
    kern_return_t k = mach_ports_lookup(mach_task_self(), &ports, &count);
    fprintf(stderr, "%s: lookup 0x%x count %u slots %s %s %s\n", who, k, count,
            count > 0 && MACH_PORT_VALID(ports[0]) ? "set" : "null", count > 1 && MACH_PORT_VALID(ports[1]) ? "set" : "null",
            count > 2 && MACH_PORT_VALID(ports[2]) ? "set" : "null");
}
static void spawn_report(char *self, const char *tag) {
    char *argv[] = { self, "report", (char *)tag, NULL }; pid_t pid;
    if (posix_spawn(&pid, self, NULL, NULL, argv, environ) == 0) waitpid(pid, NULL, 0);
}
int main(int argc, char **argv) {
    if (argc > 2 && strcmp(argv[1], "report") == 0) { report(argv[2]); return 0; }
    report("child, as spawned");
    spawn_report(argv[0], "grandchild spawned before the clear");
    pid_t f = fork(); if (f == 0) { report("forked child before the clear"); _exit(0); } waitpid(f, NULL, 0);
    mach_ports_register(mach_task_self(), NULL, 0);
    report("child, after the clear");
    spawn_report(argv[0], "grandchild spawned after the clear");
    return 0;
}
