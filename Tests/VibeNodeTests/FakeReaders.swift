import Foundation
@testable import VibeNode

/// The endpoint's stand-in behind `ReadersSource` (This node › Reading from your devices): the state a test gives it,
/// and every closing it was asked, in order (`nil`: all of them, Turn off).
final class FakeReaders: ReadersSource, @unchecked Sendable {
    private let lock = NSLock()
    private var now: ReadersState
    private var asked: [String?] = []
    private var refusal: ReadersRefusal?
    private var reads = 0

    init(_ state: ReadersState = ReadersState(reads: .on)) { now = state }

    /// What `state()` answers.
    var answer: ReadersState {
        get { lock.withLock { now } }
        set { lock.withLock { now = newValue } }
    }
    /// What `close` answers (nil: closed).
    var refuses: ReadersRefusal? {
        get { lock.withLock { refusal } }
        set { lock.withLock { refusal = newValue } }
    }
    /// The closings asked, in order.
    var closings: [String?] { lock.withLock { asked } }
    /// How many times the state was read.
    var stateReads: Int { lock.withLock { reads } }

    func state() -> ReadersState { lock.withLock { reads += 1; return now } }

    func close(device: String?) -> ReadersRefusal? {
        lock.withLock {
            asked.append(device)
            guard refusal == nil else { return refusal }
            // As the endpoint does: a closed device stops reading and is listed closed; Turn off closes every reader.
            if let device {
                let gone = now.reading.first { $0.id == device }
                now.reading.removeAll { $0.id == device }
                if !now.closed.contains(where: { $0.id == device }) { now.closed.append(gone ?? .init(id: device, name: nil, system: nil)) }
            } else {
                now.reads = .off
                now.reading = []
            }
            return nil
        }
    }
}
