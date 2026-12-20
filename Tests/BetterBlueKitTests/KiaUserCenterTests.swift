import XCTest
@testable import BetterBlueKit

final class KiaUserCenterTests: XCTestCase {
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
