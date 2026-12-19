import Foundation

/// `launchctl print` of a job of the node's key set, cut from this Mac's captures (macOS 27.2, scratch jobs, the design's
/// "The re-check's round", measured): only the job's own values are placeholders, `{…}`, filled by `MacAgentTests.printed`.
enum PrintFixtures {
    static let running = """
        {TARGET} = {
        \tactive count = 1
        \tpath = {PLIST}
        \ttype = LaunchAgent
        \tstate = running
        
        \tprogram = {PROGRAM}
        \targuments = {
        {ARGUMENTS}\t}
        
        \tstdout path = /dev/null
        \tstderr path = {STDERR}
        \tinherited environment = {
        \t\tSSH_AUTH_SOCK => /var/run/com.apple.launchd.XXXXXXXXXX/Listeners
        \t}
        
        \tdefault environment = {
        \t\tPATH => /usr/bin:/bin:/usr/sbin:/sbin
        \t}
        
        \tenvironment = {
        {ENVIRONMENT}\t}
        
        \tdomain = gui/{UID} [100020]
        \tasid = 100020
        \tminimum runtime = 10
        \texit timeout = 5
        \truns = 1
        \tpid = {PID}
        \timmediate reason = non-ipc demand
        \tforks = 0
        \texecs = 1
        \tinitialized = 1
        \ttrampolined = 1
        \tstarted suspended = 0
        \tproxy started suspended = 0
        \tchecked allocations = 0 (queried = 1)
        \tchecked allocations reason = no host
        \tchecked allocations flags = 0x0
        \tlast exit code = (never exited)
        
        \tresource coalition = {
        \t\tID = 229261
        \t\ttype = resource
        \t\tstate = active
        \t\tactive count = 1
        \t\tname = {LABEL}
        \t}
        
        \tjetsam coalition = {
        \t\tID = 229262
        \t\ttype = jetsam
        \t\tstate = active
        \t\tactive count = 1
        \t\tname = {LABEL}
        \t}
        
        \tspawn type = interactive (4)
        \tjetsam priority = 40
        \tjetsam memory limit (active) = (unlimited)
        \tjetsam memory limit (inactive) = (unlimited)
        \tjetsamproperties category = daemon
        \tjetsam thread limit = 32
        \tcpumon = default
        \tsanitizer flags = 0x0
        
        \tproperties = inferred program
        }
        """
    static let loaded = """
        {TARGET} = {
        \tactive count = 0
        \tpath = {PLIST}
        \ttype = LaunchAgent
        \tstate = not running
        
        \tprogram = {PROGRAM}
        \targuments = {
        {ARGUMENTS}\t}
        
        \tstdout path = /dev/null
        \tstderr path = {STDERR}
        \tinherited environment = {
        \t\tSSH_AUTH_SOCK => /var/run/com.apple.launchd.XXXXXXXXXX/Listeners
        \t}
        
        \tdefault environment = {
        \t\tPATH => /usr/bin:/bin:/usr/sbin:/sbin
        \t}
        
        \tenvironment = {
        {ENVIRONMENT}\t}
        
        \tdomain = gui/{UID} [100020]
        \tasid = 100020
        \tminimum runtime = 10
        \texit timeout = 5
        \truns = 0
        \tlast exit code = (never exited)
        
        \tspawn type = interactive (4)
        \tjetsam priority = 40
        \tjetsam memory limit (active) = (unlimited)
        \tjetsam memory limit (inactive) = (unlimited)
        \tjetsamproperties category = daemon
        \tjetsam thread limit = 32
        \tcpumon = default
        \tsanitizer flags = 0x0
        
        \tproperties = inferred program
        }
        """
    static let killed = """
        {TARGET} = {
        \tactive count = 0
        \tpath = {PLIST}
        \ttype = LaunchAgent
        \tstate = not running
        
        \tprogram = {PROGRAM}
        \targuments = {
        {ARGUMENTS}\t}
        
        \tstdout path = /dev/null
        \tstderr path = {STDERR}
        \tinherited environment = {
        \t\tSSH_AUTH_SOCK => /var/run/com.apple.launchd.XXXXXXXXXX/Listeners
        \t}
        
        \tdefault environment = {
        \t\tPATH => /usr/bin:/bin:/usr/sbin:/sbin
        \t}
        
        \tenvironment = {
        {ENVIRONMENT}\t}
        
        \tdomain = gui/{UID} [100020]
        \tasid = 100020
        \tminimum runtime = 10
        \texit timeout = 5
        \truns = 1
        \tlast terminating signal = Killed: 9
        
        \tresource coalition = {
        \t\tID = 229261
        \t\ttype = resource
        \t\tstate = active
        \t\tactive count = 1
        \t\tname = {LABEL}
        \t}
        
        \tjetsam coalition = {
        \t\tID = 229262
        \t\ttype = jetsam
        \t\tstate = active
        \t\tactive count = 1
        \t\tname = {LABEL}
        \t}
        
        \tspawn type = interactive (4)
        \tjetsam priority = 40
        \tjetsam memory limit (active) = (unlimited)
        \tjetsam memory limit (inactive) = (unlimited)
        \tjetsamproperties category = daemon
        \tjetsam thread limit = 32
        \tcpumon = default
        \tsanitizer flags = 0x0
        
        \tproperties = inferred program
        }
        """

