import CoreFoundation
import Foundation

/// A point-in-time, local projection. It has no VIN and cannot be used as a
/// VehicleStatus, as a capability, or to satisfy any remote-control precondition.
public struct K5Inspection: Sendable {
    public static let maximumBytes = 16 * 1024 * 1024
    public static let maximumTextBytes = 1024 * 1024
    public enum Group: String, CaseIterable, Sendable {
        case headUnit = "车机自检"
        case power = "电源与点火"
        case temperatures = "动力温度"
        case climate = "空调与座椅"
        case body = "车身与照明"
        case drive = "行驶与仪表"
        case settings = "车机设置"
    }

    /// Milliseconds since the Inspector session began. Source timestamps belong
    /// to different clocks and must never be used to align independent channels.
    public struct TemperatureSample: Sendable, Identifiable, Hashable {
        public let id: Int
        public let elapsedMilliseconds: Int
        public let celsius: Double
    }

    public struct Reading: Sendable, Identifiable, Equatable {
        public let id: String
        public let group: Group
        public let title: String
        public let value: String
        public let note: String
        public enum Quality: Sendable, Equatable { case interpreted, raw, invalid, missing }
        public let quality: Quality
        public var hasValue: Bool { quality == .interpreted || quality == .raw }
        public fileprivate(set) var temperatureSamples: [TemperatureSample] = []
    }

    public enum Issue: Error, LocalizedError {
        case fileSize, textSize, unsupported, recording, malformed, duplicate, noReadings, simulation
        public var errorDescription: String? {
            switch self {
            case .fileSize: "文件为空或超过 16 MB。请选择完整的报告。"
            case .textSize: "诊断 TXT 超过 1 MB。请选择原始导出文件。"
            case .unsupported: "请选择凯酷桌面的自检 JSON、只读诊断 TXT 或 HKCar Inspector 0.4.0 至 0.7.0 的 JSON。"
            case .simulation: "这是数字孪生的调试记录。为避免和车辆样本混淆，此处不导入模拟文件。"
            case .recording: "报告尚未结束。请使用已停止采集后导出的报告。"
            case .malformed: "报告格式、数据类型或采样记录不一致。请重新选择原始导出文件。"
            case .duplicate: "同一属性或区域出现重复记录，无法确定应使用哪条数据。"
            case .noReadings: "这份报告没有可显示的凯酷车况记录。"
            }
        }
    }

    public let exportedAt: Date?
    public private(set) var isSelfCheck = false
    public private(set) var captureQuality: CaptureQuality?
    public var title: String {
        if isSelfCheck { return "凯酷桌面 · 车机自检 0.4.0" }
        return exportedAt == nil ? "HKCar Inspector " + version : "凯酷桌面 · 只读诊断"
    }
    public let version: String
    public let readings: [Reading]
    public private(set) var climateStages: [ClimateStage] = []
    public private(set) var recoveryNotice: String?

    public init(data: Data) throws {
        guard !data.isEmpty, data.count <= Self.maximumBytes else { throw Issue.fileSize }
        let payload = data.starts(with: [0xef, 0xbb, 0xbf]) ? Data(data.dropFirst(3)) : data
        if payload.starts(with: "凯酷桌面 · 只读诊断".utf8) {
            let desktop = try Self.desktopReport(payload)
            self.exportedAt = desktop.0
            self.version = "T3113C-230717"
            self.readings = desktop.1
            return
        }
        self.exportedAt = nil
        guard let doc = (try? JSONSerialization.jsonObject(with: payload)) as? Object,
              Self.int(doc["schema"]) == 2, doc["catalog"] as? String == "T3113C-230717",
              let app = doc["app"] as? String else { throw Issue.unsupported }
        if app == "HKCar Inspector 0.4.0", doc["edition"] as? String == "youth-ui-040" {
            guard Self.flag(doc["stopped"]) == true else { throw Issue.recording }
            self.isSelfCheck = true
            self.version = "0.4.0"
            self.readings = try Self.selfCheck(doc)
            return
        }
        guard doc["edition"] == nil, doc["modules"] == nil, doc["probes040"] == nil,
              let profile = doc["profile"] as? String,
              let version = ["inspection-040": "0.4.0", "inspection-050": "0.5.0",
                             "inspection-060": "0.6.0", "inspection-070": "0.7.0"][profile],
              app == "HKCar Inspector " + version else { throw Issue.unsupported }
        guard Self.flag(doc["stopped"]) == true else { throw Issue.recording }
        guard doc["permissions"] is Object, let configs = doc["propertyConfigs"] as? [Object],
              let rows = doc["results"] as? [Object], configs.count <= 4096, rows.count <= 4096 else {
            throw Issue.malformed
        }
        self.version = version
        captureQuality = try Self.captureQuality(doc, version: version)
        // The Inspector closes a recovered copy even if its last checkpoint
        // was saved mid-capture. Do not present it as a complete session.
        if doc["recovered"] != nil || doc["stoppedAtSave"] != nil {
            guard let recovered = Self.flag(doc["recovered"]),
                  doc["stoppedAtSave"] == nil || (recovered && Self.flag(doc["stoppedAtSave"]) != nil) else {
                throw Issue.malformed
            }
            if recovered {
                recoveryNotice = switch Self.flag(doc["stoppedAtSave"]) {
                case true: "这份报告从暂存恢复。保存时已停止采集，记录可能不完整。"
                case false: "这份报告从暂存恢复。保存时仍在采集，后续记录可能缺失。"
                case nil: "这份报告从暂存恢复。保存时的采集状态未知，记录可能不完整。"
                }
            }
        }
        let inventory = try Self.inventory(configs)
        // Capability rows may appear after status rows. Use the same source,
        // access, area and time checks for both, scoped to this file and seat.
        var seatConfiguration: [Int: Int] = [:]
        var steeringConfiguration: Int?
        for row in rows {
            guard let key = Self.property(row), key == 0x25402017 || key == 0x21402022,
                  let area = Self.int(row["area"]), let meta = Self.catalog[key] else { continue }
            let setup = try Self.reading(row, property: key, area: area, id: "", definition: meta, config: inventory[key])
            guard setup.quality == .interpreted, let code = Self.int(row["value"]) else { continue }
            if key == 0x25402017 { seatConfiguration[area] = code }
            else { steeringConfiguration = code }
        }
        var values = [Reading]()
        var seen = Set<String>()
        for row in rows {
            guard let property = Self.property(row), let meta = Self.catalog[property] else { continue }
            guard let area = Self.int(row["area"]), (0...Int(Int32.max)).contains(area) else { throw Issue.malformed }
            let address = String(format: "0x%08X", property) + (area == 0 ? "" : " · \(area)")
            guard seen.insert(address).inserted else { throw Issue.duplicate }
            let sample = try Self.reading(row, property: property, area: area, id: address,
                                          definition: meta, config: inventory[property],
                                          equipment: property == 0x25402018 ? seatConfiguration[area] : steeringConfiguration)
            values.append(sample)
        }
        if let powertrain = doc["powertrainTemperatures"] {
            guard version == "0.7.0", let block = powertrain as? Object else { throw Issue.malformed }
            values += try Self.temperatures(block)
        }
        if let stages = doc["climateStages"] {
            guard let frames = stages as? [Object] else { throw Issue.malformed }
            climateStages = try Self.climateHistory(frames, legacy: version == "0.4.0")
        }
        self.readings = values
        guard !values.isEmpty || !climateStages.isEmpty else { throw Issue.noReadings }
    }
}

