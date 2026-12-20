import Foundation

/// Lossless JSON value for China profile fields that vary between vehicle trims.
public indirect enum KiaJSONValue: Decodable, Sendable {
    case string(String), integer(Int), number(Double), bool(Bool)
    case object([String: KiaJSONValue]), array([KiaJSONValue]), null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .integer(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([String: KiaJSONValue].self) { self = .object(v) }
        else if let v = try? c.decode([KiaJSONValue].self) { self = .array(v) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value") }
    }

    public var intValue: Int? {
        switch self {
        case .integer(let v): v
        case .number(let v): Int(v)
        case .string(let v): Int(v)
        default: nil
        }
    }
    public var stringValue: String? {
        switch self {
        case .string(let v): v
        case .integer(let v): String(v)
        case .number(let v): String(v)
        case .bool(let v): String(v)
        default: nil
        }
    }
    public var objectValue: [String: KiaJSONValue]? { if case .object(let v) = self { v } else { nil } }
    public var arrayValue: [KiaJSONValue]? { if case .array(let v) = self { v } else { nil } }
}

public struct KiaProfileSection: Decodable, Sendable {
    public let fields: [String: KiaJSONValue]
    public subscript(_ key: String) -> KiaJSONValue? { fields[key] }
    public func int(_ key: String) -> Int? { fields[key]?.intValue }
    public func string(_ key: String) -> String? { fields[key]?.stringValue }
    public init(from decoder: Decoder) throws {
        fields = try decoder.singleValueContainer().decode([String: KiaJSONValue].self)
    }
    fileprivate init(_ fields: [String: KiaJSONValue]) { self.fields = fields }
}

/// Profile payload retaining the complete server field set, with convenient K5 capability accessors.
public struct VehicleProfile: Decodable, Sendable {
    public let basic: KiaProfileSection
    public let option: KiaProfileSection
    public let serviceOption: KiaProfileSection
    public let device: KiaProfileSection
    public let vehicleOption: KiaProfileSection
    public let raw: [String: KiaJSONValue]

    public init(response: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: response)
        let root = try JSONDecoder().decode([String: KiaJSONValue].self, from: data)
        let payload = root["resMsg"]?.objectValue ?? root
        let item = payload["vinInfo"]?.arrayValue?.first?.objectValue ?? payload
        raw = item
        basic = KiaProfileSection(item["basic"]?.objectValue ?? [:])
        option = KiaProfileSection(item["option"]?.objectValue ?? [:])
        serviceOption = KiaProfileSection(item["serviceOption"]?.objectValue ?? [:])
        device = KiaProfileSection(item["device"]?.objectValue ?? [:])
        vehicleOption = KiaProfileSection(item["vehicleOption"]?.objectValue ?? [:])
    }

    public var generation: Int? { (tmu["protocolType"]?.intValue ?? basic.int("protocolType")).map { $0 == 1 ? 3 : 2 } }
    public var ccs2Supported: Bool? { (tmu["ccuCCS2ProtocolSupport"]?.intValue ?? basic.int("ccuCCS2ProtocolSupport")).map { $0 == 1 } }
    public var driverSeatLocation: String? { option.string("drvSeatLoc") }
    public var autoCare: Int? { vehicleOption["carInfo"]?.objectValue?["autoCare"]?.intValue }
    private func remoteOption(_ key: String) -> Int? {
        vehicleOption["tmuInfo"]?.objectValue?["remoteServiceOption"]?.objectValue?[key]?.intValue
    }
    public var remoteVentilationMode: Int? { remoteOption("remoteVentilationMode") }
    public var remoteWindow: Int? { remoteOption("remoteWindow") }

    public func redactedDictionary() -> [String: Any] {
        func bridge(_ v: KiaJSONValue) -> Any {
            switch v {
            case .string(let x): x
            case .integer(let x): x
            case .number(let x): x
            case .bool(let x): x
            case .null: NSNull()
            case .object(let x): x.mapValues(bridge)
            case .array(let x): x.map(bridge)
            }
        }
        return raw.mapValues(bridge)
    }
}

public struct KiaResultCode: Decodable, Sendable, Equatable {
    public let value: String
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(String.self) { value = v }
        else if let v = try? c.decode(Int.self) { value = String(v) }
        else if let v = try? c.decode(Double.self) { value = String(v) }
        else { throw DecodingError.typeMismatch(String.self, .init(codingPath: decoder.codingPath, debugDescription: "resultCode must be string or number")) }
    }
}

