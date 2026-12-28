import Foundation

// T3113C 230717 · HKCar Inspector 0.4–0.7. A display allowlist, never a command list.
// Excludes metadata-only properties, the redacted odometer and arbitrary export text.
extension K5Inspection {
    /// Static classifications from the 230717 capability matrix. Even a
    /// documented signal may be absent on a particular car or in a file.
    public enum FirmwareEvidence: String, Sendable {
        case documented = "固件有记录"
        case derived = "根据资料推断"
        case unverified = "车机支持或编码待核实"

        var caution: String? { self == .documented ? nil : rawValue }
    }

    struct Definition: Sendable {
        enum Kind: String, Sendable {
            case int = "INT32", flag = "BOOLEAN", float = "FLOAT"
        }

        let title: String
        let group: Group
        let kind: Kind
        let live: Bool
        let evidence: FirmwareEvidence

        init(_ title: String, _ group: Group, _ kind: Kind = .int, live: Bool = false,
             evidence: FirmwareEvidence = .documented) {
            self.title = title
            self.group = group
            self.kind = kind
            self.live = live
            self.evidence = evidence
        }
    }

    static let catalog: [UInt32: Definition] = [
        0x11200402: .init("驻车制动信号", .drive, .flag),
        0x11200405: .init("低油量提醒", .drive, .flag, live: true),
        0x11400400: .init("选挡信号", .drive, live: true),
        0x11400409: .init("点火状态", .power, evidence: .unverified),
        0x1140050D: .init("方向盘加热", .climate),
        0x11400A02: .init("车机启动原因", .power, evidence: .unverified),
        0x11400E00: .init("前照灯", .body),
        0x11400E01: .init("远光灯", .body),
        0x11600207: .init("车速", .drive, .float, live: true),
        0x11600305: .init("发动机转速", .drive, .float, live: true),
        0x15200505: .init("空调制冷", .climate, .flag),
        0x15200508: .init("内循环", .climate, .flag),
        0x1520050A: .init("自动空调", .climate, .flag),
        0x15400500: .init("风量", .climate),
        0x21401002: .init("发动机状态", .power),
        0x21401003: .init("自动启停一", .power),
        0x21401004: .init("自动启停二", .power),
        0x21401013: .init("驾驶模式变化", .drive),
        0x21401019: .init("驾驶模式", .drive, evidence: .unverified),
        0x21401026: .init("手机无线充电", .body),
        0x21402003: .init("室外温度", .climate),
        0x21402004: .init("室外温度（华氏通道）", .climate),
        0x21402005: .init("出风方向", .climate),
        0x21402006: .init("空气净化", .climate),
        0x21402007: .init("空调运行", .climate, evidence: .unverified),
        0x21402010: .init("空调配置一", .climate),
        0x21402011: .init("空调配置二", .climate),
        0x21402012: .init("空调配置三", .climate),
        0x21402014: .init("空调故障码", .climate),
        0x21402016: .init("双区温度同步", .climate, evidence: .unverified),
        0x21402021: .init("空调全屏", .climate),
        0x21402022: .init("方向盘加热配置", .climate, evidence: .unverified),
        0x21403004: .init("天窗开合", .body, evidence: .derived),
        0x21403007: .init("智能座椅配置", .body),
        0x21403016: .init("后视镜折叠", .body, evidence: .derived),
        0x21403020: .init("防夹车窗配置", .body),
        0x21403021: .init("座椅记忆配置", .body),
        0x21403022: .init("天窗玻璃", .body),
        0x21403023: .init("遮阳帘", .body),
        0x21403024: .init("天窗玻璃异常", .body),
        0x21403025: .init("遮阳帘异常", .body),
        0x21403026: .init("天窗配置", .body),
        0x21403035: .init("雨刮", .body, evidence: .derived),
        0x21404001: .init("自动驻车", .drive, evidence: .derived),
        0x21404002: .init("电子手刹", .drive),
        0x21404003: .init("自动灯光", .body, evidence: .derived),
        0x21404022: .init("方向盘转角", .drive, evidence: .derived),
        0x21405001: .init("夜间模式", .drive, evidence: .derived),
        0x21405002: .init("碰撞检测", .drive, evidence: .derived),
        0x21406001: .init("仪表显示模式", .drive),
        0x21406002: .init("仪表亮度", .drive),
        0x21406003: .init("仪表车速", .drive),
        0x21406005: .init("速度单位", .drive),
        0x21406017: .init("剩余续航信号", .drive),
        0x21408001: .init("温度单位", .settings),
        0x21408002: .init("自动除雾", .settings),
        0x21408003: .init("自动新风", .settings),
        0x21408004: .init("氛围灯红", .settings),
        0x21408005: .init("氛围灯绿", .settings),
        0x21408006: .init("氛围灯蓝", .settings),
        0x21408007: .init("氛围灯亮度", .settings),
        0x21408008: .init("自动远光辅助", .settings),
        0x21408016: .init("自动落锁设置", .settings),
        0x21408017: .init("手机无线充电设置", .settings),
        0x21408018: .init("自动解锁设置", .settings),
        0x21408019: .init("智能尾门设置", .settings),
        0x21408020: .init("迎宾系统", .settings),
        0x21408021: .init("一键转向", .settings),
        0x21408022: .init("大灯延时", .settings, evidence: .unverified),
        0x21408023: .init("迎宾解锁", .settings),
        0x21408024: .init("智能钥匙迎宾", .settings),
        0x21408025: .init("离车落锁设置", .settings),
        0x21408027: .init("前碰撞预警", .settings),
        0x21408028: .init("盲区预警", .settings),
        0x21408029: .init("巡航摄像头", .settings),
        0x21408030: .init("高速辅助", .settings),
        0x21408031: .init("安全下车辅助", .settings),
        0x21408032: .init("车道偏离", .settings),
        0x21408033: .init("弯道巡航", .settings),
        0x21408034: .init("后方交叉预警", .settings),
        0x21408035: .init("胎压显示单位", .settings),
        0x21408036: .init("前碰撞辅助", .settings),
        0x21408037: .init("盲区辅助", .settings),
        0x21408038: .init("盲区提醒", .settings),
        0x21408039: .init("车道跟随", .settings),
        0x21408040: .init("前车起步提醒", .settings),
        0x21408041: .init("语音音量", .settings),
        0x21408042: .init("油耗自动重置设置", .settings, evidence: .unverified),
        0x21408043: .init("迎宾音", .settings, evidence: .unverified),
        0x21408044: .init("雨刮灯光提示", .settings, evidence: .unverified),
        0x21408045: .init("挡位提示", .settings),
        0x21408046: .init("公制油耗单位", .settings),
        0x21408047: .init("英制油耗单位", .settings),
        0x21408048: .init("驾驶辅助音量", .settings),
        0x21408049: .init("喇叭反馈", .settings),
        0x21408050: .init("助力转向模式", .settings),
        0x21408051: .init("动力模式", .settings),
        0x21408052: .init("后方交叉提醒", .settings),
        0x21408054: .init("PSM设置", .settings),
        0x21408056: .init("氛围灯联动", .settings),
        0x21408057: .init("疲劳提醒", .settings),
        0x21408058: .init("车道保持模式", .settings),
        0x21408060: .init("方向盘加热设置", .settings),
        0x21408061: .init("洗涤液提醒", .settings),
        0x21408063: .init("后排遗留提醒", .settings),
        0x21408064: .init("导航巡航", .settings),
        0x21408065: .init("氛围灯驾驶模式", .settings),
        0x21408066: .init("后方交叉辅助", .settings),
        0x21408067: .init("智能钥匙选项", .settings),
        0x21408068: .init("落锁配置", .settings),
        0x2140A018: .init("蓄电池电源态", .power, evidence: .unverified),
        0x2140A01A: .init("IGN3 点火态", .power, evidence: .unverified),
        0x2140A020: .init("当前电源状态", .power, evidence: .unverified),
        0x2140A021: .init("上次电源状态", .power, evidence: .unverified),
        0x23402008: .init("除雾", .climate, evidence: .unverified),
        0x23403018: .init("车窗开合信号", .body),
        0x25402001: .init("空调设定", .climate),
        0x25402002: .init("空调设定（华氏通道）", .climate),
        0x25402017: .init("座椅温控配置", .climate, evidence: .unverified),
        0x25402018: .init("座椅温控状态", .climate, evidence: .derived),
        0x25408059: .init("座椅加热设置", .settings),
        0x26403001: .init("开闭信号", .body),
        0x2E400007: .init("行驶信息", .drive),
        0x2E400010: .init("仪表主题", .settings),
        0x2E400014: .init("用户设置", .settings),
    ]
}

