import XCTest
@testable import BetterBlueKit

final class KiaResponseFieldsTests: XCTestCase {
    private func snapshot(_ json: String, path: String = "/status", status: Int = 200) throws -> KiaResponseFields {
        try XCTUnwrap(KiaResponseFields(url: URL(string: "https://example.invalid" + path)!, method: "GET",
                                        status: status, data: Data(json.utf8), date: .now))
    }

    func testNestedFieldsAndEmptyValues() throws {
        let result = try snapshot(#"{"items":[{"doorLock":true,"breakOilStatus":false,"new":42},null,[],{}],"unknown":""}"#)
        XCTAssertEqual(result.fields.count, 7)
        let fields = Dictionary(uniqueKeysWithValues: result.fields.map { ($0.path, $0.value) })
        XCTAssertEqual(fields["items[0].doorLock"], "已上锁（true）")
        XCTAssertEqual(fields["items[0].breakOilStatus"], "无报警（false）")
        XCTAssertEqual(fields["items[0].new"], "42")
        XCTAssertEqual(fields["items[1]"], "空值（null）")
        XCTAssertEqual(fields["items[2]"], "空列表 []")
        XCTAssertEqual(fields["items[3]"], "空对象 {}")
        XCTAssertEqual(fields["unknown"], "空字符串")
    }

    func testCredentialsAndRoute() throws {
        let result = try snapshot(#"{"access_token":"sensitive","cookie":["sensitive"],"PIN":"sensitive","link":"https://host/?key=sensitive","mobileNum":"sensitive"}"#,
                                  path: "/vehicles/12345678-1111-2222-3333-444444444444/profile?token=sensitive")
        XCTAssertFalse(result.endpoint.contains("12345678"))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(result), as: UTF8.self).contains("sensitive"))
        XCTAssertEqual(result.fields.count, 5)
    }

    func testJSONPAndErrorIsolation() throws {
        let ok = try snapshot(#"cb({"score":80});"#)
        XCTAssertEqual(ok.fields.first?.value, "80")
        XCTAssertNotEqual(ok.id, try snapshot(#"{"error":"bad"}"#, status: 401).id)
        XCTAssertNil(KiaResponseFields(url: URL(string: "https://example.invalid")!, method: "GET",
                                       status: 200, data: Data("<html>Login</html>".utf8), date: .now))
    }

    func testAccountScope() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = KiaPageCache(account: UUID(), root: root)
        let b = KiaPageCache(account: UUID(), root: root)
        let item = try snapshot(#"{"newField":true}"#)
        XCTAssertTrue(a.save(item, as: "response-" + item.id))
        XCTAssertEqual(a.responses().first?.fields.first?.path, "newField")
        XCTAssertTrue(b.responses().isEmpty)
        a.removeAccount()
        XCTAssertTrue(a.responses().isEmpty)
    }
}
