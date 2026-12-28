import Foundation
import Testing
@testable import BetterBlueKit

struct KiaCabinTests {
    @Test func features() throws {
        func parse(_ option: [String: Any]) throws -> [KiaCabinFeature] {
            try VehicleProfile(response: ["resMsg": ["vinInfo": [["option": option]]]]).cabinFeatures
        }
        #expect(try parse([:]).isEmpty)
        #expect(try parse(["heatingSteeringWheel": "0", "heatingSideMirror": "0",
                           "heatingRearWindow": "0", "seatHeaterVent": ["drvSeatHeat": "0",
                           "astSeatHeat": "0", "rlSeatHeat": "0", "rrSeatHeat": "0"]]).isEmpty)
        #expect(try parse(["heatingSteeringWheel": true, "heatingSideMirror": 1,
                           "seatHeaterVent": ["astSeatHeat": "2", "rlSeatHeat": "1"]])
                == [.steering, .mirrors, .passenger, .rearLeft])
        #expect(try parse(["heating1": "1", "heatingRearWindow": "0",
                           "heatingSteeringWheel": "0", "heatingSideMirror": "0"])
                == [.rearWindow])
    }

    @Test @MainActor func windowsAndSunroof() throws {
        let status = try KiaChinaAPIClient.parseVehicleStatus([
            "windowOpen": ["frontLeft": 1, "frontRight": 0, "backLeft": 0, "backRight": 1],
            "sunroofOpen": true
        ], vin: "TEST")
        #expect(status.windowOpen == .init(frontLeft: true, frontRight: false, backLeft: false, backRight: true))
        #expect(status.cabinStatus?.windowsOpen == true)
        #expect(status.sunroofOpen == true)

        let levelStatus = try KiaChinaAPIClient.parseVehicleStatus([
            "windowOpen2": ["frontLeft": 0, "frontRight": 2, "backLeft": 0, "backRight": 0],
            "sunroofOpen": false
        ], vin: "TEST")
        #expect(levelStatus.windowOpen == .init(frontLeft: false, frontRight: true, backLeft: false, backRight: false))
        #expect(levelStatus.sunroofOpen == false)
    }

    @Test @MainActor func newestWindowGroupWinsAsAWhole() throws {
        let old = ["frontLeft": 1, "frontRight": 0, "backLeft": 0, "backRight": 0]
        let payload: [String: Any] = [
            "latestUpdateTime": "20261227090520",
            "status": ["windowOpen": old, "windowOpen2": ["frontRight": 2]]
        ]
        let status = try KiaChinaAPIClient.parseVehicleStatus(payload, vin: "TEST")
        let cabin = try #require(status.cabinStatus)
        let body = try #require(cabin.kiaBody)
        #expect(body.reportedAt != nil)
        #expect(body.reportedAt == status.syncDate)
        #expect(body.windowSource == .windowOpen2)
        #expect(body.windows.frontLeft == nil)
        #expect(body.windows.frontRight == true)
        #expect(body.windows.frontRightCode == 2)
        #expect(body.windows.backLeft == nil)
        #expect(body.windows.backRight == nil)
        #expect(body.windows.anyOpen == true)
        #expect(cabin.windowsOpen == true)
        #expect(!body.windows.isComplete)
        #expect(status.windowOpen == nil)
        let rows = KiaVehicleReading.statusPayload(payload)
        #expect(cabin.kiaReadings == rows)
        #expect(rows.filter { $0.warningIcon != nil }.map(\.title) == ["右前车窗"])
        #expect(rows.first { $0.title == "车窗" }?.value == "右前未关")

        let closed = ["frontLeft": 0, "frontRight": 0, "backLeft": 0, "backRight": 0]
        let all = try KiaChinaAPIClient.parseVehicleStatus(["windowOpen": old, "windowOpen2": closed], vin: "TEST")
        #expect(all.windowOpen?.anyOpen == false)
        #expect(all.cabinStatus?.windowsOpen == false)
        #expect(all.cabinStatus?.kiaReadings?.map(\.value) == ["全部关闭"])
    }

    @Test @MainActor func loneClosedPositionsSurviveWithoutClaimingAllClosed() throws {
        for group in ["doorOpen", "windowOpen", "windowOpen2"] {
            let status = try KiaChinaAPIClient.parseVehicleStatus([group: ["backLeft": 0]], vin: "TEST")
            let body = try #require(status.cabinStatus?.kiaBody)
            let positions = group == "doorOpen" ? body.doors : body.windows
            #expect(positions.hasReading)
            #expect(positions.backLeft == false)
            #expect(positions.frontLeft == nil)
            #expect(positions.anyOpen == nil)
            #expect(status.doorOpen == nil)
            #expect(status.windowOpen == nil)
            #expect(status.cabinStatus?.windowsOpen == nil)
            #expect(status.cabinStatus?.kiaReadings?.map(\.value) == ["左后已关闭"])
        }
    }

    @Test @MainActor func doorsLockAndTrunkAreIndependent() throws {
        let status = try KiaChinaAPIClient.parseVehicleStatus([
            "doorOpen": ["backLeft": true], "doorLock": true, "trunkOpen": false
        ], vin: "TEST")
        let body = try #require(status.cabinStatus?.kiaBody)
        #expect(body.reportedAt == nil)
        #expect(body.doors.anyOpen == true)
        #expect(body.doors.backLeft == true)
        #expect(body.doors.frontRight == nil)
        #expect(status.cabinStatus?.doorsOpen == true)
        #expect(status.doorOpen == nil)
        #expect(body.lockStatus == .locked)
        #expect(body.trunkOpen == false)
        #expect(body.hoodOpen == nil)
        #expect(body.sunroofOpen == nil)
        #expect(body.windowSource == nil)
        #expect(!body.windows.hasReading)
        let mixed: [String: Any] = ["frontLeft": false, "frontRight": 0, "backLeft": 1, "backRight": true]
        let legacy = try KiaChinaAPIClient.parseVehicleStatus(["doorOpen": mixed, "windowOpen": mixed], vin: "TEST")
        #expect(legacy.doorOpen == .init(frontLeft: false, frontRight: false, backLeft: true, backRight: true))
        #expect(legacy.windowOpen == .init(frontLeft: false, frontRight: false, backLeft: true, backRight: true))
        #expect(legacy.cabinStatus?.kiaBody?.windowSource == .windowOpen)
    }

    @Test @MainActor func invalidGroupsNeverBorrowLegacyPositions() throws {
        let old = ["frontLeft": 1, "frontRight": 0, "backLeft": 0, "backRight": 0]
        let invalidNumbers: [String: Any] = ["frontLeft": -1, "frontRight": 4, "backLeft": 0.5, "backRight": 1.5]
        let invalidTypes: [String: Any] = ["frontLeft": true, "frontRight": "02", "backLeft": "Y", "backRight": NSNull()]
        let groups: [Any] = [NSNull(), [:] as [String: Any], "invalid", invalidNumbers, invalidTypes]
        for value in groups {
            let raw: [String: Any] = ["windowOpen": old, "windowOpen2": value]
            #expect(KiaVehicleReading.statusPayload(raw).isEmpty)
            #expect(throws: APIError.self) { try KiaChinaAPIClient.parseVehicleStatus(raw, vin: "TEST") }
            var withEngine = raw
            withEngine["engine"] = false
            let status = try KiaChinaAPIClient.parseVehicleStatus(withEngine, vin: "TEST")
            #expect(status.cabinStatus?.kiaBody?.windowSource == .windowOpen2)
            #expect(status.cabinStatus?.kiaBody?.windows.hasReading == false)
            #expect(status.cabinStatus?.windowsOpen == nil)
            #expect(status.windowOpen == nil)
        }
        let invalid: [String: Any] = ["frontLeft": -1, "frontRight": 2, "backLeft": 0.5, "backRight": NSNull()]
        #expect(throws: APIError.self) {
            try KiaChinaAPIClient.parseVehicleStatus(["doorOpen": invalid, "windowOpen": invalid], vin: "TEST")
        }
        let partial = ["frontLeft": 4, "frontRight": 0, "backLeft": 0, "backRight": 0]
        let status = try KiaChinaAPIClient.parseVehicleStatus(["windowOpen": old, "windowOpen2": partial], vin: "TEST")
        #expect(status.cabinStatus?.kiaBody?.windows.frontLeft == nil)
        #expect(status.cabinStatus?.kiaBody?.windows.backRight == false)
        #expect(status.cabinStatus?.windowsOpen == nil)
        #expect(status.windowOpen == nil)
        #expect(status.cabinStatus?.kiaReadings?.map(\.value) == ["右前已关闭、左后已关闭、右后已关闭"])
    }

    @Test @MainActor func bodyAndLegacyCabinCache() throws {
        let levels: [String: Any] = ["frontLeft": 0, "frontRight": 1, "backLeft": "2", "backRight": 3]
        let status = try KiaChinaAPIClient.parseVehicleStatus(["windowOpen2": levels], vin: "TEST")
        let body = try #require(status.cabinStatus?.kiaBody)
        #expect(body.windows.isComplete)
        #expect(body.windows.frontLeftCode == 0)
        #expect(body.windows.frontRightCode == 1)
        #expect(body.windows.backLeftCode == 2)
        #expect(body.windows.backRightCode == 3)
        let restored = try JSONDecoder().decode(VehicleStatus.self, from: JSONEncoder().encode(status))
        #expect(restored.cabinStatus?.kiaBody == body)
        #expect(restored.cabinStatus?.windowsOpen == true)
        let data = Data(#"{"windowsOpen":false,"airControlOn":true}"#.utf8)
        let old = try JSONDecoder().decode(VehicleStatus.CabinStatus.self, from: data)
        #expect(old.kiaBody == nil)
        #expect(old.windowsOpen == false)
        #expect(old.airControlOn == true)
        let current = try KiaChinaAPIClient.parseVehicleStatus(["engine": false], vin: "TEST")
        let unknown = try #require(current.cabinStatus?.kiaBody)
        #expect(unknown.lockStatus == .unknown)
        #expect(!unknown.doors.hasReading)
        #expect(!unknown.windows.hasReading)
    }

    @Test @MainActor func cabinWithoutTemperature() throws {
        let status = try KiaChinaAPIClient.parseVehicleStatus([
            "hoodOpen": false, "defrost": true, "sideBackWindowHeat": 0,
            "seatHeaterVentInfo": ["drvSeatHeatState": "6"]
        ], vin: "TEST")
        #expect(status.hasClimateReading == false)
        #expect(status.cabinStatus?.defrostOn == true)
        #expect(status.cabinStatus?.rearWindowHeating == false)
        #expect(status.cabinStatus?.mirrorHeating == nil)
        #expect(status.cabinStatus?.seatHeatStates?["drvSeatHeatState"] == 6)
    }

    @Test @MainActor func independentReadings() throws {
        for (flag, value, expected) in [(false, "00H", nil), (true, "FEH", nil),
                                        (true, "0CH", 22.0), (true, "22.5", 22.5)] {
            let status = try KiaChinaAPIClient.parseVehicleStatus([
                "airCtrlOn": flag, "airTemp": ["value": value, "unit": 0], "fuelLevel": 78
            ], vin: "TEST")
            #expect(status.cabinStatus?.airControlOn == flag)
            #expect(status.cabinStatus?.setPoint?.value == expected)
            #expect(status.cabinStatus?.fuelPercent == 78)
            #expect(status.gasRange == nil)
        }
        let partial = try KiaChinaAPIClient.parseVehicleStatus(["fuelLevel": 0], vin: "TEST")
        #expect(partial.cabinStatus?.airControlOn == nil)
        #expect(partial.cabinStatus?.fuelPercent == 0)
    }

    @Test @MainActor func setPointRequiresAnExplicitUnit() throws {
        let invalid: [Any?] = [nil, NSNull(), false, -1, 2, 0.5, "?", "00"]
        for value in invalid {
            var air: [String: Any] = ["value": "0CH"]
            air["unit"] = value
            let raw: [String: Any] = ["engine": true, "airCtrlOn": "1", "airTemp": air]
            let status = try KiaChinaAPIClient.parseVehicleStatus(raw, vin: "TEST")
            let cabin = try #require(status.cabinStatus)
            #expect(cabin.running(for: .gas) == true)
            #expect(cabin.setPoint == nil)
            #expect(cabin.activeSetPoint(for: .gas) == nil)
            #expect(status.hasClimateReading == false)
            #expect(cabin.kiaReadings == KiaVehicleReading.statusPayload(raw))
            #expect(cabin.kiaReadings?.first { $0.title == "空调设定温度" }?.value == "暂无有效读数")
        }
        let raw = ["airTemp": ["value": "0CH", "unit": "1"]]
        let status = try KiaChinaAPIClient.parseVehicleStatus(raw, vin: "TEST")
        #expect(status.cabinStatus?.airControlOn == nil)
        #expect(status.cabinStatus?.setPoint == Temperature(value: 71, units: .fahrenheit))
        #expect(status.hasClimateReading == false)
    }

    @Test @MainActor func retainedSwitchAfterShutdown() throws {
        let raw: [String: Any] = ["engine": false, "airCtrlOn": true,
                                  "airTemp": ["value": "1AH", "unit": 0]]
        let cabin = try #require(KiaChinaAPIClient.parseVehicleStatus(raw, vin: "TEST").cabinStatus)
        #expect(cabin.airControlOn == true)
        #expect(cabin.setPoint?.value == 29)
        #expect(cabin.running(for: .gas) == false)
        #expect(cabin.activeSetPoint(for: .gas) == nil)
        #expect(cabin.running(for: .electric) == true)
        #expect(cabin.running(for: .phev) == true)
        let restored = try JSONDecoder().decode(VehicleStatus.CabinStatus.self, from: JSONEncoder().encode(cabin))
        #expect(restored.running(for: .gas) == false)
    }

    @Test @MainActor func partialOrRunning() throws {
        var payload: [String: Any] = ["airCtrlOn": "1", "airTemp": ["value": "0CH", "unit": 0]]
        func reading() throws -> VehicleStatus.CabinStatus? {
            try KiaChinaAPIClient.parseVehicleStatus(payload, vin: "TEST").cabinStatus
        }
        #expect(try reading()?.running(for: .gas) == nil)
        #expect(try reading()?.activeSetPoint(for: .gas) == nil)
        payload["engine"] = "1"
        #expect(try reading()?.running(for: .gas) == true)
        #expect(try reading()?.activeSetPoint(for: .gas)?.value == 22)
        payload["airCtrlOn"] = false
        #expect(try reading()?.running(for: .gas) == false)
        payload["airCtrlOn"] = nil
        #expect(try reading()?.running(for: .gas) == nil)
    }

    @Test func plates() {
        #expect(VehicleProfile.nicknamePlate("测试 (京A12345)") == "京A12345")
        #expect(VehicleProfile.nicknamePlate("测试（京AD12345）") == "京AD12345")
        #expect(VehicleProfile.nicknamePlate("测试 (2023)") == nil)
    }
}
