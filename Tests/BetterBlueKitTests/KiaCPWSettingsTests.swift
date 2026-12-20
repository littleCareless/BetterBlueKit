import Foundation
import Testing
@testable import BetterBlueKit

struct KiaCPWSettingsTests {
    private let lock = "setting.usm.doorTrunk.autoLock"

    private func fixture(version: String) throws -> KiaCPWSettings {
        let keys = ["driverAssistance.SCCResponsiveness", "driverAssistance.drivingAssist.laneFollowingAssist",
                    "driverAssistance.forwardSafety", "driverAssistance.blindSpotSafety", "doorTrunk.walkAwayLock",
                    "doorTrunk.hornFeedback", "seatSteeringWheel"]
        var values = Dictionary(uniqueKeysWithValues: keys.map { ("setting.usm." + $0, 3) })
        for key in [lock, "setting.usm.doorTrunk.autoUnlock", "setting.usm.doorTrunk.smartTrunkTailgate",
                    KiaCPWSettings.mirrorUnlock, KiaCPWSettings.mirrorApproach] { values[key] = 1 }
        func entry(_ settings: [String: Int], time: String) throws -> [String: Any] {
            ["category": "00", "metaDataVersion": version, "savedTime": ["utc": time],
             "setupFile": try JSONEncoder().encode(settings).base64EncodedString()]
        }
        let menu = [lock: ["value": "2, 1", "valueTitleChinese": "开启, 关闭"]]
        return try KiaCPWSettings.make(profile: [
            "presentSetupList": [try entry(values, time: "20261103175553")],
            "changedSetupList": [try entry(["setting.usm.doorTrunk.autoUnlock": 2], time: "20261207064645")]
        ], metadata: ["metaDataFile": try JSONEncoder().encode(menu).base64EncodedString()])
    }

    @Test func nativeProfile() throws {
        let settings = try fixture(version: "1.0.0")
        #expect(settings.syncState == .pendingApply)
        #expect(settings.rows.filter(\.isNotApplicable).count == 7)
        #expect(settings.rows.filter { !$0.options.isEmpty }.count == 5)
        #expect(settings.rows.first { $0.key == lock }?.label == "行驶时")
        let payload = try settings.nativePayload(changes: [lock: "2"], profileIndex: 1)
        #expect(payload.count == 14)
        #expect(payload[lock] as? Int == 2)
        #expect(payload["setting.usm.doorTrunk.autoUnlock"] as? Int == 2)
        #expect(payload["setting.usm.seatSteeringWheel"] as? Int == 3)
        for key in [KiaCPWSettings.mirrorUnlock, "setting.usm.seatSteeringWheel"] {
            #expect(throws: KiaCPWSettings.Failure.self) {
                try settings.nativePayload(changes: [key: "0"], profileIndex: 1)
            }
        }
    }

    @Test func newerMenuRetainsOrder() throws {
        let settings = try fixture(version: "2.0.0")
        #expect(settings.rows.first { $0.key == lock }?.label == "关闭")
    }
}

extension KiaCPWSettingsTests {
    @Test func persistAcrossLaunchAndIsolate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let store = KiaPageCache(account: id, vehicle: "first", root: root)
        let date = Date(timeIntervalSince1970: 1234)
        let settings = try fixture(version: "1.0.0")
        #expect(store.save(settings, as: "cpw", date: date))
        let reopened = KiaPageCache(account: id, vehicle: "first", root: root)
        let saved = try #require(reopened.load("cpw", as: KiaCPWSettings.self))
        #expect(saved.date == date)
        #expect(saved.value.rows.count == settings.rows.count)
        #expect(saved.value.rows.first { $0.key == lock }?.label == "行驶时")
        #expect(saved.value.syncState == .pendingApply)
        #expect(saved.value.rows.first { $0.key == lock }?.options.count == 3)
        #expect(KiaPageCache(account: id, vehicle: "second", root: root).load("cpw", as: KiaCPWSettings.self) == nil)
        #expect(KiaPageCache(account: UUID(), vehicle: "first", root: root).load("cpw", as: KiaCPWSettings.self) == nil)
        let owner = KiaPageCache(account: id, root: root)
        #expect(owner.save(KiaUserProfile(nickName: "测试"), as: "identity"))
        #expect(owner.load("identity", as: KiaUserProfile.self)?.value.displayName == "测试")
        owner.removeAccount()
        #expect(reopened.load("cpw", as: KiaCPWSettings.self) == nil)
        #expect(owner.load("identity", as: KiaUserProfile.self) == nil)
    }

    @Test func legacyReadOnlyLabels() throws {
        let data = Data(#"{"capturedAt":"2026-12-11T15:40:23Z","profileVersion":"1.0.0","rows":[{"key":"setting.usm.doorTrunk.autoLock","code":"1"},{"key":"unrecognized","code":"1"}]}"#.utf8)
        let history = try #require(KiaCPWSettings.LocalHistory(data: data))
        #expect(history.rows.count == 1)
        #expect(history.rows.first?.value == "行驶时")
        #expect(KiaCPWSettings.LocalHistory(data: Data()) == nil)
    }
}
