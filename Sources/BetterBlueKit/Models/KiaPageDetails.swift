import Foundation

extension KiaResponseFields {
    public static let updated = Notification.Name("KiaResponseFields.updated")
}

/// Supplement existing native sections with locally saved details. Do not infer vehicle state from a response envelope.
public enum KiaPageDetails: Sendable, Hashable {
    case identity, security, registration, power, lights, diagnosis, weather, location
    case reservation, notifications, trips, notices, score, service(KiaServiceQuery)

    public struct Row: Sendable, Equatable {
        public let title: String
        public let value: String
    }

    public var heading: String {
        switch self {
        case .identity: "账号资料"
        case .security: "安全记录"
        case .registration: "车辆登记与服务"
        case .power: "供电与远程服务"
        case .lights: "车灯线路检查"
        case .diagnosis: "车载系统自检"
        case .weather: "天气实况"
        case .location: "定位信息"
        case .reservation: "云端预约记录"
        case .notifications: "其他提醒"
        case .trips: "最近查询的行程统计"
        case .notices: "公告发布信息"
        case .score: "驾驶报告"
        case .service(let service): service.rawValue
        }
    }

    public func matches(_ endpoint: String) -> Bool {
        switch self {
        case .identity, .security: endpoint.hasSuffix("/user/profile")
        case .registration: endpoint.hasSuffix("/v1/vehicles") || endpoint.hasSuffix("/cars")
        case .power, .lights, .diagnosis:
            endpoint.contains("/spa/vehicles/") && (endpoint.hasSuffix("/status") || endpoint.hasSuffix("/status/latest"))
        case .weather: endpoint.hasSuffix("/weather")
        case .location: endpoint.hasSuffix("/location")
        case .reservation: endpoint.hasSuffix("/reservation/engine")
        case .notifications: endpoint.hasSuffix("/setting/noti")
        case .trips: endpoint.hasSuffix("/tripinfo") || endpoint.hasSuffix("/tripinfo/detail")
        case .notices: endpoint.contains("/app/notice")
        case .score: endpoint.contains("getSafeDrivingPoint")
        case .service(let service):
            switch service {
            case .monthly: endpoint.contains("/monthlyreport/")
            case .valet: endpoint.hasSuffix("/status/valet")
            case .notices: endpoint.hasSuffix("/fotaNoticeList")
            case .version: endpoint.hasSuffix("/status/huversion")
            case .alerts: endpoint.hasSuffix("/setting/alert")
            case .destination: endpoint.hasSuffix("/finaldestination")
            }
        }
    }

