import XCTest
@testable import BetterBlueKit

final class KiaMyPageTests: XCTestCase {
    func testAccountAvatar() {
        let profile = KiaUserProfile(response: ["responseEntity": ["avatarUrl": "https://example.invalid/a.jpg"]])
        XCTAssertEqual(profile?.avatarSource, "https://example.invalid/a.jpg")
        XCTAssertEqual(KiaUserProfile(response: ["data": ["profileImage": "AQID"]])?.avatarSource, "AQID")
        XCTAssertNil(KiaUserProfile(response: ["avatar": " "]))
    }

    @MainActor func testPictureResponses() throws {
        let missing = Data(#"{"resultType":"F","resultCode":"5017"}"#.utf8)
        XCTAssertNil(try KiaChinaAPIClient.avatarResponse(missing, status: 400))
        let unavailable = Data(#"{"resultType":"F","resultCode":5003}"#.utf8)
        XCTAssertThrowsError(try KiaChinaAPIClient.avatarResponse(unavailable, status: 500))
        let success = Data(#"{"resultType":"S","responseEntity":{"profilePicture":"AQID"}}"#.utf8)
        XCTAssertEqual(try KiaChinaAPIClient.avatarResponse(success, status: 200), Data([1,2,3]))
        XCTAssertThrowsError(try KiaChinaAPIClient.avatarResponse(Data(), status: 200))
    }

    @MainActor func testPNGUploadBodyAndPixelLimit() throws {
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let body = try KiaChinaAPIClient.avatarBody(png)
        XCTAssertEqual(try JSONDecoder().decode([String:String].self, from: body), ["profilePicture": png.base64EncodedString()])
        XCTAssertThrowsError(try KiaChinaAPIClient.avatarBody(Data()))
        XCTAssertThrowsError(try KiaChinaAPIClient.avatarBody(Data([255,216,255])))
        var oversized = png
        oversized.replaceSubrange(16..<24, with: [0,0,2,108,0,0,2,108])
        XCTAssertThrowsError(try KiaChinaAPIClient.avatarBody(oversized))
    }

    @MainActor func testNoPicture() {
        XCTAssertNil(KiaChinaAPIClient.pictureData([:]))
        XCTAssertNil(KiaChinaAPIClient.pictureData(["profileImage": ""]))
        XCTAssertNil(KiaChinaAPIClient.pictureData(["picture": "https://example.invalid/avatar"]))
        XCTAssertNil(KiaChinaAPIClient.pictureData(["picture": String(repeating: "A", count: 5_000_004)]))
    }

    @MainActor func testBase64Candidates() {
        let bytes = Data([1, 2, 3])
        XCTAssertEqual(KiaChinaAPIClient.pictureData(["profileImage": "AQID"]), bytes)
        XCTAssertEqual(KiaChinaAPIClient.pictureData(["picture": "data:image/png;base64,AQID"]), bytes)
    }

    @MainActor func testK5MenuInputs() throws {
        let profile = try VehicleProfile(response: ["resMsg": ["vinInfo": [[
            "basic": ["fuel": "U"], "option": ["digitalKey2Option": 0]
        ]]]])
        XCTAssertEqual(profile.option.int("digitalKey2Option"), 0)
        XCTAssertNil(profile.basic.string("webManualUrl"))
        XCTAssertFalse(FuelType.gas.hasElectricCapability)
        XCTAssertTrue(FuelType.phev.hasElectricCapability)
        XCTAssertTrue(FuelType.electric.hasElectricCapability)
    }
}
