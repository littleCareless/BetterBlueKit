import Foundation

public struct KiaCPWSettings: Codable, Sendable {
    public struct Row: Identifiable, Codable, Sendable {
        public var id: String { key }
        public let key: String
        public let title: String
        public let rawValue: String
        public let label: String?
        public let options: [Option]
        public let matchesDefinition: Bool
        public let pending: Bool
        /// The profile's invalid sentinel only applies when the menu has no explicit meaning for code 3.
        public var isNotApplicable: Bool { rawValue == "3" && label == nil }

        public struct Option: Codable, Sendable {
            public let code: String
            public let title: String?
        }
    }

    public enum Failure: LocalizedError, Sendable {
        case invalidVehicle, invalidResponse, missingProfile, staleSettings, invalidSelection, unconfirmedSave, rejectedSave, http(Int)

        public var errorDescription: String? {
            switch self {
            case .invalidVehicle: "车辆 ID 不可用"
            case .invalidResponse: "服务返回的车辆设定格式不正确"
            case .missingProfile: "本车没有已保存的车辆设定档案"
            case .staleSettings: "云端设定已更新，请刷新后重新选择"
            case .invalidSelection: "选项与当前菜单不符，请刷新后再试"
            case .unconfirmedSave: "未能确认保存结果，请刷新查看云端状态"
            case .rejectedSave: "云端未保留所选设定"
            case .http(let status): "车辆设定请求失败（HTTP \(status)）"
            }
        }
    }

    public enum SyncState: String, Codable, Sendable {
        case synced, pendingApply, neverApplied
    }

    public let syncState: SyncState
    public let profileVersion: String?
    public let metadataVersion: String?
    public let metadataUnavailable: Bool
    public let rows: [Row]
    public var usesNativeProfile: Bool { profileVersion == "1.0.0" }
    public static let mirrorUnlock = "setting.usm.welcomeMirrorLight.enableonDoorUnlock"
    public static let mirrorApproach = "setting.usm.welcomeMirrorLight.enableonDriverApproach"

    private static let nativeChoices: [String: [String]] = [
        "setting.usm.doorTrunk.autoLock": ["关闭", "行驶时", "R/N/D 档时"],
        "setting.usm.doorTrunk.autoUnlock": ["关闭", "关闭电源", "P 档时"],
        "setting.usm.doorTrunk.smartTrunkTailgate": ["关闭", "开启"],
        mirrorUnlock: ["关闭", "开启"], mirrorApproach: ["关闭", "开启"]
    ]

    func nativePayload(changes: [String: String], profileIndex: Int) throws -> [String: Any] {
        guard usesNativeProfile, Set(rows.map(\.key)) == Set(Self.fallbackTitles.keys) else {
            throw Failure.missingProfile
        }
        var payload: [String: Any] = ["profileIndex": profileIndex, "unixTimeStamp": 0]
        for row in rows {
            guard let value = Int(row.rawValue), (0...3).contains(value) else { throw Failure.invalidResponse }
            payload[row.key] = value
        }
        for (key, code) in changes {
            guard let row = rows.first(where: { $0.key == key }), row.label != nil,
                  row.options.contains(where: { $0.code == code }), let value = Int(code) else {
                throw Failure.invalidSelection
            }
            payload[key] = value
        }
        if payload[Self.mirrorApproach] as? Int == 1, payload[Self.mirrorUnlock] as? Int != 1,
           changes[Self.mirrorApproach] != nil || changes[Self.mirrorUnlock] != nil {
            throw Failure.invalidSelection
        }
        return payload
    }

    static func make(profile: [String: Any], metadata: [String: Any]?) throws -> Self {
        let present = categoryEntry("presentSetupList", in: profile)
        guard let present else { throw Failure.missingProfile }
        let applied = try settings(from: present)
        let pending = categoryEntry("changedSetupList", in: profile)
        let presentTime = savedTime(present)
        let changedTime = pending.flatMap(savedTime)
        let syncState: SyncState
        if let changedTime, let presentTime {
            syncState = changedTime > presentTime ? .pendingApply : .synced
        } else if changedTime != nil {
            syncState = .pendingApply
        } else {
            syncState = presentTime != nil ? .synced : .neverApplied
        }
        let changes = try syncState == .pendingApply ? (pending.map(settings(from:)) ?? [:]) : [:]
        let effective = applied.merging(changes) { _, pending in pending }

        let definitions: [String: Any]?
        if let encoded = metadata?["metaDataFile"] as? String, let data = Data(base64Encoded: encoded) {
            definitions = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        } else {
            definitions = nil
        }

        let version = text(present["metaDataVersion"])
        if version == "1.0.0", syncState == .pendingApply, let pending,
           text(pending["metaDataVersion"]) != version { throw Failure.staleSettings }
        let rows = effective.keys.sorted().compactMap { key -> Row? in
            guard let value = effective[key] else { return nil }
            if version == "1.0.0" {
                let options = (nativeChoices[key] ?? []).enumerated().map {
                    Row.Option(code: String($0.offset), title: $0.element)
                }
                let label = options.first { $0.code == value }?.title
                return Row(key: key, title: fallbackTitles[key] ?? key, rawValue: value, label: label,
                           options: label == nil ? [] : options, matchesDefinition: !options.isEmpty,
                           pending: changes[key] != nil && applied[key] != value)
            }
            let definition = findDefinition(for: key, in: definitions)
            let codes = csv(definition?["value"])
            let localized = ["valueTitleChinese", "valueTitleUsEnglish", "valueTitleKorean"]
                .map { csv(definition?[$0]) }
                .filter { $0.count == codes.count }
            let options: [Row.Option] = codes.enumerated().compactMap { index, code in
                guard !code.isEmpty else { return nil }
                let title = localized.lazy.map { $0[index] }.first { !$0.isEmpty }
                return Row.Option(code: code, title: title)
            }
            let labels = options.filter { $0.code == value }
            let label = labels.count == 1 ? labels.first?.title : nil
            let title = ["menuTitleChinese", "menuTitleUsEnglish", "menuTitleKorean"]
                .compactMap { text(definition?[$0]) }.first ?? fallbackTitles[key] ?? key
            return Row(key: key, title: title, rawValue: value, label: label, options: options,
                       matchesDefinition: definition != nil, pending: changes[key] != nil && applied[key] != value)
        }
        return Self(syncState: syncState, profileVersion: text(present["metaDataVersion"]),
                    metadataVersion: text(metadata?["metaDataVersion"]),
                    metadataUnavailable: definitions == nil, rows: rows)
    }

