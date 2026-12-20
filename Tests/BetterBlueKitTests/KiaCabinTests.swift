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