    /// `launchctl print gui/501/dev.vibeswitcher.node` of the user's installed node job on this Mac (macOS 27.2,
    /// Darwin 27.2.0; build A″ 7e332cb4, running, 2026-12-01 22:5x), captured byte for byte: only the account's home is
    /// `{HOME}`. Its line 74, `job state = running`, is one the grammar didn't know, and start refused the job for it.
    static let usersNodeJob20261201 = """
        gui/501/dev.vibeswitcher.node = {
        \tactive count = 1
        \tpath = {HOME}/Library/LaunchAgents/dev.vibeswitcher.node.plist
        \ttype = LaunchAgent
        \tstate = running
        
        \tprogram = {HOME}/.vibeswitcher/v2/builds/7e332cb47c76c24a142d09830fe4ae1ccb8b0224/bin/vibeswitcher-host
        \targuments = {
        \t\t{HOME}/.vibeswitcher/v2/builds/7e332cb47c76c24a142d09830fe4ae1ccb8b0224/bin/vibeswitcher-host
        \t\t--node
        \t\t--node-root
        \t\t{HOME}/.vibeswitcher/v2/builds/7e332cb47c76c24a142d09830fe4ae1ccb8b0224
        \t\t--server
        \t\t{HOME}/.vibeswitcher/v2/builds/7e332cb47c76c24a142d09830fe4ae1ccb8b0224/bin/vibeswitcher-server
        \t}
        
        \tstdout path = /dev/null
        \tstderr path = {HOME}/.vibeswitcher/v2/node/node.log
        \tinherited environment = {
        \t\tSSH_AUTH_SOCK => /var/run/com.apple.launchd.Ncbt2w7v91/Listeners
        \t}
        
        \tdefault environment = {
        \t\tPATH => /usr/bin:/bin:/usr/sbin:/sbin
        \t}
        
        \tenvironment = {
        \t\tOSLogRateLimit => 64
        \t\tSWIFT_BACKTRACE => enable=no
        \t\tXPC_SERVICE_NAME => dev.vibeswitcher.node
        \t}
        
        \tdomain = gui/501 [100021]
        \tasid = 100021
        \tminimum runtime = 10
        \texit timeout = 5
        \truns = 1
        \tpid = 91556
        \timmediate reason = non-ipc demand
        \tforks = 1
        \texecs = 1
        \tinitialized = 1
        \ttrampolined = 1
        \tstarted suspended = 0
        \tproxy started suspended = 0
        \tchecked allocations = 0 (queried = 1)
        \tchecked allocations reason = no host
        \tchecked allocations flags = 0x0
        \tlast exit code = (never exited)
        
        \tresource coalition = {
        \t\tID = 7861
        \t\ttype = resource
        \t\tstate = active
        \t\tactive count = 1
        \t\tname = dev.vibeswitcher.node
        \t}
        
        \tjetsam coalition = {
        \t\tID = 7862
        \t\ttype = jetsam
        \t\tstate = active
        \t\tactive count = 1
        \t\tname = dev.vibeswitcher.node
        \t}
        
        \tspawn type = interactive (4)
        \tjetsam priority = 40
        \tjetsam memory limit (active) = (unlimited)
        \tjetsam memory limit (inactive) = (unlimited)
        \tjetsamproperties category = daemon
        \tjetsam thread limit = 32
        \tcpumon = default
        \tjob state = running
        \tsanitizer flags = 0x0
        
        \tproperties = inferred program
        }
        """