extension K5Inspection {
    typealias Object = [String: Any]
    // Inspector040Bridge exports a device self-check, not vehicle properties.
    // Keep only known module states and aggregate counts. In particular, do
    // not retain identifiers, addresses, diagnostic text or chip temperatures.
    private static func selfCheck(_ doc: Object) throws -> [Reading] {
        let titles = [
            ("baseline", "运行环境"), ("compat", "系统兼容性"), ("carplay", "CarPlay 与 USB"),
            ("codecs", "媒体编解码"), ("effects", "音效"), ("bluetooth", "蓝牙"),
            ("settings", "系统设置"), ("nodes", "硬件接口"), ("trust", "系统信任库"), ("gnss", "卫星定位")
        ]
        let states = ["ok": "已检查", "limit": "受限", "missing": "缺少样本", "idle": "未检查"]
        guard doc["results"] == nil, doc["profile"] == nil, doc["propertyConfigs"] == nil,
              doc["powertrainTemperatures"] == nil, doc["climateStages"] == nil,
              doc["permissions"] is Object, doc["fieldReport"] is Object,
              let api = int(doc["androidApi"]), api == 28,
              let modules = doc["modules"] as? [String: Object], Set(modules.keys) == Set(titles.map(\.0)),
              let signals = doc["probes040"] as? [String: String] else { throw Issue.malformed }
        let allowed = Set(([1] + Array(5...24)).map { String(format: "B%02d", $0) })
        guard Set(signals.keys).isSubset(of: allowed),
              signals.values.allSatisfy({ ["pass", "limit", "missing"].contains($0) }) else { throw Issue.malformed }
        let completed = signals.values.filter { $0 == "pass" }.count
        let limited = signals.values.filter { $0 == "limit" }.count
        var rows = [Reading]()
        if !signals.isEmpty {
            rows.append(Reading(id: "probes040", group: .headUnit, title: "自检信号", value: "共 \(signals.count) 项",
                                note: "通过 \(completed) 项 · 受限 \(limited) 项 · 缺样 \(signals.count - completed - limited) 项",
                                quality: .interpreted))
        }
        for (id, title) in titles {
            guard let code = modules[id]?["status"] as? String, let value = states[code] else { throw Issue.malformed }
            rows.append(Reading(id: id, group: .headUnit, title: title, value: value, note: "",
                                quality: code == "ok" || code == "limit" ? .interpreted : .missing))
        }
        return rows
    }
    private struct Configuration {
        let readable: Bool
        let areas: Set<Int>?
    }

