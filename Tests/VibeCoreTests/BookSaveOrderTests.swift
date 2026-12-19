import Foundation
import Testing
@testable import VibeCore

/// The book's saves come in the order of its changes: each change hands its whole state to `onChange` (the host's
/// sealed file, `VaultStorage`; the Mac node's record, `MacRecordStorage`) before another change can be made, so the
/// last state saved is the newest and a restart keeps every change. A save made after the lock is let go can be
/// overtaken: a seal or a verdict made meanwhile is saved first, then the older state over it, and lost at the restart.
/// `holdsFirstLook`'s setter, `adoptAppKey` and `acceptMove` saved so until PR #14.
struct BookSaveOrderTests {
    @Test func turningTheFirstLookHoldOnIsSavedBeforeASealMadeRightAfterIt() throws {
        let book = LeadVault.Book()
        let saves = BookSaves.order(of: book, first: { book.holdsFirstLook = true }, then: { BookSaves.seal("m1", in: book) })
        let restarted = LeadVault.Book(restoring: try #require(saves.last))
        #expect(BookSaves.sealed("m1", in: restarted), "the seal made after the hold was saved before it, then lost")
        #expect(restarted.holdsFirstLook)
    }

    @Test func adoptingTheAppsKeyIsSavedBeforeASealMadeRightAfterIt() throws {
        let book = LeadVault.Book()
        let key = Data(repeating: 0xAB, count: AppProof.keySize)
        let saves = BookSaves.order(of: book, first: { #expect(book.adoptAppKey(key)) }, then: { BookSaves.seal("m2", in: book) })
        let restarted = LeadVault.Book(restoring: try #require(saves.last))
        #expect(BookSaves.sealed("m2", in: restarted), "the seal made after the key was saved before it, then lost")
        // The key kept: another isn't taken in its place, and it is the app's.
        #expect(!restarted.adoptAppKey(Data(repeating: 0xCD, count: AppProof.keySize)))
        #expect(restarted.adoptAppKey(key))
    }
}

/// `onChange`'s saves of two changes to a book, the second made from another thread while the first's save is in
/// `onChange`: what a host's vault sees when two callers change it at once, with the worst timing forced.
enum BookSaves {
    /// The saves `onChange` was given while `first` (on this thread) and then `second` (on its own, started from inside
    /// `first`'s save) changed `book`. When the first's save is made with the book's lock let go, the second can
    /// overtake it, and is let do so: the save waits for the second to end (its own save made), then goes in after it.
    /// When it is made under the lock (`lockedNow`, asked before the second starts, so only this save can hold it), the
    /// second waits on that lock, so the save goes in first and the second's after it. Waits on the second's end, never
    /// on a time window.
    static func order(of book: LeadVault.Book, first: () -> Void, then second: @escaping @Sendable () -> Void,
                      sourceLocation: SourceLocation = #_sourceLocation) -> [Data] {
        final class Record: @unchecked Sendable {
            let lock = NSLock()
            var saves: [Data] = []
            var started = false
            var waited = false
        }
        let record = Record(), ended = DispatchSemaphore(value: 0)
        book.onChange = { [unowned book] data in
            let isFirst = record.lock.withLock {
                defer { record.started = true }
                return !record.started
            }
            if isFirst {
                let underLock = book.lockedNow
                Thread {
                    second()
                    ended.signal()
                }.start()
                if !underLock {
                    #expect(patiently(ended, hangGuard) == .success, "the second change never ended", sourceLocation: sourceLocation)
                    record.lock.withLock { record.waited = true }
                }
            }
            record.lock.withLock { record.saves.append(data) }
        }
        first()
        if !record.lock.withLock({ record.waited }) {
            #expect(patiently(ended, hangGuard) == .success, "the second change never ended", sourceLocation: sourceLocation)
        }
        book.onChange = nil
        let saves = record.lock.withLock { record.saves }
        #expect(saves.count == 2, "\(saves.count) saves", sourceLocation: sourceLocation)
        return saves
    }

    /// A `.user` seal recorded for message `id`, as the host's seal records it (`LeadVaultV2.Book.seals`).
    static func seal(_ id: String, in book: LeadVault.Book) {
        book.v2 { record in
            var changed = record ?? LeadVaultV2.Book()
            changed.seals[id] = Date().timeIntervalSince1970
            record = changed
        }
    }

    static func sealed(_ id: String, in book: LeadVault.Book) -> Bool {
        book.v2 { $0?.seals[id] != nil }
    }
}
