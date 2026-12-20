import Foundation
import Testing
@testable import BetterBlueKit

@MainActor
struct KiaAdditionalServicesTests {
    @Test func quotaTimeAndBounds() throws {
        func quota(_ left: String) -> KiaQuota? {
            HTTPURLResponse(url: URL(string: "https://example.org")!, statusCode: 200, httpVersion: nil,
                headerFields: ["X-RateLimit-Limit":"20", "X-RateLimit-Remaining":left,
                               "X-RateLimit-Reset":"2200000000"]).flatMap(KiaQuota.init)
        }
        #expect(quota("0")?.reset?.timeIntervalSince1970 == 2200000000.0)
        #expect(quota("21") == nil)
    }

    @Test func idleConflictAndPreservation() throws {
        let data: [String: Any] = ["idlevalue":["maxNotiCount":2, "time":5], "ignored":1]
        let updated = try KiaIdleAlert.update(data, old: 2, new: 3)
        #expect(KiaIdleAlert.count(updated) == 3)
        #expect((updated["idlevalue"] as? [String:Int])?["time"] == 5)
        #expect(updated["ignored"] == nil)
        #expect(throws: APIError.self) { try KiaIdleAlert.update(data, old: 1, new: 3) }
        #expect(KiaIdleAlert.count(["idlevalue":["maxNotiCount":true]]) == nil)
    }

    @Test func invalidDestination() {
        #expect(throws: APIError.self) { try KiaExtraAction.route("test", .nan, 116, device: "fixture") }
        #expect(throws: APIError.self) { try KiaExtraAction.route("test", 39, 116, device: "") }
    }
}