    // JSONSerialization bridges both true and 1 to NSNumber. Avoid Swift's
    // permissive NSNumber casts for counters, state codes and Boolean flags.
    static func flag(_ raw: Any?) -> Bool? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }

    static func number(_ raw: Any?) -> NSNumber? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite else { return nil }
        return value
    }

    static func int(_ raw: Any?) -> Int? {
        guard let value = number(raw), !["d", "f"].contains(String(cString: value.objCType)) else { return nil }
        return Int(value.stringValue)
    }

    static func property(_ row: Object) -> UInt32? {
        guard let text = row["id"] as? String, text.utf8.count == 10,
              text.hasPrefix("0x") || text.hasPrefix("0X") else { return nil }
        return UInt32(text.dropFirst(2), radix: 16)
    }

    private static func inventory(_ rows: [Object]) throws -> [UInt32: Configuration] {
        var result = [UInt32: Configuration]()
        for row in rows {
            guard let key = property(row), catalog[key] != nil else { continue }
            guard result[key] == nil else { throw Issue.duplicate }
            guard let access = int(row["access"]), (0...3).contains(access) else { throw Issue.malformed }
            var areas: Set<Int>?
            if row["areaIdsKnown"] != nil, flag(row["areaIdsKnown"]) == nil { throw Issue.malformed }
            if flag(row["areaIdsKnown"]) == true || (row["areaIdsKnown"] == nil && row["areaIds"] != nil) {
                guard let list = row["areaIds"] as? [Any], list.count <= 256 else { throw Issue.malformed }
                let ids = Set(list.compactMap(int))
                guard ids.count == list.count, ids.allSatisfy({ (0...Int(Int32.max)).contains($0) }) else {
                    throw Issue.malformed
                }
                areas = ids.isEmpty ? [0] : ids
            }
            result[key] = Configuration(readable: access & 1 == 1, areas: areas)
        }
        return result
    }

    private static func reading(_ row: Object, property: UInt32, area: Int, id: String,
                        definition: Definition, config: Configuration?, equipment: Int? = nil) throws -> Reading {
        let title = scopedTitle(property, area: area, title: definition.title)
        func unavailable(_ reason: String) -> Reading {
            Reading(id: id, group: definition.group, title: title, value: reason, note: "", quality: .missing)
        }
        guard let state = row["state"] as? String, row["expected"] as? String == definition.kind.rawValue,
              let source = row["source"] as? String, ["", "snapshot", "event"].contains(source),
              let callbacks = int(row["callbacks"]), (0...Int(Int32.max)).contains(callbacks) else {
            throw Issue.malformed
        }
        if ["callbackArrivals", "callbacksApplied", "callbacksRejectedOlder"].contains(where: { row[$0] != nil }) {
            guard int(row["callbackArrivals"]) == callbacks, let applied = int(row["callbacksApplied"]),
                  (0...callbacks).contains(applied), int(row["callbacksRejectedOlder"]) == callbacks - applied,
                  source != "event" || state != "OK" || applied > 0 else { throw Issue.malformed }
        }
        guard state == "OK" else { return unavailable(states[state] ?? "未取得读数") }
        guard !source.isEmpty, source != "event" || callbacks > 0,
              callbacks == 0 || row["subscription"] as? String == "registered",
              property != 0x11400A02 || (callbacks == 0 && row["subscription"] == nil) else {
            return unavailable("来源不一致")
        }
        guard config?.readable ?? definition.live else { return unavailable("缺少可读配置") }
        if let areas = config?.areas, !areas.contains(area) { return unavailable("区域与配置不符") }
        guard knownAreas(property)?.contains(area) ?? true else { return unavailable("区域待确认") }
        let timed = (row["timestampNs"] as? String).flatMap(Int64.init).map { $0 > 0 } == true
        let origin = source == "event" ? "事件" : "快照"
        let raw: String
        var interpretation: String?
        var equipmentNote: String?
        switch definition.kind {
        case .int:
            guard let code = int(row["value"]), Int32(exactly: code) != nil else { throw Issue.malformed }
            raw = String(code)
            if timed {
                if property == 0x25402018 && (area == 1 || area == 4) {
                    if let setup = equipment {
                        if ((3...5).contains(code) && setup <= 2) || ((6...8).contains(code) && (3...4).contains(setup)) {
                            equipmentNote = "座椅配置与状态冲突"
                        }
                    } else { equipmentNote = "缺少同侧有效座椅配置" }
                }
                if property == 0x1140050D {
                    if equipment == 1 { interpretation = [0: "关闭", 1: "开启"][code] }
                    else { equipmentNote = "缺少有效方向盘加热配置" }
                } else if equipmentNote == nil {
                    interpretation = display(property, area: area, code: code)
                }
            }
        case .flag:
            guard let enabled = flag(row["value"]) else { throw Issue.malformed }
            raw = enabled ? "true" : "false"
            if timed { interpretation = flagDescription(property, enabled: enabled) }
        case .float:
            guard let n = number(row["value"]), n.floatValue.isFinite else { throw Issue.malformed }
            raw = n.stringValue
            if timed, property == 0x11600305, n.doubleValue >= 0 { interpretation = raw + " rpm" }
        }
        var notes = [origin]
        if let reason = invalidSample(property, raw: raw) {
            return Reading(id: id, group: definition.group, title: title, value: "原值 " + raw,
                           note: origin + " · " + reason, quality: .invalid)
        }
        if interpretation != nil || equipmentNote != nil { notes.append("原值 " + raw) }
        if let caution = definition.evidence.caution { notes.append(caution) }
        if !timed { notes.append("无有效时戳，仅保留原值") }
        else if let equipmentNote { notes.append(equipmentNote) }
        else if property == 0x2140A018 { notes.append("电源状态码，不代表电压或 SOC") }
        else if property == 0x26403001 || property == 0x23403018 { notes.append("开闭编码待核实") }
        else if property == 0x11600207 || property == 0x21406003 {
            notes.append("单位待核实")
        } else if interpretation == nil && definition.evidence != .unverified { notes.append("含义待核实") }
        return Reading(id: id, group: definition.group, title: title,
                       value: interpretation ?? "原值 " + raw, note: notes.joined(separator: " · "),
                       quality: interpretation == nil ? .raw : .interpreted)
    }

    /// DL3C 230717 raw limits, shared with desktop TXT imports. A special
    /// code remains inspectable but must not contribute to the valid count.
    static func invalidSample(_ key: UInt32, raw: String) -> String? {
        switch key {
        case 0x11600207:
            guard let value = Double(raw), (0...511).contains(value), value.rounded() == value else {
                return "平台车速原值超出范围或不是整数"
            }
            return value == 511 ? "疑似无效车速，特殊码不能当作零速" : nil
        case 0x11600305:
            guard let value = Double(raw), (0...16383.75).contains(value), (value * 4).rounded() == value * 4 else {
                return "转速原值超出范围或不符合 0.25 的步长"
            }
            return value >= 16383.5 ? "高位码含义待核实" : nil
        case 0x21406003, 0x21406005, 0x11400400, 0x26403001:
            let maximum = key == 0x21406003 ? 255 : key == 0x11400400 ? 15 : 3
            guard let value = Int(raw), (0...maximum).contains(value) else { return "原码超出 0 至 \(maximum) 的范围" }
            return nil
        default: return nil
        }
    }
}

