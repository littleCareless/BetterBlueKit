import XCTest
@testable import BetterBlueKit

final class KiaPageDetailsTests: XCTestCase {
    private func read(_ page: KiaPageDetails, _ json: String, path: String = "/api/v2/spa/vehicles/car/status", registration: String = "car") throws -> [KiaPageDetails.Row] {
        let response = try XCTUnwrap(KiaResponseFields(url: URL(string: "https://example.invalid" + path)!,
            method: "GET", status: 200, data: Data(json.utf8), date: .now))
        return page.rows(from: response, registration: registration)
    }

    func testSeparateStatusGroupsAndVehicle() throws {
        let json = #"{"resMsg":{"status":{"acc":false,"lampWireStatus":{"headLamp":{"leftLowLamp":false,"rightLowLamp":true}},"dtcAutocare":{"dtcEPS":1,"dtcAT":0}}}}"#
        XCTAssertEqual(try read(.power, json).map(\.value), ["已断开"])
        XCTAssertEqual(try read(.lights, json).map(\.value), ["无报警","有报警"])
        XCTAssertEqual(try read(.diagnosis, json).map(\.value), ["未报故障","报告故障"])
        XCTAssertTrue(try read(.power, json, registration: "other").isEmpty)
        XCTAssertTrue(try read(.location, json).isEmpty)
        XCTAssertTrue(try read(.power, #"{"retCode":"F","acc":true}"#).isEmpty)
    }

    func testRegistrationOnlyUsesSelectedCar() throws {
        let json = #"{"vehicles":[{"vehicleId":"other","nickname":"other car"},{"vehicleId":"car","nickname":"我的车","master":true,"regDate":"2026-12-12 10:08:05.000"}]}"#
        let values = try read(.registration, json, path: "/api/v1/vehicles").map(\.value)
        XCTAssertEqual(values, ["主用户","我的车","2026年12月12日 10:08"])
    }

    func testLocationAndWeather() throws {
        let json = #"{"resMsg":{"head":350,"time":"20261212110803","speed":{"value":0,"unit":0}}}"#
        let values = try read(.location, json, path: "/api/v1/spa/vehicles/car/location").map(\.value)
        XCTAssertEqual(values, ["北（350°）","静止","2026年12月12日 11:08"])
        let weather = try read(.weather, #"{"weatherInfo":{"condition":{"temp":"-3","humidity":"40","windLevel":"3"}}}"#, path: "/app/weather")
        XCTAssertEqual(weather.map(\.value), ["40%","-3 ℃","3 级"])
    }

    func testNoFalseCapability() throws {
        let profile = try VehicleProfile(response: ["option":["windowSafetyOption":0],
            "vehicleOption":["tmuInfo":["tmuType":"KC3B","windowSafetyOption":1,
                "remoteServiceOption":["remoteClimate":0,"remoteWindow":1],
                "userProfileOption":["forwardSafety":0]]]])
        let rows = KiaVehicleReading.additionalEquipment(profile)
        XCTAssertEqual(rows.first { $0.title == "车窗联动控制" }?.value, "全开、全关")
        XCTAssertEqual(rows.first { $0.title == "车联网终端型号" }?.value, "KC3B")
        XCTAssertEqual(rows.first { $0.title == "独立远程空调" }?.value, "无独立按钮")
        XCTAssertEqual(rows.first { $0.title == "前方安全辅助" }?.value, "本车不适用")
    }
}
