#if canImport(Darwin)
import Foundation

// The Mac's calls for `Platform.ChildProof` (ChildProof.swift). Messages are built and read in raw buffers at the C
// structs' offsets (a Swift struct's layout isn't C's), and every message refused is destroyed (`mach_msg_destroy`), so
// no right it carried stays in this task.

/// xnu's `csops_audittoken(2)`: the kernel's record of the process an audit token names, refused (`ESRCH`) once that
/// pid's pidversion isn't the token's. Not in the SDK's public headers; libsystem_kernel exports it (K-M16 here, (d3)).
@_silgen_name("csops_audittoken")
private func vibeCsopsAuditToken(_ pid: pid_t, _ ops: UInt32, _ addr: UnsafeMutableRawPointer?, _ size: Int,
                                 _ token: UnsafeMutablePointer<audit_token_t>) -> Int32
/// <sys/fileport.h>'s two calls: a descriptor as a Mach send right, and back.
@_silgen_name("fileport_makeport") private func vibeFileportMakePort(_ fd: Int32, _ port: UnsafeMutablePointer<mach_port_t>) -> Int32
@_silgen_name("fileport_makefd") private func vibeFileportMakeFD(_ port: mach_port_t) -> Int32

extension Platform.ChildProof {
    enum System {
        static let isAvailable = true

        // xnu's message bits and types (<mach/message.h>), spelled out: their macros don't import.
        static let complexBit: UInt32 = 0x8000_0000
        static let moveReceive: UInt32 = 16
        static let moveSend: UInt32 = 17
        static let moveSendOnce: UInt32 = 18
        static let copySend: UInt32 = 19
        static let makeSendOnce: UInt32 = 21
        static let portDescriptor: UInt8 = 0
        /// `MACH_RCV_TRAILER_TYPE(MACH_MSG_TRAILER_FORMAT_0) | MACH_RCV_TRAILER_ELEMENTS(MACH_RCV_TRAILER_AUDIT)`.
        static let auditTrailer: Int32 = 3 << 24

        static let headerSize = MemoryLayout<mach_msg_header_t>.size
        static let bodySize = MemoryLayout<mach_msg_body_t>.size
        static let descriptorSize = MemoryLayout<mach_msg_port_descriptor_t>.size
        /// The proof's size: a header and 48 bytes (16, then its binding's 32); the handout's: a header, a body, one
        /// port descriptor, 16 bytes.
        static var proofSize: Int { headerSize + 48 }
        static var handoutSize: Int { headerSize + bodySize + descriptorSize + 16 }
        /// Room to receive either with its audit trailer; a larger message is destroyed by the kernel (no
        /// `MACH_RCV_LARGE`) and read as of another form.
        static let room = 512

        static func code(of token: audit_token_t) -> Platform.ChildProof.Code? {
            var token = token
            var cdhash = [UInt8](repeating: 0, count: 20)
            var status: UInt32 = 0
            let pid = token.pid
            guard vibeCsopsAuditToken(pid, 5 /* CS_OPS_CDHASH */, &cdhash, cdhash.count, &token) == 0,
                  vibeCsopsAuditToken(pid, 0 /* CS_OPS_STATUS */, &status, MemoryLayout<UInt32>.size, &token) == 0,
                  cdhash.contains(where: { $0 != 0 }) else { return nil }
            return Platform.ChildProof.Code(cdhash: Data(cdhash), status: status)
        }

