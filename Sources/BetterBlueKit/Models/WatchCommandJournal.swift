import Foundation

/// Write-ahead journal for Watch remote commands.
///
/// A record is persisted *before* the command is sent, so killing the
/// Watch app mid-flight cannot turn into a duplicate command on the
/// next launch: the pending record blocks new commands until its
/// original receipt has been checked. Ownership uses local UUIDs only.
/// Never store a full VIN, login, location, token or PIN.
///
/// Design reference: q10283245/zhilian-car-control (MIT) Watch command
/// journal semantics, reimplemented with this package's own types.
public struct WatchCommandRecord: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Persisted, command not yet known to be accepted.
        case pending
        /// Server accepted and issued a receipt id; result unknown.
        case awaitingReceipt
        case succeeded
        case failed
        /// Waiting gave up; the vehicle may still have executed.
        case timedOut

        public var isTerminal: Bool {
            switch self {
            case .pending, .awaitingReceipt: false
            case .succeeded, .failed, .timedOut: true
            }
        }
    }

    public let id: UUID
    /// Absent on records created before the Watch tracked ownership.
    public let accountId: UUID?
    public let vehicleId: UUID?
    public let action: String
    public let vehicleName: String
    /// Last characters of the VIN only, for the confirmation screen.
    public let vinSuffix: String
    public let createdAt: Date
    public var receiptId: String?
    public var state: State
    public var finishedAt: Date?

    public init(
        id: UUID = UUID(),
        action: String,
        vehicleName: String,
        vinSuffix: String,
        accountId: UUID? = nil,
        vehicleId: UUID? = nil,
        createdAt: Date = Date(),
        receiptId: String? = nil,
        state: State = .pending,
        finishedAt: Date? = nil
    ) {
        self.id = id
        self.accountId = accountId
        self.vehicleId = vehicleId
        self.action = action
        let suffix = String(vinSuffix.suffix(6))
        self.vinSuffix = suffix
        // A custom display name can itself contain the VIN.
        self.vehicleName = vinSuffix.count > 6
            ? vehicleName.replacingOccurrences(of: vinSuffix, with: "…" + suffix, options: .caseInsensitive)
            : vehicleName
        self.createdAt = createdAt
        self.receiptId = receiptId
        self.state = state
        self.finishedAt = finishedAt
    }

    public var isPending: Bool { !state.isTerminal }

    public var hasOwner: Bool { accountId != nil && vehicleId != nil }

    public func belongsTo(accountId: UUID, vehicleId: UUID) -> Bool {
        self.accountId == accountId && self.vehicleId == vehicleId
    }

    /// A matching name or VIN suffix is never sufficient to authorize a read.
    public func receiptForQuery(accountId: UUID, vehicleId: UUID, canUseChinaServices: Bool) -> String? {
        guard canUseChinaServices, isPending, belongsTo(accountId: accountId, vehicleId: vehicleId),
              let receipt = receiptId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !receipt.isEmpty else { return nil }
        return receipt
    }

    /// Legacy records may be dismissed explicitly after checking the car.
    /// Respect any ownership information that is present, even a partial pair.
    public func canClear(accountId: UUID, vehicleId: UUID) -> Bool {
        isPending && (self.accountId == nil || self.accountId == accountId)
            && (self.vehicleId == nil || self.vehicleId == vehicleId)
    }
}

public enum WatchCommandJournalError: LocalizedError, Equatable {
    /// Another command is still unresolved; sending a new one could
    /// duplicate an action the vehicle already received.
    case pendingExists(action: String)
    /// The journal file exists but cannot be decoded. Fail closed:
    /// refuse new commands rather than forget a pending one.
    case corrupted

    public var errorDescription: String? {
        switch self {
        case .pendingExists(let action):
            "上一条指令（\(action)）尚未确认结果，请先查询原回执，勿重复发送。"
        case .corrupted:
            "指令记录已损坏，为避免重复发送，已暂停 Watch 控车。"
        }
    }
}