extension K5Inspection {
    /// Describes a file format, not an observed value or a vehicle capability.
    public struct Parameter: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let group: Group
        public let decimalID: String?
        public let evidence: FirmwareEvidence?
        public let format: String
        public let explanation: String
        public let areas: [String]
        public let examples: [String]

        public func matches(_ query: String) -> Bool {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return term.isEmpty || [title, id, decimalID ?? "", group.rawValue, explanation, format, evidence?.rawValue ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(term) } ||
                areas.contains { $0.localizedCaseInsensitiveContains(term) }
        }
    }

    public static let headUnitParameters: [Parameter] = catalog.sorted { $0.key < $1.key }.map { key, item in
        let areas = knownAreas(key)?.map { area in
            let name = scopedTitle(key, area: area, title: "")
            if area == 0 { return "未分区 0" }
            return name.isEmpty ? "区域 \(area)" : "\(name) \(area)"
        } ?? ["沿用报告中的区域编号"]
        let format: String
        let examples: [String]
        switch item.kind {
        case .flag:
            format = "布尔值 · BOOLEAN"
            examples = [false, true].compactMap { flag in
                flagDescription(key, enabled: flag).map { "\(flag) → \($0)" }
            }
        case .float:
            format = "浮点数 · FLOAT"
            examples = []
        case .int:
            format = "整数 · INT32"
            let codes: [Int] = switch key {
            case 0x21402003: [0, 40, 62, 100]
            case 0x25402001: [1, 6, 16, 26, 254]
            default: Array(0...9)
            }
            // Use the actual decoder and one verified area. Never infer a
            // rear seat state by applying the front seat code table.
            let area = knownAreas(key)?.first ?? 0
            examples = codes.compactMap { code in
                display(key, area: area, code: code).map { "\(code) → \($0)" }
            }
        }
        return Parameter(id: String(format: "0x%08X", key), title: item.title, group: item.group,
                         decimalID: String(key), evidence: item.evidence, format: format,
                         explanation: meaning(key, item, hasExamples: !examples.isEmpty),
                         areas: areas, examples: examples)
    }

    private static func meaning(_ key: UInt32, _ item: Definition, hasExamples: Bool) -> String {
        switch key {
        case 0x2140A018: "车机电源状态码。固件中有供值逻辑，应用能否读取仍待核实。不能换算为 12 V 蓄电池电压、SOC 或健康度。"
        case 0x2140A020, 0x2140A021: "车机电源模式。影音关闭或延时供电时，发动机状态需要单独查看。"
        case 0x11200402, 0x11400400, 0x21404002: "保留原值。仅凭该信号不能判断车辆已安全驻车。"
        case 0x11600207: "平台车速原码为 0 至 511 的整数。511 是待核实的特殊码。单位未知，不能据此判断车辆是否静止。"
        case 0x21406003: "仪表车速原码范围为 0 至 255。与平台车速的单位和对应关系待核实。"
        case 0x21406005: "仪表的速度单位码范围为 0 至 3。含义待核实，不能据此给车速添加单位。"
        case 0x26403001: "四门及后备箱各自上报 0 至 3 的状态码，开闭含义待核实。"
        case 0x21408001: "车机的温度显示偏好。切换单位不会改变另一通道的原始读数。"
        case 0x21402006: "表示净化功能的状态。原码 3 含义不明，不能推断已关闭或空气质量。"
        case 0x1140050D: "只有同份报告的方向盘加热配置为 1 时才解释开关。具体车型的配置及反馈仍需核实。"
        case 0x11600305: "转速以 0.25 rpm 为步长。16383.5 和 16383.75 为待核实的高位码，仅保留原值。"
        case 0x23403018: "已区分车窗位置。开闭编码待核实，不套用云端门窗状态。"
        case 0x21402003: "车外温度。有效原值 0 至 100 减去 40 后得到摄氏温度。"
        case 0x25402001: "主副驾的空调目标温度。报告按原码 6 至 26 显示 17 至 27 °C，每挡 0.5 °C。实际温度上限待核实，不能当作实测舱温。"
        case 0x21402004, 0x25402002: "华氏通道仅保留原值，不能沿用摄氏通道的换算。"
        case 0x25402017: "描述座椅具备的加热或通风功能。下方示例只适用于前排，运行情况请看座椅温控状态。"
        case 0x25402018: "示例只适用于前排，须先核对同侧座椅配置。车机用 2 表示关闭，云端使用另一套编码。后排仅保留原值。"
        case 0x21402016: "不同资料中的开关编码有出入。报告按 1 开、2 关解释，实际状态待核实。"
        case 0x21402007: "按采样工具的模式表解释。原码 3 可能表示自诊断，不能据此判定故障。"
        case 0x23402008: "报告使用前挡 1、后窗 2 区分除雾位置。不同资料中的区域编号有出入，其他编号不作推断。"
        case 0x21408035: "仪表使用的胎压显示单位，无法由此得出四轮胎压。"
        case 0x21408046, 0x21408047: "仪表油耗单位设置，不能据此计算本次行程的油耗。"
        default:
            if item.group == .settings { "车机设置原值。具体选项待核实，不代表本车具备该功能。" }
            else if item.kind == .flag { "按报告中的布尔值显示。没有有效读数时保留缺失原因。" }
            else if hasExamples {
                "示例沿用报告的编码表。时间戳无效或编码未知时保留原值。"
            } else { "字段名称和类型已核对，数值含义待确认。报告保留原值。" }
        }
    }

    public static let batteryParameters: [Parameter] = {
        func field(_ id: String, _ title: String, _ note: String) -> Parameter {
            Parameter(id: id, title: title, group: .power, decimalID: nil, evidence: nil,
                      format: id == "4007" ? "服务端提示" : "中国区车况 · 原始字段",
                      explanation: note, areas: [], examples: [])
        }
        return [
            field("battery.batSoc", "蓄电池 SOC", "范围 0 至 255。尚未确认它与网关、蓄电池传感器的荷电状态是否同源。127 的含义和百分比换算待核实。"),
            field("4007", "放电保护", "服务端明确返回此码时才提示保护。请暂停远程操作，避免连续重试。不能根据 SOC 推算。"),
            field("battery.batState", "蓄电池状态", "状态码的分级含义待核实，不能当作健康度。"),
            field("battery.powerAutoCutMode", "自动断电模式", "供电模式原值，不能证明已触发放电保护。"),
            field("battery.sjbDeliveryMode", "SJB 配电盒模式", "车机有交付模式定义，尚未确认与云端的对应关系。此处只显示模式原值。"),
            field("battery.batSignalReferenceValue.batWarning", "电量告警参考值", "现有资料无法区分告警阈值和告警时的数值。请勿把参考值当作剩余百分比。"),
            field("battery.batSignalReferenceValue.batAlert", "电量提醒参考值", "仅保留上报的参考值。0 也不能证明当前没有告警。")
        ]
    }()

    /// These names have an empty receiving-property mapping in the DL3C
    /// 230717 table. Keep them out of catalog, report decoding and controls.
    public static let batterySignalDefinitions: [Parameter] = {
        func signal(_ id: String, _ bits: Int, _ title: String, _ note: String) -> Parameter {
            Parameter(id: id, title: title, group: .power, decimalID: nil, evidence: nil,
                      format: "原厂信号 · \(bits) 位 · 车机报告无对应属性",
                      explanation: note, areas: [], examples: [])
        }
        return [
            signal("Batt_SoC", 8, "网关蓄电池荷电状态", "尚未确认与 IBS 的 BS2_SOC 同步，也没有可用于云端电量的百分比换算。"),
            signal("BS2_SOC", 8, "IBS 蓄电池荷电状态", "蓄电池传感器的估算量。与网关、云端 SOC 的对应关系及标定待核实。"),
            signal("Batt_SoCWarningValue", 8, "网关电量告警值", "阈值与告警发生时的电量尚无法区分。"),
            signal("Batt_SoCWarningAlertMsgReq", 2, "网关电量提醒请求", "有消息请求也不能证明仪表已显示告警或服务端已启动放电保护。"),
            signal("ICUPowerAutoCutMode", 2, "ICU 自动断电模式", "用于描述模式，无法据此确认是否已经断电。"),
            signal("CF_Gway_SJBDeliveryMode", 1, "SJB 配电盒交付模式", "仅有模式标志，开关含义及其与云端的关系待核实。"),
            signal("BS1_VBAT", 14, "IBS 电池端电压", "与开路电压分别记录。缺少换算依据，不能显示为伏特。"),
            signal("BS2_OCV", 12, "IBS 开路电压", "开路电压与带负载时的端电压含义不同，不能直接换算电量。"),
            signal("BS1_IBAT_Conversion", 18, "IBS 电流转换值", "符号和比例待核实，不能据此判断充放电方向。"),
            signal("BS1_TBAT", 9, "IBS 蓄电池温度", "温度零点和有效性待核实。不能用车机处理器温度或系统电池广播补齐。"),
            signal("BS2_CNOM", 8, "IBS 标称容量候选", "单位待核实，不能作为当前可用容量。"),
            signal("BAT_SOH", 8, "IBS 电池健康状态", "量纲尚未确认，不能当作健康百分比或据此建议更换电池。"),
            signal("BAT_SOF", 8, "IBS 电池功能状态", "功能状态与剩余电量分别定义，未核实各档含义。"),
            signal("BS1_BSInvalidFlag", 1, "IBS 传感器有效性标志", "标志含义待核实，不能单凭此项诊断故障。"),
            signal("BS1_ErrorResp", 1, "IBS 传感器错误响应", "只定义了响应标志，未指明具体故障。"),
            signal("BS2_FSOC", 1, "IBS 荷电状态标志", "只是一位标志，不能用作 SOC 数值。"),
            signal("BS2_FSOH", 1, "IBS 健康状态标志", "两种取值的含义待核实，不能当作健康度。"),
            signal("BS2_FSOF", 1, "IBS 功能状态标志", "标志不含电量读数，具体含义待核实。"),
            signal("BS2_FQSTAT", 1, "IBS 质量标志", "标志取值与样本有效性的关系待核实。"),
            signal("C_FOBBatteryStatusInfo", 2, "遥控钥匙电池状态", "对应钥匙电池。它与车辆 12 V 蓄电池、云端智能钥匙告警分别处理。")
        ]
    }()
}