        static func makePort() -> UInt32? {
            var port = mach_port_t(MACH_PORT_NULL)
            guard mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &port) == KERN_SUCCESS else { return nil }
            guard mach_port_insert_right(mach_task_self_, port, port, mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND)) == KERN_SUCCESS else {
                mach_port_mod_refs(mach_task_self_, port, MACH_PORT_RIGHT_RECEIVE, -1)
                return nil
            }
            return port
        }

        /// Its receive right, and the send right `makePort` made (whatever of it this task still holds), let go.
        static func destroy(_ port: UInt32) {
            // The send right first: once the receive right goes, a send right left is a dead name `releaseSend` skips.
            releaseSend(port)
            mach_port_mod_refs(mach_task_self_, port, MACH_PORT_RIGHT_RECEIVE, -1)
        }

        /// This task's send right (or rights) under `port`'s name let go, when it holds one.
        static func releaseSend(_ port: UInt32) {
            var type = mach_port_type_t(0)
            guard mach_port_type(mach_task_self_, port, &type) == KERN_SUCCESS else { return }
            if type & mach_port_type_t(1 << 16) /* MACH_PORT_TYPE_SEND */ != 0 {
                var references = mach_port_urefs_t(0)
                if mach_port_get_refs(mach_task_self_, port, MACH_PORT_RIGHT_SEND, &references) == KERN_SUCCESS, references > 0 {
                    mach_port_mod_refs(mach_task_self_, port, MACH_PORT_RIGHT_SEND, -mach_port_delta_t(references))
                }
            }
        }

        /// A send-once right let go unused (`mach_port_deallocate` on it sends the port's owner a send-once notification
        /// of nothing: the proof's sender reads it as of another form).
        static func release(_ name: UInt32) {
            mach_port_deallocate(mach_task_self_, name)
        }

        /// The first message on `port`, read once a receive source says one is there, or the limit: `done` once, on
        /// `queue`; the port destroyed with the source either way.
        final class Wait: Platform.Cancellable, @unchecked Sendable {
            private let lock = NSLock()
            private var over = false
            private var cancelled = false
            private var source: DispatchSourceMachReceive?
            private var timer: DispatchSourceTimer?

            var isCancelled: Bool { lock.withLock { cancelled } }

            func cancel() {
                lock.withLock { cancelled = true }
                finish()
            }

            /// Once: true the first time, after which nothing more is told.
            fileprivate func end() -> Bool {
                lock.withLock {
                    guard !over else { return false }
                    over = true
                    return !cancelled
                }
            }

            fileprivate func finish() {
                let (source, timer) = lock.withLock { () -> (DispatchSourceMachReceive?, DispatchSourceTimer?) in
                    defer { self.source = nil; self.timer = nil }
                    return (self.source, self.timer)
                }
                timer?.cancel()
                source?.cancel()
            }

            fileprivate func set(_ source: DispatchSourceMachReceive, _ timer: DispatchSourceTimer) {
                lock.withLock {
                    self.source = source
                    self.timer = timer
                }
            }
        }

        static func awaitProof(on port: UInt32, queue: DispatchQueue, limit: TimeInterval,
                               _ done: @escaping @Sendable (Platform.ChildProof.Received) -> Void) -> any Platform.Cancellable {
            let wait = Wait()
            let source = DispatchSource.makeMachReceiveSource(port: port, queue: queue)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            // The receive right goes with the source (dispatch reads the port until its cancel handler has run).
            source.setCancelHandler { destroy(port) }
            // The handlers hold the wait (and so the sources) until it ends: `finish` cancels both, which lets go of them.
            source.setEventHandler {
                guard wait.end() else { return }
                let received = receiveProof(on: port)
                wait.finish()
                done(received)
            }
            timer.setEventHandler {
                guard wait.end() else { return }
                wait.finish()
                done(.timedOut)
            }
            timer.schedule(deadline: .now() + max(0, limit))
            wait.set(source, timer)
            source.resume()
            timer.resume()
            // Kept alive by the sources' handlers until either fires or the wait is cancelled.
            return WaitHolder(wait, source, timer)
        }

        /// What `awaitProof` returns: the wait, holding its sources so that letting go of it doesn't end them early.
        final class WaitHolder: Platform.Cancellable, @unchecked Sendable {
            let wait: Wait
            let source: DispatchSourceMachReceive
            let timer: DispatchSourceTimer
            init(_ wait: Wait, _ source: DispatchSourceMachReceive, _ timer: DispatchSourceTimer) {
                self.wait = wait
                self.source = source
                self.timer = timer
            }
            func cancel() { wait.cancel() }
            var isCancelled: Bool { wait.isCancelled }
        }

        /// One message off `port`, without waiting, judged for a proof's exact form; anything else destroyed.
        static func receiveProof(on port: UInt32) -> Platform.ChildProof.Received {
            var buffer = [UInt8](repeating: 0, count: room)
            return buffer.withUnsafeMutableBytes { raw -> Platform.ChildProof.Received in
                let header = raw.baseAddress!.assumingMemoryBound(to: mach_msg_header_t.self)
                let got = mach_msg(header, MACH_RCV_MSG | MACH_RCV_TIMEOUT | auditTrailer, 0, mach_msg_size_t(room), port, 0, mach_port_t(MACH_PORT_NULL))
                if got == MACH_RCV_TIMED_OUT { return .failed("no message was there") }
                if got == MACH_RCV_TOO_LARGE { return .otherForm("a message larger than a proof (destroyed)") }
                guard got == KERN_SUCCESS else { return .failed("its read failed (0x\(String(got, radix: 16)))") }
                let bits = header.pointee.msgh_bits
                let size = Int(header.pointee.msgh_size)
                let refuse = { (why: String) -> Platform.ChildProof.Received in
                    mach_msg_destroy(header)
                    return .otherForm(why)
                }
                guard size == proofSize, bits & complexBit == 0 else { return refuse("not a proof's size and form (\(size) bytes)") }
                guard bits & 0x1f == moveSendOnce, header.pointee.msgh_remote_port != mach_port_t(MACH_PORT_NULL) else {
                    return refuse("no send-once reply right")
                }
                guard (bits >> 16) & 0x1f == 0, header.pointee.msgh_voucher_port == mach_port_t(MACH_PORT_NULL) else { return refuse("a voucher") }
                guard header.pointee.msgh_id == Platform.ChildProof.proofID else { return refuse("another message (id 0x\(String(header.pointee.msgh_id, radix: 16)))") }
                let body = Array(UnsafeRawBufferPointer(rebasing: raw[headerSize..<(headerSize + 16)]))
                guard let role = Platform.ChildProof.role(of: body, prefix: Platform.ChildProof.proofPrefix) else { return refuse("not a proof's body") }
                let binding = Data(UnsafeRawBufferPointer(rebasing: raw[(headerSize + 16)..<(headerSize + 48)]))
                let trailer = raw.load(fromByteOffset: (size + 3) & ~3, as: mach_msg_audit_trailer_t.self)
                guard trailer.msgh_trailer_size >= UInt32(MemoryLayout<mach_msg_audit_trailer_t>.size) else { return refuse("no audit trailer") }
                return .proof(Platform.ChildProof.Proof(role: role, token: trailer.msgh_audit, binding: binding,
                                                        reply: Platform.ChildProof.Reply(name: header.pointee.msgh_remote_port)))
            }
        }

        /// Whether a failed `mach_msg` send returned before copying in `msgh_remote_port`, leaving a `MOVE_SEND_ONCE`
        /// right (or dead name) in this task. Post-copy-in errors (`MACH_SEND_TIMED_OUT`, `MACH_SEND_INTERRUPTED`) and
        /// body copy-in errors have already consumed and destroyed it in XNU.
        static func sendLeftRemotePort(_ result: kern_return_t) -> Bool {
            switch result {
            case MACH_SEND_INVALID_DEST, MACH_SEND_INVALID_DATA, MACH_SEND_MSG_TOO_SMALL,
                 MACH_SEND_NO_BUFFER, MACH_SEND_TOO_LARGE, MACH_SEND_INVALID_HEADER:
                return true
            default:
                return false
            }
        }

        static func handOut(_ fd: Int32, role: Platform.ChildProof.Role, to reply: UInt32) -> String? {
            var fileport = mach_port_t(MACH_PORT_NULL)
            guard vibeFileportMakePort(fd, &fileport) == 0, fileport != mach_port_t(MACH_PORT_NULL) else {
                release(reply)
                return "the descriptor couldn't be made a fileport (errno \(errno))"
            }
            defer { mach_port_deallocate(mach_task_self_, fileport) }
            var buffer = [UInt8](repeating: 0, count: handoutSize)
            let sent = buffer.withUnsafeMutableBytes { raw -> kern_return_t in
                var header = mach_msg_header_t()
                header.msgh_bits = moveSendOnce | complexBit
                header.msgh_size = mach_msg_size_t(handoutSize)
                header.msgh_remote_port = reply
                header.msgh_local_port = mach_port_t(MACH_PORT_NULL)
                header.msgh_id = Platform.ChildProof.handoutID
                raw.storeBytes(of: header, as: mach_msg_header_t.self)
                raw.storeBytes(of: mach_msg_body_t(msgh_descriptor_count: 1), toByteOffset: headerSize, as: mach_msg_body_t.self)
                var descriptor = mach_msg_port_descriptor_t()
                descriptor.name = fileport
                descriptor.disposition = mach_msg_type_name_t(copySend)
                descriptor.type = mach_msg_descriptor_type_t(portDescriptor)
                raw.storeBytes(of: descriptor, toByteOffset: headerSize + bodySize, as: mach_msg_port_descriptor_t.self)
                let body = Platform.ChildProof.body(Platform.ChildProof.handoutPrefix, role)
                for (offset, byte) in body.enumerated() { raw[headerSize + bodySize + descriptorSize + offset] = byte }
                return mach_msg(raw.baseAddress!.assumingMemoryBound(to: mach_msg_header_t.self), MACH_SEND_MSG | MACH_SEND_TIMEOUT,
                                mach_msg_size_t(handoutSize), 0, mach_port_t(MACH_PORT_NULL), 1_000, mach_port_t(MACH_PORT_NULL))
            }
            guard sent == KERN_SUCCESS else {
                if sendLeftRemotePort(sent) { release(reply) }
                return "the handout couldn't be sent (0x\(String(sent, radix: 16)))"
            }
            return nil
        }

        // MARK: The child's side

        static func takeHostPort() -> Result<UInt32, Platform.ChildProofRefused> {
            var ports: mach_port_array_t?
            var count = mach_msg_type_number_t(0)
            let looked = mach_ports_lookup(mach_task_self_, &ports, &count)
            let found = (0..<Int(count)).map { ports?[$0] ?? mach_port_t(MACH_PORT_NULL) }
            if let ports {
                vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: ports)), vm_size_t(Int(count) * MemoryLayout<mach_port_t>.size))
            }
            // Cleared first, whatever was found: nothing this process starts from here on holds them.
            let cleared = mach_ports_register(mach_task_self_, nil, 0)
            let valid = found.filter { $0 != mach_port_t(MACH_PORT_NULL) && $0 != ~mach_port_t(0) }
            guard looked == KERN_SUCCESS else { return .failure(.init("its registered ports can't be read (0x\(String(looked, radix: 16)))")) }
            guard cleared == KERN_SUCCESS else {
                valid.forEach { mach_port_deallocate(mach_task_self_, $0) }
                return .failure(.init("its registered ports can't be cleared (0x\(String(cleared, radix: 16)))"))
            }
            guard let first = found.first, valid.first == first else {
                valid.forEach { mach_port_deallocate(mach_task_self_, $0) }
                return .failure(.init("it was given no host port"))
            }
            guard valid.count == 1 else {
                valid.forEach { mach_port_deallocate(mach_task_self_, $0) }
                return .failure(.init("it was given \(valid.count) registered ports, not the host's alone"))
            }
            return .success(first)
        }

        static func holdsRegisteredPorts() -> Bool? {
            var ports: mach_port_array_t?
            var count = mach_msg_type_number_t(0)
            guard mach_ports_lookup(mach_task_self_, &ports, &count) == KERN_SUCCESS else { return nil }
            let found = (0..<Int(count)).map { ports?[$0] ?? mach_port_t(MACH_PORT_NULL) }
            if let ports {
                vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: ports)), vm_size_t(Int(count) * MemoryLayout<mach_port_t>.size))
            }
            let valid = found.filter { $0 != mach_port_t(MACH_PORT_NULL) && $0 != ~mach_port_t(0) }
            valid.forEach { mach_port_deallocate(mach_task_self_, $0) }
            return !valid.isEmpty
        }

        static func clearStartPorts() -> Platform.ChildProofRefused? {
            guard let found = holdsRegisteredPorts() else { return .init("its registered ports can't be read") }
            let cleared = mach_ports_register(mach_task_self_, nil, 0)
            guard cleared == KERN_SUCCESS else { return .init("its registered ports can't be cleared (0x\(String(cleared, radix: 16)))") }
            switch holdsRegisteredPorts() {
            case false?: return nil
            case true?: return .init("it still holds registered ports after clearing \(found ? "them" : "none")")
            case nil: return .init("its registered ports can't be read after the clear")
            }
        }

        static func sendProof(role: Platform.ChildProof.Role, to host: UInt32, binding: Data, reply: UInt32) -> kern_return_t {
            var out = [UInt8](repeating: 0, count: proofSize)
            let sent = out.withUnsafeMutableBytes { raw -> kern_return_t in
                var header = mach_msg_header_t()
                header.msgh_bits = copySend | (makeSendOnce << 8)
                header.msgh_size = mach_msg_size_t(proofSize)
                header.msgh_remote_port = host
                header.msgh_local_port = reply
                header.msgh_id = Platform.ChildProof.proofID
                raw.storeBytes(of: header, as: mach_msg_header_t.self)
                for (offset, byte) in (Platform.ChildProof.body(Platform.ChildProof.proofPrefix, role) + Array(binding)).enumerated() {
                    raw[headerSize + offset] = byte
                }
                return mach_msg(raw.baseAddress!.assumingMemoryBound(to: mach_msg_header_t.self), MACH_SEND_MSG | MACH_SEND_TIMEOUT,
                                mach_msg_size_t(proofSize), 0, mach_port_t(MACH_PORT_NULL), 1_000, mach_port_t(MACH_PORT_NULL))
            }
            // The host's port is used once: let go whatever came of the send.
            mach_port_deallocate(mach_task_self_, host)
            return sent
        }

        static func prove(role: Platform.ChildProof.Role, to host: UInt32, binding: Data,
                          limit: TimeInterval) -> Result<(token: Platform.PeerToken, fd: Int32), Platform.ChildProofRefused> {
            var reply = mach_port_t(MACH_PORT_NULL)
            guard mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &reply) == KERN_SUCCESS else {
                return .failure(.init("no port to be answered on"))
            }
            defer { mach_port_mod_refs(mach_task_self_, reply, MACH_PORT_RIGHT_RECEIVE, -1) }
            let sent = sendProof(role: role, to: host, binding: binding, reply: reply)
            guard sent == KERN_SUCCESS else { return .failure(.init("its proof couldn't be sent (0x\(String(sent, radix: 16)))")) }
            var inbox = [UInt8](repeating: 0, count: room)
            return inbox.withUnsafeMutableBytes { raw -> Result<(token: Platform.PeerToken, fd: Int32), Platform.ChildProofRefused> in
                let header = raw.baseAddress!.assumingMemoryBound(to: mach_msg_header_t.self)
                let milliseconds = mach_msg_timeout_t(min(max(0, limit * 1_000), Double(UInt32.max)))
                let got = mach_msg(header, MACH_RCV_MSG | MACH_RCV_TIMEOUT | auditTrailer, 0, mach_msg_size_t(room), reply, milliseconds,
                                   mach_port_t(MACH_PORT_NULL))
                if got == MACH_RCV_TIMED_OUT { return .failure(.init("no handout came within \(Int(limit)) s")) }
                guard got == KERN_SUCCESS else { return .failure(.init("its handout couldn't be read (0x\(String(got, radix: 16)))")) }
                let refuse = { (why: String) -> Result<(token: Platform.PeerToken, fd: Int32), Platform.ChildProofRefused> in
                    mach_msg_destroy(header)
                    return .failure(.init(why))
                }
                let bits = header.pointee.msgh_bits
                let size = Int(header.pointee.msgh_size)
                guard size == handoutSize, bits & complexBit != 0, header.pointee.msgh_id == Platform.ChildProof.handoutID else {
                    return refuse("what came isn't a handout (\(size) bytes, id 0x\(String(header.pointee.msgh_id, radix: 16)))")
                }
                guard raw.load(fromByteOffset: headerSize, as: mach_msg_body_t.self).msgh_descriptor_count == 1 else {
                    return refuse("a handout carrying other than one descriptor")
                }
                let descriptor = raw.load(fromByteOffset: headerSize + bodySize, as: mach_msg_port_descriptor_t.self)
                guard descriptor.type == mach_msg_descriptor_type_t(portDescriptor), descriptor.disposition == mach_msg_type_name_t(moveSend),
                      descriptor.name != mach_port_t(MACH_PORT_NULL) else { return refuse("a handout whose descriptor isn't a send right") }
                let body = Array(UnsafeRawBufferPointer(rebasing: raw[(headerSize + bodySize + descriptorSize)..<(headerSize + bodySize + descriptorSize + 16)]))
                guard Platform.ChildProof.role(of: body, prefix: Platform.ChildProof.handoutPrefix) == role else {
                    return refuse("a handout for another role")
                }
                let trailer = raw.load(fromByteOffset: (size + 3) & ~3, as: mach_msg_audit_trailer_t.self)
                guard trailer.msgh_trailer_size >= UInt32(MemoryLayout<mach_msg_audit_trailer_t>.size) else { return refuse("a handout with no audit trailer") }
                let fd = vibeFileportMakeFD(descriptor.name)
                mach_port_deallocate(mach_task_self_, descriptor.name)
                guard fd >= 0 else { return .failure(.init("its handout's descriptor couldn't be taken (errno \(errno))")) }
                _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
                return .success((trailer.msgh_audit, fd))
            }
        }

        static func rawEnvironment() -> [String]? {
            var entries: [String] = []
            var at = environ
            while let entry = at.pointee {
                guard let text = String(validatingUTF8: entry) else { return nil }
                entries.append(text)
                at += 1
            }
            return entries
        }

        static func clearExceptionPorts() -> Bool {
            // `EXC_MASK_ALL | EXC_MASK_CRASH | EXC_MASK_CORPSE_NOTIFY` (<mach/exception_types.h>: exceptions 1 to 13,
            // `EXC_MASK_MACHINE` none on this system), as K-M16's clear: its macro doesn't import.
            let every = (1...13).reduce(exception_mask_t(0)) { $0 | exception_mask_t(1 << $1) }
            let thread = mach_thread_self()
            defer { mach_port_deallocate(mach_task_self_, thread) }
            let task = task_set_exception_ports(mach_task_self_, every, mach_port_t(MACH_PORT_NULL), EXCEPTION_DEFAULT, THREAD_STATE_NONE)
            let main = thread_set_exception_ports(thread, every, mach_port_t(MACH_PORT_NULL), EXCEPTION_DEFAULT, THREAD_STATE_NONE)
            return task == KERN_SUCCESS && main == KERN_SUCCESS
        }
    }
}
#endif