extension K5Inspection {
    static let states = [
        "OK": "取得样本", "PENDING": "等待读取", "NOT_LISTED": "未列出", "NO_AREA": "缺少区域",
        "INITIAL": "疑似初值", "DENIED": "读取被拒", "LIMITED": "接口受限", "DISCONNECTED": "已断开",
        "NO_TIME": "无时戳", "STALE": "样本过期", "FUTURE": "时戳超前", "OLDER": "时戳回退",
        "REPEATED_TIME": "时戳冲突", "API_MISSING": "缺少接口", "UNAVAILABLE": "不可用",
        "UNSUPPORTED": "未支持", "NO_DATA": "无数据", "WRONG_ID": "通道不符", "TYPE_MISMATCH": "类型不符",
        "WRITE_ONLY": "不可读", "RANGE": "超出范围", "EDGE": "边界码", "BAD_FRAME": "帧异常",
        "LAYOUT": "版式不符", "NEGATIVE": "否定响应", "NO_DEVICE": "未配对", "IDLE": "未启用",
        "CONNECTING": "连接中", "STOPPED": "已停止", "WAITING": "等待服务", "TIMEOUT": "超时",
        "IO_ERROR": "通信失败", "NO_RESPONSE": "无有效响应", "ERROR": "读取失败",
        "INCOMPATIBLE": "不兼容", "UNAVAILABLE_BT": "蓝牙不可用", "FINISHED": "采集结束"
    ]

    /// The reference and importer share the same scope. A nil list preserves
    /// an explicit numeric area without assigning it a name.
    static func knownAreas(_ key: UInt32) -> [Int]? {
        switch key {
        case 0x15200505, 0x15200508, 0x1520050A, 0x15400500: [117]
        case 0x23402008: [1, 2]
        case 0x25402001, 0x25402002: [1, 4]
        case 0x25402017, 0x25402018: [1, 4, 16, 64]
        case 0x26403001: [1, 4, 16, 64, 536870912]
        case 0x23403018: [16, 64, 256, 1024]
        case 0x25408059, 0x2E400010, 0x2E400014: nil
        default: [0]
        }
    }

    static func flagDescription(_ key: UInt32, enabled: Bool) -> String? {
        switch key {
        case 0x11200405: enabled ? "低油量提示" : "未见提示"
        case 0x11200402: nil // no parked-state inference
        default: enabled ? "开启" : "关闭"
        }
    }

    static func scopedTitle(_ key: UInt32, area: Int, title: String) -> String {
        let prefix: String?
        switch key {
        case 0x26403001:
            prefix = [1: "左前门", 4: "右前门", 16: "左后门", 64: "右后门", 536870912: "后备箱"][area]
        case 0x23403018:
            prefix = [16: "左前", 64: "右前", 256: "左后", 1024: "右后"][area]
        case 0x25402001, 0x25402002, 0x25402017, 0x25402018:
            prefix = [1: "主驾", 4: "副驾", 16: "左后", 64: "右后"][area]
        case 0x23402008: prefix = [1: "前挡", 2: "后窗"][area]
        default: prefix = nil
        }
        return (prefix ?? "") + title
    }

    static func display(_ key: UInt32, area: Int, code: Int) -> String? {
        switch key {
        case 0x11400409:
            return [1: "LOCK", 2: "OFF", 3: "ACC", 4: "ON", 5: "START"][code]
        case 0x21401002:
            return [0: "停止", 1: "起动中", 2: "失速", 3: "运转", 7: "故障码", 8: "无效码"][code]
        case 0x2140A020, 0x2140A021:
            return [4: "电源关闭", 5: "影音关闭", 6: "正常模式", 7: "延时模式"][code]
        case 0x21402003 where (0...100).contains(code):
            return "\(code - 40) °C"
        case 0x25402001:
            if code == 1 { return "最低温" }
            if code == 254 { return "最高温" }
            guard (6...26).contains(code) else { return nil }
            return degrees(14 + Double(code) / 2)
        case 0x21402016: return [1: "开启", 2: "关闭"][code]
        case 0x21402006: return [0: "关闭", 1: "开启", 2: "报告标为不支持"][code]
        case 0x21408001: return [1: "摄氏", 2: "华氏"][code]
        case 0x21402022: return code == 1 ? "已配置" : nil
        case 0x23402008: return [0: "关闭", 1: "开启"][code]
        case 0x15400500:
            if (2...9).contains(code) { return "\(code - 1) 挡" }
            return [0: "关闭", 1: "零风量"][code]
        case 0x21402005: return [1: "吹面", 2: "吹面和脚", 3: "吹脚", 4: "吹脚和前挡"][code]
        case 0x21402007: return [0: "断电", 1: "正常模式", 2: "风机关闭", 3: "可能正在自诊断"][code]
        case 0x25402017 where area == 1 || area == 4:
            switch code {
            case 1...2: return "仅加热"
            case 3...4: return "仅通风"
            case 5...6: return "加热和通风"
            default: return nil
            }
        case 0x25402018 where area == 1 || area == 4:
            // Code 2 means off on this head unit only. The cloud uses 0.
            switch code {
            case 2: return "关闭"
            case 3...5: return "通风 \(code - 2) 挡"
            case 6...8: return "加热 \(code - 5) 挡"
            default: return nil
            }
        default: return nil
        }
    }