    public func rows(from snapshot: KiaResponseFields, registration: String) -> [Row] {
        guard matches(snapshot.endpoint), (200..<300).contains(snapshot.status) else { return [] }
        if let scope = snapshot.vehicleScope, scope != KiaResponseFields.digest(registration) { return [] }
        if snapshot.endpoint.contains("/spa/vehicles/"), snapshot.vehicleScope == nil { return [] }
        let fields = snapshot.fields
        if fields.contains(where: { ($0.path == "retCode" && $0.value != "S") || ($0.path == "resCode" && $0.value != "0000") }) { return [] }
        var result: [Row] = []
        let owners = fields.filter { ($0.path.hasSuffix(".vehicleId") || $0.path.hasSuffix(".carId")) && $0.value == registration }
            .map { String($0.path.prefix(while: { $0 != "." })) + "." }
        func add(_ title: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            let row = Row(title: title, value: value)
            if !result.contains(row) { result.append(row) }
        }
        for field in fields {
            let key = String(field.path.split(separator: ".").last ?? "")
            let raw = field.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !["", "已隐藏","空值（null）","空列表 []","空对象 {}","空字符串","null","-"].contains(raw) else { continue }
            let bit: Bool? = switch raw {
            case "是（true）","true","1","Y": true
            case "否（false）","false","0","N": false
            default: nil
            }
            func flag(_ title: String, _ yes: String, _ no: String) { add(title, bit.map { $0 ? yes : no }) }
            func unit(_ suffix: String) -> String? {
                guard let number = Double(raw), number.isFinite else { return nil }
                return number.formatted(.number.precision(.fractionLength(0...6))) + suffix
            }
            switch self {
            case .registration:
                guard owners.contains(where: field.path.hasPrefix) else { continue }
                switch key {
                case "regDate": add("车辆登记日期", Self.date(raw))
                case "enrollmentDate": add("车辆加入日期", Self.date(raw))
                case "createDate": add("绑定记录创建时间", Self.date(raw))
                case "subscribeDate": add("服务订阅日期", Self.date(raw))
                case "master", "IsMater": flag("车辆身份","主用户","非主用户")
                case "carShare": flag("车辆共享","已共享","未共享")
                case "carUserProfile": flag("车内用户档案","有","无")
                case "genType": add("车机代际", ["GEN1":"第一代","GEN2":"第二代","GEN3":"第三代"][raw])
                case "type": if raw == "GN" { add("动力类型","燃油车") }
                case "saleCarmdlEnNm": add("销售车型", raw)
                case "saleSpecYearCd": if raw.count == 4, Int(raw) != nil { add("销售年款",raw + " 款") }
                case "nickname": add("车辆昵称",raw)
                case "bleFunc": flag("普通蓝牙钥匙","支持","不支持")
                case "digitalKey2Option": flag("数字钥匙 2","支持","不支持")
                default: break
                }
            case .power:
                switch key {
                case "acc": flag("附件电源","已接通","已断开")
                case "ign3": flag("第三路点火电源","已接通","已断开")
                case "remoteControlAvailable": flag("远程控制","可用","暂不可用")
                case "systemCutOffAlert": flag("系统断电提醒","有提醒","无提醒")
                default: break
                }
            case .lights:
                if field.path.contains(".lampWireStatus."), let name = KiaVehicleReading.lampTitles[key] {
                    flag(name,"有报警","无报警")
                }
            case .diagnosis:
                if field.path.contains(".dtcAutocare."), let item = KiaDiagnostic(rawValue: key), ["0","1"].contains(raw) {
                    add(item.title, raw == "1" ? "报告故障" : "未报故障")
                }
            case .location:
                switch key {
                case "lat": add("纬度",unit("°"))
                case "lon","lng": add("经度",unit("°"))
                case "head": if let angle = Double(raw), (0...360).contains(angle) {
                    add("车头朝向", ["北","东北","东","东南","南","西南","西","西北"][Int((angle + 22.5) / 45) % 8] + "（" + raw + "°）")
                }
                case "time": add("定位时间",Self.date(raw))
                case "value" where field.path.hasSuffix("speed.value"):
                    if Double(raw) == 0 { add("定位时车速","静止") }
                    else if let speedUnit = fields.first(where: { $0.path.hasSuffix("speed.unit") })?.value,
                            let suffix = ["km/h":" 公里/小时","mph":" 英里/小时"][speedUnit] { add("定位时车速",unit(suffix)) }
                case "hdop","pdop": add(key == "hdop" ? "水平精度因子" : "位置精度因子",raw == "0" ? "暂无有效读数" : unit(""))
                default: break
                }
            case .weather:
                switch key {
                case "city": add("城市",raw)
                case "condition": add("天气",raw)
                case "temp": add("气温",unit(" ℃") ?? raw)
                case "humidity": add("相对湿度",unit("%") ?? raw)
                case "vis": add("能见度",unit(" 米") ?? raw)
                case "windDegrees": add("风向角",unit("°"))
                case "windDir": add("风向",raw)
                case "windLevel": add("风力",unit(" 级") ?? raw)
                case "limit": if Int(raw) == nil { add("限行提示",raw) }
                case "liveIndex": if Int(raw) == nil { add("生活指数",raw) }
                case "updatetime": add("观测时间",Self.date(raw))
                default: break
                }
            case .identity:
                if key == "social" { flag("第三方账号登录","是","否") }
                if key == "nickName" { add("昵称",raw) }
            case .security:
                if key == "passwordDate" { add("密码更新时间",Self.date(raw)) }
                if key == "pinDate" { add("控车密码更新时间",Self.date(raw)) }
            case .reservation:
                if key == "airCtrl" { add("预约空调",["0":"关闭","1":"开启","2":"沿用上次设置"][raw]) }
                if key == "igniOnDuration" { add("预约启动时长",raw == "0" ? "默认时长" : unit(" 分钟")) }
                if key == "defrost" { flag("预约除霜","开启","关闭") }
                if key == "heating1" { flag("预约加热","开启","关闭") }
            case .trips:
                guard !field.path.contains("[") else { continue }
                switch key {
                case "monthTripDayCnt": add("行驶天数",unit(" 天"))
                case "tripDist": add("行驶里程",unit(" 公里"))
                case "tripDrvTime": add("行驶时长",unit(" 分钟"))
                case "tripIdleTime": add("怠速时长",unit(" 分钟"))
                case "tripAvgSpeed": add("平均车速",unit(" 公里/小时"))
                case "tripMaxSpeed": add("最高车速",unit(" 公里/小时"))
                default: break
                }
            case .notifications:
                if let title = ["doorNotiYn":"车门提醒","engineNotiYn":"发动机提醒","serviceNotiYn":"服务提醒","noticeNotiYn":"公告提醒"][key] {
                    flag(title,"已开启","已关闭")
                }
            case .notices, .service(.notices):
                if ["regdt","regDate","startDate","endDate"].contains(key) {
                    add(key == "endDate" ? "公告截止时间" : key == "startDate" ? "公告生效时间" : "发布时间",Self.date(raw))
                }
            case .score:
                if key == "rptYearMonth" { add("统计月份", ChinaDisplayTime.month(raw)) }
            case .service:
                if key == "updateTime" || key == "lastUpdateTime" { add("更新时间",Self.date(raw)) }
            }
        }
        return result
    }

