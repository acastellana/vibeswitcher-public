// Measurement PORTS-1's probe (scripts/mac-measure/registered-ports.sh): this process's own registered ports
// (mach_ports_lookup), as a checked node start reads them (Platform.ChildProof.holdsRegisteredPorts), and what each one
// is: its name, its rights and their counts, whether it is a right this task already holds under a known name (its
// bootstrap port, its task port, the host port), and the kernel's description of its object where the kernel gives one.
// Read at the start of main, again after the calls a Swift host's start makes before the check (CoreFoundation,
// Security's SecCodeCopySelf, getpwuid), and by a child it spawns (no attribute: what a child of this process gets).
// Reads only this task's own name space: no other task's port; the one change is its own clear, after two readings.
//
// Then it clears them (mach_ports_register(NULL, 0)), as a checked host now does, reads again, makes the calls a host
// makes through launchd's services (Security, getpwuid, bootstrap_look_up, notify, an XPC request), and spawns its child
// after the clear.
//
//   ports [TAG]        prints its readings, then `end`
//   ports child TAG    the spawned child's form: one reading, then exit
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <libproc.h>
#include <bsm/audit_session.h>
#include <mach/mach.h>
#include <notify.h>
#include <servers/bootstrap.h>
#include <xpc/xpc.h>
#include <pwd.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
extern int csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize);
// Declared in the kernel's mach_port.defs; on a release kernel it may refuse (its result is printed either way).
extern kern_return_t mach_port_kobject_description(ipc_space_read_t task, mach_port_name_t name, natural_t *object_type,
                                                   mach_vm_address_t *object_addr, char description[512]);

static const char *right_names(mach_port_type_t type, char *out, size_t size) {
    out[0] = 0;
    if (type & MACH_PORT_TYPE_SEND) strlcat(out, "send,", size);
    if (type & MACH_PORT_TYPE_RECEIVE) strlcat(out, "receive,", size);
    if (type & MACH_PORT_TYPE_SEND_ONCE) strlcat(out, "send-once,", size);
    if (type & MACH_PORT_TYPE_PORT_SET) strlcat(out, "port-set,", size);
    if (type & MACH_PORT_TYPE_DEAD_NAME) strlcat(out, "dead-name,", size);
    size_t length = strlen(out);
    if (length) out[length - 1] = 0; else strlcpy(out, "none", size);
    return out;
}