    static func degrees(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2))) + " °C"
    }

    private struct TemperaturePoint: Equatable {
        let state: String
        let timestamp: Int?
        let elapsed: Int?
        let celsius: Double?

        // Some summaries omit the receipt time. Compare all fields that both
        // copies carry, including the source timestamp for accepted samples.
        func matches(_ other: Self) -> Bool {
            state == other.state && celsius == other.celsius
                && (timestamp == nil || other.timestamp == nil || timestamp == other.timestamp)
                && (elapsed == nil || other.elapsed == nil || elapsed == other.elapsed)
        }
    }

    private struct TemperatureHistory {
        var latest: TemperaturePoint?
        var lastGood: TemperaturePoint?
        var firstReceipt: Int?
        var lastReceipt: Int?
        var samples = [TemperatureSample]()

        mutating func append(_ point: TemperaturePoint, at index: Int) throws {
            if let elapsed = point.elapsed {
                guard elapsed >= (lastReceipt ?? 0) else { throw Issue.malformed }
                firstReceipt = firstReceipt ?? elapsed
                lastReceipt = elapsed
            }
            latest = point
            guard let celsius = point.celsius else { return }
            guard let elapsed = point.elapsed, lastGood != point else { throw Issue.malformed }
            lastGood = point
            samples.append(TemperatureSample(id: index, elapsedMilliseconds: elapsed, celsius: celsius))
        }
    }

    private static func isCarTemperature(_ key: String) -> Bool {
        key.hasSuffix("_PROPERTY") || key.hasSuffix("_DIAGNOSTIC")
    }

    private static func temperatureMessage(_ code: String) -> String? {
        switch code {
        case "OK": return "曾有候选值"
        case "INITIAL", "DENIED", "LIMITED", "DISCONNECTED", "NO_TIME", "STALE", "FUTURE",
             "OLDER", "REPEATED_TIME", "API_MISSING", "UNAVAILABLE", "UNSUPPORTED", "NOT_LISTED",
             "NO_DATA", "WRONG_ID", "TYPE_MISMATCH", "RANGE", "EDGE", "BAD_FRAME", "LAYOUT",
             "NEGATIVE", "NO_DEVICE", "IDLE", "CONNECTING", "STOPPED", "PENDING", "WAITING",
             "TIMEOUT", "IO_ERROR", "NO_RESPONSE", "ERROR", "INCOMPATIBLE", "UNAVAILABLE_BT", "FINISHED":
            return states[code]
        default: return nil
        }
    }

    private static func temperatureSource(_ raw: Any?, name: String) throws -> String? {
        guard let raw else { return nil }
        guard let code = raw as? String else { throw Issue.malformed }
        return "记录时" + name + (temperatureMessage(code) ?? "状态未知")
    }

    private static func temperatureCounter(_ raw: Any?, limit: Int = Int(Int32.max)) throws -> Int? {
        guard let raw else { return nil }
        guard let value = int(raw), (0...limit).contains(value) else { throw Issue.malformed }
        return value
    }

    private static func temperaturePoint(_ sample: Object, for key: String) throws -> TemperaturePoint {
        guard sample["key"] as? String == key, let state = sample["state"] as? String,
              temperatureMessage(state) != nil else { throw Issue.malformed }
        let elapsed = try temperatureCounter(sample["elapsedMs"], limit: Int.max / 1_000_000)
        let timestamp = int(sample["timestampNs"])
        guard sample["timestampNs"] == nil || timestamp != nil else { throw Issue.malformed }
        guard state == "OK" else {
            guard sample["candidateC"] == nil else { throw Issue.malformed }
            return TemperaturePoint(state: state, timestamp: timestamp, elapsed: elapsed, celsius: nil)
        }
        guard let timestamp, timestamp > 0, sample["rejectedValue"] == nil,
              let c = number(sample["candidateC"])?.doubleValue, (-48...200).contains(c) else {
            throw Issue.malformed
        }
        if isCarTemperature(key) {
            guard sample["temperatureByte"] == nil else { throw Issue.malformed }
        } else {
            guard let byte = int(sample["temperatureByte"]), (1...254).contains(byte),
                  c == (key == "K5_EOT" ? Double(byte) * 0.75 - 48 : Double(byte - 40)) else {
                throw Issue.malformed
            }
        }
        return TemperaturePoint(state: state, timestamp: timestamp, elapsed: elapsed, celsius: c)
    }

    private static func temperatures(_ block: Object) throws -> [Reading] {
        let channels = [
            ("COOLANT_PROPERTY", "车机水温"), ("OIL_PROPERTY", "车机机油温度"),
            ("COOLANT_DIAGNOSTIC", "车机诊断水温"), ("OIL_DIAGNOSTIC", "车机诊断机油温度"),
            ("ECT", "OBD 标准水温"), ("ECT_1", "OBD 水温 1"), ("ECT_2", "OBD 水温 2"),
            ("K5_EOT", "OBD 扩展机油温度"), ("EOT", "OBD 标准机油温度"),
            ("K5_ATF_T", "OBD 变速箱油温"), ("K5_DUAL_CLU_ATF_T_1", "OBD 双离合油温 1"),
            ("K5_DUAL_CLU_ATF_T_2", "OBD 双离合油温 2")
        ]
        guard let latest = block["latest"] as? [String: Object], latest.count <= channels.count,
              let lastGood = block["lastGood"] as? [String: Object], lastGood.count <= latest.count,
              let totals = block["accepted"] as? Object, totals.count == lastGood.count,
              Set(lastGood.keys) == Set(totals.keys),
              Set(lastGood.keys).isSubset(of: latest.keys),
              Set(latest.keys).isSubset(of: channels.map(\.0)) else { throw Issue.malformed }
        // carLost/adapterLost clear live readings but keep latest and lastGood.
        // The export has no live snapshot or clock for recomputing freshness.
        let car = try temperatureSource(block["car"], name: "车机")
        let adapter = try temperatureSource(block["adapter"], name: " OBD ")
        let opened = try temperatureCounter(block["opened"])
        let dropped = try temperatureCounter(block["dropped"])
        guard block["freshMs"] == nil || int(block["freshMs"]) == 8_000,
              !latest.isEmpty || (dropped ?? 0) == 0 else { throw Issue.malformed }
        let discarded = dropped.map { "各温度通道共淘汰 \($0) 条记录" }
        // Inspector 0.7.0 keeps one 240-entry ring across all sources. Its
        // lifetime counts can exceed the retained history. Never interpolate
        // missing records or turn a rejected value into a temperature.
        let limit = 240
        var series = [String: TemperatureHistory]()
        if let rawHistory = block["history"] {
            guard let history = rawHistory as? [Object], history.count <= limit,
                  (dropped ?? 0) == 0 || history.count == limit else { throw Issue.malformed }
            for (index, event) in history.enumerated() {
                guard let key = event["key"] as? String, latest[key] != nil else { throw Issue.malformed }
                let point = try temperaturePoint(event, for: key)
                guard point.celsius == nil || lastGood[key] != nil else { throw Issue.malformed }
                try series[key, default: TemperatureHistory()].append(point, at: index)
            }
        }
        var rows = [Reading]()
        var missingEvents: Int64 = 0
        for (key, label) in channels {
            guard let item = latest[key] else { continue }
            let last = try temperaturePoint(item, for: key)
            let history = series[key] ?? TemperatureHistory()
            guard let message = temperatureMessage(last.state), history.latest?.matches(last) != false else {
                throw Issue.malformed
            }
            if let elapsed = last.elapsed, elapsed < (history.lastReceipt ?? 0) { throw Issue.malformed }
            let source = isCarTemperature(key) ? car : adapter
            if last.state != "OK", history.latest == nil { missingEvents += 1 }
            if let sample = lastGood[key] {
                let best = try temperaturePoint(sample, for: key)
                let points = history.samples
                guard let celsius = best.celsius, let count = try temperatureCounter(totals[key]),
                      count > 0, count >= points.count, history.lastGood?.matches(best) != false,
                      last.state != "OK" || last.matches(best) else {
                    throw Issue.malformed
                }
                missingEvents += Int64(count - points.count)
                let lastTime = last.elapsed ?? history.latest?.elapsed
                let goodTime = best.elapsed ?? history.lastGood?.elapsed ?? (last.state == "OK" ? lastTime : nil)
                // An evicted lastGood must precede the retained failures.
                let upperBound = points.isEmpty ? (history.firstReceipt ?? lastTime) : lastTime
                if let goodTime, let upperBound, goodTime > upperBound { throw Issue.malformed }
                var notes = ["历史候选值"]
                if let source { notes.append(source) }
                if last.state != "OK" { notes.append("末次" + message) }
                if let goodTime {
                    let seconds = (Double(goodTime) / 1000).formatted(.number.precision(.fractionLength(0...3)))
                    notes.append("末次有效采样在开始后 \(seconds) 秒")
                }
                notes.append("共 \(count) 次有效采样")
                if let discarded { notes.append(discarded) }
                var reading = Reading(id: key, group: .temperatures, title: label, value: degrees(celsius),
                                      note: notes.joined(separator: " · "), quality: .interpreted)
                reading.temperatureSamples = points
                rows.append(reading)
            } else {
                guard last.state != "OK" else { throw Issue.malformed }
                let notes = ["没有可用的历史样本", source, discarded].compactMap { $0 }
                rows.append(Reading(id: key, group: .temperatures, title: label, value: message,
                                    note: notes.joined(separator: " · "), quality: .missing))
            }
        }
        // Discarded entries may also be failures. A missing history array
        // leaves up to one full ring unaccounted for in a compact summary.
        if let dropped {
            let capacity = block["history"] == nil ? limit : 0
            guard missingEvents <= Int64(dropped) + Int64(capacity) else { throw Issue.malformed }
        }
        if rows.isEmpty, (opened ?? 0) > 0 {
            let notes = [car, adapter, discarded].compactMap { $0 }
            rows.append(Reading(id: "powertrainTemperatures", group: .temperatures, title: "温度采集",
                                value: "未收到温度样本", note: notes.joined(separator: " · "), quality: .missing))
        }
        return rows
    }
}


