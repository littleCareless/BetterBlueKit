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

    // Conservative interpretation of explicit Chinese execution text. Never treat
    // generic success, confirmedYn or the disappearance of a schedule as execution.
    static func assess(_ rows: [[String: Any]], vehicle: String, receipt: Self?, now: Date) -> Evidence {
        guard !rows.isEmpty else { return .empty }
        guard let receipt, !receipt.cancelled, let id = receipt.submission else { return .unrelated }
        let matches = rows.filter {
            if let other = $0["vehicleId"] as? String, other != vehicle { return false }
            return ($0["recordId"] as? String) == id
        }
        guard !matches.isEmpty else { return .unrelated }
        guard matches.count == 1, let row = matches.first,
              let stamp = row["createdAt"] as? String, let text = row["record"] as? String,
              text.contains("预约启动"), !text.contains("取消"), !text.contains("设置"),
              !text.contains("提交"), !text.contains("保存") else { return .ambiguous }
        let iso = ISO8601DateFormatter()
        let normal = iso.date(from: stamp)
        iso.formatOptions.insert(.withFractionalSeconds)
        guard let date = normal ?? iso.date(from: stamp), date >= receipt.scheduled,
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
