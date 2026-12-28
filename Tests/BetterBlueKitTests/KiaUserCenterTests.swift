import XCTest
@testable import BetterBlueKit

final class KiaUserCenterTests: XCTestCase {
    func testManualPINRequiresSuccessfulAuthorization() throws {
        let valid = #"{"retCode":"S","resCode":"0000","resMsg":{"controlToken":"fixture"}}"#
        XCTAssertEqual(try KiaChinaAPIClient.verifiedPINToken(Data(valid.utf8), status: 200), "fixture")
        let legacy = #"{"controlToken":"Bearer fixture"}"#
        XCTAssertEqual(try KiaChinaAPIClient.verifiedPINToken(Data(legacy.utf8), status: 200), "Bearer fixture")
    }

    func testManualPINDoesNotExposeRejectedReply() {
        let rejected: [(Int, String)] = [
            (401, #"{"errMsg":"private-fixture","controlToken":"private-fixture"}"#),
            (200, #"{"retCode":"F","resMsg":{"controlToken":"private-fixture"}}"#),
            (200, #"{"resCode":"4001","controlToken":"private-fixture"}"#),
            (200, #"{"errCode":false,"controlToken":"private-fixture"}"#),
            (200, #"{"retCode":"S","resMsg":{"errCode":"4001","controlToken":"private-fixture"}}"#),
            (200, #"{"resultType":"F","controlToken":"private-fixture"}"#),
            (200, #"{"success":false,"controlToken":"private-fixture"}"#),
            (200, #"{"controlToken":"Bearer "}"#),
            (200, #"{"controlToken":"a\nb"}"#),
            (200, #"{"resMsg":"private-fixture"}"#),
            (200, "private-fixture"), (204, "")
        ]
        for (status, json) in rejected {
            XCTAssertThrowsError(try KiaChinaAPIClient.verifiedPINToken(Data(json.utf8), status: status)) { error in
                XCTAssertEqual(error as? KiaUserCenterError, .serverError(status, "未能确认 PIN 校验成功"))
                XCTAssertFalse(error.localizedDescription.contains("private-fixture"))
            }
        }
    }

    func testParseUserProfileResMsg() {
        let payload: [String: Any] = [
            "resMsg": [
                "userId": "user@example.com",
                "name": "张三",
                "nickName": "小张",
                "phone": "13800138000",
                "email": "user@example.com",
                "birthdate": "1990-01-01"
            ]
        ]
        let profile = KiaUserProfile(response: payload)
        XCTAssertNotNil(profile)
        XCTAssertEqual(profile?.userId, "user@example.com")
        XCTAssertEqual(profile?.name, "张三")
        XCTAssertEqual(profile?.nickName, "小张")
        XCTAssertEqual(profile?.displayName, "小张")
        XCTAssertEqual(profile?.phone, "13800138000")
    }

    func testParseUserProfileEmptyReturnsNil() {
        XCTAssertNil(KiaUserProfile(response: [:]))
        XCTAssertNil(KiaUserProfile(response: ["resMsg": ["name": "   "]]))
    }

    func testParseWechatBindStatusVariants() {
        let bound = KiaWechatBindStatus(response: [
            "code": "0000",
            "data": ["bind": true, "nickName": "K5车主", "openId": "o_123"]
        ])
        XCTAssertTrue(bound.isBound)
        XCTAssertEqual(bound.nickName, "K5车主")
        XCTAssertEqual(bound.openId, "o_123")

        let unbound = KiaWechatBindStatus(response: [
            "code": "0000",
            "data": ["bindStatus": "N"]
        ])
        XCTAssertFalse(unbound.isBound)
        XCTAssertNil(unbound.nickName)
    }
}
