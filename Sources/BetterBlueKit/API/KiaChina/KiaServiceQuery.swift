import Foundation

public enum KiaServiceQuery: String, CaseIterable, Sendable {
    case monthly = "月度故障排查"
    case valet = "代客泊车状态"
    case notices = "OTA 升级公告"
    case version = "车机和地图版本"
    case alerts = "车辆提醒设置"
    case destination = "目的地步行导航"

    public struct Section: Sendable {
        public let title: String
        public let rows: [(String, String)]
        public var destination: URL? = nil
        public var idleCount: Int? = nil
    }

    func request(id: String, month: String, page: Int = 1) throws -> (path: String, body: [String: Any]?) {
        guard !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            throw APIError(message: "车辆标识无效")
        }
        let base = "/api/v1/spa/vehicles/\(id)/"
        switch self {
        case .monthly:
            guard month.range(of: #"^[0-9]{4}(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil else {
                throw APIError(message: "月份无效")
            }
            return (base + "monthlyreport/v2", ["setRptMonth": month])
        case .valet: return ("/api/v2/spa/vehicles/\(id)/status/valet", nil)
        case .notices:
            guard page > 0 else { throw APIError(message: "页码无效") }
            return ("/api/v1/ispa/app/fotaNoticeList", ["pageIndex": page])
        case .version: return (base + "status/huversion", nil)
        case .alerts: return (base + "setting/alert", nil)
        case .destination: return (base + "finaldestination", nil)
        }
    }

    static func payload(_ json: [String: Any], status: Int) throws -> [String: Any] {
        guard status == 200, json["retCode"] as? String == "S", json["resCode"] as? String == "0000",
              let data = json["resMsg"] as? [String: Any] else {
            throw APIError(message: "未能确认服务端返回成功（HTTP \(status)，业务码 \(json["resCode"] as? String ?? "缺失")）")
        }
        return data
    }

    func sections(_ data: [String: Any]) throws -> [Section] {
        func group(_ title: String, _ source: [String: Any], _ fields: [(String, String)]) -> Section? {
            let rows = fields.compactMap { key, label -> (String, String)? in
                guard let raw = (source[key] as? String) ?? (source[key] as? NSNumber)?.stringValue,
                      !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                let options: [String: String]
                switch key {
                case "needUpdate": options = ["0":"无需更新","1":"有可用更新"]
                case "ecuOtaUpdateSupport": options = ["0":"不支持","1":"支持"]
                case "valetMode": options = ["0":"已关闭","1":"已开启"]
                case "areaCheck": options = ["0":"否","1":"是"]
                case "regdt","createDate","startDate","endDate":
                    return (label, KiaPageDetails.date(raw) ?? "时间待确认")
                case "status","failureStatus","speedUnit":
                    return (label, Int(raw) == nil ? raw : "含义待确认（编号 " + raw + "）")
                case "maxNotiCount": return (label, raw + " 次")
                default: return (label, raw)
                }
                let normalized = ["true":"1", "false":"0", "Y":"1", "N":"0"][raw] ?? raw
                return (label, options[normalized] ?? "含义待确认")
            }
            return rows.isEmpty ? nil : Section(title: title, rows: rows)
        }
        switch self {
        case .monthly:
            let report = data["monthlyReport"] as? [String: Any] ?? data
            guard let list = report["breakdown"] as? [[String: Any]] else {
                throw APIError(message: "月报未返回故障列表")
            }
            if list.isEmpty { return [Section(title: "本月故障列表为空", rows: [])] }
            return list.enumerated().compactMap { index, item in
                group("故障记录 \(index + 1)", item, [("systemName","系统"), ("title","标题"), ("message","说明"),
                    ("ecuID","控制器编号"), ("failureStatus","故障状态"), ("createDate","记录时间")])
            }
        case .notices:
            guard let list = data["noticeInfo"] as? [[String: Any]] else {
                throw APIError(message: "未收到升级公告列表")
            }
            if list.isEmpty { return [Section(title: "本页暂无升级公告", rows: [])] }
            return list.enumerated().compactMap { index, notice in
                group("升级公告 \(index + 1)", notice, [("regdt","日期"), ("contents","内容"), ("status","发布状态")])
            }
        case .version:
            return [group(rawValue, data, [("headUnitModelname","车机型号"), ("currentHeadUnitVersion","车机版本"),
                ("currentMapVersion","地图版本"), ("eventSourceVersionNm","升级前版本"), ("eventTargetVersionNm","目标版本"),
                ("needUpdate","软件更新"), ("ecuOtaUpdateSupport","控制器无线升级")])].compactMap { $0 }
        case .valet:
            return [group(rawValue, data, [("valetMode","代客模式"), ("startDate","开始时间"),
                ("endDate","结束时间"), ("areaCheck","区域检查")])].compactMap { $0 }
        case .alerts:
            var groups = [group("怠速提醒", data["idlevalue"] as? [String: Any] ?? [:], [("maxNotiCount","最大提醒次数")]),
                    group("代客提醒", data["valetvalue"] as? [String: Any] ?? [:], [("idletime","怠速时长（单位待确认）"),
                        ("speed","车速"), ("speedUnit","车速单位")])].compactMap { $0 }
            if !groups.isEmpty { groups[0].idleCount = KiaIdleAlert.count(data) }
            return groups
        case .destination:
            guard let raw = data["fdgURL"] as? String, let url = URL(string: raw), url.scheme == "https",
                  let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
                throw APIError(message: "未返回有效的 HTTPS 导航链接")
            }
            return [Section(title: "步行导航", rows: [("链接来源", host)], destination: url)]
        }
    }
}

extension KiaChinaAPIClient {
    public func query(_ service: KiaServiceQuery, vehicle: Vehicle, token: AuthToken, month: String, page: Int = 1, alternateMonth: Bool = false) async throws -> [KiaServiceQuery.Section] {
        let request = try service.request(id: vehicle.regId, month: month, page: page)
        let path = service == .monthly && alternateMonth
            ? "/api/v2/spa/vehicles/\(vehicle.regId)/monthlyreport" : request.path
        let (_, json, response) = try await performJSONRequest(url: baseURL + path,
            method: request.body == nil ? .GET : .POST,
            headers: chinaUserHeaders(token),
            body: request.body, requestType: .fetchVehicleStatus, vin: vehicle.vin)
        if service == .notices, json["noticeInfo"] != nil {
            guard response.statusCode == 200, json["retCode"] as? String == "S",
                  json["resCode"] as? String == "0000" else {
                throw APIError(message: "升级公告缺少可确认的业务成功码")
            }
            return try service.sections(json)
        }
        return try service.sections(KiaServiceQuery.payload(json, status: response.statusCode))
    }
}

extension VehicleProfile {
    public var valetModeOption: Int? {
        let value = vehicleOption["tmuInfo"]?.objectValue?["remoteServiceOption"]?.objectValue?["valetModeOption"]
        if case .integer(let code) = value { return code }
        return nil
    }
}
