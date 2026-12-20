import Foundation

/// The single saved engine reservation on a Kia China vehicle.
public struct KiaEngineReservation: Equatable, Codable, Sendable {
    public enum Climate: Int, CaseIterable, Decodable, Sendable {
        case off = 0
        case on = 1
        case previousSettings = 2
    }

    /// 11 discrete temperature levels confirmed on Kia China vehicles:
    /// Low (01H) -> 18...26°C (08H...18H) -> High (FEH).
    public enum TemperatureLevel: Equatable, Hashable, Sendable {
        case low
        case celsius(Int)
        case high

        public static let supportedCelsius = 18...26
        public static let allLevels: [TemperatureLevel] =
            [.low] + supportedCelsius.map(TemperatureLevel.celsius) + [.high]

        public var isFastCooling: Bool { self == .low }
        public var isFastHeating: Bool { self == .high }

        public var displayText: String {
            switch self {
            case .low: "Low"
            case .celsius(let c): "\(c)°C"
            case .high: "High"
            }
        }

        public var shortText: String {
            switch self {
            case .low: "Low"
            case .celsius(let c): "\(c)"
            case .high: "High"
            }
        }

        /// Hex value with trailing "H" (NewTempConverManager: v = (temp - 14) / 0.5).
        public var hexValue: String {
            switch self {
            case .low: "01H"
            case .celsius(let c): String(format: "%02XH", (c - 14) * 2)
            case .high: "FEH"
            }
        }

        public static func from(hex value: String) -> TemperatureLevel? {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if trimmed.hasSuffix("H"), let code = Int(trimmed.dropLast(), radix: 16) {
                switch code {
                case 0x01:
                    return .low
                case 0xFE:
                    return .high
                case 0x00, 0xFF:
                    return nil
                default:
                    let celsius = Int((14.0 + Double(code) * 0.5).rounded())
                    guard supportedCelsius.contains(celsius) else { return nil }
                    return .celsius(celsius)
                }
            }
            if let numeric = Double(trimmed) {
                let rounded = Int(numeric.rounded())
                guard supportedCelsius.contains(rounded) else { return nil }
                return .celsius(rounded)
            }
            return nil
        }
    }

    public struct ScheduledTime: Equatable, Codable, Sendable {
        public let startDate: String
        public let reserveTime: String

        fileprivate init(_ date: Date) {
            let formatter = Self.formatter("yyyyMMdd")
            startDate = formatter.string(from: date)
            formatter.dateFormat = "HHmm"
            reserveTime = formatter.string(from: date)
        }

        public var date: Date? {
            let text = startDate + reserveTime
            guard startDate.utf8.count == 8, reserveTime.utf8.count == 4,
                  let date = Self.formatter("yyyyMMddHHmm").date(from: text),
                  Self(date) == self else { return nil }
            return date
        }

        private static func formatter(_ format: String) -> DateFormatter {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = KiaEngineReservation.calendar
            formatter.timeZone = KiaEngineReservation.timeZone
            formatter.dateFormat = format
            return formatter
        }
    }

    public struct AirTemperature: Equatable, Codable, Sendable {
        public let value: String?
        public let unit: Int
        public let hvacTempType: Int

        public var level: TemperatureLevel? {
            guard unit == 0, let value else { return nil }
            return TemperatureLevel.from(hex: value)
        }

        public var celsius: Double? {
            guard unit == 0, let value else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if trimmed.hasSuffix("H"), let code = Int(trimmed.dropLast(), radix: 16) {
                guard code != 0x00, code != 0x01, code != 0xFE, code != 0xFF else { return nil }
                return 14.0 + Double(code) * 0.5
            }
            return Double(trimmed)
        }
    }

    public static let timeZone = TimeZone(identifier: "Asia/Shanghai")!
    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    public static let durations = [0, 5, 10]

    public let prctIgniTime: ScheduledTime
    public let igniOnDuration: Int?
    public let airCtrl: Int?
    public let airTemp: AirTemperature?
    public let defrost: String?
    public let heating1: Int?

    public struct Draft: Sendable {
        public var date: Date
        public var durationMinutes: Int
        public var climate: Climate
        public var temperatureLevel: TemperatureLevel?
        public var defrost: Bool?
        public var heating: Bool?

        public init(date: Date, durationMinutes: Int, climate: Climate,
                    temperatureLevel: TemperatureLevel? = nil, defrost: Bool? = nil, heating: Bool? = nil) {
            self.date = date
            self.durationMinutes = durationMinutes
            self.climate = climate
            self.temperatureLevel = temperatureLevel
            self.defrost = defrost
            self.heating = heating
        }

        public func isFuture(asOf now: Date = .now) -> Bool {
            let minute = floor(date.timeIntervalSince1970 / 60) * 60
            return minute > now.timeIntervalSince1970
        }

        func requestBody(profile: VehicleProfile? = nil, asOf now: Date = .now) throws -> [String: Any] {
            guard isFuture(asOf: now) else { throw APIError(message: "请选择未来的预约时间") }
            guard KiaEngineReservation.durations.contains(durationMinutes) else {
                throw APIError(message: "启动时长须为 0、5 或 10 分钟")
            }

            let time = ScheduledTime(date)
            var body: [String: Any] = [
                "prctIgniTime": ["startDate": time.startDate, "reserveTime": time.reserveTime],
                "igniOnDuration": durationMinutes,
                "airCtrl": climate.rawValue,
            ]
            if climate == .on, let hvacType = profile?.option.int("hvacTempType") {
                if let temperatureLevel {
                    if case let .celsius(c) = temperatureLevel,
                       !TemperatureLevel.supportedCelsius.contains(c) {
                        throw APIError(message: "温度须为 Low、18–26°C 或 High")
                    }
                    body["airTemp"] = [
                        "value": temperatureLevel.hexValue,
                        "unit": 0,
                        "hvacTempType": hvacType,
                    ] as [String: Any]
                }
                if let defrost { body["defrost"] = defrost ? "1" : "0" }
            }
            if climate == .on, profile?.option.int("heating1") == 1, let heating {
                body["heating1"] = heating ? 1 : 0
            }
            return body
        }

        func matches(_ saved: KiaEngineReservation, body: [String: Any]) -> Bool {
            guard saved.prctIgniTime == ScheduledTime(date),
                  saved.igniOnDuration == durationMinutes, saved.airCtrl == climate.rawValue else { return false }
            if let requested = body["airTemp"] as? [String: Any] {
                let requestedHex = (requested["value"] as? String)?.uppercased()
                let savedHex = saved.airTemp?.value?.uppercased()
                if savedHex != requestedHex
                    || saved.airTemp?.hvacTempType != requested["hvacTempType"] as? Int {
                    return false
                }
            }
            // The service may omit the front defrost field when it is off.
            if let defrost = body["defrost"] as? String, (saved.defrost ?? "0") != defrost { return false }
            if let heating = body["heating1"] as? Int, saved.heating1 != heating { return false }
            return true
        }
    }
}