    /// `launchctl print gui/501/dev.vibeswitcher.node` of the user's node job as launchd loaded it at a login (2026-12-03,
    /// macOS 27.2, build db80dbe3 installed, the node stopped before the login; the plist's `RunAtLoad` false, so launchd
    /// loaded it and never ran it: the runbook's 5.4). Reconstructed, not captured (the job was booted out before a capture):
    /// the lead's read facts of 18:50 that day (the path, `type = LaunchAgent`, `state = not running`, `job state =
    /// uninitialized`, the installed build's program and arguments, line 44 `jetsamproperties category = daemon`, line 50
    /// `properties = inferred program | needs LWCR update | managed LWCR`) laid on the shape of the 2026-12-01 capture and
    /// of the same login's running print after start (77 lines, captured: its inherited environment, domain and asid, no
    /// coalition blocks while nothing runs, as `loaded`). Inferred: `active count = 0`, `runs = 0`, `last exit code =
    /// (never exited)`, and `job state = uninitialized` between `cpumon` and `sanitizer flags` (where 2026-12-01 printed
    /// `job state = running`), which puts `jetsamproperties` on line 44 and `properties` on line 50 as read. Start refused
    /// it at line 50 ("properties").
    static let usersNodeJobAfterLogin20261203 = """
        gui/501/dev.vibeswitcher.node = {
        \tactive count = 0
        \tpath = {HOME}/Library/LaunchAgents/dev.vibeswitcher.node.plist
        \ttype = LaunchAgent
        \tstate = not running
        
        \tprogram = {HOME}/.vibeswitcher/v2/builds/db80dbe3ee420d46edc5b8450edc0712bda2fe56/bin/vibeswitcher-host
        \targuments = {
        \t\t{HOME}/.vibeswitcher/v2/builds/db80dbe3ee420d46edc5b8450edc0712bda2fe56/bin/vibeswitcher-host
        \t\t--node
        \t\t--node-root
        \t\t{HOME}/.vibeswitcher/v2/builds/db80dbe3ee420d46edc5b8450edc0712bda2fe56
        \t\t--server
        \t\t{HOME}/.vibeswitcher/v2/builds/db80dbe3ee420d46edc5b8450edc0712bda2fe56/bin/vibeswitcher-server
        \t}
        
        \tstdout path = /dev/null
        \tstderr path = {HOME}/.vibeswitcher/v2/node/node.log
        \tinherited environment = {
        \t\tSSH_AUTH_SOCK => /var/run/com.apple.launchd.05goQFLack/Listeners
        \t}
        
        \tdefault environment = {
        \t\tPATH => /usr/bin:/bin:/usr/sbin:/sbin
        \t}
        
        \tenvironment = {
        \t\tOSLogRateLimit => 64
        \t\tSWIFT_BACKTRACE => enable=no
        \t\tXPC_SERVICE_NAME => dev.vibeswitcher.node
        \t}
        
        \tdomain = gui/501 [100022]
        \tasid = 100022
        \tminimum runtime = 10
        \texit timeout = 5
        \truns = 0
        \tlast exit code = (never exited)
        
        \tspawn type = interactive (4)
        \tjetsam priority = 40
        \tjetsam memory limit (active) = (unlimited)
        \tjetsam memory limit (inactive) = (unlimited)
        \tjetsamproperties category = daemon
        \tjetsam thread limit = 32
        \tcpumon = default
        \tjob state = uninitialized
        \tsanitizer flags = 0x0
        
        \tproperties = inferred program | needs LWCR update | managed LWCR
        }
        """