// The Android desktop emits a human-readable snapshot followed by an event
// history. Never parse the history as a second set of current properties.
private extension K5Inspection {
    struct DesktopField: Sendable {
        let key: UInt32
        let area: Int
        let channel: String
        init(_ key: UInt32, _ area: Int = 0, _ channel: String = "Car") {
            self.key = key
            self.area = area
            self.channel = channel
        }
    }

    static let desktopFields: [String: DesktopField] = [
        "平台车速 · 0x11600207": .init(0x11600207),
        "仪表车速 · 0x21406003": .init(0x21406003),
        "速度单位码 · 0x21406005": .init(0x21406005),
        "选挡（候选） · 0x11400400": .init(0x11400400),
        "发动机转速 · 0x11600305": .init(0x11600305),
        "方向盘转角 · 0x21404022": .init(0x21404022),
        "驻车制动（非 EPB） · 0x11200402": .init(0x11200402),
        "点火 · 0x11400409": .init(0x11400409),
        "发动机 · 0x21401002": .init(0x21401002),
        "剩余续航快照 · 0x21406017": .init(0x21406017),
        "低油量提醒 · 0x11200405": .init(0x11200405),
        "车门 · 左前 [1]": .init(0x26403001, 1),
        "车门 · 右前 [4]": .init(0x26403001, 4),
        "车门 · 左后 [16]": .init(0x26403001, 16),
        "车门 · 右后 [64]": .init(0x26403001, 64),
        "车门 · 尾门 [536870912]": .init(0x26403001, 536870912),
        "车窗 · 左前 [16]": .init(0x23403018, 16),
        "车窗 · 右前 [64]": .init(0x23403018, 64),
        "车窗 · 左后 [256]": .init(0x23403018, 256),
        "车窗 · 右后 [1024]": .init(0x23403018, 1024),
        "无线充电 · 0x21401026": .init(0x21401026),
        "昼夜 · 0x21405001": .init(0x21405001),
        "仪表亮度 · 0x21406002": .init(0x21406002),
        "温度单位偏好 · 0x21408001": .init(0x21408001),
        "车道保持 LKA · 0x21408058": .init(0x21408058),
        "历史启动原因 · 0x11400A02": .init(0x11400A02),
        "CarEx · 点火": .init(0x11400409, 0, "CarEx"),
        "CarEx · 发动机": .init(0x21401002, 0, "CarEx"),
        "CarEx · 启停 1": .init(0x21401003, 0, "CarEx"),
        "CarEx · 启停 2": .init(0x21401004, 0, "CarEx"),
        "空调运行": .init(0x21402007, 0, "CarEx"),
        "方向盘加热": .init(0x1140050D, 0, "CarEx"),
        "主驾温度": .init(0x25402001, 1, "CarEx"),
        "副驾温度": .init(0x25402001, 4, "CarEx"),
        "车外温度": .init(0x21402003, 0, "CarEx"),
        "空气净化": .init(0x21402006, 0, "CarEx"),
        "风量": .init(0x15400500, 117, "CarEx"),
        "A/C": .init(0x15200505, 117, "CarEx"),
        "内循环": .init(0x15200508, 117, "CarEx"),
        "自动空调": .init(0x1520050A, 117, "CarEx"),
        "双区同步": .init(0x21402016, 0, "CarEx"),
        "主驾加热": .init(0x25402018, 1, "CarEx"),
        "主驾通风": .init(0x25402018, 1, "CarEx"),
        "副驾加热": .init(0x25402018, 4, "CarEx"),
        "副驾通风": .init(0x25402018, 4, "CarEx")
    ]

