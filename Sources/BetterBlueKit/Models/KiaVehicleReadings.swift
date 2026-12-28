import Foundation

/// Presentation only. An absent flag never means "off".
public struct KiaVehicleReading: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public let title: String
    public let value: String
    public let technical: Bool

    public private(set) var warningIcon: String?
    public private(set) var activeIcon: String?

    public typealias Fields = [String: KiaJSONValue]
    private static func flag(_ text: String) -> Bool? {
        switch text.uppercased() {
        case "1", "Y", "TRUE": true
        case "0", "N", "FALSE": false
        default: nil
        }
    }

    private static func date(_ text: String) -> String? {
        guard text.count == 8, text.allSatisfy(\.isNumber),
              let month = Int(text.dropFirst(4).prefix(2)), let day = Int(text.suffix(2)),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        return "\(text.prefix(4))年\(month)月\(day)日"
    }

    private static let capabilities = [
        "autoCare":"车辆健康检查", "ccuCCS2ProtocolSupport":"第二代车联网协议", "digitalKey2Option":"第二代数字钥匙",
        "heating1":"加热功能", "heatingRearWindow":"后窗独立加热", "heatingSideMirror":"后视镜独立加热",
        "heatingSteeringWheel":"方向盘加热", "drvSeatHeat":"主驾座椅加热", "astSeatHeat":"副驾座椅加热",
        "flSeatHeat":"左前座椅加热", "frSeatHeat":"右前座椅加热", "rlSeatHeat":"左后座椅加热", "rrSeatHeat":"右后座椅加热",
        "drvSeatHeatOption":"主驾座椅加热", "astSeatHeatOption":"副驾座椅加热", "rlSeatHeatOption":"左后座椅加热",
        "rrSeatHeatOption":"右后座椅加热", "seatVentilation":"座椅通风", "remoteHeatControl":"远程加热控制",
        "rearWindowCurtainOption":"后窗遮阳帘", "airPurifierOption":"空气净化器", "windowSafetyOption":"车窗防夹配置",
        "centerUserProfileOption":"个人设置云同步", "finalDestinationNoti":"到达目的地提醒",
        "remoteAirControlOption":"远程空气调节", "remoteClimate":"独立远程空调", "remoteDoor":"远程锁车与解锁",
        "remoteHorn":"远程鸣笛", "remoteIGN":"远程启动发动机", "remoteLight":"远程闪灯",
        "remotePSD":"远程电动侧滑门", "remoteSunroof":"远程天窗", "remoteTrunk":"远程后备箱",
        "remoteFrontTrunk":"远程前备箱", "remoteValetActOption":"远程代客泊车模式", "remoteVentilationMode":"远程通风",
        "remoteWindow":"远程车窗", "valetModeOption":"代客泊车模式", "bleFunc":"蓝牙钥匙", "bleWelcome":"蓝牙迎宾",
        "fobKey":"遥控钥匙", "imsOption":"驾驶位记忆", "remainDistance":"剩余续航查询", "remainFuel":"剩余油量查询",
        "sunroof":"天窗", "svm":"全景影像", "tms":"车联网", "batteryStatus":"蓄电池状态查询",
        "autoLock":"自动上锁", "autoUnlock":"自动解锁", "blindSpotSafety":"盲区安全辅助",
        "forwardSafety":"前方安全辅助", "hornFeedback":"锁车鸣笛反馈", "laneFollowingAssist":"车道跟随辅助",
        "seatSteering":"座椅与方向盘迎宾", "smartTrunk":"智能后备箱", "walkAwayLock":"离车自动上锁",
        "welcomeEnableonDoorUnlock":"解锁时展开迎宾后视镜", "welcomeEnableonDriverApproach":"靠近时展开迎宾后视镜",
        "idleAlertSettingService":"怠速提醒设置", "ecuOtaUpdateSupport":"控制单元无线升级", "drivingLicense":"驾驶证服务",
        "cpw":"车辆个性化设置", "navigation":"导航服务", "naviApplied":"原厂导航"
    ]

    private static let authorization = [
        "realNmAuth":"实名认证", "ccsSvcAuth":"车联网服务", "weatherAuth":"天气服务",
        "fineAuth":"违章查询", "rvpAuth":"代客泊车服务", "otaAuth":"无线升级", "fleetinAuth":"专属服务"
    ]
    private static let dates = ["simStartDate":"车载网络开通日","simEndDate":"车载网络到期日",
                                "tmsStartDate":"车联网开通日","tmsEndDate":"车联网到期日","expiryInfo":"服务到期日"]
    private static let labels = [
        "modelCode":"车型代号","trimName":"配置版本","deviceType":"设备类型","deviceModel":"车载终端",
        "engineType":"发动机类型","exteriorColor":"车身颜色","interiorColor":"内饰颜色","fuelType":"动力类型",
        "fuel":"燃料","brand":"品牌","drvSeatLoc":"驾驶位","modelType":"动力形式","protocolType":"通信协议",
        "windowSafetyOption2":"车窗控制方式","hvacTempType":"空调温标","airControlType":"空调控制类型",
        "opnSt":"服务开通状态","simStatus":"车载网络状态","tmuType":"车联网终端型号","remotePreIGN":"远程预启动空调",
        "custCenter":"客服电话","custmerType":"客户类别","csmcScn":"车型场景","modelTypeApp":"应用车型分类"
    ]
    static func fieldTitle(_ key: String) -> String? {
        capabilities[key] ?? authorization[key] ?? dates[key] ?? labels[key]
    }

    public static func profile(_ fields: Fields) -> [Self] {
        var rows = [Self]()
        func visit(_ object: Fields, _ prefix: String) {
            for key in object.keys.sorted() {
                guard let item = object[key] else { continue }
                let path = prefix + key
                if let nested = item.objectValue {
                    if key != "carInfo" { visit(nested, path + ".") }
                    continue
                }
                guard let raw = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !["", "-", "null", "n/a"].contains(raw.lowercased()) else { continue }
                func add(_ title: String, _ value: String?, technical: Bool = false) {
                    rows.append(Self(id: path, title: title, value: value ?? "含义待确认（\(raw)）",
                                     technical: technical || value == nil))
                }
                // A raw option is not necessarily the active TMU configuration.
                if ["cpw","csmcScn","custmerType","modelTypeApp","airControlType","hvacTempType",
                    "windowSafetyOption","windowSafetyOption2","tmuType","protocolType","ccuCCS2ProtocolSupport",
                    "centerUserProfileOption","navigation","naviApplied","batteryStatus"].contains(key) { continue }
                if prefix == "tmuInfo." && key == "heating1" { continue }
                if prefix.hasSuffix("remoteServiceOption.") {
                    if raw == "0" { continue }
                    if key == "remoteWindow" {
                        guard let tmu = fields["tmuInfo"]?.objectValue else { continue }
                        if VehicleProfile.windowControl(tmu) == true { add("远程车窗", "全开、全关") }
                        continue
                    }
                    if key == "remoteClimate" {
                        guard let type = fields["tmuInfo"]?.objectValue?["vehicleType"]?.intValue,
                              [30,32].contains(type) else { continue }
                    }
                }
                if let name = capabilities[key] {
                    if key == "remoteTrunk" {
                        add(name, ["0":"不支持","1":"仅解锁","2":"电动开关"][raw])
                        continue
                    }
                    var supported = flag(raw)
                    if raw == "2" && key.contains("SeatHeat") { supported = true }
                    if prefix.hasSuffix("userProfileOption.") {
                        if supported == true { add(name, "可设置") }
                    } else {
                        add(name, supported.map { $0 ? "支持" : "不支持" })
                    }
                } else if let name = authorization[key] {
                    add(name, flag(raw).map { key == "realNmAuth" ? ($0 ? "已认证" : "未认证") : ($0 ? "已授权" : "未授权") })
                } else if let name = dates[key] {
                    add(name, date(raw))
                } else if let name = labels[key] {
                    switch key {
                    case "brand": add(name, raw == "K" ? "起亚" : nil)
                    case "fuel": add(name, raw == "U" ? "汽油" : nil)
                    case "fuelType": add(name, raw == "1" && object["fuel"]?.stringValue == "U" ? "汽油车" : nil)
                    case "modelType": if raw == "GN" { add(name, "燃油车") }
                    case "deviceModel": add(name, raw == "AVNT" ? "车载影音导航系统（AVNT）" : raw)
                    case "drvSeatLoc": add(name, ["L":"左侧","R":"右侧"][raw])
                    case "simStatus": add("车载网络", raw == "A" ? "正常" : nil)
                    case "opnSt": add(name, raw == "A" ? "已开通" : nil)
                    case "remotePreIGN": add(name, flag(raw).map { $0 ? "支持" : "不支持" })
                    case "engineType", "exteriorColor", "interiorColor", "deviceType": add(name, nil)
                    default: add(name, raw)
                    }
                }
            }
        }
        if let tmu = fields["tmuInfo"]?.objectValue {
            let indicators = ["navigation", "naviApplied"].map { tmu[$0]?.intValue }
            if indicators.contains(1) || indicators.allSatisfy({ $0 == 0 }) {
                rows.append(Self(id: "tmuInfo.navigation", title: "原厂导航",
                                 value: indicators.contains(1) ? "支持" : "不支持", technical: false))
            }
        }
        visit(fields, "")
        return rows
    }

    public static func seat(_ code: Int) -> String {
        switch code {
        case 0: "关闭"
        case 3...5: "通风 \(code - 2) 档"
        case 6...8: "加热 \(code - 5) 档"
        default: "档位待确认（\(code)）"
        }
    }

    public static let socTitle = "蓄电池 SOC" // Persisted row identifier
    public static let rawBatteryLabel = "蓄电池 SOC（原值）"

    public static func statusPayload(_ payload: [String: Any]) -> [Self] {
        status(decodedFields(payload))
    }

    static func decodedFields(_ payload: [String: Any]) -> Fields {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let fields = try? JSONDecoder().decode(Fields.self, from: data) else { return [:] }
        return fields
    }

    public static func status(_ fields: Fields) -> [Self] {
        let values = fields["status"]?.objectValue ?? fields
        return status(values, report: KiaCabinReport(values))
    }

    static func status(_ fields: Fields, report: KiaCabinReport) -> [Self] {
        var rows = [Self]()
        func add(_ name: String, _ value: String, technical: Bool = false,
                 warning: String? = nil, active: String? = nil) {
            rows.append(Self(id: name, title: name, value: value, technical: technical,
                             warningIcon: warning, activeIcon: active))
        }
        func state(_ item: KiaJSONValue?, _ title: String, _ yes: String = "开启", _ no: String = "关闭", warning: String? = nil) {
            guard let text = item?.stringValue else { return }
            if let on = flag(text) { add(title, on ? yes : no, warning: on ? warning : nil) }
            else { add(title, "含义待确认（\(text)）", technical: true) }
        }
        if let soc = KiaAuxiliaryBattery(fields["battery"])?.batSoc {
            add(socTitle, "\(soc)")
        }
        state(fields["engine"], "发动机", "运行中", "已熄火")
        let body = report.body
        switch body.lockStatus {
        case .locked: add("车门锁", "已上锁")
        case .unlocked: add("车门锁", "已解锁")
        case .unknown:
            if let raw = fields["doorLock"]?.stringValue { add("车门锁", "含义待确认（\(raw)）", technical: true) }
        }
        if let level = fields["fuelLevel"]?.intValue, (0...100).contains(level) { add("剩余油量", "\(level)%") }
        for (key, name) in [("dte","剩余续航"),("odometer","累计里程")] {
            if let distance = fields[key]?.objectValue, let raw = distance["value"]?.stringValue,
               let length = Double(raw), length.isFinite, length >= 0 {
                let unit = ["1":"公里", "0":"英里", "km":"公里", "mi":"英里"][distance["unit"]?.stringValue ?? ""]
                add(name, length.formatted() + " " + (unit ?? "（单位未知）"))
            }
        }
        func openings(_ group: KiaOpeningPositions, windows: Bool) {
            guard group.hasReading else { return }
            let name = windows ? "车窗" : "车门"
            let opened = windows ? "未关" : "已打开"
            let positions = [
                ("左前", group.frontLeft, windows ? "car.window.left" : "car.side.front.open"),
                ("右前", group.frontRight, windows ? "car.window.right" : "car.side.front.open"),
                ("左后", group.backLeft, windows ? "car.window.left" : "car.side.rear.open"),
                ("右后", group.backRight, windows ? "car.window.right" : "car.side.rear.open")
            ]
            let values = positions.compactMap { label, open, icon -> String? in
                guard let open else { return nil }
                if open { add(label + name, opened, warning: icon) }
                return label + (open ? opened : "已关闭")
            }
            add(name, group.anyOpen == false ? "全部关闭" : values.joined(separator: "、"))
        }
        openings(body.doors, windows: false)
        openings(body.windows, windows: true)
        for (open, title, icon) in [(body.hoodOpen,"引擎盖","car.side.front.open"),
                                    (body.trunkOpen,"后备箱","car.side.rear.open"),(body.sunroofOpen,"天窗","sun.max")] {
            if let open {
                add(title, open ? "已打开" : "已关闭", warning: open ? icon : nil)
            }
        }
        if let on = report.airControlOn { add("空调", on ? "开启" : "关闭", active: on ? "fan" : nil) }
        for (key, title, icon) in [("defrost","前挡除霜","windshield.front.and.heat.waves"),
                                   ("deicer","雨刷除冰","windshield.front.and.wiper"),
                                   ("steerWheelHeat","方向盘加热","steeringwheel"),
                                   ("sideRearMirrorHeating","后视镜加热","thermometer.medium"),
                                   ("sideBackWindowHeat","后窗加热","windshield.rear.and.heat.waves")] {
            if let on = fields[key]?.stringValue.flatMap(flag) {
                add(title, on ? "开启" : "关闭", active: on ? icon : nil)
            }
        }
        state(fields["sleepModeCheck"], "休眠模式检查", "是", "否")
        state(fields["transCond"], "变速箱条件", "满足", "未满足")
        if let mode = fields["drivingModeState"]?.stringValue, !mode.isEmpty {
            add("驾驶模式原始值", mode, technical: true)
        }
        if fields["airTemp"]?.objectValue?["value"]?.stringValue != nil {
            if let point = report.setPoint {
                add("空调设定温度", point.value.formatted() + (point.units == .celsius ? " ℃" : " ℉"))
            } else { add("空调设定温度", "暂无有效读数") }
        }
        if let seats = fields["seatHeaterVentInfo"]?.objectValue {
            for (key, title) in [("drvSeatHeatState","主驾"),("astSeatHeatState","副驾"),("rlSeatHeatState","左后"),("rrSeatHeatState","右后")] {
                if let code = seats[key]?.intValue {
                    let icon = (3...5).contains(code) ? "fan" : ((6...8).contains(code) ? "flame" : nil)
                    add(title + "座椅", seat(code), active: icon)
                }
            }
        }
        if let low = fields["lowFuelLight"]?.stringValue.flatMap(flag) {
            add("燃油不足", low ? "低油量" : "无报警", warning: low ? "fuelpump.fill" : nil)
        }
        for (key, title, icon) in [("breakOilStatus","制动油","exclamationmark.circle"),
                                   ("engineOilStatus","发动机机油","oilcan"),
                                   ("washerFluidStatus","玻璃水","windshield.front.and.spray")] {
            if let alarm = fields[key]?.stringValue.flatMap(flag) {
                add(title, alarm ? "请检查" + title : "无报警", warning: alarm ? icon : nil)
            }
        }
        if let low = fields["smartKeyBatteryWarning"]?.stringValue.flatMap(flag) {
            add("智能钥匙电池", low ? "电量低" : "正常", warning: low ? "key.fill" : nil)
        }
        if let tire = fields["tirePressureLamp"]?.objectValue {
            for (suffix,title) in [("All","胎压总报警"),("FL","左前胎压"),("FR","右前胎压"),("RL","左后胎压"),("RR","右后胎压")] {
                guard let raw = tire["tirePressureLamp" + suffix]?.stringValue, raw == "0" || raw == "1" else { continue }
                add(title, raw == "1" ? "有报警" : "无报警", warning: raw == "1" ? "tirepressure" : nil)
            }
        }
        if let lamps = fields["lampWireStatus"]?.objectValue {
            for group in lamps.keys.sorted() {
                guard let signals = lamps[group]?.objectValue else { continue }
                for key in signals.keys.sorted() {
                    if let title = lampTitles[key] { state(signals[key], title + "线路", "有报警", "无报警", warning: "lightbulb.slash") }
                }
            }
        }
        return rows
    }
}

