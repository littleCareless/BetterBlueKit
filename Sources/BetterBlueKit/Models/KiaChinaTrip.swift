//
//  KiaChinaTrip.swift
//  BetterBlueKit
//
//  中国区行程明细、月/日行程汇总与 MQTT 油耗模型
//

import Foundation

// MARK: - 逐日行程明细 (POST /api/v1/spa/vehicles/{id}/tripinfo/detail)

/// 逐日行程明细请求体：四个字段必须全部填写且非空，否则服务端返回 400
public struct ChinaTripDetailRequest: Codable, Sendable, Equatable {
    public let setTripDay: String
    public let setServiceTID: String
    public let tripStartTime: String
    public let tripEndTime: String

    public init(
        setTripDay: String,
        setServiceTID: String = "1",
        tripStartTime: String = "000000",
        tripEndTime: String = "235959"
    ) {
        self.setTripDay = setTripDay
        self.setServiceTID = setServiceTID.isEmpty ? "1" : setServiceTID
        self.tripStartTime = tripStartTime.isEmpty ? "000000" : tripStartTime
        self.tripEndTime = tripEndTime.isEmpty ? "235959" : tripEndTime
    }

    public var jsonDictionary: [String: Any] {
        [
            "setTripDay": setTripDay,
            "setServiceTID": setServiceTID,
            "tripStartTime": tripStartTime,
            "tripEndTime": tripEndTime
        ]
    }
}

/// 逐日行程明细响应项（10 个字段；注意服务端拼写 `tripRapidAccelationTime`）
public struct ChinaTripDetail: Codable, Sendable, Equatable, Identifiable {
    public let dayTripCnt: Int
    public let tripDay: String
    public let tripDist: Double
    public let tripDrvTime: Int
    public let tripIdleTime: Int
    public let tripAvgSpeed: Double
    public let tripMaxSpeed: Double
    public let tripHardBreakingTime: Double
    /// 服务端原始拼写为 `tripRapidAccelationTime`（非 Acceleration）
    public let tripRapidAccelationTime: Double
    public let tripExcessiveSpeedTime: Double

    public var id: String {
        "\(tripDay)-\(dayTripCnt)-\(tripDist)-\(tripDrvTime)"
    }

    public init(
        dayTripCnt: Int,
        tripDay: String,
        tripDist: Double,
        tripDrvTime: Int,
        tripIdleTime: Int,
        tripAvgSpeed: Double,
        tripMaxSpeed: Double,
        tripHardBreakingTime: Double,
        tripRapidAccelationTime: Double,
        tripExcessiveSpeedTime: Double
    ) {
        self.dayTripCnt = dayTripCnt
        self.tripDay = tripDay
        self.tripDist = tripDist
        self.tripDrvTime = tripDrvTime
        self.tripIdleTime = tripIdleTime
        self.tripAvgSpeed = tripAvgSpeed
        self.tripMaxSpeed = tripMaxSpeed
        self.tripHardBreakingTime = tripHardBreakingTime
        self.tripRapidAccelationTime = tripRapidAccelationTime
        self.tripExcessiveSpeedTime = tripExcessiveSpeedTime
    }

    public init(dictionary: [String: Any]) {
        self.dayTripCnt = Self.parseInt(dictionary["dayTripCnt"])
        self.tripDay = (dictionary["tripDay"] as? String) ?? ""
        self.tripDist = Self.parseDouble(dictionary["tripDist"])
        self.tripDrvTime = Self.parseInt(dictionary["tripDrvTime"])
        self.tripIdleTime = Self.parseInt(dictionary["tripIdleTime"])
        self.tripAvgSpeed = Self.parseDouble(dictionary["tripAvgSpeed"])
        self.tripMaxSpeed = Self.parseDouble(dictionary["tripMaxSpeed"])
        self.tripHardBreakingTime = Self.parseDouble(dictionary["tripHardBreakingTime"])
        let rapid = dictionary["tripRapidAccelationTime"] ?? dictionary["tripRapidAccelerationTime"]
        self.tripRapidAccelationTime = Self.parseDouble(rapid)
        self.tripExcessiveSpeedTime = Self.parseDouble(dictionary["tripExcessiveSpeedTime"])
    }

    public static func parseList(from response: [String: Any]) -> [ChinaTripDetail] {
        guard let resMsg = response["resMsg"] as? [String: Any],
              let list = resMsg["tripInfo"] as? [[String: Any]] else {
            return []
        }
        return list.map(ChinaTripDetail.init(dictionary:))
    }

    private static func parseInt(_ value: Any?) -> Int {
        if let v = value as? Int { return v }
        if let v = value as? NSNumber { return v.intValue }
        if let s = value as? String, let v = Int(s) { return v }
        return 0
    }

    private static func parseDouble(_ value: Any?) -> Double {
        if let v = value as? Double { return v }
        if let v = value as? NSNumber { return v.doubleValue }
        if let s = value as? String, let v = Double(s) { return v }
        return 0
    }
}

// MARK: - 月/日行程汇总 (POST /api/v1/spa/vehicles/{id}/tripinfo)

