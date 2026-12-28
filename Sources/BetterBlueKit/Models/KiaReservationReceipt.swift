import Foundation

/// The POST identifier is only a candidate. GET identifiers are unrelated.
public struct KiaReservationReceipt: Codable, Sendable {
    public enum Evidence: String, Codable, Sendable {
        case empty, unrelated, ambiguous, success, failure, noResponse
        public var message: String {
            switch self {
            case .empty: "通知历史为空，暂未取得执行回执"
            case .unrelated: "未找到与本次预约匹配的执行记录"
            case .ambiguous: "有相关记录，但无法确认发动机是否启动"
            case .success: "服务端回执显示预约启动成功"
            case .failure: "服务端回执显示预约启动失败"
            case .noResponse: "服务端报告车辆无响应，启动结果未知"
            }
        }
        public var definitive: Bool { self == .success || self == .failure }
    }
    public let version: UUID
    public let scheduled: Date
    public let minutes: Int?
    public let submission: String?
    public var cancelled = false
    public var missing = false
    public var missingBeforeStart: Bool?
    public var lastAutomaticAttempt: Date?
    public var automaticFailure: Bool?
    public var checked: Date?
    public var evidence: Evidence?
    public var reminder: String?
    public var manualStartNearby: Bool?
    public private(set) var serverMessage: String?
    public private(set) var inferred: Bool?

    public struct Report: Sendable {
        public let evidence: Evidence
        public var record: String? = nil
        public var inferred = false
    }

    public var summary: String? {
        guard let evidence else { return nil }
        var text = evidence.message
        if inferred == true {
            text = evidence == .success ? "预约启动很可能已成功" : "预约时段内的启动记录"
            text += "（按车辆和时间匹配）"
        }
        if evidence == .success, let minutes { text += "，设定时长 \(minutes) 分钟" }
        if let serverMessage { text += "\n" + serverMessage }
        return text
    }

    public mutating func apply(_ report: Report) {
        guard !cancelled else { return }
        if report.inferred && manualStartNearby == true { observe(.ambiguous); return }
        observe(report.evidence)
        if evidence == report.evidence {
            serverMessage = report.record
            inferred = report.inferred
        } else if evidence == .ambiguous {
            serverMessage = nil
            inferred = nil
        }
    }

    public init(scheduled: Date, minutes: Int?, submission: String?) {
        version = UUID()
        self.scheduled = scheduled
        self.minutes = minutes
        self.submission = submission?.isEmpty == false ? submission : nil
    }

    public mutating func observe(_ value: Evidence, at date: Date = .now) {
        guard !cancelled else { return }
        if evidence?.definitive == true {
            guard value.definitive && value != evidence else { return }
            evidence = .ambiguous
        } else { evidence = value }
        checked = date
    }

    private static func creation(_ row: [String: Any]) -> Date? {
        guard let stamp = row["createdAt"] as? String else { return nil }
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = TimeZone(identifier: "Asia/Shanghai")
        local.dateFormat = stamp.contains(".") ? "yyyy-MM-dd HH:mm:ss.SSS" : "yyyy-MM-dd HH:mm:ss"
        if let date = local.date(from: stamp) { return date }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: stamp) { return date }
        iso.formatOptions.insert(.withFractionalSeconds)
        return iso.date(from: stamp)
    }

    static func assess(_ rows: [[String: Any]], vehicle: String, receipt: Self?, now: Date) -> Evidence {
        report(rows, vehicle: vehicle, receipt: receipt, now: now).evidence
    }

    static func report(_ rows: [[String: Any]], vehicle: String, receipt: Self?, now: Date) -> Report {
        guard !rows.isEmpty else { return Report(evidence: .empty) }
        guard let receipt, !receipt.cancelled, receipt.missingBeforeStart != true,
              let id = receipt.submission, !vehicle.isEmpty else { return Report(evidence: .unrelated) }
        let exact = rows.filter { ($0["recordId"] as? String) == id &&
            (($0["vehicleId"] as? String) ?? vehicle) == vehicle }
        if !exact.isEmpty {
            let result = explicit(exact, vehicle: vehicle, receipt: receipt, now: now)
            return Report(evidence: result, record: result.definitive ? exact.first?["record"] as? String : nil)
        }

        // The scheduler generates a new command ID at the minute boundary.
        // Count pending commands too, so two concurrent starts cannot look unique.
        let candidates = rows.filter { row in
            guard row["vehicleId"] as? String == vehicle,
                  row["action"] as? String == "uvo://control/engine/start",
                  let date = creation(row), date <= now else { return false }
            return abs(date.timeIntervalSince(receipt.scheduled)) <= 10
        }
        guard !candidates.isEmpty else { return Report(evidence: .unrelated) }
        guard receipt.manualStartNearby != true, candidates.count == 1, let row = candidates.first,
              let date = creation(row), (0..<5).contains(date.timeIntervalSince(receipt.scheduled)),
              let key = row["recordId"] as? String, !key.isEmpty,
              let text = row["record"] as? String, text.contains("远程启动") else {
            return Report(evidence: .ambiguous)
        }
        let result: Evidence
        switch row["result"] as? String {
        case "success" where text.contains("成功") && !text.contains("失败"): result = .success
        case "fail", "failure", "error":
            guard text.contains("失败"), !text.contains("成功") else { return Report(evidence: .ambiguous) }
            result = .failure
        case "non-response": result = .noResponse
        default: return Report(evidence: .ambiguous)
        }
        return Report(evidence: result, record: text, inferred: true)
    }

    private static func explicit(_ rows: [[String: Any]], vehicle: String, receipt: Self?, now: Date) -> Evidence {
        guard !rows.isEmpty else { return .empty }
        guard let receipt, !receipt.cancelled, let id = receipt.submission else { return .unrelated }
        let matches = rows.filter {
            if let other = $0["vehicleId"] as? String, other != vehicle { return false }
            return ($0["recordId"] as? String) == id
        }
        guard !matches.isEmpty else { return .unrelated }
        guard matches.count == 1, let row = matches.first,
              let date = creation(row), let text = row["record"] as? String,
              text.contains("预约启动"), !text.contains("取消"), !text.contains("设置"),
              !text.contains("提交"), !text.contains("保存") else { return .ambiguous }
        guard date >= receipt.scheduled,
              date <= now, date.timeIntervalSince(receipt.scheduled) < 3600 else { return .ambiguous }
        let positive = text.contains("发动机已启动") || text.contains("发动机启动成功") || text.contains("预约启动执行成功")
        let negative = text.contains("发动机启动失败") || text.contains("预约启动执行失败") || text.contains("预约启动失败")
        switch row["result"] as? String {
        case "success" where positive && !negative && !text.contains("失败"): return .success
        case "fail", "failure", "error": return negative && !positive ? .failure : .ambiguous
        case "non-response": return .noResponse
        default: return .ambiguous
        }
    }
}

extension KiaReservationReceipt {
    /// Finite opportunities after the scheduled time. A delayed wake makes one
    /// request, never a burst of all missed checks. A generic success is not final.
    public func nextCheck(now: Date) -> Date? {
        guard submission != nil, !cancelled, missingBeforeStart != true,
              evidence?.definitive != true, evidence != .noResponse,
              now < scheduled.addingTimeInterval(3600) else { return nil }
        let times = [5.0, 15.0, 35.0].map { scheduled.addingTimeInterval($0) }
        let last = [lastAutomaticAttempt, checked].compactMap { $0 }.max()
        return times.first { time in last.map { time > $0 } ?? true }
    }
}
