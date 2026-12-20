//
//  VehicleCommands.swift
//  BetterBlueKit
//
//  Vehicle command definitions and climate options
//

import Foundation

// MARK: - Vehicle Commands

public enum VehicleCommand: Sendable {
    case lock, unlock, startClimate(ClimateOptions)
    case stopClimate, startCharge, stopCharge
    case setTargetSOC(acLevel: Int, dcLevel: Int)
    /// Set when the vehicle's off-peak charging starts and stops.
    /// Everything else in its schedule (off-peak preference, departure
    /// times) stays as it is. Only clients declaring `.chargingSchedule`
    /// support it.
    case setChargingSchedule(ChargingSchedule.OffPeakWindow)

    // MARK: 中国区独有控车能力
    /// 闪灯 + 鸣笛（寻车）
    case hornAndLights
    /// 闪灯（双闪）
    case flashLights
    /// 车窗打开
    case openWindows
    /// 车窗关闭
    case closeWindows
    /// 解锁后备箱
    case unlockTrunk
}

public struct ClimateOptions: Codable, Equatable, Sendable {
    public enum KiaExtreme: String, Codable, Sendable { case low, high }
    public var kiaExtreme: KiaExtreme?
    public var climate: Bool = true
    public var temperature: Temperature = .init(units: 1, value: "72")
    public var defrost: Bool = false
    public var duration: Int = 10
    public var frontLeftSeat: Int = 0, frontRightSeat: Int = 0
    public var rearLeftSeat: Int = 0, rearRightSeat: Int = 0
    public var steeringWheel: Int = 0

    // New fields added in v1.0.7-1.0.8 - made optional for backward compatibility
    public var frontLeftVentilation: Bool? = false
    public var frontRightVentilation: Bool? = false
    public var rearLeftVentilation: Bool? = false
    public var rearRightVentilation: Bool? = false
    public var rearDefrost: Bool? = false

    public init() {}

    /// Create a fresh `ClimateOptions` with the temperature defaulted
    /// to the comfortable midpoint of the HVAC range in the caller's
    /// preferred unit — 72°F or 22°C. Use this when creating a new
    /// preset so the user doesn't see a converted (and often
    /// off-grid) starting value.
    public init(preferredUnits: Temperature.Units) {
        self.init()
        switch preferredUnits {
        case .fahrenheit:
            self.temperature = Temperature(value: 72, units: .fahrenheit)
        case .celsius:
            self.temperature = Temperature(value: 22, units: .celsius)
        }
    }

    // Safe getters and setters with default values
    public var frontLeftVentilationEnabled: Bool {
        get { frontLeftVentilation ?? false }
        set { frontLeftVentilation = newValue }
    }
    public var frontRightVentilationEnabled: Bool {
        get { frontRightVentilation ?? false }
        set { frontRightVentilation = newValue }
    }
    public var rearLeftVentilationEnabled: Bool {
        get { rearLeftVentilation ?? false }
        set { rearLeftVentilation = newValue }
    }
    public var rearRightVentilationEnabled: Bool {
        get { rearRightVentilation ?? false }
        set { rearRightVentilation = newValue }
    }
    public var rearDefrostEnabled: Bool {
        get { rearDefrost ?? false }
        set { rearDefrost = newValue }
    }

    public var heatValue: Int {
        if !rearDefrostEnabled && steeringWheel == 0 {
            return 0
        } else if rearDefrostEnabled && steeringWheel != 0 {
            return 4
        } else if rearDefrostEnabled {
            return 2
        } else if steeringWheel != 0 {
            return 3
        }
        return 0
    }

    public func getSeatHeaterVentInfo() -> [String: Int] {
        return ["drvSeatHeatState":
                    convertSeatSetting(self.frontLeftSeat, self.frontLeftVentilationEnabled),
                  "astSeatHeatState":
                    convertSeatSetting(self.frontRightSeat, self.frontRightVentilationEnabled),
                  "rlSeatHeatState":
                    convertSeatSetting(self.rearLeftSeat, self.rearLeftVentilationEnabled),
                  "rrSeatHeatState":
                    convertSeatSetting(self.rearRightSeat, self.rearRightVentilationEnabled)]
    }
}

// Taken from the Scriptable project
// Maps the internal ClimateOptions to the values Hyundai/Kia expect
// https://github.com/andyfase/egmp-bluelink-scriptable/blob/e86ccf383944c88a0c17228a6ddd75e34e9c4dac/src/config.ts#L29
func convertSeatSetting(_ value: Int, _ cooling: Bool) -> Int {
    if value == 0 {
        return 0
    }
    // For cooling, 1 -> 3, 2 -> 4, 3 -> 5
    // For warm, 1 -> 6, 2 -> 7, 3 -> 8
    if cooling {
        return value + 2
    } else {
        return value + 5
    }

}

/// A scene is one engine command. Creating or selecting one never sends it.
public enum KiaClimateScene: String, CaseIterable, Sendable {
    case cool = "急速降温", comfort = "舒适预冷", heat = "急速升温", frost = "冰雪除霜"

    public var symbol: String {
        switch self {
        case .cool: "snowflake"
        case .comfort: "wind"
        case .heat: "flame.fill"
        case .frost: "windshield.front.and.heat.waves"
        }
    }

    public func options(rearHeating: Bool = false) -> ClimateOptions {
        var value = ClimateOptions(preferredUnits: .celsius)
        value.duration = self == .comfort ? 5 : 10
        switch self {
        case .cool: value.kiaExtreme = .low
        case .comfort: break
        case .heat, .frost: value.kiaExtreme = .high
        }
        value.defrost = self == .frost
        value.rearDefrostEnabled = value.defrost && rearHeating
        return value
    }
}

extension ClimateOptions {
    public var kiaSceneLevel: KiaEngineReservation.TemperatureLevel {
        if let kiaExtreme { return kiaExtreme == .low ? .low : .high }
        let value = temperature.units.convert(temperature.value, to: .celsius).rounded()
        return .celsius(Int(min(26, max(18, value))))
    }

    public var kiaSceneSummary: String {
        guard climate else { return "仅启动发动机 · \(duration) 分钟" }
        let target = switch kiaExtreme {
        case .low: "最低温度"
        case .high: "最高温度"
        case nil: kiaSceneLevel.displayText
        }
        var items = [target, "\(duration) 分钟"]
        if defrost { items.append("前挡除霜") }
        if rearDefrostEnabled { items.append("后挡加热") }
        return items.joined(separator: " · ")
    }
}