    /// `launchctl print gui/501/dev.vibeswitcher.node` of the user's node job as launchd loaded it at a login from
    /// `start --at-login`'s plist and ran it (2026-12-10, macOS 27.2, build af00cf5c installed; start and status refused it
    /// at line 33, `LWCR = {`). Made by `scripts/mac-measure/lwcr-fixture.sh` from this Mac's print of the same job as start
    /// bootstrapped it (captured 2026-12-10, running). What a login adds wasn't captured on the node (the user booted the
    /// job out first): the `LWCR` block before `domain` (line 33, as the refusal read) and `managed LWCR | has LWCR` are in
    /// the shape launchd printed for three other agents it loaded at a login that day, with the node's own values (its
    /// host's signing identifier) and placeholder numbers.
    static let usersNodeJobAfterLogin20261210 = """
        gui/501/dev.vibeswitcher.node = {
        \tactive count = 1
        \tpath = {HOME}/Library/LaunchAgents/dev.vibeswitcher.node.plist
        \ttype = LaunchAgent
        \tstate = running
        
        \tprogram = {HOME}/.vibeswitcher/v2/builds/af00cf5c07c09b0d0f8ba6809271fbd6ca02a39f/bin/vibeswitcher-host
        \targuments = {
        \t\t{HOME}/.vibeswitcher/v2/builds/af00cf5c07c09b0d0f8ba6809271fbd6ca02a39f/bin/vibeswitcher-host
        \t\t--node
        \t\t--node-root
        \t\t{HOME}/.vibeswitcher/v2/builds/af00cf5c07c09b0d0f8ba6809271fbd6ca02a39f
        \t\t--server
        \t\t{HOME}/.vibeswitcher/v2/builds/af00cf5c07c09b0d0f8ba6809271fbd6ca02a39f/bin/vibeswitcher-server
        \t}
        
        \tstdout path = /dev/null
        \tstderr path = {HOME}/.vibeswitcher/v2/node/node.log
        \tinherited environment = {
        \t\tSSH_AUTH_SOCK => /var/run/com.apple.launchd.XXXXXXXXXX/Listeners
        \t}
        
        \tdefault environment = {
        \t\tPATH => /usr/bin:/bin:/usr/sbin:/sbin
        \t}
        
        \tenvironment = {
        \t\tOSLogRateLimit => 64
        \t\tSWIFT_BACKTRACE => enable=no
        \t\tXPC_SERVICE_NAME => dev.vibeswitcher.node
        \t}
        
        \tLWCR = {
        \t\t"reqs" => {
        \t\t\t"signing-identifier" => "vibeswitcher-host-55554944f8b3ce1b7566303d8392fa1a13beab4b"
        \t\t\t"validation-category" => 0
        \t\t}
        \t\t"vers" => 1
        \t\t"comp" => 1
        \t\t"ccat" => 0
        \t}
        
        \tdomain = gui/501 [100020]
        \tasid = 100020
        \tminimum runtime = 10
        \texit timeout = 5
        \truns = 1
        \tpid = 6141
        \timmediate reason = speculative
        \tforks = 8
        \texecs = 1
        \tinitialized = 1
        \ttrampolined = 1
        \tstarted suspended = 0
        \tproxy started suspended = 0
        \tchecked allocations = 0 (queried = 1)
        \tchecked allocations reason = no host
        \tchecked allocations flags = 0x0
        \tlast exit code = (never exited)
        
        \tresource coalition = {
        \t\tID = 1827
        \t\ttype = resource
        \t\tstate = active
        \t\tactive count = 1
        \t\tname = dev.vibeswitcher.node
        \t}
        
        \tjetsam coalition = {
        \t\tID = 1828
        \t\ttype = jetsam
        \t\tstate = active
        \t\tactive count = 1
        \t\tname = dev.vibeswitcher.node
        \t}
        
        \tspawn type = interactive (4)
        \tjetsam priority = 40
        \tjetsam memory limit (active) = (unlimited)
        \tjetsam memory limit (inactive) = (unlimited)
        \tjetsamproperties category = daemon
        \tjetsam thread limit = 32
        \tcpumon = default
        \tsanitizer flags = 0x0
        
        \tproperties = runatload | inferred program | managed LWCR | has LWCR
        }
        """
}