extension KiaVehicleReading {
    /// Complement the standard profile groups without using an option flag as a live vehicle state.
    public static func additionalEquipment(_ profile: VehicleProfile) -> [Self] {
        let tmu = profile.vehicleOption["tmuInfo"]?.objectValue ?? [:]
        let remote = tmu["remoteServiceOption"]?.objectValue ?? [:]
        let settings = tmu["userProfileOption"]?.objectValue ?? [:]
        var rows: [Self] = []
        func append(_ key: String, _ title: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            rows.append(Self(id: key, title: title, value: value, technical: false))
        }
        append("tmuType", "车联网终端型号", tmu["tmuType"]?.stringValue)
        if let type = tmu["protocolType"]?.intValue, type == 1 { append("protocolType", "车联网平台", "第三代") }
        if let supported = profile.ccs2Supported { append("ccs2", "第二代车联网协议", supported ? "支持" : "不支持") }
        if let supported = VehicleProfile.windowControl(tmu) {
            append("windowSafetyOption", "车窗联动控制", supported ? "全开、全关" : "不支持全开全关")
        }
        if let value = tmu["batteryStatus"]?.stringValue.flatMap(flag) {
            append("batteryStatus", "蓄电池状态查询", value ? "支持" : "不支持")
        }
        if let value = profile.serviceOption["centerUserProfileOption"]?.stringValue.flatMap(flag) {
            append("centerUserProfileOption", "个人设置云同步", value ? "支持" : "不支持")
        }
        for key in remote.keys.sorted() where remote[key]?.stringValue == "0" {
            guard !["centerUserProfileOption","remoteWindow"].contains(key), let name = fieldTitle(key) else { continue }
            append("remote." + key, name, key == "remoteClimate" ? "无独立按钮" : "不支持")
        }
        for key in settings.keys.sorted() where settings[key]?.stringValue == "0" {
            if let name = fieldTitle(key) { append("settings." + key, name, "本车不适用") }
        }
        return rows
    }
}

extension KiaVehicleReading {
    static let lampTitles = ["headLampStatus":"前大灯","leftBifuncLamp":"左侧双功能灯","rightBifuncLamp":"右侧双功能灯",
                          "leftHighLamp":"左远光灯","rightHighLamp":"右远光灯","leftLowLamp":"左近光灯","rightLowLamp":"右近光灯",
                          "stopLampStatus":"制动灯","leftLamp":"左制动灯","rightLamp":"右制动灯","turnSignalLampStatus":"转向灯",
                          "leftFrontLamp":"左前转向灯","rightFrontLamp":"右前转向灯","leftRearLamp":"左后转向灯","rightRearLamp":"右后转向灯"]
}
