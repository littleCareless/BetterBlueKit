import Foundation
import Testing
@testable import BetterBlueKit

struct WatchCommandJournalTests {
    private func makeStore() -> (WatchCommandJournalStore, URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-journal-\(UUID().uuidString).json")
        return (WatchCommandJournalStore(fileURL: url), url)
    }

    private func record(action: String = "锁车") -> WatchCommandRecord {
        WatchCommandRecord(action: action, vehicleName: "凯酷", vinSuffix: "ABC123456")
    }

    @Test func beginPersistsBeforeSendAndTruncatesVin() throws {
        let (store, url) = makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        let begun = try store.begin(record())
        #expect(begun.vinSuffix == "123456")
        // A fresh store over the same file (app restart) sees it pending.
        let reopened = WatchCommandJournalStore(fileURL: url)
        #expect(try reopened.pendingRecord()?.id == begun.id)
    }

    @Test func duplicateIdIsIdempotentAndPendingBlocksNew() throws {
        let (store, url) = makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try store.begin(record())
        #expect(try store.begin(first).id == first.id)
        #expect(throws: WatchCommandJournalError.pendingExists(action: "锁车")) {
            try store.begin(record(action: "解锁"))
        }
    }

    @Test func receiptAndTerminalOutcomeRoundTrip() throws {
        let (store, url) = makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        let begun = try store.begin(record())
        try store.attachReceipt(id: begun.id, receiptId: "msg-1")
        #expect(try store.pendingRecord()?.state == .awaitingReceipt)
        #expect(try store.pendingRecord()?.receiptId == "msg-1")
        try store.finish(id: begun.id, state: .succeeded)
        #expect(try store.pendingRecord() == nil)
        // A new command may begin once the previous one is terminal.
        _ = try store.begin(record(action: "解锁"))
    }

    @Test func corruptedJournalFailsClosed() throws {
        let (store, url) = makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not json".utf8).write(to: url)
        #expect(throws: WatchCommandJournalError.corrupted) { try store.load() }
        #expect(throws: WatchCommandJournalError.corrupted) { try store.begin(record()) }
    }

    @Test func pruneKeepsPendingForeverDropsOldTerminal() throws {
        let (store, url) = makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        let old = Date(timeIntervalSinceNow: -72 * 60 * 60)
        let done = try store.begin(WatchCommandRecord(
            action: "锁车", vehicleName: "凯酷", vinSuffix: "123456", createdAt: old
        ))
        try store.finish(id: done.id, state: .failed, at: old)
        let pending = try store.begin(WatchCommandRecord(
            action: "解锁", vehicleName: "凯酷", vinSuffix: "123456", createdAt: old
        ))
        try store.prune()
        let remaining = try store.load()
        #expect(remaining.map(\.id) == [pending.id])
    }
}
