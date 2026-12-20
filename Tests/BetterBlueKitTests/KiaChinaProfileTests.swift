import XCTest
@testable import BetterBlueKit

final class KiaChinaProfileTests: XCTestCase {
    func testVehicleProfileReadsNestedEnvelopeAndCapabilityFields() throws {
        let response: [String: Any] = [
            "retCode": "S",
            "resMsg": ["vinInfo": [[
                "basic": ["protocolType": 1, "ccuCCS2ProtocolSupport": "1", "modelName": "DL3N"],
                "option": ["drvSeatLoc": "L", "windowSafetyOption2": 2],
                "serviceOption": ["centerUserProfileOption": 1],
                "device": ["webManualUrl": "https://example.invalid/manual"],
                "vehicleOption": ["carInfo": ["autoCare": 1], "tmuInfo": [
                    "remoteServiceOption": ["remoteVentilationMode": 1, "remoteWindow": 1]
                ]]
            ]]]
        ]

        let profile = try VehicleProfile(response: response)
        XCTAssertEqual(profile.generation, 3)
        XCTAssertEqual(profile.ccs2Supported, true)
        XCTAssertEqual(profile.driverSeatLocation, "L")
        XCTAssertEqual(profile.option.int("windowSafetyOption2"), 2)
        XCTAssertEqual(profile.device.string("webManualUrl"), "https://example.invalid/manual")
        XCTAssertEqual(profile.autoCare, 1)
        XCTAssertEqual(profile.remoteVentilationMode, 1)
        XCTAssertEqual(profile.remoteWindow, 1)
    }

    func testServiceAuthorizationDecodesStringAndIntegerResultCodes() throws {
        let stringCode = Data(#"{"ccsSvcAuth":1,"otaAuth":1,"resultInfo":{"resultCode":"200","resultMsg":"success"}}"#.utf8)
        let numericCode = Data(#"{"weatherAuth":1,"resultInfo":{"resultCode":0,"resultMsg":"success"}}"#.utf8)
        let first = try JSONDecoder().decode(ServiceAuthorization.self, from: stringCode)
        let second = try JSONDecoder().decode(ServiceAuthorization.self, from: numericCode)

        XCTAssertEqual(first.resultInfo?.resultCode.value, "200")
        XCTAssertEqual(second.resultInfo?.resultCode.value, "0")
        XCTAssertEqual(first.ccsSvcAuth, 1)
        XCTAssertEqual(second.weatherAuth, 1)
    }
}