static void describe(mach_port_t name, const char *who) {
    mach_port_t task = mach_task_self();
    if (name == MACH_PORT_NULL) { printf("%s   null\n", who); return; }
    if (name == MACH_PORT_DEAD) { printf("%s   dead (MACH_PORT_DEAD)\n", who); return; }
    mach_port_type_t type = 0;
    kern_return_t typed = mach_port_type(task, name, &type);
    char rights[80];
    printf("%s   name=0x%x type_kr=0x%x rights=%s", who, name, typed, typed == KERN_SUCCESS ? right_names(type, rights, sizeof rights) : "?");
    static const struct { mach_port_right_t right; const char *label; } kinds[] = {
        { MACH_PORT_RIGHT_SEND, "send" }, { MACH_PORT_RIGHT_RECEIVE, "receive" },
        { MACH_PORT_RIGHT_SEND_ONCE, "send-once" }, { MACH_PORT_RIGHT_DEAD_NAME, "dead" },
    };
    for (size_t i = 0; i < sizeof kinds / sizeof kinds[0]; i++) {
        mach_port_urefs_t refs = 0;
        if (mach_port_get_refs(task, name, kinds[i].right, &refs) == KERN_SUCCESS) printf(" refs_%s=%u", kinds[i].label, refs);
    }
    // The same port as a right this task holds already has the same name in its space (send rights are merged).
    mach_port_t host = mach_host_self();
    mach_port_t special = MACH_PORT_NULL;
    printf(" same_as=");
    int any = 0;
    if (name == bootstrap_port) { printf("%sbootstrap_port", any++ ? "+" : ""); }
    if (name == task) { printf("%stask_self", any++ ? "+" : ""); }
    if (name == host) { printf("%shost_self", any++ ? "+" : ""); }
    // Every task special port (1 to 12), the task's and the main thread's exception ports, the thread's own port, the
    // host's specials this task may ask for, and its audit session: a match prints its label.
    for (int which = 1; which <= 12; which++) {
        special = MACH_PORT_NULL;
        if (task_get_special_port(task, which, &special) == KERN_SUCCESS && MACH_PORT_VALID(special)) {
            if (special == name) printf("%stask_special_%d", any++ ? "+" : "", which);
            mach_port_deallocate(task, special);
        }
    }
    exception_mask_t masks[EXC_TYPES_COUNT];
    mach_port_t handlers[EXC_TYPES_COUNT];
    exception_behavior_t behaviors[EXC_TYPES_COUNT];
    thread_state_flavor_t flavors[EXC_TYPES_COUNT];
    mach_msg_type_number_t handler_count = EXC_TYPES_COUNT;
    if (task_get_exception_ports(task, EXC_MASK_ALL, masks, &handler_count, handlers, behaviors, flavors) == KERN_SUCCESS) {
        for (mach_msg_type_number_t i = 0; i < handler_count; i++) {
            if (handlers[i] == name) printf("%stask_exception_mask_0x%x", any++ ? "+" : "", masks[i]);
            if (MACH_PORT_VALID(handlers[i])) mach_port_deallocate(task, handlers[i]);
        }
    }
    mach_port_t thread = mach_thread_self();
    if (thread == name) printf("%sthread_self", any++ ? "+" : "");
    handler_count = EXC_TYPES_COUNT;
    if (thread_get_exception_ports(thread, EXC_MASK_ALL, masks, &handler_count, handlers, behaviors, flavors) == KERN_SUCCESS) {
        for (mach_msg_type_number_t i = 0; i < handler_count; i++) {
            if (handlers[i] == name) printf("%sthread_exception_mask_0x%x", any++ ? "+" : "", masks[i]);
            if (MACH_PORT_VALID(handlers[i])) mach_port_deallocate(task, handlers[i]);
        }
    }
    mach_port_deallocate(task, thread);
    for (int which = 1; which <= 32; which++) {
        special = MACH_PORT_NULL;
        if (host_get_special_port(host, HOST_LOCAL_NODE, which, &special) == KERN_SUCCESS && MACH_PORT_VALID(special)) {
            if (special == name) printf("%shost_special_%d", any++ ? "+" : "", which);
            mach_port_deallocate(task, special);
        }
    }
    mach_port_t session = audit_session_self();
    if (MACH_PORT_VALID(session)) {
        if (session == name) printf("%saudit_session", any++ ? "+" : "");
        mach_port_deallocate(task, session);
    }
    if (!any) printf("none");
    mach_port_deallocate(task, host);
    if (type & MACH_PORT_TYPE_RECEIVE) {
        mach_port_status_t status;
        mach_msg_type_number_t count = MACH_PORT_RECEIVE_STATUS_COUNT;
        if (mach_port_get_attributes(task, name, MACH_PORT_RECEIVE_STATUS, (mach_port_info_t)&status, &count) == KERN_SUCCESS)
            printf(" recv_msgcount=%u recv_srights=%d", status.mps_msgcount, status.mps_srights);
    }
    natural_t object_type = 0;
    mach_vm_address_t object_addr = 0;
    char description[512] = "";
    kern_return_t described = mach_port_kobject_description(task, name, &object_type, &object_addr, description);
    printf(" kobject_kr=0x%x", described);
    if (described == KERN_SUCCESS) printf(" kobject_type=%u kobject=\"%s\"", object_type, description);
    printf("\n");
}

static void reading(const char *who) {
    int flags = 0;
    int read = csops(getpid(), 0 /* CS_OPS_STATUS */, &flags, sizeof flags);
    char parent[PROC_PIDPATHINFO_MAXSIZE] = "?";
    proc_name(getppid(), parent, sizeof parent);
    const char *service = getenv("XPC_SERVICE_NAME");
    printf("%s pid=%d ppid=%d parent=%s csflags=%s0x%x runtime=%s xpc_service=%s bootstrap_port=0x%x\n", who, getpid(),
           getppid(), parent, read == 0 ? "" : "unread:", flags, read == 0 ? ((flags & 0x10000) ? "yes" : "no") : "?",
           service ? service : "(unset)", bootstrap_port);
    mach_port_array_t ports = NULL;
    mach_msg_type_number_t count = 0;
    kern_return_t looked = mach_ports_lookup(mach_task_self(), &ports, &count);
    printf("%s lookup_kr=0x%x (%s) count=%u\n", who, looked, mach_error_string(looked), count);
    int valid = 0;
    for (mach_msg_type_number_t i = 0; i < count; i++) {
        char slot[96];
        snprintf(slot, sizeof slot, "%s slot %u", who, i);
        describe(ports[i], slot);
        if (MACH_PORT_VALID(ports[i])) valid++;
    }
    // What holdsRegisteredPorts answers: nil (refused) when the lookup fails, else whether any slot is valid.
    printf("%s holdsRegisteredPorts=%s\n", who, looked != KERN_SUCCESS ? "nil (lookup failed)" : (valid ? "true" : "false"));
    if (ports) {
        for (mach_msg_type_number_t i = 0; i < count; i++)
            if (MACH_PORT_VALID(ports[i])) mach_port_deallocate(mach_task_self(), ports[i]);
        vm_deallocate(mach_task_self(), (vm_address_t)ports, count * sizeof(mach_port_t));
    }
    fflush(stdout);
}