    static let desktopStatuses: [String: (id: String, group: Group, values: [String])] = [
        "车辆服务": ("Car · service", .headUnit, [
            "已连接", "连接中", "连接超时", "连接中断", "服务未提供连接", "连接失效",
            "连接或授权已变化，等待读取", "车型不支持", "拒绝访问", "接口不存在",
            "不可用 · 拒绝访问", "不可用 · 接口不存在"
        ]),
        "空调服务": ("CarEx · service", .headUnit, ["已连接", "未连接"]),
        "空调数据": ("CarEx · data", .climate, ["未取得或已过期"])
    ]

    static func desktopStatus(_ label: String, payload: String) -> Reading? {
        guard let status = desktopStatuses[label] else { return nil }
        var value = status.values.first { $0 == payload }
        if label == "车辆服务", value == nil {
            // The exported exception class is not part of the status.
            if payload.hasPrefix("不可用 · 读取失败 · ") { value = "不可用 · 读取失败" }
            else if payload.hasPrefix("读取失败 · ") { value = "读取失败" }
        }
        return Reading(id: status.id, group: status.group, title: label, value: value ?? "状态未知",
                       note: "", quality: value == "已连接" ? .interpreted : .missing)
    }

    static let desktopFailures: Set<String> = [
        "未授权", "拒绝访问", "拒绝访问 · 无读位", "接口不存在", "读取失败", "无数据", "状态未知",
        "连接已关闭", "连接中断", "配置未列出", "配置重复", "配置类型不符", "类型不符", "属性不符",
        "无区域", "配置未列出该区域", "无法核验区域", "区域不符", "全局区域不符", "区域重复",
        "源时间未知", "源时间异常", "源时间回退", "源时间未更新", "快照过期", "事件过期", "回调错误",
        "无效 · 门区原码越界", "无效 · 续航原码越界", "无效 · 平台原值应为 0 至 511 的整数",
        "无效 · 超出 8 位范围", "无效 · 单位码越界", "无效 · 选挡原码越界", "无效 · 转速原值越界或精度不符"
    ]

    static func desktopDetail(_ payload: String, key: UInt32) -> String {
        // A failed callback can be followed by a successful snapshot, or by
        // a different error. Only Dl3cDiagnosticSignals.append adds this prefix.
        switch key {
        case 0x21401026, 0x21405001, 0x21406002, 0x21408001, 0x21408058, 0x11400A02: break
        default: return payload
        }
        if let marker = payload.range(of: " · 快照 · ", options: .backwards) {
            return String(payload[marker.upperBound...])
        }
        if payload.hasPrefix("仅快照 · ") { return String(payload.dropFirst("仅快照 · ".count)) }
        return payload
    }

    static func desktopFailure(_ result: String) -> String? {
        if let index = desktopFailures.firstIndex(of: result) { return desktopFailures[index] }
        if result.hasPrefix("未授权 · ") { return "未授权" }
        if result.hasPrefix("读取失败 · ") { return "读取失败" }
        if result.hasPrefix("不可用 · 状态 ") { return "不可用" }
        if result.hasPrefix("快照过期 · 源时间 ") { return "快照过期" }
        if result.hasPrefix("源时间异常 · 源时间 ") { return "源时间异常" }
        if result.hasPrefix("无效") { return "无效读数" }
        return nil
    }

    // CarEx exports one state twice. A supported, idle function is "0 档",
    // an unsupported function is "未知". Missing options or an incompatible
    // state make BOTH unknown. Never borrow the Car session's trim summary.
    static func desktopSeatMatches(heat: String?, vent: String?) throws -> Bool {
        guard let heat, let vent else { return false }
        let h = heat.components(separatedBy: "原值 ")
        let v = vent.components(separatedBy: "原值 ")
        guard h.count == v.count, h.last == v.last else { throw Issue.duplicate }
        guard h.count == 2 else { return false }
        let sample = h[1].components(separatedBy: " · 源时间 ")
        guard sample.count == 2, let code = Int32(sample[0]), String(code) == sample[0],
              desktopTimeIsValid(sample[1]) else { return false }
        let idle = "0 档   "
        let unknown = "未知   "
        switch code {
        case 2: return (h[0] == idle && (v[0] == idle || v[0] == unknown)) || (h[0] == unknown && v[0] == idle)
        case 3...5: return (h[0] == idle || h[0] == unknown) && v[0] == "\(code - 2) 档   "
        case 6...8: return h[0] == "\(code - 5) 档   " && (v[0] == idle || v[0] == unknown)
        default: return false
        }
    }

    static func desktopTimeIsValid(_ value: String) -> Bool {
        guard value.hasSuffix(" ms"), let ms = Int64(value.dropLast(3)), ms > 0 else { return false }
        return value == "\(ms) ms"
    }

