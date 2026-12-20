import XCTest
@testable import BetterBlueKit

final class KiaBLEKeysTests: XCTestCase {
    private func client(_ uid: String = "user1") throws -> KiaBLEKeys {
        try KiaBLEKeys(headers: ["ccsp-device-id":"dev", "SID":"session", "Authorization":"Bearer test"],
                       uid: uid, car: "car1", vin: "vin1")
    }

    func testPathsAndHeaders() throws {
        let api = try client()
        let paths: [KiaBLEKeys.Query: String] = [
            .count:"owner/dev/user1/sharekeycnt", .keys:"user/dev/user1/sharekey",
            .devices:"owner/dev/user1/car1/device", .shared:"owner/dev/user1/car1/sharekey",
            .incoming:"owner/dev/user1/req/sharekey", .outgoing:"user/dev/user1/req/sharekey",
            .status:"car/dev/user1/vin1/status"
        ]
        for query in KiaBLEKeys.Query.allCases {
            let request = try api.readRequest(query)
            XCTAssertEqual(request.url?.path, "/api/v1/apps/dkc/dkcsa/data/" + (paths[query] ?? ""))
            XCTAssertEqual(request.value(forHTTPHeaderField: "offset"), "8")
            XCTAssertNil(request.value(forHTTPHeaderField: "controlToken"))
        }
        XCTAssertThrowsError(try client("../other"))
    }

    func testHandoffResponses() throws {
        let data = Data(#"{"ownerShareKeyCnt":1,"ownerRequestKeyAcceptCnt":2,"userRequestKeyCnt":3,"userShareKeyAcceptCnt":4}"#.utf8)
        guard case let .counts(c) = try KiaBLEKeys.decode(data, for: .count) else { return XCTFail() }
        XCTAssertEqual([c.ownerShareKeyCnt,c.ownerRequestKeyAcceptCnt,c.userRequestKeyCnt,c.userShareKeyAcceptCnt], [1,2,3,4])
        for query in [KiaBLEKeys.Query.keys,.shared,.devices,.incoming,.outgoing] {
            let json = query == .keys || query == .shared ? #"{"sharingList":[]}"# : #"{"requestSharingList":[]}"#
            guard case let .rows(rows) = try KiaBLEKeys.decode(Data(json.utf8), for: query) else { return XCTFail() }
            XCTAssertTrue(rows.isEmpty)
        }
    }

    func testErrorsAreNotEmptyLists() {
        for json in ["{}", #"{"errorCode":"4002","sharingList":[]}"#, #"{"sharingList":[null]}"#] {
            XCTAssertThrowsError(try KiaBLEKeys.decode(Data(json.utf8), for: .keys))
        }
    }

    func testSharingDetailsExcludeSDKDataAndRequestActions() throws {
        let data = Data(#"{"sharingList":[{"requestId":"r","virtualKeys":[{"secret":"x"}],"requestUserInfo":{"userId":"u","userName":"甲"},"period":{"endDate":"2030"},"permission":[{"actionName":"权限一"}]}]}"#.utf8)
        guard case let .rows(rows) = try KiaBLEKeys.decode(data, for: .shared) else { return XCTFail() }
        let row = try XCTUnwrap(rows.first)
        XCTAssertNil(row["virtualKeys"])
        XCTAssertNil(row["requestId"])
        XCTAssertNil(row["requestUserInfo"]?.objectValue?["userId"])
        XCTAssertEqual(row["requestUserInfo"]?.objectValue?["userName"]?.stringValue, "甲")
        XCTAssertEqual(row["period"]?.objectValue?["endDate"]?.stringValue, "2030")
        XCTAssertEqual(row["permission"]?.arrayValue?.first?.objectValue?["actionName"]?.stringValue, "权限一")
    }

    func testOnlyStringIdentifiersCanEnableActions() throws {
        let keys = Data(#"{"sharingList":[{"virtualKeyAssetId":true},{"virtualKeyAssetId":"a"}]}"#.utf8)
        guard case let .rows(rows) = try KiaBLEKeys.decode(keys, for: .keys) else { return XCTFail() }
        XCTAssertNil(rows.first?["virtualKeyAssetId"])
        XCTAssertEqual(rows.last?["virtualKeyAssetId"]?.stringValue, "a")
        let requests = Data(#"{"requestSharingList":[{"requestId":123},{"requestId":"r"}]}"#.utf8)
        for query in [KiaBLEKeys.Query.incoming, .outgoing] {
            guard case let .rows(items) = try KiaBLEKeys.decode(requests, for: query) else { return XCTFail() }
            XCTAssertNil(items.first?["requestId"])
            XCTAssertEqual(items.last?["requestId"]?.stringValue, "r")
        }
    }

    func testMutations() throws {
        let api = try client()
        let cases: [(KiaBLEKeys.Change, String, [String:String])] = [
            (.rename(asset:"asset",alias:" 小车 "), "nick/sharekey", ["virtualKeyAssetId":"asset","vehicleAlias":"小车"]),
            (.cancel(request:"r"), "cancel/sharekey", ["requestId":"r","divType":"S"]),
            (.refuse(request:"r"), "refusal/owner/req/sharekey", ["requestId":"r"])
        ]
        for (change,path,fields) in cases {
            let request = try api.writeRequest(change)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.url?.path, "/api/v1/apps/dkc/dkcsa/mod/" + path)
            XCTAssertEqual(request.value(forHTTPHeaderField: "controlToken"), "test")
            let body = try JSONDecoder().decode([String:String].self, from: XCTUnwrap(request.httpBody))
            XCTAssertEqual(body, fields.merging(["userId":"user1","deviceId":"dev"]) { _,v in v })
        }
        XCTAssertThrowsError(try api.writeRequest(.rename(asset:"",alias:"A")))
        XCTAssertThrowsError(try api.writeRequest(.cancel(request:" ")))
    }
}