int main(int argc, char **argv) {
    if (argc > 2 && strcmp(argv[1], "child") == 0) { reading(argv[2]); return 0; }
    const char *tag = argc > 1 ? argv[1] : "probe";
    char who[128];
    snprintf(who, sizeof who, "[%s at main]", tag);
    reading(who);

    // What a Swift host has done by its check: CoreFoundation up, Security asked about itself, the user database read.
    CFBundleRef bundle = CFBundleGetMainBundle();
    (void)bundle;
    SecCodeRef code = NULL;
    OSStatus copied = SecCodeCopySelf(kSecCSDefaultFlags, &code);
    if (code) CFRelease(code);
    struct passwd *user = getpwuid(getuid());
    printf("[%s] SecCodeCopySelf=%d getpwuid=%s\n", tag, (int)copied, user ? "found" : "nil");
    snprintf(who, sizeof who, "[%s after CF, Security, getpwuid]", tag);
    reading(who);

    // What the host does after it clears its registered ports at its checked start: cleared here, then each call a
    // host and its children make through launchd and its daemons, asked again.
    kern_return_t cleared = mach_ports_register(mach_task_self(), NULL, 0);
    printf("[%s] cleared: mach_ports_register(NULL, 0)=0x%x\n", tag, cleared);
    snprintf(who, sizeof who, "[%s after the clear]", tag);
    reading(who);
    code = NULL;
    copied = SecCodeCopySelf(kSecCSDefaultFlags, &code);
    OSStatus checked = code ? SecCodeCheckValidity(code, kSecCSDefaultFlags, NULL) : -1;
    if (code) CFRelease(code);
    endpwent();
    user = getpwuid(getuid());
    mach_port_t service = MACH_PORT_NULL;
    kern_return_t looked_up = bootstrap_look_up(bootstrap_port, "com.apple.system.notification_center", &service);
    if (MACH_PORT_VALID(service)) mach_port_deallocate(mach_task_self(), service);
    uint32_t posted = notify_post("dev.vibeswitcher.measure.ports");
    // An XPC request to launchd's own domain service, as libxpc makes them: a connection to a launchd-managed
    // service and one message with a reply (opendirectoryd answers getpwuid through it too).
    xpc_connection_t connection = xpc_connection_create_mach_service("com.apple.system.opendirectoryd.libinfo", NULL, 0);
    xpc_connection_set_event_handler(connection, ^(xpc_object_t event) { (void)event; });
    xpc_connection_resume(connection);
    xpc_object_t message = xpc_dictionary_create(NULL, NULL, 0);
    xpc_object_t reply = xpc_connection_send_message_with_reply_sync(connection, message);
    const char *replied = xpc_get_type(reply) == XPC_TYPE_ERROR ? xpc_dictionary_get_string(reply, XPC_ERROR_KEY_DESCRIPTION) : "a reply";
    printf("[%s] after the clear: SecCodeCopySelf=%d SecCodeCheckValidity=%d getpwuid=%s bootstrap_look_up=0x%x notify_post=%u xpc=%s\n",
           tag, (int)copied, (int)checked, user ? "found" : "nil", looked_up, posted, replied ? replied : "(no description)");
    xpc_connection_cancel(connection);
    fflush(stdout);

    char child_tag[128];
    snprintf(child_tag, sizeof child_tag, "[%s's spawned child]", tag);
    char *child_argv[] = { argv[0], "child", child_tag, NULL };
    pid_t pid = 0;
    int spawned = posix_spawn(&pid, argv[0], NULL, NULL, child_argv, environ);
    if (spawned == 0) waitpid(pid, NULL, 0);
    else printf("[%s] posix_spawn failed: %d\n", tag, spawned);
    printf("[%s] end\n", tag);
    fflush(stdout);
    return 0;
}
