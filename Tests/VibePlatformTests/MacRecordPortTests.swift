#if canImport(Darwin)
import Foundation
import Testing
@testable import VibePlatform

struct MacRecordPortTests {
    /// A real anonymous Mach exchange on this task. No launchd name is published and no key store is involved.
    @Test func theFixedHandoutArrivesWithItsAuthorsAuditTrailer() throws {
        let port = try #require(Platform.ChildProof.Port.make())
        let bytes = Data(repeating: 0x31, count: 32)
        let service = Platform.RecordPort.listen(on: port) { use, sender in
            guard use == 1, sender.pid == getpid(), Platform.RecordPort.sameUser(sender) else { return nil }
            return bytes
        }
        defer { service.cancel() }
        try #require(mach_port_mod_refs(mach_task_self_, port.name, MACH_PORT_RIGHT_SEND, 1) == KERN_SUCCESS)
        let response = try #require(Platform.RecordPort.exchange(Data(repeating: 1, count: 32), service: port.name))
        #expect(response.bytes == bytes)
        #expect(response.sender.pid == getpid())
        #expect(Platform.RecordPort.sameUser(response.sender))
        try #require(mach_port_mod_refs(mach_task_self_, port.name, MACH_PORT_RIGHT_SEND, 1) == KERN_SUCCESS)
        #expect(Platform.RecordPort.exchange(Data(repeating: 2, count: 32), service: port.name) == nil)
    }

    @Test func failedExchangeToDeadPortReturnsNilCleanly() throws {
        let port = try #require(Platform.ChildProof.Port.make())
        try #require(mach_port_mod_refs(mach_task_self_, port.name, MACH_PORT_RIGHT_SEND, 1) == KERN_SUCCESS)
        let deadName = port.name
        port.destroy()
        #expect(Platform.RecordPort.exchange(Data(repeating: 3, count: 32), service: deadName) == nil)
    }
}
#endif
