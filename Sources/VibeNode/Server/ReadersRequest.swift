import Foundation
import VibeCore

// MARK: readers.state, readers.close

extension Requests {
    /// `readers.state` (This node › Reading from your devices, the seamless design's slice 6): whether the user's other
    /// devices read this node's page, why not when they don't, who reads and who is closed, with the one line to run
    /// where a change is root's (`Readers.state`). A read of the user's own (`webRead`: the terminal, or the node's own
    /// page whose token reads; the tailnet's screen refuses it, `Principal.loopbackKinds`; never a session's process, never
    /// a serve reader). The seam is asked off `queue` (a socket's round trip); nothing is recorded: it changes nothing.
    func readersState(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        if case .failure(let failure) = request.typedArgs(WireKinds.ReadersState.Args.self) { return reply(.init(re: request.id, error: failure)) }
        let (gate, source, queue) = (readersGate, readers, self.queue)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Readers.state(gate: gate, source: source)
            queue.async { reply(.init(re: request.id, typed: result)) }
        }
    }

    /// `readers.close` with `device` (a stable id: Stop reading from this device) or `all` true (Turn off): asked of the
    /// seam, at once (`Readers.close`). The user's voice, recorded; from the node's own acting page or the terminal.
    /// Closing again leaves things as one closing does, so a retry begun with no outcome is done again.
    func readersClose(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        let args: WireKinds.ReadersClose.Args
        switch request.typedArgs(WireKinds.ReadersClose.Args.self) {
        case .failure(let failure): return reply(.init(re: request.id, error: failure))
        case .success(let typed): args = typed
        }
        let (gate, source, queue, note) = (readersGate, readers, self.queue, self.note)
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Readers.close(args, gate: gate, source: source)
            queue.async {
                switch outcome {
                case .failure(let failure): reply(.init(re: request.id, error: failure))
                case .success(let result):
                    note("readers.close: \(result.device.map { "device \($0)" } ?? "all reads") closed")
                    reply(.init(re: request.id, typed: result))
                }
            }
        }
    }
}