    private static func savedTime(_ entry: [String: Any]) -> String? {
        guard let utc = (entry["savedTime"] as? [String: Any])?["utc"] as? String,
              utc.range(of: #"^[0-9]{14}$"#, options: .regularExpression) != nil,
              utc != "00000000000000" else { return nil }
        return utc
    }

    private static func findDefinition(for key: String, in definitions: [String: Any]?) -> [String: Any]? {
        if let exact = definitions?[key] as? [String: Any] { return exact }
        // The K5 profile and the latest menu use different casing for USM0355.
        guard key == "setting.usm.doorTrunk.hornFeedback",
              let alias = definitions?["setting.usm.doorTrunk.HornFeedback"] as? [String: Any],
              alias["keyNo"] as? String == "USM0355" else { return nil }
        return alias
    }

    static func categoryEntry(_ key: String, in profile: [String: Any]) -> [String: Any]? {
        (profile[key] as? [[String: Any]])?.first { $0["category"] as? String == "00" }
    }

    static func rawSettings(from entry: [String: Any]) throws -> [String: Any] {
        guard let encoded = entry["setupFile"] as? String, let data = Data(base64Encoded: encoded),
              let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Failure.invalidResponse
        }
        return raw
    }

    private static func settings(from entry: [String: Any]) throws -> [String: String] {
        try rawSettings(from: entry).filter { $0.key.hasPrefix("setting.") }.compactMapValues(text)
    }

    private static func text(_ value: Any?) -> String? {
        let value = (value as? String) ?? (value as? NSNumber)?.stringValue
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    private static func csv(_ value: Any?) -> [String] {
        (value as? String)?.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? []
    }

    private static let fallbackTitles: [String: String] = [
        "setting.usm.doorTrunk.autoLock": "车门自动落锁",
        "setting.usm.doorTrunk.autoUnlock": "车门自动解锁",
        "setting.usm.doorTrunk.smartTrunkTailgate": "智能行李箱",
        "setting.usm.doorTrunk.walkAwayLock": "离车自动落锁",
        "setting.usm.doorTrunk.hornFeedback": "喇叭反馈",
        "setting.usm.seatSteeringWheel": "座椅及方向盘便利进出",
        mirrorUnlock: "车门解锁时启用",
        mirrorApproach: "驾驶员靠近时启用",
        "setting.usm.driverAssistance.SCCResponsiveness": "智能巡航响应",
        "setting.usm.driverAssistance.forwardSafety": "前方安全",
        "setting.usm.driverAssistance.blindSpotSafety": "盲区安全",
        "setting.usm.driverAssistance.drivingAssist.laneFollowingAssist": "车道跟随"
    ]
}

extension KiaCPWSettings {
    /// Old diagnostic exports have no owner or registration. Never use them as a write baseline.
    public struct LocalHistory: Sendable {
        public let date: Date
        public let rows: [(title: String, value: String)]

        public init?(data: Data) {
            struct Report: Decodable {
                struct Record: Decodable { let key: String; let code: String }
                let capturedAt: String
                let profileVersion: String
                let rows: [Record]
            }
            guard let report = try? JSONDecoder().decode(Report.self, from: data),
                  report.profileVersion == "1.0.0",
                  let timestamp = ISO8601DateFormatter().date(from: report.capturedAt) else { return nil }
            date = timestamp
            rows = report.rows.compactMap { entry in
                guard let title = fallbackTitles[entry.key], let code = Int(entry.code) else { return nil }
                if let names = nativeChoices[entry.key], names.indices.contains(code) { return (title, names[code]) }
                return code == 3 ? (title, "本车不适用") : nil
            }
            if rows.isEmpty { return nil }
        }
    }
}