    static func desktopReport(_ data: Data) throws -> (Date, [Reading]) {
        guard data.count <= maximumTextBytes else { throw Issue.textSize }
        guard let text = String(data: data, encoding: .utf8) else { throw Issue.malformed }
        let lines = text.split(maxSplits: 1024, omittingEmptySubsequences: true, whereSeparator: \.isNewline)
        let title = "凯酷桌面 · 只读诊断  "
        guard lines.count > 4, lines.count < 1024, lines[0].hasPrefix(title),
              lines[1].hasPrefix("最近本机读取 "), let end = lines.firstIndex(of: "最近变化（新到旧）"),
              lines.prefix(end).contains(where: { $0.hasPrefix("仅供停车核对") }) else { throw Issue.unsupported }
        if lines.prefix(end).contains(where: { $0.contains("调试模拟数据") || $0.contains("数字孪生") }) {
            throw Issue.simulation
        }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        let time = String(lines[0].dropFirst(title.count))
        guard time.utf8.count == 25, let exported = date.date(from: time) else { throw Issue.malformed }

        var snapshot = [String: String]()
        var labels = [String]()
        for line in lines[2..<end] {
            guard line.utf8.count <= 4096 else { throw Issue.malformed }
            guard let delimiter = line.range(of: "　　 ") else { continue }
            let label = String(line[..<delimiter.lowerBound])
            guard desktopFields[label] != nil || desktopStatuses[label] != nil else { continue }
            guard snapshot[label] == nil else { throw Issue.duplicate }
            snapshot[label] = String(line[delimiter.upperBound...])
            labels.append(label)
        }

        var rows = [Reading]()
        var seatAreas = Set<Int>()
        for label in labels {
            guard let payload = snapshot[label] else { continue }
            if let status = desktopStatus(label, payload: payload) {
                rows.append(status)
                continue
            }
            guard let field = desktopFields[label], let meta = catalog[field.key] else { continue }
            let id = field.channel + " · " + String(format: "0x%08X", field.key)
                + (field.area == 0 ? "" : " · \(field.area)")
            let name = scopedTitle(field.key, area: field.area, title: meta.title)
            var seatConfirmed = false
            if field.key == 0x25402018 {
                guard seatAreas.insert(field.area).inserted else { continue }
                let zone = field.area == 1 ? "主驾" : "副驾"
                seatConfirmed = try desktopSeatMatches(heat: snapshot[zone + "加热"], vent: snapshot[zone + "通风"])
            }
            rows.append(try desktopReading(payload, field: field, meta: meta, id: id, title: name,
                                           seatConfirmed: seatConfirmed))
        }
        guard !rows.isEmpty else { throw Issue.noReadings }
        return (exported, rows)
    }

    static func desktopReading(_ payload: String, field: DesktopField, meta: Definition,
                               id: String, title: String, seatConfirmed: Bool) throws -> Reading {
        func unavailable(_ message: String) -> Reading {
            Reading(id: id, group: meta.group, title: title, value: message, note: "", quality: .missing)
        }
        let detail = desktopDetail(payload, key: field.key)
        if let reason = desktopFailure(detail) { return unavailable(reason) }
        if field.key == 0x21402007 {
            // Unlike the other HVAC rows this format never includes a timestamp.
            guard payload != "未知" else { return unavailable("未知") }
            let status = payload.components(separatedBy: " · ")
            guard status.count == 2, let code = Int32(status[1]), String(code) == status[1] else {
                throw Issue.malformed
            }
            let expected = [0: "掉电", 1: "正常", 2: "停风", 3: "自诊断"][Int(code)] ?? "未知"
            guard status[0] == expected else { return unavailable("状态与原码不符") }
            let mode = display(field.key, area: field.area, code: Int(code)) ?? "状态未知"
            let notes = [mode, "源时间未知", meta.evidence.caution]
            return Reading(id: id, group: meta.group, title: title, value: "原值 \(code)",
                           note: notes.compactMap { $0 }.joined(separator: " · "), quality: .raw)
        }
        let parts = detail.components(separatedBy: "原值 ")
        guard parts.count <= 2 else { throw Issue.malformed }
        guard parts.count == 2 else { return unavailable("未取得读数") }
        let raw = parts[1].prefix { !" （·\t".contains($0) }
        guard !raw.isEmpty, raw.utf8.count <= 20 else { throw Issue.malformed }
        let suffix = parts[1].components(separatedBy: " · 源时间 ")
        let stamped = suffix.count == 2 && desktopTimeIsValid(suffix[1])
        let suspect = ["过期", "初值", "未更新", "源时间未知", "回退", "超前", "冲突", "无效", "异常", "拒绝",
                       "重复事件", "未授权", "类型不符", "区域不符"].contains { detail.contains($0) }
        let interpret = stamped && !suspect
        var value: String?
        var formatted: String
        switch meta.kind {
        case .int:
            guard let n = Int32(raw), String(n) == raw else { throw Issue.malformed }
            formatted = String(n)
            if interpret, field.key != 0x25402018 || seatConfirmed {
                value = display(field.key, area: field.area, code: Int(n))
            }
        case .flag:
            guard raw == "true" || raw == "false" else { throw Issue.malformed }
            formatted = String(raw)
            if interpret { value = flagDescription(field.key, enabled: raw == "true") }
        case .float:
            guard let n = Double(raw), n.isFinite else { throw Issue.malformed }
            if field.key == 0x11600305 {
                guard (0...16383.75).contains(n), (n * 4).rounded() == n * 4 else { throw Issue.malformed }
            } else {
                guard (0...511).contains(n), n.rounded() == n else { throw Issue.malformed }
            }
            formatted = n.rounded() == n ? String(Int(n)) : String(n)
            // Match Java's integer/quarter-step spellings. Double alone
            // would round a forged 510.00000000000001 down to 510.
            guard raw == formatted || raw == String(n) else { throw Issue.malformed }
        }
        if let reason = invalidSample(field.key, raw: formatted) {
            return Reading(id: id, group: meta.group, title: title, value: "原值 " + formatted,
                           note: reason, quality: .invalid)
        }
        let note: String
        if value != nil { note = "原值 " + formatted }
        else if suspect { note = "采样质量待确认" }
        else if !stamped { note = "源时间未知" }
        else if field.key == 0x25402018 { note = "座椅配置或状态无法核实" }
        else if field.key == 0x21404022 { note = "符号与比例待核实" }
        else if field.key == 0x11600305 { note = "平台转速原值，实车待核实" }
        else { note = "含义或单位待核实" }
        let details = value == nil ? note : [note, meta.evidence.caution].compactMap { $0 }.joined(separator: " · ")
        return Reading(id: id, group: meta.group, title: title, value: value ?? "原值 " + formatted,
                       note: details, quality: value == nil ? .raw : .interpreted)
    }
}