    public static func date(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count == 13, text.allSatisfy(\.isNumber), let millis = Double(text) {
            return ChinaDisplayTime.record(Date(timeIntervalSince1970: millis / 1000))
        }
        // An explicit offset marks an instant. Bare Kia timestamps already use Beijing wall time.
        if text.contains(":"), text.range(of: #"(Z|[+-]\d{2}:?\d{2})$"#, options: .regularExpression) != nil {
            let iso = text.replacingOccurrences(of: " ", with: "T")
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let instant = formatter.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) else { return nil }
            return ChinaDisplayTime.record(instant)
        }
        let digits = text.filter(\.isNumber)
        guard digits.count >= 8, let year = Int(digits.prefix(4)), (1900...2199).contains(year),
              let month = Int(digits.dropFirst(4).prefix(2)), let day = Int(digits.dropFirst(6).prefix(2)),
              let date = ChinaDisplayTime.calendar.date(from: DateComponents(year: year, month: month, day: day)),
              ChinaDisplayTime.calendar.component(.month, from: date) == month,
              ChinaDisplayTime.calendar.component(.day, from: date) == day else { return nil }
        let label = ChinaDisplayTime.day(date)
        if digits.count == 8 { return label }
        guard digits.count >= 12, let hour = Int(digits.dropFirst(8).prefix(2)), hour < 24,
              let minute = Int(digits.dropFirst(10).prefix(2)), minute < 60 else { return nil }
        return label + String(format: " %02d:%02d", hour, minute)
    }
}

extension KiaPageDetails {
    public struct Snapshot: Sendable {
        public let rows: [Row]
        public let date: Date
    }

    public func latest(account: UUID, registration: String, logs: [HTTPLog]) async -> Snapshot? {
        let archive = KiaPageCache(account: account)
        var candidates = archive.responses().filter { matches($0.endpoint) }
        var seen = Set<String>()
        for log in logs where log.accountId == account && log.error == nil && log.responseStatus == 200 {
            guard let url = URL(string: log.url), matches(url.path),
                  !url.path.contains("/spa/vehicles/") || url.pathComponents.contains(registration),
                  !seen.contains(url.path), let body = log.responseBody,
                  let response = KiaResponseFields(url: url, method: log.method, status: 200,
                                                   data: Data(body.utf8), date: log.timestamp) else { continue }
            guard !rows(from: response, registration: registration).isEmpty else { continue }
            seen.insert(url.path)
            candidates.append(response)
        }
        var displayed: [Row] = []
        var date: Date?
        for candidate in candidates.sorted(by: { $0.date > $1.date }) {
            let values = rows(from: candidate, registration: registration)
            guard !values.isEmpty else { continue }
            date = date ?? candidate.date
            for row in values where !displayed.contains(where: { $0.title == row.title }) { displayed.append(row) }
            if self != .registration { break }
        }
        guard let date else { return nil }
        return Snapshot(rows: displayed, date: date)
    }
}
