import Foundation

extension BranchRun {
    /// Tests of the merge entry point supply Linux probe results without changing the host.
    @TaskLocal static var linuxTestProbe: Platform.Sandbox.Facts?

    /// Installed by the Linux test target at bundle load for its synthetic commands in processes without a launcher.
    /// The tool server always uses its registered launcher. No production caller supplies this dependency.
    nonisolated(unsafe) static var unlaunchedFixture: (@Sendable ([String]) -> [String])?

    /// The kernel probe's own reason, followed by the action for that reason. An undiagnosed denial
    /// gives the exact diagnostic to run under the node account.
    public static func probeRefusal(_ why: String) -> String {
        let action: String
        if why.contains("user.max_user_namespaces is 0") {
            action = "Enable user namespaces on the node: sudo sysctl -w user.max_user_namespaces=1024. Then restart the node."
        } else if why.hasPrefix("AppArmor refuses unprivileged user namespaces") {
            action = "If the administrator permits unprivileged user namespaces machine-wide: sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0. Then restart the node."
        } else if why == "no /usr/bin/unshare to try the namespaces with" {
            action = "Install util-linux on the node (on Ubuntu: sudo apt-get install --reinstall util-linux). Then restart the node."
        } else {
            action = "Check as the node account: /usr/bin/unshare --user --map-current-user --mount --pid --ipc --uts --cgroup --net --fork /bin/true"
        }
        return "\(why). \(action)"
    }
}