/// 月模式中单日有行程的标记项
public struct ChinaTripMonthDay: Codable, Sendable, Equatable, Identifiable {
    public let tripDayInMonth: String
    public let tripCntDay: Int

    public var id: String { tripDayInMonth }

    public init(tripDayInMonth: String, tripCntDay: Int) {
        self.tripDayInMonth = tripDayInMonth
        self.tripCntDay = tripCntDay
    }
}

/// 单段行程记录（`dayTripList[].tripList[]` 或 `lastestTripList[]`）
public struct ChinaTripItem: Codable, Sendable, Equatable, Identifiable {
    public let serviceTID: String?
    public let tripDay: String?
    public let tripTime: String?
    public let tripStartTime: String?
    public let tripEndTime: String?
    public let tripDist: Double
    public let tripDrvTime: Int
    public let tripIdleTime: Int
    public let tripAvgSpeed: Double
    public let tripMaxSpeed: Double

    public var id: String {
        [tripDay, tripStartTime, tripEndTime, tripTime, serviceTID]
            .compactMap { $0 }
            .joined(separator: "-") + "-\(tripDist)-\(tripDrvTime)"
    }

    public init(
        serviceTID: String? = nil,
        tripDay: String? = nil,
        tripTime: String? = nil,
        tripStartTime: String? = nil,
        tripEndTime: String? = nil,
        tripDist: Double,
        tripDrvTime: Int,
        tripIdleTime: Int,
        tripAvgSpeed: Double,
        tripMaxSpeed: Double
    ) {
        self.serviceTID = serviceTID
        self.tripDay = tripDay
        self.tripTime = tripTime
        self.tripStartTime = tripStartTime
        self.tripEndTime = tripEndTime
        self.tripDist = tripDist
        self.tripDrvTime = tripDrvTime
        self.tripIdleTime = tripIdleTime
        self.tripAvgSpeed = tripAvgSpeed
        self.tripMaxSpeed = tripMaxSpeed
    }
}

/// 单日汇总记录（`dayTripList[]`）
public struct ChinaTripDayRecord: Codable, Sendable, Equatable, Identifiable {
    public let tripDay: String
    public let dayTripCnt: Int
    public let tripDist: Double
    public let tripDrvTime: Int
    public let tripIdleTime: Int
    public let tripAvgSpeed: Double
    public let tripMaxSpeed: Double
    public let tripList: [ChinaTripItem]

    public var id: String { "\(tripDay)-\(dayTripCnt)" }

    public init(
        tripDay: String,
        dayTripCnt: Int,
        tripDist: Double,
        tripDrvTime: Int,
        tripIdleTime: Int,
        tripAvgSpeed: Double,
        tripMaxSpeed: Double,
        tripList: [ChinaTripItem]
    ) {
        self.tripDay = tripDay
        self.dayTripCnt = dayTripCnt
        self.tripDist = tripDist
        self.tripDrvTime = tripDrvTime
        self.tripIdleTime = tripIdleTime
        self.tripAvgSpeed = tripAvgSpeed
        self.tripMaxSpeed = tripMaxSpeed
        self.tripList = tripList
    }
}

/// 月/日行程汇总响应（`TripInfoResponse.resMsg`）
public struct ChinaTripSummary: Codable, Sendable, Equatable {
    public let tripPeriodType: Int
    public let monthTripDayCnt: Int
    public let tripDist: Double
    public let tripDrvTime: Int
    public let tripIdleTime: Int
    public let tripAvgSpeed: Double
    public let tripMaxSpeed: Double
    public let tripDayList: [ChinaTripMonthDay]
    public let dayTripList: [ChinaTripDayRecord]
    public let lastestTripList: [ChinaTripItem]

    public var isEmpty: Bool {
        tripDayList.isEmpty
            && dayTripList.isEmpty
            && lastestTripList.isEmpty
            && monthTripDayCnt == 0
            && tripDist <= 0
            && tripDrvTime == 0
    }

    public init(
        tripPeriodType: Int,
        monthTripDayCnt: Int,
        tripDist: Double,
        tripDrvTime: Int,
        tripIdleTime: Int,
        tripAvgSpeed: Double,
        tripMaxSpeed: Double,
        tripDayList: [ChinaTripMonthDay],
        dayTripList: [ChinaTripDayRecord],
        lastestTripList: [ChinaTripItem]
    ) {
        self.tripPeriodType = tripPeriodType
        self.monthTripDayCnt = monthTripDayCnt
        self.tripDist = tripDist
        self.tripDrvTime = tripDrvTime
        self.tripIdleTime = tripIdleTime
        self.tripAvgSpeed = tripAvgSpeed
        self.tripMaxSpeed = tripMaxSpeed
        self.tripDayList = tripDayList
        self.dayTripList = dayTripList
        self.lastestTripList = lastestTripList
    }

