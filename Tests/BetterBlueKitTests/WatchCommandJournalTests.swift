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

    @Test func receiptRequiresBothLocalOwnerIDsAndRealChinaAccess() throws {
        let (store, url) = makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        let account = UUID(), vehicle = UUID()
        let vin = "TESTVEHICLE123456"
        let command = try store.begin(WatchCommandRecord(
            action: "锁车", vehicleName: "凯酷 \(vin)", vinSuffix: vin, accountId: account, vehicleId: vehicle
        ))
        try store.attachReceipt(id: command.id, receiptId: "msg-1")
        let reopened = WatchCommandJournalStore(fileURL: url)
        let pending = try #require(try reopened.pendingRecord())
        #expect(pending.hasOwner)
        #expect(pending.vinSuffix == "123456")
        let json = try String(contentsOf: url, encoding: .utf8)
        #expect(!json.contains(vin))
        #expect(pending.receiptForQuery(accountId: account, vehicleId: vehicle, canUseChinaServices: true) == "msg-1")
        #expect(pending.receiptForQuery(accountId: UUID(), vehicleId: vehicle, canUseChinaServices: true) == nil)
        #expect(pending.receiptForQuery(accountId: account, vehicleId: UUID(), canUseChinaServices: true) == nil)
        #expect(pending.receiptForQuery(accountId: account, vehicleId: vehicle, canUseChinaServices: false) == nil)
        #expect(try !store.clearPending(pending, accountId: UUID(), vehicleId: vehicle))
        #expect(try !store.clearPending(pending, accountId: account, vehicleId: UUID()))
        #expect(try store.pendingRecord() == pending)
        #expect(try store.clearPending(pending, accountId: account, vehicleId: vehicle))
        #expect(try !store.clearPending(pending, accountId: account, vehicleId: vehicle))
    }

    @Test func legacyReceiptStaysUnresolvedUntilExplicitClear() throws {
        let (store, url) = makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        let json = """
        [{"id":"\(UUID())","action":"锁车","vehicleName":"凯酷","vinSuffix":"123456",
          "createdAt":0,"receiptId":"old-1","state":"awaitingReceipt"}]
        """
        try Data(json.utf8).write(to: url)
        let account = UUID(), vehicle = UUID()
        try store.prune()
        let legacy = try #require(try store.pendingRecord())
        #expect(!legacy.hasOwner)
        #expect(legacy.vehicleName == "凯酷" && legacy.vinSuffix == "123456")
        #expect(legacy.receiptForQuery(accountId: account, vehicleId: vehicle, canUseChinaServices: true) == nil)
        #expect(throws: WatchCommandJournalError.pendingExists(action: "锁车")) {
            try store.begin(record(action: "解锁"))
        }
        #expect(try store.clearPending(legacy, accountId: account, vehicleId: vehicle))
        #expect(try store.load().isEmpty)
    }

    @Test func partialOwnerAndBlankReceiptsNeverAuthorizeQueries() {
        let account = UUID(), vehicle = UUID()
        for pair: (UUID?, UUID?) in [(account, nil), (nil, vehicle)] {
            let item = WatchCommandRecord(
                action: "锁车", vehicleName: "凯酷", vinSuffix: "123456",
                accountId: pair.0, vehicleId: pair.1, receiptId: "msg-1", state: .awaitingReceipt
            )
            #expect(!item.hasOwner)
            #expect(item.receiptForQuery(accountId: account, vehicleId: vehicle, canUseChinaServices: true) == nil)
            #expect(!item.canClear(accountId: UUID(), vehicleId: UUID()))
        }
        var item = WatchCommandRecord(
            action: "锁车", vehicleName: "凯酷", vinSuffix: "123456", accountId: account, vehicleId: vehicle
        )
        #expect(item.receiptForQuery(accountId: account, vehicleId: vehicle, canUseChinaServices: true) == nil)
        item.receiptId = " \n "
        #expect(item.receiptForQuery(accountId: account, vehicleId: vehicle, canUseChinaServices: true) == nil)
        item.receiptId = "msg-1"
        item.state = .succeeded
        #expect(item.receiptForQuery(accountId: account, vehicleId: vehicle, canUseChinaServices: true) == nil)
    }

    @Test func staleConfirmationCannotClearChangedReceiptOrLaterCommand() throws {
        let (store, url) = makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        let account = UUID(), vehicle = UUID()
        let original = try store.begin(WatchCommandRecord(
            action: "锁车", vehicleName: "凯酷", vinSuffix: "123456", accountId: account, vehicleId: vehicle
        ))
        try store.attachReceipt(id: original.id, receiptId: "msg-1")
        #expect(try !store.clearPending(original, accountId: account, vehicleId: vehicle))
        let updated = try #require(try store.pendingRecord())
        try store.finish(id: updated.id, state: .failed)
        let later = try store.begin(record())
        #expect(try !store.clearPending(updated, accountId: account, vehicleId: vehicle))
        #expect(try store.pendingRecord() == later)
        #expect(try store.load().first?.state == .failed)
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
