#if canImport(Darwin)
import Foundation
import notify

// <servers/bootstrap.h> is outside Swift's Darwin module. Both functions use the caller's bootstrap namespace.
@_silgen_name("bootstrap_register") private func recordRegister(_ bootstrap: UInt32, _ name: UnsafePointer<CChar>, _ port: UInt32) -> Int32
@_silgen_name("bootstrap_look_up") private func recordLookup(_ bootstrap: UInt32, _ name: UnsafePointer<CChar>, _ port: UnsafeMutablePointer<UInt32>) -> Int32

extension Platform.RecordPort {
    private typealias Mach = Platform.ChildProof.System
    private static let replyID: Int32 = 0x7673726b
    private static let size = MemoryLayout<mach_msg_header_t>.size + 64

    private final class Lifetime: Platform.Cancellable, @unchecked Sendable {
        let lock = NSLock()
        var close: (() -> Void)?
        init(_ close: @escaping () -> Void) { self.close = close }
        var isCancelled: Bool { lock.withLock { close == nil } }
        func cancel() { lock.withLock { close?(); close = nil } }
        deinit { cancel() }
    }

    static func watchPublication(_ wake: DispatchSemaphore) -> (any Platform.Cancellable)? {
        var token: Int32 = 0
        guard notify_register_dispatch(Route.start.name, &token, .global(qos: .utility), { _ in wake.signal() }) == 0 else { return nil }
        return Lifetime { notify_cancel(token) }
    }

    static func serve(_ route: Route, _ release: @escaping Release) -> (any Platform.Cancellable)? {
        guard let port = Platform.ChildProof.Port.make() else { return nil }
        let registered = route.name.withCString { recordRegister(bootstrap_port, $0, port.name) }
        guard registered == KERN_SUCCESS else { port.destroy(); return nil }
        let serving = listen(on: port, release: release)
        if route == .start { notify_post(route.name) }
        return serving
    }

    /// Owns the supplied receive port. An anonymous port exercises the same messages in a test.
    static func listen(on port: Platform.ChildProof.Port, release: @escaping Release) -> any Platform.Cancellable {
        let queue = DispatchQueue(label: "dev.vibeswitcher.node.record.offer")
        let source = DispatchSource.makeMachReceiveSource(port: port.name, queue: queue)
        source.setEventHandler {
            guard case .proof(let proof) = Mach.receiveProof(on: port.name) else { return }
            guard proof.role == .nodeRecord, let use = proof.binding.first,
                  let bytes = release(use, proof.token), bytes.count == 32 else { proof.reply.discard(); return }
            // Both the key and the challenge are inline in this CLI-authored message.
            var buffer = [UInt8](repeating: 0, count: size)
            let sent = buffer.withUnsafeMutableBytes { raw in
                let header = raw.baseAddress!.assumingMemoryBound(to: mach_msg_header_t.self)
                header.pointee.msgh_bits = Mach.moveSendOnce
                header.pointee.msgh_remote_port = proof.reply.name
                header.pointee.msgh_size = UInt32(size)
                header.pointee.msgh_id = replyID
                raw[Mach.headerSize..<size].copyBytes(from: proof.binding + bytes)
                return mach_msg(header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, UInt32(size), 0, 0, 1000, 0)
            }
            if sent != KERN_SUCCESS, Mach.sendLeftRemotePort(sent) { proof.reply.discard() }
        }
        source.setCancelHandler { port.destroy() }
        source.resume()
        return Lifetime { queue.sync { source.cancel() } }
    }

    static func exchange(_ binding: Data, route: Route) -> Packet? {
        guard binding.count == 32 else { return nil }
        var service = mach_port_t(MACH_PORT_NULL)
        guard route.name.withCString({ recordLookup(bootstrap_port, $0, &service) }) == KERN_SUCCESS else { return nil }
        return exchange(binding, service: service)
    }

    /// Consumes one send right to the service.
    static func exchange(_ binding: Data, service: UInt32) -> Packet? {
        guard binding.count == 32 else { Mach.release(service); return nil }
        var reply = mach_port_t(MACH_PORT_NULL)
        guard mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &reply) == KERN_SUCCESS else {
            Mach.release(service)
            return nil
        }
        defer { mach_port_mod_refs(mach_task_self_, reply, MACH_PORT_RIGHT_RECEIVE, -1) }
        guard Mach.sendProof(role: .nodeRecord, to: service, binding: binding, reply: reply) == KERN_SUCCESS else { return nil }
        var inbox = [UInt8](repeating: 0, count: Mach.room)
        return inbox.withUnsafeMutableBytes { raw -> Packet? in
            let header = raw.baseAddress!.assumingMemoryBound(to: mach_msg_header_t.self)
            guard mach_msg(header, MACH_RCV_MSG | MACH_RCV_TIMEOUT | Mach.auditTrailer, 0, UInt32(Mach.room), reply, 10_000, 0) == KERN_SUCCESS else { return nil }
            let h = header.pointee
            guard h.msgh_size == size, h.msgh_bits & (Mach.complexBit | 0x00ff001f) == 0,
                  h.msgh_id == replyID, h.msgh_remote_port == 0, h.msgh_voucher_port == 0,
                  raw[Mach.headerSize..<(Mach.headerSize + 32)].elementsEqual(binding) else { mach_msg_destroy(header); return nil }
            let trailer = raw.load(fromByteOffset: size, as: mach_msg_audit_trailer_t.self)
            guard trailer.msgh_trailer_size >= MemoryLayout<mach_msg_audit_trailer_t>.size else { return nil }
            return Packet(bytes: Data(raw[(size-32)..<size]), sender: trailer.msgh_audit)
        }
    }
}
#endif