/// JSON file store for `WatchCommandRecord`s. All mutations are
/// serialised with a lock and written atomically.
public final class WatchCommandJournalStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Default location inside the app's Application Support folder.
    public static func defaultStore() -> WatchCommandJournalStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return WatchCommandJournalStore(
            fileURL: base.appendingPathComponent("watch-command-journal.json")
        )
    }

    public func load() throws -> [WatchCommandRecord] {
        lock.lock()
        defer { lock.unlock() }
        return try loadLocked()
    }

    /// The unresolved record, if any. Throws on a corrupted journal.
    public func pendingRecord() throws -> WatchCommandRecord? {
        try load().first(where: \.isPending)
    }

    /// Persist a pending record before the command is sent.
    ///
    /// Idempotent for a repeated `id` (returns the stored record).
    /// Throws `pendingExists` when a different command is unresolved.
    @discardableResult
    public func begin(_ record: WatchCommandRecord) throws -> WatchCommandRecord {
        lock.lock()
        defer { lock.unlock() }
        var records = try loadLocked()
        if let existing = records.first(where: { $0.id == record.id }) {
            return existing
        }
        if let pending = records.first(where: \.isPending) {
            throw WatchCommandJournalError.pendingExists(action: pending.action)
        }
        records.append(record)
        try saveLocked(records)
        return record
    }

    /// Attach the server receipt id and move to `awaitingReceipt`.
    public func attachReceipt(id: UUID, receiptId: String) throws {
        try update(id: id) { record in
            record.receiptId = receiptId
            if record.state == .pending { record.state = .awaitingReceipt }
        }
    }

    /// Record a terminal outcome.
    public func finish(id: UUID, state: WatchCommandRecord.State, at date: Date = Date()) throws {
        precondition(state.isTerminal, "finish requires a terminal state")
        try update(id: id) { record in
            record.state = state
            record.finishedAt = date
        }
    }

    /// Explicit user-confirmed removal, e.g. after manually verifying
    /// the vehicle state for a record that never got a receipt.
    public func remove(id: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        var records = try loadLocked()
        records.removeAll { $0.id == id }
        try saveLocked(records)
    }

    /// A confirmation dialog can outlive the displayed record or its receipt.
    /// Compare the exact snapshot and remove it under the same lock.
    public func clearPending(_ expected: WatchCommandRecord, accountId: UUID, vehicleId: UUID) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var records = try loadLocked()
        guard expected.canClear(accountId: accountId, vehicleId: vehicleId),
              let index = records.firstIndex(where: \.isPending),
              records[index] == expected else { return false }
        records.remove(at: index)
        try saveLocked(records)
        return true
    }

    /// Drop terminal records older than `retention`. Pending records
    /// are never pruned, however old.
    public func prune(now: Date = Date(), retention: TimeInterval = 24 * 60 * 60) throws {
        lock.lock()
        defer { lock.unlock() }
        let records = try loadLocked()
        let kept = records.filter { record in
            guard record.state.isTerminal else { return true }
            let finished = record.finishedAt ?? record.createdAt
            return now.timeIntervalSince(finished) <= retention
        }
        if kept.count != records.count {
            try saveLocked(kept)
        }
    }

    private func update(id: UUID, _ mutate: (inout WatchCommandRecord) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        var records = try loadLocked()
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        mutate(&records[index])
        try saveLocked(records)
    }

    private func loadLocked() throws -> [WatchCommandRecord] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw WatchCommandJournalError.corrupted
        }
        if data.isEmpty { return [] }
        do {
            return try JSONDecoder().decode([WatchCommandRecord].self, from: data)
        } catch {
            throw WatchCommandJournalError.corrupted
        }
    }

    private func saveLocked(_ records: [WatchCommandRecord]) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(records)
        #if os(iOS) || os(watchOS)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: fileURL, options: [.atomic])
        #endif
    }
}
