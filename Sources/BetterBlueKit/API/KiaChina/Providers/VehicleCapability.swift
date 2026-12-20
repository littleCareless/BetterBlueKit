//
//  VehicleCapability.swift
//  BetterBlueKit
//
//  统一车辆能力层（四态）。
//
//  设计要点：
//  1. 原始响应（Raw）与业务能力（Semantic）分离：Raw 只存字典，永不直接驱动 UI
//  2. 四态：supported / unsupported / unavailable / unknown
//  3. unknown 绝不当作 unsupported 使用
//  4. 按 vehicleId 隔离缓存
//  5. 能力接口失败不得影响已 VERIFIED 的车控
//

import Foundation

// MARK: - 四态

public enum CapabilityState: Equatable, Sendable {
    /// 本车支持且当前可用
    case supported
    /// 明确不支持（硬件/配置/区域）
    case unsupported(UnsupportedReason)
    /// 支持但当前不可用（服务未开通、权限不足、协议未验证、临时失败）
    case unavailable(UnavailableReason)
    /// 未验证——**不得渲染为"不支持"**
    case unknown

    public var isSupported: Bool { if case .supported = self { return true }; return false }
    public var isUnknown: Bool { if case .unknown = self { return true }; return false }
}

public enum UnsupportedReason: String, Sendable {
    case vehicleHardware     // 本车无该硬件（数字钥匙/充电口盖/电池预热）
    case modelVariant        // 车型配置差异（PSD 滑门/前备箱）
    case region              // 区域未开放
}

public enum UnavailableReason: String, Sendable {
    case serviceNotActivated // 服务未开通/过期
    case accountPermission   // 账号权限不足
    case notVerified         // 协议未验证，禁止开放操作
    case temporaryFailure    // 接口临时失败
}

// MARK: - 能力键（对应官方 64 个开关 + 派生）

public enum VehicleCapabilityKey: String, CaseIterable, Sendable {
    // RemoteServiceOption（28）
    case remoteDoor, remoteClimate, remoteHorn, remoteLight, remoteWindow
    case remoteTrunk, remoteFrontTrunk, remoteSunroof, remoteIGN, remotePreIGN
    case remotePSD, remoteCharging, remoteAirControl, remoteVentilationMode
    case remoteLightControl, digitalKey2, digitalKey2Option, newBleKey
    case centerUserProfile, valetMode, airPurifier, batteryPreconditioning
    case chargePortDoor, cms, easyPowerOff, evPowerType, finalDestinationNoti, fineDust
    // TmuInfoG2（派生）
    case sunroofHardware, svm360, bleFunc, fobKey
    case windowSafetyOption, windowSafetyOption2
    // SeatHeaterVentOption（4）
    case seatHeatDrv, seatHeatAst, seatHeatRl, seatHeatRr
}

// MARK: - 原始响应（只存，不解释）

public struct RawCapabilitySnapshot {
    public let vehicleId: String
    public let fetchedAt: Date
    public let source: Source
    /// 原始字典，保持服务端字段名不变
    public let raw: [String: Any]

    public enum Source: String { case status, tmuFeature, cpwProfile }

    public init(vehicleId: String, fetchedAt: Date = Date(),
                source: Source, raw: [String: Any]) {
        self.vehicleId = vehicleId; self.fetchedAt = fetchedAt
        self.source = source; self.raw = raw
    }
}

// MARK: - 业务能力（UI 只读这一层）

public struct VehicleCapability {
    public let vehicleId: String
    public let fetchedAt: Date
    public let states: [VehicleCapabilityKey: CapabilityState]
    /// 该车的原始快照（用于诊断/回溯，UI 不使用）
    public let raw: RawCapabilitySnapshot?

    public func state(_ key: VehicleCapabilityKey) -> CapabilityState {
        states[key] ?? .unknown
    }

    /// 全部 unknown 的空能力（接口失败时的安全回退）
    public static func unknownAll(vehicleId: String, reason: UnavailableReason? = nil) -> VehicleCapability {
        var m: [VehicleCapabilityKey: CapabilityState] = [:]
        for k in VehicleCapabilityKey.allCases {
            m[k] = reason.map { .unavailable($0) } ?? .unknown
        }
        return VehicleCapability(vehicleId: vehicleId, fetchedAt: Date(), states: m, raw: nil)
    }
}

