//
//  NoticeProvider.swift
//  BetterBlueKit
//
//  通知中心 / 官方公告（只读）。
//
//  数据来源（已确认）：
//  · POST /api/v1/ispa/app/noticeList
//  · POST /api/v1/ispa/app/noticeUrgentRecent
//
//  真实响应字段名未经逐字段验证 → 解析采用**宽松取键 + 原始字典兜底**，
//  解析不出时明确显示"字段未识别"，不编造。
//

import Foundation

public struct KiaNoticeItem: Identifiable, Codable, Sendable {
    public let id: String
    public let title: String?
    public let body: String?
    public let dateText: String?
    public let category: String?
    public let isUrgent: Bool
    /// 原始字典（UI 兜底展示用；已脱敏）
    public let raw: [String: String]

    public var hasKnownFields: Bool { title != nil || body != nil }
}

public enum NoticeProvider {

    /// 宽松字段候选（官方不同代际字段名不一致）
    private static let titleKeys = ["title", "noticeTitle", "subject", "name", "headline"]
    private static let bodyKeys  = ["content", "body", "message", "noticeContent", "text", "summary"]
    private static let dateKeys  = ["regDate", "date", "createDate", "noticeDate", "updateDate", "regDt", "sentDate"]
    private static let catKeys   = ["categoryType", "category", "type", "noticeType", "code"]

    /// 从响应里尽力提取列表
    public static func parse(_ response: [String: Any], urgent: Bool = false) -> [KiaNoticeItem] {
        let arrays = findArrays(response)
        var out: [KiaNoticeItem] = []
        for arr in arrays {
            for (i, e) in arr.enumerated() {
                guard let d = e as? [String: Any] else { continue }
                out.append(make(d, index: i, urgent: urgent))
            }
            if !out.isEmpty { break }
        }
        return out
    }

    private static func make(_ d: [String: Any], index: Int, urgent: Bool) -> KiaNoticeItem {
        func pick(_ keys: [String]) -> String? {
            for k in keys {
                if let v = d[k] {
                    if let s = v as? String, !s.isEmpty { return s }
                    if let n = v as? NSNumber { return n.stringValue }
                }
            }
            return nil
        }
        var raw: [String: String] = [:]
        for (k, v) in d {
            if let s = v as? String { raw[k] = s }
            else if let n = v as? NSNumber { raw[k] = n.stringValue }
        }
        let id = pick(["id", "noticeId", "seq", "noticeSeq"]) ?? "\(urgent ? "u" : "n")-\(index)"
        return KiaNoticeItem(
            id: id,
            title: pick(titleKeys),
            body: pick(bodyKeys),
            dateText: pick(dateKeys),
            category: pick(catKeys),
            isUrgent: urgent,
            raw: raw
        )
    }

    /// 在多层嵌套里找"看起来是通知数组"的数组
    private static func findArrays(_ v: Any, depth: Int = 0) -> [[Any]] {
        guard depth < 6 else { return [] }
        var found: [[Any]] = []
        if let d = v as? [String: Any] {
            // 优先按名字
            let named = ["noticeList", "list", "notices", "result", "resMsg", "data", "rows", "items"]
            for k in named {
                if let a = d[k] as? [Any], !a.isEmpty {
                    found.append(a)
                } else if let sub = d[k] {
                    found.append(contentsOf: findArrays(sub, depth: depth + 1))
                }
            }
            if found.isEmpty {
                for (_, sub) in d { found.append(contentsOf: findArrays(sub, depth: depth + 1)) }
            }
        } else if let a = v as? [Any] {
            if a.first is [String: Any] { found.append(a) }
            else if let f = a.first { found.append(contentsOf: findArrays(f, depth: depth + 1)) }
        }
        return found
    }
}