    /// 从完整响应体（含 `resMsg`）或已解包的 `resMsg` 解析；无有效数据体时返回 `nil`
    public static func parse(from response: [String: Any]) -> ChinaTripSummary? {
        let payload: [String: Any]
        if let resMsg = response["resMsg"] as? [String: Any] {
            payload = resMsg
        } else if response["retCode"] != nil || response["resCode"] != nil {
            // 服务端返回 200 {"retCode":"S"} 但无 resMsg
            return nil
        } else {
            payload = response
        }

        if payload.isEmpty { return nil }

        let monthDays: [ChinaTripMonthDay] = ((payload["tripDayList"] as? [[String: Any]]) ?? []).compactMap { item in
            guard let day = item["tripDayInMonth"] as? String, !day.isEmpty else { return nil }
            return ChinaTripMonthDay(tripDayInMonth: day, tripCntDay: parseInt(item["tripCntDay"]))
        }

        let dayRecords: [ChinaTripDayRecord] = ((payload["dayTripList"] as? [[String: Any]]) ?? []).map { dayDict in
            let dayStr = (dayDict["tripDay"] as? String) ?? ""
            let trips = ((dayDict["tripList"] as? [[String: Any]]) ?? []).map { parseTripItem($0, fallbackDay: dayStr) }
            return ChinaTripDayRecord(
                tripDay: dayStr,
                dayTripCnt: parseInt(dayDict["dayTripCnt"]),
                tripDist: parseDouble(dayDict["tripDist"]),
                tripDrvTime: parseInt(dayDict["tripDrvTime"]),
                tripIdleTime: parseInt(dayDict["tripIdleTime"]),
                tripAvgSpeed: parseDouble(dayDict["tripAvgSpeed"]),
                tripMaxSpeed: parseDouble(dayDict["tripMaxSpeed"]),
                tripList: trips
            )
        }

        let latestTrips: [ChinaTripItem] = ((payload["lastestTripList"] as? [[String: Any]]) ?? []).map {
            parseTripItem($0, fallbackDay: nil)
        }

        let summary = ChinaTripSummary(
            tripPeriodType: parseInt(payload["tripPeriodType"]),
            monthTripDayCnt: parseInt(payload["monthTripDayCnt"]),
            tripDist: parseDouble(payload["tripDist"]),
            tripDrvTime: parseInt(payload["tripDrvTime"]),
            tripIdleTime: parseInt(payload["tripIdleTime"]),
            tripAvgSpeed: parseDouble(payload["tripAvgSpeed"]),
            tripMaxSpeed: parseDouble(payload["tripMaxSpeed"]),
            tripDayList: monthDays,
            dayTripList: dayRecords,
            lastestTripList: latestTrips
        )

        return summary.isEmpty ? nil : summary
    }

    private static func parseTripItem(_ dict: [String: Any], fallbackDay: String?) -> ChinaTripItem {
        let tid: String?
        if let s = dict["serviceTID"] as? String, !s.isEmpty {
            tid = s
        } else if let n = dict["serviceTID"] as? NSNumber {
            let intVal = n.intValue
            tid = Double(intVal) == n.doubleValue ? String(intVal) : String(n.doubleValue)
        } else {
            tid = nil
        }

        return ChinaTripItem(
            serviceTID: tid,
            tripDay: (dict["tripDay"] as? String) ?? fallbackDay,
            tripTime: dict["tripTime"] as? String,
            tripStartTime: dict["tripStartTime"] as? String,
            tripEndTime: dict["tripEndTime"] as? String,
            tripDist: parseDouble(dict["tripDist"]),
            tripDrvTime: parseInt(dict["tripDrvTime"]),
            tripIdleTime: parseInt(dict["tripIdleTime"]),
            tripAvgSpeed: parseDouble(dict["tripAvgSpeed"]),
            tripMaxSpeed: parseDouble(dict["tripMaxSpeed"])
        )
    }

    private static func parseInt(_ value: Any?) -> Int {
        if let v = value as? Int { return v }
        if let v = value as? NSNumber { return v.intValue }
        if let s = value as? String, let v = Int(s) { return v }
        return 0
    }

    private static func parseDouble(_ value: Any?) -> Double {
        if let v = value as? Double { return v }
        if let v = value as? NSNumber { return v.doubleValue }
        if let s = value as? String, let v = Double(s) { return v }
        return 0
    }
}

// MARK: - 平均油耗模型（MQTT FuelSystem.averageFuelEconomy）

/// 平均油耗：REST `/status/latest` 不包含此字段，需通过 MQTT 实时通道获取
public struct ChinaAverageFuelEconomy: Codable, Sendable, Equatable {
    /// 累计平均油耗
    public let accumulated: Double
    /// 加油后平均油耗
    public let afterRefuel: Double
    /// 本次行驶油耗
    public let drive: Double
    /// 单位枚举（待 MQTT 实测确认）
    public let unit: Int

    public init(accumulated: Double, afterRefuel: Double, drive: Double, unit: Int) {
        self.accumulated = accumulated
        self.afterRefuel = afterRefuel
        self.drive = drive
        self.unit = unit
    }
}

// MARK: - 日期格式工具（固定 Asia/Shanghai）

public enum ChinaTripDateFormatter {
    private static let shanghaiTimeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current

    public static func monthString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = shanghaiTimeZone
        formatter.dateFormat = "yyyyMM"
        return formatter.string(from: date)
    }

    public static func dayString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = shanghaiTimeZone
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: date)
    }
}