// MARK: - 解析（raw → semantic，纯函数）

public enum CapabilityParser {

    /// 从 `/g2/tmu/feature` 或 status 的 remoteServiceOption 解析
    public static func parse(vehicleId: String, raw: [String: Any],
                             source: RawCapabilitySnapshot.Source) -> VehicleCapability {
        let options = findOptions(in: raw)
        var states: [VehicleCapabilityKey: CapabilityState] = [:]

        for key in VehicleCapabilityKey.allCases {
            guard let field = fieldName(for: key) else { continue }
            if let v = intValue(options, field) {
                states[key] = v == 1 ? .supported : .unsupported(.modelVariant)
            } else if let v = intValue(raw, field) {
                states[key] = v == 1 ? .supported : .unsupported(.modelVariant)
            } else {
                states[key] = .unknown
            }
        }

        // 燃油车确定性判定（不受接口影响）
        states[.remoteCharging] = .unsupported(.vehicleHardware)
        states[.chargePortDoor] = .unsupported(.vehicleHardware)
        states[.batteryPreconditioning] = .unsupported(.vehicleHardware)
        states[.evPowerType] = .unsupported(.vehicleHardware)

        return VehicleCapability(vehicleId: vehicleId, fetchedAt: Date(),
                                 states: states,
                                 raw: RawCapabilitySnapshot(vehicleId: vehicleId,
                                                            source: source, raw: raw))
    }

    /// 官方字段名映射
    static func fieldName(for key: VehicleCapabilityKey) -> String? {
        switch key {
        case .remoteDoor: return "remoteDoor"
        case .remoteClimate: return "remoteClimate"
        case .remoteHorn: return "remoteHorn"
        case .remoteLight: return "remoteLight"
        case .remoteWindow: return "remoteWindow"
        case .remoteTrunk: return "remoteTrunk"
        case .remoteFrontTrunk: return "remoteFrontTrunk"
        case .remoteSunroof: return "remoteSunroof"
        case .remoteIGN: return "remoteIGN"
        case .remotePreIGN: return "remotePreIGN"
        case .remotePSD: return "remotePSD"
        case .remoteCharging: return "remoteCharging"
        case .remoteAirControl: return "remoteAirControlOption"
        case .remoteVentilationMode: return "remoteVentilationMode"
        case .remoteLightControl: return "remoteLightControlOption"
        case .digitalKey2: return "digitalKey2"
        case .digitalKey2Option: return "digitalKey2Option"
        case .newBleKey: return "newBleKeyOption"
        case .centerUserProfile: return "centerUserProfileOption"
        case .valetMode: return "valetModeOption"
        case .airPurifier: return "airPurifierOption"
        case .batteryPreconditioning: return "batteryPreconditioningOption"
        case .chargePortDoor: return "chargePortDoorOption"
        case .cms: return "cmsOption"
        case .easyPowerOff: return "easyPowerOffOption"
        case .evPowerType: return "evPowerType"
        case .finalDestinationNoti: return "finalDestinationNoti"
        case .fineDust: return "fineDustOption"
        case .sunroofHardware: return "sunroof"
        case .svm360: return "svm"
        case .bleFunc: return "bleFunc"
        case .fobKey: return "fobKey"
        case .windowSafetyOption: return "windowSafetyOption"
        case .windowSafetyOption2: return "windowSafetyOption2"
        case .seatHeatDrv: return "drvSeatHeatOption"
        case .seatHeatAst: return "astSeatHeatOption"
        case .seatHeatRl: return "rlSeatHeatOption"
        case .seatHeatRr: return "rrSeatHeatOption"
        }
    }

