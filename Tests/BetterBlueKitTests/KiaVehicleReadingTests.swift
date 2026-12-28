import XCTest
@testable import BetterBlueKit

final class KiaVehicleReadingTests: XCTestCase {
    private func fields(_ json: String) throws -> KiaVehicleReading.Fields {
        try JSONDecoder().decode(KiaVehicleReading.Fields.self, from: Data(json.utf8))
    }

    func testChineseProfileOptions() throws {
        let rows = KiaVehicleReading.profile(try fields(#"""
        {"brand":"K","fuel":"U","fuelType":1,"tmsEndDate":"20300228","deviceModel":"AVNT",
         "SeatHeaterVent":{"flSeatHeat":"0"},"hvacTempType":"1","windowSafetyOption2":0,
         "tmuInfo":{"windowSafetyOption":1,"windowSafetyOption2":0,"remoteServiceOption":{"remoteTrunk":1,"remoteWindow":1,"remoteClimate":0},
         "userProfileOption":{"autoLock":1,"walkAwayLock":0}}}
        """#))
        let values = Dictionary(uniqueKeysWithValues: rows.map { ($0.title,$0.value) })
        XCTAssertEqual(values["品牌"],"起亚")
        XCTAssertEqual(values["燃料"],"汽油")
        XCTAssertEqual(values["车联网到期日"],"2030年2月28日")
        XCTAssertEqual(values["左前座椅加热"],"不支持")
        XCTAssertEqual(values["远程后备箱"],"仅解锁")
        XCTAssertEqual(values["远程车窗"],"全开、全关")
        XCTAssertEqual(values["自动上锁"],"可设置")
        XCTAssertNil(values["离车自动上锁"])
        XCTAssertNil(values["空调温标"])
    }

    func testStatusFlagsAreContextual() throws {
        let rows = KiaVehicleReading.status(try fields(#"""
        {"engine":false,"doorLock":true,"dte":{"unit":1,"value":437},"fuelLevel":80,
         "airTemp":{"value":"00H","unit":0},"windowOpen":{"frontLeft":0},
         "doorOpen":{"frontLeft":0,"frontRight":0,"backLeft":0,"backRight":0},
         "tirePressureLamp":{"tirePressureLampRR":1},"engineOilStatus":false,
         "seatHeaterVentInfo":{"drvSeatHeatState":3,"astSeatHeatState":8}}
        """#))
        let values = Dictionary(uniqueKeysWithValues: rows.map { ($0.title,$0.value) })
        XCTAssertEqual(values["发动机"],"已熄火")
        XCTAssertEqual(values["车门锁"],"已上锁")
        XCTAssertEqual(values["车门"],"全部关闭")
        XCTAssertEqual(values["车窗"],"左前已关闭")
        XCTAssertEqual(values["剩余油量"],"80%")
        XCTAssertEqual(values["剩余续航"],"437 公里")
        XCTAssertEqual(values["右后胎压"],"有报警")
        XCTAssertEqual(values["发动机机油"],"无报警")
        XCTAssertEqual(values["空调设定温度"],"暂无有效读数")
        XCTAssertEqual(values["主驾座椅"],"通风 1 档")
        XCTAssertEqual(values["副驾座椅"],"加热 3 档")
        XCTAssertNil(values["天窗"])
    }

    func testNoFalseDefaults() throws {
        XCTAssertTrue(KiaVehicleReading.status([:]).isEmpty)
        let rows = KiaVehicleReading.profile(try fields(#"{"remoteTrunk":9,"autoLock":null,"heating1":"N"}"#))
        XCTAssertEqual(rows.first { $0.title == "远程后备箱" }?.technical, true)
        XCTAssertFalse(rows.contains { $0.title == "自动上锁" })
        XCTAssertEqual(rows.first { $0.title == "加热功能" }?.value,"不支持")
    }
    @MainActor
    func testRawBatteryDoesNotBecomePercentage() throws {
        let status = try KiaChinaAPIClient.parseVehicleStatus(["engine":false, "battery":["batSoc":16]], vin:"VIN")
        XCTAssertNil(status.battery12V)
        let rows = KiaVehicleReading.status(try fields(#"{"battery":{"batSoc":16,"batState":0,"batSignalReferenceValue":{"batWarning":65}},"transCond":true,"acc":false,"ign3":false}"#))
        XCTAssertEqual(rows.map(\.title), ["蓄电池 SOC", "变速箱条件"])
        XCTAssertEqual(rows.map(\.value), ["16", "满足"])
    }

    func testIndependentWarningIcons() throws {
        let rows = KiaVehicleReading.status(try fields(#"""
        {"breakOilStatus":true,"engineOilStatus":true,"washerFluidStatus":true,
         "lowFuelLight":true,"smartKeyBatteryWarning":true,"defrost":true,"deicer":false,
         "windowOpen2":{"frontRight":2},"doorOpen":{"backLeft":true,"frontLeft":0},
         "sunroofOpen":true,"hoodOpen":true,"trunkOpen":true}
        """#))
        XCTAssertEqual(Set(rows.filter { $0.warningIcon != nil }.map(\.title)),
                       ["制动油","发动机机油","玻璃水","燃油不足","智能钥匙电池",
                        "右前车窗","左后车门","天窗","引擎盖","后备箱"])
        XCTAssertEqual(rows.filter { $0.activeIcon != nil }.map(\.title), ["前挡除霜"])
        XCTAssertEqual(rows.first { $0.title == "智能钥匙电池" }?.value, "电量低")
        let normal = KiaVehicleReading.status(try fields(#"""
        {"breakOilStatus":false,"engineOilStatus":false,"washerFluidStatus":false,
         "lowFuelLight":false,"smartKeyBatteryWarning":false,"hoodOpen":false,
         "battery":{"batSoc":10},"evStatus":{"batteryStatus":1}}
        """#))
        XCTAssertTrue(normal.allSatisfy { $0.warningIcon == nil })
        XCTAssertEqual(normal.first { $0.title == "智能钥匙电池" }?.value, "正常")
    }

    func testInvalidLegacyCodesCannotRaiseWarnings() throws {
        let rows = KiaVehicleReading.status(try fields(#"""
        {"windowOpen":{"frontRight":2},"doorOpen":{"backLeft":3,"frontLeft":0}}
        """#))
        XCTAssertEqual(rows.map(\.title), ["车门"])
        XCTAssertEqual(rows.first?.value, "左前已关闭")
        XCTAssertNil(rows.first?.warningIcon)
    }

    func testWindowResponseLabelsPreserveBothRawGroups() throws {
        let data = Data(#"{"status":{"windowOpen":{"frontLeft":1},"windowOpen2":{"frontLeft":0,"backRight":3}}}"#.utf8)
        let snapshot = try XCTUnwrap(KiaResponseFields(url: URL(fileURLWithPath: "/status"),
                                                       method: "GET", status: 200, data: data, date: .now))
        let rows = Dictionary(uniqueKeysWithValues: snapshot.fields.map { ($0.path, $0) })
        XCTAssertEqual(rows["status.windowOpen.frontLeft"]?.title, "左前车窗")
        XCTAssertEqual(rows["status.windowOpen2.frontLeft"]?.title, "左前车窗")
        XCTAssertEqual(rows["status.windowOpen2.backRight"]?.title, "右后车窗")
        XCTAssertEqual(rows["status.windowOpen2.backRight"]?.value, "3")
    }

    @MainActor
    func testPartialTireReportsAndCabinRoundTrip() throws {
        for (suffix, title) in [("FL","左前胎压"),("FR","右前胎压"),("RL","左后胎压"),
                                ("RR","右后胎压"),("All","胎压总报警")] {
            let payload = ["tirePressureLamp": ["tirePressureLamp" + suffix: 1]]
            let report = try KiaChinaAPIClient.parseVehicleStatus(payload, vin: "VIN")
            let cabin = try XCTUnwrap(report.cabinStatus)
            let saved = try JSONEncoder().encode(cabin)
            let decoded = try JSONDecoder().decode(VehicleStatus.CabinStatus.self, from: saved)
            XCTAssertEqual(decoded.kiaReadings?.filter { $0.warningIcon == "tirepressure" }.map(\.title), [title])
        }
        let rows = KiaVehicleReading.statusPayload(["tirePressureLamp": ["tirePressureLampAll": 0,
            "tirePressureLampFL": 2, "tirePressureLampRR": 1]])
        XCTAssertEqual(rows.filter { $0.warningIcon != nil }.map(\.title), ["右后胎压"])
    }

    func testBatteryRawByteBounds() {
        for value in [-1, 0, 10, 20, 48, 255, 256] {
            let rows = KiaVehicleReading.statusPayload(["battery": ["batSoc": value]])
            XCTAssertEqual(rows.map(\.value), (0...255).contains(value) ? [String(value)] : [])
            XCTAssertTrue(rows.allSatisfy { $0.warningIcon == nil })
        }
    }

    func testWindowPriorityAndUnknownGeneration() throws {
        for (legacy,mode,remote,allowed) in [(1,0,1,true),(1,1,1,false),(1,2,1,false),(0,3,1,true),(1,3,0,false)] {
            let tmu: [String:Any] = ["windowSafetyOption":legacy,"windowSafetyOption2":mode,
                                     "remoteServiceOption":["remoteWindow":remote]]
            let p = try VehicleProfile(response:["option":["windowSafetyOption":0],"vehicleOption":["tmuInfo":tmu]])
            XCTAssertEqual(p.supportsWindowOpenClose, allowed)
            XCTAssertNil(p.generation)
            XCTAssertNil(p.vehicleType)
        }
    }

    func testCPWAndNavigationUseTMU() throws {
        let tmu: [String:Any] = ["naviApplied":1,"navigation":0,"protocolType":1,"vehicleType":30,
                                 "userProfileOption":["forwardSafety":0,"autoLock":1,"welcomeEnableonDoorUnlock":0]]
        let p = try VehicleProfile(response:["vehicleOption":["carInfo":["cpw":0],"tmuInfo":tmu]])
        XCTAssertEqual(p.generation,3)
        XCTAssertEqual(p.vehicleType,30)
        XCTAssertEqual(p.excludedCPWKeys, ["setting.usm.driverAssistance.forwardSafety",KiaCPWSettings.mirrorUnlock])
        let rows = KiaVehicleReading.profile(p.vehicleOption.fields)
        XCTAssertEqual(rows.filter { $0.title.contains("导航") }.map(\.value), ["支持"])
        XCTAssertFalse(rows.contains { $0.id.contains("cpw") || $0.id.contains("forwardSafety") })
    }
}
