import Foundation
import VibeCore

/// Holds the authenticated inode throughout the life of the book. A checkpoint is published only
/// after its ciphertext is durable. An atomic extent change leaves the previous checkpoint intact
/// if a write is interrupted. Unmarked files use the original single ChaChaPoly box.
public final class MacRecordStorage {
    public let book: LeadVault.Book
    public let lock: FileHandle
    private let journal: Journal
    public var ready: Bool { journal.ready }

    public static func coldLock(_ path: String) throws -> FileHandle {
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw HostServer.Failure.lock(errno) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw HostServer.Failure.alreadyRunning }
        guard HostImages.nodeLockRefusal(fd, path) == nil else { throw HostServer.Failure.lock(EPERM) }
        return handle
    }

    /// The only entry for a cold checked launch. The key callback is unreachable until this host
    /// owns the canonical lock. A login can remain here indefinitely without serving a session.
    public static func coldStart(file: URL, lockPath: String, logPath: String?,
                                 receive: (MacRecordKey.Use) -> SymmetricKey?, wait: () throws -> Void,
                                 notice: (String) -> Void) throws -> (record: MacRecordStorage, key: SymmetricKey) {
        let held = try coldLock(lockPath)
        return try hold(wait: wait, notice: notice) {
            guard HostImages.nodeLockRefusal(held.fileDescriptor, lockPath) == nil else { throw HostServer.Failure.lock(EPERM) }
            var info = stat()
            let missing = lstat(file.path, &info) != 0 && errno == ENOENT
            if let key = receive(missing ? .create : .open) {
                do {
                    let record = try MacRecordStorage(file: file, key: key, create: missing, lock: held, lockPath: lockPath, logPath: logPath)
                    return (record, key)
                } catch {
                    notice("The saved record could not be opened. Restore it, or set it aside yourself and confirm creation with vibeswitcher start.")
                }
            }
            return nil
        }
    }

    private static func hold<T>(wait: () throws -> Void, notice: (String) -> Void,
                                attempt: () throws -> T?) rethrows -> T {
        notice("The node's record is locked. Run vibeswitcher start in Terminal.")
        while true {
            if let value = try attempt() { return value }
            try wait()
        }
    }

    /// The key at the replacement image's single record-key seam, before parcel adoption.
    public static func receiverKey(receive: (MacRecordKey.Use) -> SymmetricKey?, wait: () throws -> Void,
                                   notice: (String) -> Void) rethrows -> SymmetricKey? {
        if let key = receive(.receiver) { return key }
        let key: SymmetricKey = try hold(wait: wait, notice: notice) { receive(.resume) }
        return key
    }

    public init(file: URL, key: SymmetricKey, create: Bool, lock: FileHandle, lockPath: String, restored: Data? = nil,
                logPath: String? = nil) throws {
        guard HostImages.nodeLockRefusal(lock.fileDescriptor, lockPath) == nil else { throw CocoaError(.fileLocking) }
        self.lock = lock
        let directory = file.deletingLastPathComponent().path
        if create, mkdir(directory, 0o700) != 0, errno != EEXIST { throw CocoaError(.fileWriteNoPermission) }
        let dir = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        defer { Sys.close(dir) }
        let name = file.lastPathComponent
        let held: FileHandle
        if create {
            var atName = stat()
            guard restored == nil, fstatat(dir, name, &atName, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
                throw CocoaError(.fileWriteFileExists)
            }
            let initial = LeadVault.Book(restoring: nil).serialized
            guard LeadVault.Book.reads(initial) else { throw CocoaError(.fileWriteUnknown) }
            let box = try ChaChaPoly.seal(initial, using: key).combined
            guard HostImages.nodeLockNames(lock.fileDescriptor, lockPath) else { throw CocoaError(.fileLocking) }
            let fd = openat(dir, name, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
            held = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            // Never rename or unlink a path on failure. A partial first creation needs explicit recovery.
            try held.write(contentsOf: box)
            guard fsync(fd) == 0, fsync(dir) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } else {
            let fd = openat(dir, name, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
            held = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
        let journal = try Journal(file: file, held: held, lock: lock, lockPath: lockPath, key: key, log: HostLog(path: logPath))
        let saved = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: journal.sealed), using: key)
        guard LeadVault.Book.reads(saved) else { throw CocoaError(.fileReadCorruptFile) }
        if let restored {
            // JSON object key ordering can differ on two encodes of the same book.
            guard LeadVault.Book.reads(restored), let disk = try JSONSerialization.jsonObject(with: saved) as? NSDictionary,
                  let parcel = try JSONSerialization.jsonObject(with: restored) as? NSDictionary, disk == parcel else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        guard journal.ready else { throw CocoaError(.fileReadCorruptFile) }
        book = LeadVault.Book(restoring: restored ?? saved)
        self.journal = journal
        book.onChange = { journal.save($0) }
    }

    private struct Extent: Equatable {
        let offset: Int64
        let count: Int
        var end: Int64 { offset + Int64(count) }
        var bytes: Data {
            var result = Data()
            for word in [UInt64(offset), UInt64(count)] { withUnsafeBytes(of: word.bigEndian) { result.append(contentsOf: $0) } }
            return result
        }
        static func read(fd: Int32, size: Int64) throws -> Extent {
            let marker = try Platform.Files.recordExtent(fd)
            let offset = marker.map { $0.withUnsafeBytes { UInt64(bigEndian: $0.loadUnaligned(as: UInt64.self)) } } ?? 0
            let count = marker.map { $0.withUnsafeBytes { UInt64(bigEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self)) } } ?? UInt64(max(0, size))
            guard let start = Int64(exactly: offset), let length = Int(exactly: count), length >= 28, length <= 256 * 1024 * 1024,
                  start <= size - Int64(length) else { throw CocoaError(.fileReadCorruptFile) }
            return Extent(offset: start, count: length)
        }
        func readBox(fd: Int32) throws -> Data {
            var data = Data(count: count)
            try data.withUnsafeMutableBytes { buffer in
                guard let base = buffer.baseAddress else { throw CocoaError(.fileReadCorruptFile) }
                var total = 0
                while total < count {
                    let read = pread(fd, base + total, count - total, off_t(offset + Int64(total)))
                    if read < 0, errno == EINTR { continue }
                    guard read > 0 else { throw CocoaError(.fileReadCorruptFile) }
                    total += read
                }
            }
            return data
        }
    }

    private final class Journal: @unchecked Sendable {
        let file: URL
        let held: FileHandle
        let lock: FileHandle
        let lockPath: String
        let key: SymmetricKey
        let log: HostLog
        let mutex = NSLock()
        var extent: Extent
        var sealed: Data
        var pending: Data?
        var retryArmed = false
        var lockLost = false
        var fd: Int32 { held.fileDescriptor }

        init(file: URL, held: FileHandle, lock: FileHandle, lockPath: String, key: SymmetricKey, log: HostLog) throws {
            self.file = file
            self.held = held
            self.lock = lock
            self.lockPath = lockPath
            self.key = key
            self.log = log
            var info = stat()
            guard fstat(held.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_nlink == 1, info.st_uid == geteuid(), HostImages.nodeLockNames(held.fileDescriptor, file.path) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            extent = try Extent.read(fd: held.fileDescriptor, size: Int64(info.st_size))
            sealed = try extent.readBox(fd: held.fileDescriptor)
        }

        func matches() -> Bool {
            var info = stat()
            guard stillHoldsLock() else { return false }
            return HostImages.nodeLockNames(fd, file.path)
                && fstat(fd, &info) == 0 && info.st_nlink == 1
                && (try? Extent.read(fd: fd, size: Int64(info.st_size))) == extent && (try? extent.readBox(fd: fd)) == sealed
        }
        private func stillHoldsLock() -> Bool {
            if !lockLost, !HostImages.nodeLockNames(lock.fileDescriptor, lockPath) {
                lockLost = true
                log.note("vault: the host no longer holds its lock")
            }
            return !lockLost
        }
        var ready: Bool { mutex.withLock { pending == nil && matches() } }

        func save(_ data: Data) {
            mutex.withLock {
                pending = data
                flush()
            }
        }
        private func flush() {
            guard let pending else { return }
            guard stillHoldsLock() else { return }
            do {
                guard matches() else { throw CocoaError(.fileReadCorruptFile) }
                let box = try ChaChaPoly.seal(pending, using: key).combined
                guard box.count <= 256 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
                // Mark a legacy file before extending it. Both markers fit in a single atomic xattr.
                if try Platform.Files.recordExtent(fd) == nil {
                    try Platform.Files.commitRecordExtent(extent.bytes, fd: fd)
                }
                guard fsync(fd) == 0 else { throw CocoaError(.fileWriteUnknown) }
                let next = Extent(offset: Int64(box.count) <= extent.offset ? 0 : extent.end, count: box.count)
                try box.withUnsafeBytes { buffer in
                    guard let base = buffer.baseAddress else { throw CocoaError(.fileWriteUnknown) }
                    var written = 0
                    while written < box.count {
                        let wrote = pwrite(fd, base + written, box.count - written, off_t(next.offset + Int64(written)))
                        if wrote < 0, errno == EINTR { continue }
                        guard wrote > 0 else { throw CocoaError(.fileWriteUnknown) }
                        written += wrote
                    }
                }
                guard fsync(fd) == 0, matches() else { throw CocoaError(.fileWriteUnknown) }
                try Platform.Files.commitRecordExtent(next.bytes, fd: fd)
                extent = next
                sealed = box
                guard fsync(fd) == 0 else { throw CocoaError(.fileWriteUnknown) }
                self.pending = nil
            } catch {
                guard !retryArmed else { return }
                log.note("vault: couldn't save the node record; check the original record and lock")
                retryArmed = true
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self else { return }
                    self.mutex.withLock { self.retryArmed = false; self.flush() }
                }
            }
        }
    }
}
