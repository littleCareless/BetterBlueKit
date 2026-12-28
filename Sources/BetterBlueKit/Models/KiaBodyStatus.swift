import Foundation

/// Positions from a single door or window group. Window codes 1...3 mean
/// "not closed", without implying a particular percentage of travel.
public struct KiaOpeningPositions: Codable, Hashable, Sendable {
    public let frontLeftCode: Int?
    public let frontRightCode: Int?
    public let backLeftCode: Int?
    public let backRightCode: Int?

    public var frontLeft: Bool? { frontLeftCode.map { $0 > 0 } }
    public var frontRight: Bool? { frontRightCode.map { $0 > 0 } }
    public var backLeft: Bool? { backLeftCode.map { $0 > 0 } }
    public var backRight: Bool? { backRightCode.map { $0 > 0 } }

    public var hasReading: Bool {
        frontLeft != nil || frontRight != nil || backLeft != nil || backRight != nil
    }
    public var isComplete: Bool {
        frontLeft != nil && frontRight != nil && backLeft != nil && backRight != nil
    }
    public var anyOpen: Bool? {
        if frontLeft == true || frontRight == true || backLeft == true || backRight == true { return true }
        return isComplete ? false : nil
    }

    /// Compatibility projection for complete Boolean snapshots saved before
    /// the China decoder retained individual positions and their raw codes.
    public init(frontLeft: Bool, frontRight: Bool, backLeft: Bool, backRight: Bool) {
        frontLeftCode = frontLeft ? 1 : 0
        frontRightCode = frontRight ? 1 : 0
        backLeftCode = backLeft ? 1 : 0
        backRightCode = backRight ? 1 : 0
    }

    fileprivate init(_ group: KiaJSONValue?, levels: Bool = false) {
        let values = group?.objectValue
        func code(_ key: String) -> Int? {
            guard let value = values?[key] else { return nil }
            if levels { return value.exactCode(in: 0...3, allowString: true) }
            return value.binaryFlag.map { $0 ? 1 : 0 }
        }
        frontLeftCode = code("frontLeft")
        frontRightCode = code("frontRight")
        backLeftCode = code("backLeft")
        backRightCode = code("backRight")
    }

    var completeDoors: VehicleStatus.DoorStatus? {
        guard let frontLeft, let frontRight, let backLeft, let backRight else { return nil }
        return .init(frontLeft: frontLeft, frontRight: frontRight, backLeft: backLeft, backRight: backRight)
    }

    var completeWindows: VehicleStatus.WindowStatus? {
        guard let frontLeft, let frontRight, let backLeft, let backRight else { return nil }
        return .init(frontLeft: frontLeft, frontRight: frontRight, backLeft: backLeft, backRight: backRight)
    }
}

/// A snapshot of this report only. Never fill gaps from a preceding report.
public struct KiaBodyStatus: Codable, Hashable, Sendable {
    public enum WindowSource: String, Codable, Hashable, Sendable {
        case windowOpen, windowOpen2
    }

    /// Vehicle report time only. A missing timestamp is not the local fetch time.
    public let reportedAt: Date?
    public let doors: KiaOpeningPositions
    public let windows: KiaOpeningPositions
    public let windowSource: WindowSource?
    public let lockStatus: VehicleStatus.LockStatus
    public let trunkOpen: Bool?
    public let hoodOpen: Bool?
    public let sunroofOpen: Bool?

    init(_ fields: KiaVehicleReading.Fields, reportedAt: Date?) {
        self.reportedAt = reportedAt
        doors = .init(fields["doorOpen"])
        // Even a null, empty or malformed new group supersedes the entire old group.
        if let levels = fields["windowOpen2"] {
            windowSource = .windowOpen2
            windows = .init(levels, levels: true)
        } else {
            windowSource = fields["windowOpen"] == nil ? nil : .windowOpen
            windows = .init(fields["windowOpen"])
        }
        lockStatus = .init(locked: fields["doorLock"]?.statusSwitch)
        trunkOpen = fields["trunkOpen"]?.binaryFlag
        hoodOpen = fields["hoodOpen"]?.binaryFlag
        sunroofOpen = fields["sunroofOpen"]?.binaryFlag
    }
}

/// The typed status and the archive rows share these decoded values.
struct KiaCabinReport {
    let body: KiaBodyStatus
    let airControlOn: Bool?
    let setPoint: Temperature?
    let temperatureUnit: Temperature.Units?

    init(_ fields: KiaVehicleReading.Fields, reportedAt: Date? = nil) {
        body = KiaBodyStatus(fields, reportedAt: reportedAt)
        airControlOn = fields["airCtrlOn"]?.statusSwitch
        let air = fields["airTemp"]?.objectValue
        if let unit = air?["unit"]?.exactCode(in: 0...1, allowString: true) {
            let units = Temperature.Units(unit)
            temperatureUnit = units
            setPoint = KiaChinaAPIClient.decodeAirTemp(air?["value"]?.stringValue, unit: unit)
                .map { Temperature(value: $0, units: units) }
        } else {
            temperatureUnit = nil
            setPoint = nil
        }
    }
}

private extension KiaJSONValue {
    // The general intValue accessor truncates fractions. Here a partial code
    // must never turn into a valid position or temperature unit.
    func exactCode(in range: ClosedRange<Int>, allowString: Bool = false) -> Int? {
        let code: Int?
        switch self {
        case .integer(let value): code = value
        case .number(let value): code = Int(exactly: value)
        case .string(let value) where allowString && value.utf8.count == 1: code = Int(value)
        default: return nil
        }
        guard let code, range.contains(code) else { return nil }
        return code
    }

    var binaryFlag: Bool? {
        if case .bool(let value) = self { return value }
        return exactCode(in: 0...1).map { $0 == 1 }
    }

    // Only doorLock and airCtrlOn also accept these string representations.
    var statusSwitch: Bool? {
        if case .string(let value) = self {
            switch value.lowercased() {
            case "1", "true": return true
            case "0", "false": return false
            default: return nil
            }
        }
        return binaryFlag
    }
}
