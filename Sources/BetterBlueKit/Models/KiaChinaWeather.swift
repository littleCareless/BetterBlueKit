import Foundation

// MARK: - Kia China Weather API Models

public struct KiaWeatherResponse: Decodable, Sendable {
    public let weatherInfo: KiaWeatherInfo?
    public let resultInfo: KiaWeatherResult?
}

public struct KiaWeatherInfo: Decodable, Sendable {
    public let city: String?
    public let condition: KiaWeatherCondition?
    public let liveIndex: String?
    public let limit: String?

    enum CodingKeys: String, CodingKey {
        case city, condition, liveIndex, limit
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        city = try container.decodeIfPresent(String.self, forKey: .city)
        liveIndex = try container.decodeIfPresent(String.self, forKey: .liveIndex)
        limit = try container.decodeIfPresent(String.self, forKey: .limit)
        if let object = try? container.decodeIfPresent(KiaWeatherCondition.self, forKey: .condition) {
            condition = object
        } else if let text = try? container.decodeIfPresent(String.self, forKey: .condition) {
            condition = KiaWeatherCondition(condition: text)
        } else {
            condition = nil
        }
    }
}

public struct KiaWeatherCondition: Decodable, Sendable, Equatable {
    public let condition: String
    public let icon: String?
    public let temp: String?
    public let humidity: String?
    public let updatetime: String?
    public let vis: String?
    public let windDegrees: String?
    public let windDir: String?
    public let windLevel: String?

    public init(
        condition: String,
        icon: String? = nil,
        temp: String? = nil,
        humidity: String? = nil,
        updatetime: String? = nil,
        vis: String? = nil,
        windDegrees: String? = nil,
        windDir: String? = nil,
        windLevel: String? = nil
    ) {
        self.condition = condition
        self.icon = icon
        self.temp = temp
        self.humidity = humidity
        self.updatetime = updatetime
        self.vis = vis
        self.windDegrees = windDegrees
        self.windDir = windDir
        self.windLevel = windLevel
    }

    enum CodingKeys: String, CodingKey {
        case condition, icon, temp, humidity, updatetime, vis, windDegrees, windDir, windLevel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        condition = (try? c.decode(String.self, forKey: .condition)) ?? ""
        icon = Self.decodeLossyString(c, forKey: .icon)
        temp = Self.decodeLossyString(c, forKey: .temp)
        humidity = Self.decodeLossyString(c, forKey: .humidity)
        updatetime = Self.decodeLossyString(c, forKey: .updatetime)
        vis = Self.decodeLossyString(c, forKey: .vis)
        windDegrees = Self.decodeLossyString(c, forKey: .windDegrees)
        windDir = Self.decodeLossyString(c, forKey: .windDir)
        windLevel = Self.decodeLossyString(c, forKey: .windLevel)
    }

    private static func decodeLossyString(
        _ container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> String? {
        if let str = try? container.decodeIfPresent(String.self, forKey: key) {
            return str
        }
        if let intVal = try? container.decodeIfPresent(Int.self, forKey: key) {
            return String(intVal)
        }
        if let doubleVal = try? container.decodeIfPresent(Double.self, forKey: key) {
            return String(doubleVal)
        }
        return nil
    }
}

public struct KiaWeatherResult: Decodable, Sendable, Equatable {
    public let resultCode: Int?
    public let resultMsg: String?
}

// MARK: - Normalized Weather Domain Types

public enum KiaWeatherType: String, Codable, CaseIterable, Sendable {
    case sunny = "晴"
    case cloudy = "阴"
    case rainy = "雨"
    case snowy = "雪"
    case foggy = "雾"
    case hazy = "霾"

    /// Maps the Chinese weather condition string (with optional AccuWeather-style icon fallback)
    /// to a normalized `KiaWeatherType`.
    public static func from(condition: String, icon: String? = nil) -> KiaWeatherType? {
        let trimmed = condition.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("雪") { return .snowy }
        if trimmed.contains("雨") { return .rainy }
        if trimmed.contains("雾") { return .foggy }
        if trimmed.contains("霾") || trimmed.contains("沙") || trimmed.contains("尘") { return .hazy }
        if trimmed.contains("晴") { return .sunny }
        if trimmed.contains("阴") || trimmed.contains("云") { return .cloudy }

        switch icon?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "30": return .sunny
        case "31": return .cloudy
        case "32", "46": return .foggy
        default: return nil
        }
    }