    /// 在多层嵌套里找 remoteServiceOption / userProfileOption / seatHeaterVentOption
    static func findOptions(in dict: [String: Any]) -> [String: Any] {
        var merged: [String: Any] = [:]
        let wanted: Set<String> = ["remoteServiceOption", "userProfileOption",
                                   "seatHeaterVentOption", "tmuInfo", "tmuInfoG2"]
        func walk(_ v: Any, depth: Int) {
            guard depth < 8 else { return }
            if let d = v as? [String: Any] {
                for (k, sub) in d {
                    if wanted.contains(k), let inner = sub as? [String: Any] {
                        for (ik, iv) in inner where merged[ik] == nil { merged[ik] = iv }
                    }
                    walk(sub, depth: depth + 1)
                }
            } else if let a = v as? [Any] {
                for e in a { walk(e, depth: depth + 1) }
            }
        }
        walk(dict, depth: 0)
        return merged
    }

    static func intValue(_ dict: [String: Any], _ key: String) -> Int? {
        if let n = dict[key] as? NSNumber { return n.intValue }
        if let s = dict[key] as? String { return Int(s) }
        if let b = dict[key] as? Bool { return b ? 1 : 0 }
        return nil
    }
}

// MARK: - Provider（按 vehicleId 隔离缓存 + 失败隔离）

@MainActor
public final class VehicleCapabilityProvider: ObservableObject {

    @Published public private(set) var capabilities: [String: VehicleCapability] = [:]

    /// 缓存 TTL
    public var ttl: TimeInterval = 600

    public init() {}

    public func capability(for vehicleId: String) -> VehicleCapability {
        capabilities[vehicleId] ?? .unknownAll(vehicleId: vehicleId)
    }

    /// 是否已有真实数据（非全 unknown）
    public func hasRealData(for vehicleId: String) -> Bool {
        guard let c = capabilities[vehicleId] else { return false }
        return c.states.values.contains { !$0.isUnknown }
    }

    /// 写入来自 status 的原始响应
    public func ingestStatus(vehicleId: String, raw: [String: Any]) {
        capabilities[vehicleId] = CapabilityParser.parse(
            vehicleId: vehicleId, raw: raw, source: .status)
    }

    /// 写入来自 /g2/tmu/feature 的原始响应
    public func ingestTmuFeature(vehicleId: String, raw: [String: Any]) {
        let parsed = CapabilityParser.parse(vehicleId: vehicleId, raw: raw, source: .tmuFeature)
        if let existing = capabilities[vehicleId], hasRealData(for: vehicleId) {
            // 合并：已有确定值优先（status 优先），本响应只补 unknown 的键
            var merged = existing.states
            for (k, v) in parsed.states where merged[k]?.isUnknown ?? true {
                merged[k] = v
            }
            capabilities[vehicleId] = VehicleCapability(
                vehicleId: vehicleId, fetchedAt: Date(), states: merged, raw: parsed.raw)
        } else {
            capabilities[vehicleId] = parsed
        }
    }

    /// 接口失败：**不清空已有确定值**，只把仍未确定的键标为临时失败
    public func markFailure(vehicleId: String) {
        guard let existing = capabilities[vehicleId] else {
            capabilities[vehicleId] = .unknownAll(vehicleId: vehicleId, reason: .temporaryFailure)
            return
        }
        var m = existing.states
        let unknownKeys = m.filter { $0.value.isUnknown }.map(\.key)
        for k in unknownKeys {
            m[k] = .unavailable(.temporaryFailure)
        }
        capabilities[vehicleId] = VehicleCapability(
            vehicleId: vehicleId, fetchedAt: existing.fetchedAt, states: m, raw: existing.raw)
    }

    /// 协议是否已验证（写操作前置条件）
    /// 仅这些写能力有实测记录，其余一律 notVerified
    public static let verifiedWriteCapabilities: Set<VehicleCapabilityKey> = [
        .remoteDoor, .remoteClimate, .remoteHorn, .remoteLight,
        .remoteWindow, .remoteTrunk, .remoteIGN
    ]

    /// 是否允许对某能力发起写操作
    public func canWrite(_ key: VehicleCapabilityKey, vehicleId: String) -> Bool {
        guard Self.verifiedWriteCapabilities.contains(key) else { return false }
        return capability(for: vehicleId).state(key).isSupported
    }
}
