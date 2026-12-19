import Darwin
import Foundation
import Security

@_silgen_name("bootstrap_look_up") func bootstrap_look_up(_ bp: mach_port_t, _ name: UnsafePointer<CChar>, _ sp: UnsafeMutablePointer<mach_port_t>) -> kern_return_t
@_silgen_name("fileport_makefd") func fileport_makefd(_ port: mach_port_t) -> Int32

var bp: mach_port_t = 0
var ports: mach_port_array_t? = nil
var count: mach_msg_type_number_t = 0
let lk = mach_ports_lookup(mach_task_self_, &ports, &count)
bp = ports![0]
mach_ports_register(mach_task_self_, nil, 0)
FileHandle.standardError.write("child: registered lookup 0x\(String(lk, radix: 16)) count \(count)\n".data(using: .utf8)!)
var reply: mach_port_t = 0
mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &reply)
var out = [UInt8](repeating: 0, count: 40)
out.withUnsafeMutableBytes { raw in
    var h = mach_msg_header_t()
    h.msgh_bits = UInt32(MACH_MSG_TYPE_COPY_SEND) | (UInt32(MACH_MSG_TYPE_MAKE_SEND_ONCE) << 8)
    h.msgh_size = 40
    h.msgh_remote_port = bp
    h.msgh_local_port = reply
    h.msgh_id = 0x76737072
    raw.storeBytes(of: h, as: mach_msg_header_t.self)
    let r = mach_msg(raw.baseAddress!.assumingMemoryBound(to: mach_msg_header_t.self), MACH_SEND_MSG | MACH_SEND_TIMEOUT, 40, 0, 0, 2000, 0)
    FileHandle.standardError.write("child: proof sent 0x\(String(r, radix: 16))\n".data(using: .utf8)!)
}
var inbox = [UInt8](repeating: 0, count: 1024)
var realPort: mach_port_t = 0
var fd: Int32 = -1
inbox.withUnsafeMutableBytes { raw in
    let h = raw.baseAddress!.assumingMemoryBound(to: mach_msg_header_t.self)
    let r = mach_msg(h, MACH_RCV_MSG | MACH_RCV_TIMEOUT | (3 << 24), 0, 1024, reply, 5000, 0)
    FileHandle.standardError.write("child: handout received 0x\(String(r, radix: 16)) size \(h.pointee.msgh_size)\n".data(using: .utf8)!)
    // header 24, body 4, descriptors 12 each
    let d0 = raw.load(fromByteOffset: 28, as: mach_msg_port_descriptor_t.self)
    let d1 = raw.load(fromByteOffset: 40, as: mach_msg_port_descriptor_t.self)
    realPort = d0.name
    fd = fileport_makefd(d1.name)
}
let set: kern_return_t = 0
var line = "set back: 0x\(String(set, radix: 16)); "
if let pw = getpwuid(getuid()) { line += "getpwuid \(String(cString: pw.pointee.pw_name)); " } else { line += "getpwuid nil; " }
var me: SecCode?
let s1 = SecCodeCopySelf([], &me)
var info: CFDictionary?
let s2 = me.map { SecCodeCopySigningInformation(unsafeBitCast($0, to: SecStaticCode.self), SecCSFlags(rawValue: numericCast(kSecCSDynamicInformation)), &info) } ?? -1
line += "SecCodeCopySelf \(s1) signing info \(s2); "
var svc: mach_port_t = 0
let l = bootstrap_look_up(bootstrap_port, "com.apple.system.notification_center", &svc)
line += "bootstrap_look_up notifyd 0x\(String(l, radix: 16)); "
let home = FileManager.default.homeDirectoryForCurrentUser.path
line += "home \(home.isEmpty ? "none" : "ok"); "
let host = ProcessInfo.processInfo.hostName
line += "hostName \(host.isEmpty ? "none" : "ok")\n"
_ = line.withCString { write(fd, $0, strlen($0)) }
close(fd)
exit(0)