    /// Maps CLI / debug string identifiers (`sunny`, `cloudy`, `rainy`, `snowy`, `foggy`, `hazy`)
    /// or Chinese labels to `KiaWeatherType`.
    public static func fromDebugToken(_ token: String) -> KiaWeatherType? {
        switch token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "sunny", "clear", "晴": return .sunny
        case "cloudy", "overcast", "阴", "多云": return .cloudy
        case "rainy", "rain", "雨": return .rainy
        case "snowy", "snow", "雪": return .snowy
        case "foggy", "fog", "雾": return .foggy
        case "hazy", "haze", "霾": return .hazy
        default: return nil
        }
    }

    /// Asset stem matching Kia's 10 exported 4:1 banner images (`gen_<stem>_day/night`).
    public var bannerStem: String {
        switch self {
        case .sunny: return "gen_sunny"
        case .cloudy: return "gen_cloudy"
        case .rainy: return "gen_rainy"
        case .snowy: return "gen_snowy"
        case .foggy, .hazy: return "gen_foggy"
        }
    }

    /// Banner image asset name for the given day/night state.
    public func bannerImageName(isNight: Bool) -> String {
        bannerStem + (isNight ? "_night" : "_day")
    }

    /// Scene key sent to the Unity 3D vehicle renderer.
    public var renderSceneKey: String {
        switch self {
        case .sunny: return "sunny"
        case .cloudy: return "cloudy"
        case .rainy: return "rainy"
        case .snowy: return "snowy"
        case .foggy, .hazy: return "foggy"
        }
    }

    /// SF Symbol representing this weather condition.
    public func sfSymbol(isNight: Bool) -> String {
        switch self {
        case .sunny: return isNight ? "moon.stars.fill" : "sun.max.fill"
        case .cloudy: return isNight ? "cloud.moon.fill" : "cloud.fill"
        case .rainy: return "cloud.rain.fill"
        case .snowy: return "cloud.snow.fill"
        case .foggy: return "cloud.fog.fill"
        case .hazy: return "aqi.medium"
        }
    }
}

public struct KiaWeatherSnapshot: Codable, Sendable, Equatable {
    public let city: String?
    public let conditionText: String
    public let weatherType: KiaWeatherType
    public let icon: String?
    public let temp: String?
    public let humidity: String?
    public let windDir: String?
    public let windLevel: String?
    public let visibility: String?
    public let serverUpdateTime: String?
    public let fetchedAt: Date

    public init(
        city: String?,
        conditionText: String,
        weatherType: KiaWeatherType,
        icon: String? = nil,
        temp: String? = nil,
        humidity: String? = nil,
        windDir: String? = nil,
        windLevel: String? = nil,
        visibility: String? = nil,
        serverUpdateTime: String? = nil,
        fetchedAt: Date = Date()
    ) {
        self.city = city
        self.conditionText = conditionText
        self.weatherType = weatherType
        self.icon = icon
        self.temp = temp
        self.humidity = humidity
        self.windDir = windDir
        self.windLevel = windLevel
        self.visibility = visibility
        self.serverUpdateTime = serverUpdateTime
        self.fetchedAt = fetchedAt
    }

    public init?(response: KiaWeatherResponse, fetchedAt: Date = Date()) {
        guard let info = response.weatherInfo, let cond = info.condition else { return nil }
        let type = KiaWeatherType.from(condition: cond.condition, icon: cond.icon) ?? .sunny
        let label = cond.condition.isEmpty ? type.rawValue : cond.condition
        self.init(
            city: info.city,
            conditionText: label,
            weatherType: type,
            icon: cond.icon,
            temp: cond.temp,
            humidity: cond.humidity,
            windDir: cond.windDir,
            windLevel: cond.windLevel,
            visibility: cond.vis,
            serverUpdateTime: cond.updatetime,
            fetchedAt: fetchedAt
        )
    }

    /// Matches Kia Android `WeatherProcess:175`: `hour < 6 || hour > 18` -> night.
    /// 18:59 is still daytime; 19:00 switches to nighttime.
    public static func isNight(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: date)
        return hour < 6 || hour > 18
    }

    public var formattedTemp: String? {
        guard let temp, !temp.isEmpty else { return nil }
        return temp.hasSuffix("°") ? temp : "\(temp)°"
    }
}