public struct ServiceAuthorization: Decodable, Sendable {
    public let ccsSvcAuth: Int?
    public let rvpAuth: Int?
    public let rfcAuth: Int?
    public let fleetinAuth: Int?
    public let realNmAuth: Int?
    public let weatherAuth: Int?
    public let fineAuth: Int?
    public let drivingLicense: Int?
    public let fleetin: Int?
    public let otaAuth: Int?
    public let resultInfo: ResultInfo?

    public struct ResultInfo: Decodable, Sendable {
        public let resultCode: KiaResultCode
        public let resultMsg: String?
    }
}

public enum KiaCabinFeature: String, CaseIterable, Sendable {
    case steering, mirrors, rearWindow, driver, passenger, rearLeft, rearRight
}

extension VehicleProfile {
    public var cabinFeatures: [KiaCabinFeature] {
        let seats = (option["seatHeaterVent"] ?? option["SeatHeaterVent"])?.objectValue
        func supported(_ value: KiaJSONValue?) -> Bool {
            switch value?.stringValue?.uppercased() {
            case "1", "2", "Y", "TRUE": true
            default: false
            }
        }
        return KiaCabinFeature.allCases.filter { feature in
            switch feature {
            case .steering: supported(option["heatingSteeringWheel"])
            case .mirrors: supported(option["heatingSideMirror"])
            case .rearWindow: supported(option["heatingRearWindow"]) || supported(option["heating1"])
            case .driver: supported(seats?["drvSeatHeat"] ?? seats?["flSeatHeat"])
            case .passenger: supported(seats?["astSeatHeat"] ?? seats?["frSeatHeat"])
            case .rearLeft: supported(seats?["rlSeatHeat"])
            case .rearRight: supported(seats?["rrSeatHeat"])
            }
        }
    }

    public static func nicknamePlate(_ nickname: String) -> String? {
        let pattern = #"[（(]([\p{Han}][A-Z][A-Z0-9]{5,6})[）)]\s*$"#
        guard let match = try? NSRegularExpression(pattern: pattern).firstMatch(
            in: nickname, range: NSRange(nickname.startIndex..., in: nickname)
        ), let range = Range(match.range(at: 1), in: nickname) else { return nil }
        return String(nickname[range])
    }
}

extension VehicleProfile {
    private var tmu: [String: KiaJSONValue] { vehicleOption["tmuInfo"]?.objectValue ?? [:] }
    public var vehicleType: Int? { tmu["vehicleType"]?.intValue ?? basic.int("vehicleType") }
    public var supportsWindowOpenClose: Bool? { Self.windowControl(tmu) }

    static func windowControl(_ tmu: [String: KiaJSONValue]) -> Bool? {
        guard let enabled = tmu["remoteServiceOption"]?.objectValue?["remoteWindow"]?.intValue else { return nil }
        guard enabled == 1 else { return false }
        if let mode = tmu["windowSafetyOption2"]?.intValue, (1...3).contains(mode) { return mode == 3 }
        return tmu["windowSafetyOption"]?.intValue.map { $0 == 1 }
    }

    /// Only an explicit zero hides an item. Keep the complete CPW snapshot for round trips.
    public var excludedCPWKeys: Set<String> {
        guard let options = tmu["userProfileOption"]?.objectValue else { return [] }
        let paths = [
            "autoLock":"doorTrunk.autoLock", "autoUnlock":"doorTrunk.autoUnlock",
            "smartTrunk":"doorTrunk.smartTrunkTailgate", "walkAwayLock":"doorTrunk.walkAwayLock",
            "hornFeedback":"doorTrunk.hornFeedback", "seatSteering":"seatSteeringWheel",
            "welcomeEnableonDoorUnlock":"welcomeMirrorLight.enableonDoorUnlock",
            "welcomeEnableonDriverApproach":"welcomeMirrorLight.enableonDriverApproach",
            "laneFollowingAssist":"driverAssistance.drivingAssist.laneFollowingAssist",
            "forwardSafety":"driverAssistance.forwardSafety", "blindSpotSafety":"driverAssistance.blindSpotSafety"
        ]
        return Set(paths.compactMap { name, path in
            options[name]?.intValue == 0 ? "setting.usm." + path : nil
        })
    }
}
