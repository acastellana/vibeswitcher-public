#if canImport(Darwin)
import Foundation

// The Mac's: a dispatch source on the process, as VibeHost's three watches made it (HostServer's on its owner,
// HostedSession's on its program, SessionParser's on its host).
extension Platform.ProcessExit {
    enum System {
        /// The Mac has no descriptor of a process: nothing is held, and nothing held runs.
        static func hold(_ pid: pid_t) -> Int32? { nil }
        static func stillRuns(_ held: Int32, pid: pid_t) -> Bool { false }

        static func watch(_ pid: pid_t, queue: DispatchQueue, _ ended: @escaping @Sendable () -> Void) -> Watch {
            let watch = Watch(ended)
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
            source.setEventHandler { [weak watch] in watch?.report() }
            watch.hold(source)
            source.resume()
            // Gone, zombie, or already exiting before the watch began: kqueue NOTE_EXIT may never fire.
            queue.async { [weak watch] in
                if hasEnded(pid) { watch?.report() }
            }
            return watch
        }

        /// Whether `pid` is no process any more, or one that has exited (zombie or exiting) and waits to be collected.
        static func hasEnded(_ pid: pid_t) -> Bool {
            if kill(pid, 0) != 0, errno == ESRCH { return true }
            switch Platform.Processes.brief(pid) {
            case .gone: return true
            case .brief(let brief): return brief.state == .zombie || brief.exiting
            case .unreadable: return false
            }
        }
    }
}
#endif
