// spike host: a port P as the child's bootstrap special port; every message on P drained and counted until the child
// exits; a message with id 0x76737072 ('vspr') answered on its reply with the real bootstrap port and a fileport.
#include <mach/mach.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/wait.h>
#include <signal.h>
extern char **environ;
extern int fileport_makeport(int fd, mach_port_t *port);
extern int posix_spawnattr_set_registered_ports_np(posix_spawnattr_t *attr, mach_port_t portarray[], uint32_t count);
int main(int argc, char **argv) { setvbuf(stdout, NULL, _IONBF, 0);
    mach_port_t p = MACH_PORT_NULL;
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &p);
    mach_port_insert_right(mach_task_self(), p, p, MACH_MSG_TYPE_MAKE_SEND);
    posix_spawnattr_t a; posix_spawnattr_init(&a);
    mach_port_t reg[1] = { p }; int sr = posix_spawnattr_set_registered_ports_np(&a, reg, 1); printf("set_registered_ports %d\n", sr);
    pid_t pid; int r = posix_spawn(&pid, argv[1], NULL, &a, argv + 1, environ);
    if (r) { printf("spawn %d\n", r); return 1; }
    mach_port_deallocate(mach_task_self(), p); // our send right: only the child's remains
    printf("spawned pid %d\n", pid);
    int reader = -1; int count = 0, exited = 0, status = 0, proven = 0;
    for (;;) {
        union { mach_msg_header_t h; char b[4096]; } m; memset(&m, 0, sizeof m);
        kern_return_t got = mach_msg(&m.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT | (3 << 24), 0, sizeof m, p, 300, MACH_PORT_NULL);
        if (got == MACH_RCV_TIMED_OUT) {
            if (!exited && waitpid(pid, &status, WNOHANG) == pid) exited = 1;
            if (exited) break;
            continue;
        }
        if (got != KERN_SUCCESS) { printf("rcv 0x%x\n", got); break; }
        count++;
        mach_msg_audit_trailer_t *t = (mach_msg_audit_trailer_t *)(m.b + round_msg(m.h.msgh_size));
        printf("msg %d: id=0x%x size=%u bits=0x%x sender pid=%d pidversion=%d\n", count, m.h.msgh_id, m.h.msgh_size, m.h.msgh_bits,
               t->msgh_audit.val[5], t->msgh_audit.val[7]);
        if (proven) {
            // A request on the child's port after its proof: made again to the real bootstrap port with this process's own
            // reply port, launchd's reply then passed to the child's reply right.
            mach_port_t real = MACH_PORT_NULL; task_get_special_port(mach_task_self(), TASK_BOOTSTRAP_PORT, &real);
            mach_msg_bits_t b = m.h.msgh_bits;
            mach_port_t childReply = m.h.msgh_remote_port; mach_msg_type_name_t childReplyType = MACH_MSGH_BITS_REMOTE(b);
            mach_port_t r = MACH_PORT_NULL; mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &r);
            m.h.msgh_remote_port = real; m.h.msgh_local_port = childReply ? r : MACH_PORT_NULL; m.h.msgh_voucher_port = 0;
            m.h.msgh_bits = MACH_MSGH_BITS_SET(MACH_MSG_TYPE_COPY_SEND, childReply ? MACH_MSG_TYPE_MAKE_SEND_ONCE : 0, 0, b & MACH_MSGH_BITS_COMPLEX);
            if (b & MACH_MSGH_BITS_COMPLEX) {
                mach_msg_body_t *body = (mach_msg_body_t *)(m.b + sizeof(mach_msg_header_t));
                char *at = (char *)(body + 1);
                for (mach_msg_size_t i = 0; i < body->msgh_descriptor_count; i++) {
                    mach_msg_type_descriptor_t *t = (mach_msg_type_descriptor_t *)at;
                    if (t->type == MACH_MSG_OOL_DESCRIPTOR || t->type == MACH_MSG_OOL_VOLATILE_DESCRIPTOR) {
                        mach_msg_ool_descriptor_t *o = (mach_msg_ool_descriptor_t *)at; o->deallocate = 1; at += sizeof *o;
                    } else if (t->type == MACH_MSG_OOL_PORTS_DESCRIPTOR) {
                        mach_msg_ool_ports_descriptor_t *o = (mach_msg_ool_ports_descriptor_t *)at; o->deallocate = 1; at += sizeof *o;
                    } else { at += sizeof(mach_msg_port_descriptor_t); }
                }
            }
            kern_return_t s = mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, m.h.msgh_size, 0, MACH_PORT_NULL, 2000, MACH_PORT_NULL);
            printf("  request 0x%x made again to the real bootstrap port: 0x%x\n", m.h.msgh_id, s);
            if (s == KERN_SUCCESS && childReply) {
                union { mach_msg_header_t h; char b[8192]; } rep; memset(&rep, 0, sizeof rep);
                kern_return_t g = mach_msg(&rep.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof rep, r, 5000, MACH_PORT_NULL);
                printf("  launchd's reply: 0x%x id 0x%x size %u\n", g, rep.h.msgh_id, rep.h.msgh_size);
                if (g == KERN_SUCCESS) {
                    mach_msg_bits_t rb = rep.h.msgh_bits;
                    rep.h.msgh_remote_port = childReply; rep.h.msgh_local_port = MACH_PORT_NULL; rep.h.msgh_voucher_port = 0;
                    rep.h.msgh_bits = MACH_MSGH_BITS_SET(childReplyType, 0, 0, rb & MACH_MSGH_BITS_COMPLEX);
                    if (rb & MACH_MSGH_BITS_COMPLEX) {
                        mach_msg_body_t *body = (mach_msg_body_t *)(rep.b + sizeof(mach_msg_header_t));
                        char *at = (char *)(body + 1);
                        for (mach_msg_size_t i = 0; i < body->msgh_descriptor_count; i++) {
                            mach_msg_type_descriptor_t *t = (mach_msg_type_descriptor_t *)at;
                            if (t->type == MACH_MSG_OOL_DESCRIPTOR || t->type == MACH_MSG_OOL_VOLATILE_DESCRIPTOR) {
                                mach_msg_ool_descriptor_t *o = (mach_msg_ool_descriptor_t *)at; o->deallocate = 1; at += sizeof *o;
                            } else if (t->type == MACH_MSG_OOL_PORTS_DESCRIPTOR) {
                                mach_msg_ool_ports_descriptor_t *o = (mach_msg_ool_ports_descriptor_t *)at; o->deallocate = 1; at += sizeof *o;
                            } else { at += sizeof(mach_msg_port_descriptor_t); }
                        }
                    }
                    kern_return_t f = mach_msg(&rep.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, rep.h.msgh_size, 0, MACH_PORT_NULL, 2000, MACH_PORT_NULL);
                    printf("  passed to the child: 0x%x\n", f);
                }
            }
            mach_port_mod_refs(mach_task_self(), r, MACH_PORT_RIGHT_RECEIVE, -1);
            continue;
        }
        if (m.h.msgh_id == 0x76737072) {
            proven = 1;
            int fds[2]; pipe(fds);
            mach_port_t fp = MACH_PORT_NULL; fileport_makeport(fds[1], &fp); close(fds[1]);
            mach_port_t real = MACH_PORT_NULL; task_get_special_port(mach_task_self(), TASK_BOOTSTRAP_PORT, &real);
            struct { mach_msg_header_t h; mach_msg_body_t body; mach_msg_port_descriptor_t d[2]; char tail[16]; } out; memset(&out, 0, sizeof out);
            out.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0) | MACH_MSGH_BITS_COMPLEX;
            out.h.msgh_size = sizeof out; out.h.msgh_remote_port = m.h.msgh_remote_port; out.h.msgh_id = 0x76736878;
            out.body.msgh_descriptor_count = 2;
            out.d[0].name = real; out.d[0].disposition = MACH_MSG_TYPE_COPY_SEND; out.d[0].type = MACH_MSG_PORT_DESCRIPTOR;
            out.d[1].name = fp; out.d[1].disposition = MACH_MSG_TYPE_MOVE_SEND; out.d[1].type = MACH_MSG_PORT_DESCRIPTOR;
            kern_return_t s = mach_msg(&out.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof out, 0, MACH_PORT_NULL, 2000, MACH_PORT_NULL);
            printf("handout sent: 0x%x\n", s);
            reader = fds[0];
        }
    }
    if (reader >= 0) { char buf[512]; ssize_t n; while ((n = read(reader, buf, sizeof buf - 1)) > 0) { buf[n] = 0; printf("child wrote: %s", buf); } }
    printf("child exited status 0x%x; messages on its bootstrap port: %d\n", status, count);
    return 0;
}
