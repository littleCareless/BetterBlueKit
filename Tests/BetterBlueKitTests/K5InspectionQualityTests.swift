import XCTest
@testable import BetterBlueKit

final class K5InspectionQualityTests: XCTestCase {
    private typealias Object = [String: Any]

    private func quality(_ doc: Object, _ version: String = "0.7.0") throws -> K5Inspection.CaptureQuality? {
        try K5Inspection.captureQuality(doc, version: version)
    }

    private func malformed(_ doc: Object, _ version: String = "0.7.0",
                           file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try quality(doc, version), file: file, line: line) { error in
            XCTAssertEqual(error as? K5Inspection.Issue, .malformed, file: file, line: line)
        }
    }

    private func split(_ arrivals: Int, _ applied: Int, _ rejected: Int) -> Object {
        ["callbackArrivals": arrivals, "callbacksApplied": applied, "callbacksRejectedOlder": rejected]
    }

    private var stream: Object {
        ["events": 6, "errors": 1, "invalidArrivals": 1, "invalidTimestamps": 1,
         "duplicateTimestamps": 2, "regressedTimestamps": 1]
    }

    func testNoSummaryAndIndependentSelfCheck() throws {
        XCTAssertNil(try quality([:]))
        XCTAssertNil(try quality(["fieldReport": Object(), "signalStats": ["streams": [Object]()]]))
        XCTAssertNil(try quality(["results": [["callbacks": 4]], "droppedChanges": 12,
                                  "fieldReport": ["description": "untrusted", "returnedAreas": 5] as Object]))
        XCTAssertNil(try quality(["fieldReport": ["unrelated": 1]], "0.4.0"))
    }

    func testStandalone040OnlyShowsDocumentedPropertyCounts() throws {
        let field: Object = ["targets": 2, "returnedIds": 0, "deniedIds": 1, "callbackArrivals": 9]
        let snapshot = try XCTUnwrap(quality(["fieldReport": field, "signalStats": ["disconnects": 9]], "0.4.0"))
        XCTAssertEqual(snapshot.targets, 2)
        XCTAssertEqual(snapshot.returnedIDs, 0)
        XCTAssertNil(snapshot.deniedIDs)
        XCTAssertNil(snapshot.callbackArrivals)
        XCTAssertNil(snapshot.disconnects)
        malformed(["fieldReport": ["targets": 1, "returnedIds": 2]], "0.4.0")
    }

    func testLegacyCountsPropertiesOnceEvenWithSomeAreasDenied() throws {
        let doc: Object = [
            "fieldReport": ["targets": 1, "returnedIds": 1, "returnedAreas": 2, "deniedIds": 1,
                            "callbackIdsIncludingErrors": 1],
            "results": [["area": 1], ["area": 4], ["area": 16]],
            "signalStats": ["streams": [stream], "disconnects": 2, "droppedEvents": 0] as Object
        ]
        let result = try XCTUnwrap(quality(doc, "0.5.0"))
        XCTAssertEqual(result.targets, 1)
        XCTAssertEqual(result.returnedIDs, 1)
        XCTAssertEqual(result.deniedIDs, 1)
        XCTAssertNil(result.callbackArrivals)
        XCTAssertNil(result.callbacksApplied)
        XCTAssertNil(result.callbacksRejectedOlder)
        XCTAssertEqual(result.disconnects, 2)
        XCTAssertEqual(result.droppedEvents, 0)
        XCTAssertEqual(result.timestampAnomalies, 4)
    }

    func testModernCallbacksIncludeErrorsAndDroppedStreams() throws {
        var field = split(16, 13, 3)
        field["targets"] = 3
        field["returnedIds"] = 2
        field["callbackIdsIncludingErrors"] = 2
        field["callbackAppliedIds"] = 2
        field["callbackRejectedOlderIds"] = 1
        var first = stream.merging(split(7, 6, 1)) { _, new in new }
        var second = stream.merging(split(7, 5, 2)) { _, new in new }
        first["area"] = 1
        second["area"] = 4
        let stats: Object = ["streams": [first, second], "disconnects": 0, "droppedEvents": 2]
        for version in ["0.6.0", "0.7.0"] {
            let result = try XCTUnwrap(quality(["fieldReport": field, "signalStats": stats], version))
            XCTAssertEqual(result.callbackArrivals, 16)
            XCTAssertEqual(result.callbacksApplied, 13)
            XCTAssertEqual(result.callbacksRejectedOlder, 3)
            XCTAssertEqual(result.timestampAnomalies, 8)
            XCTAssertEqual(result.droppedEvents, 2)
            XCTAssertNil(result.deniedIDs)
        }
    }

    func testPartialSectionsKeepExplicitZerosAndSuppressIncompleteSums() throws {
        let counts = try XCTUnwrap(quality(["fieldReport": ["returnedIds": 0, "deniedIds": 0]], "0.6.0"))
        XCTAssertNil(counts.targets)
        XCTAssertEqual(counts.returnedIDs, 0)
        XCTAssertEqual(counts.deniedIDs, 0)
        XCTAssertNil(counts.callbackArrivals)
        XCTAssertNil(counts.disconnects)
        var partial = stream
        partial.removeValue(forKey: "duplicateTimestamps")
        let stats: Object = ["disconnects": 0, "streams": [stream, partial]]
        let result = try XCTUnwrap(quality(["signalStats": stats]))
        XCTAssertEqual(result.disconnects, 0)
        XCTAssertNil(result.droppedEvents)
        XCTAssertNil(result.timestampAnomalies)
        let subset: Object = ["fieldReport": split(30, 20, 10), "signalStats": ["streams": [stream]]]
        XCTAssertEqual(try quality(subset)?.timestampAnomalies, 4)
    }

    func testJSONNumbersAndErrorOnlyStreams() throws {
        let json = """
        {"fieldReport":{"targets":1,"callbackArrivals":1,"callbacksApplied":1,"callbacksRejectedOlder":0},
         "signalStats":{"streams":[{"events":0,"errors":1,"invalidTimestamps":0,
                                    "duplicateTimestamps":0,"regressedTimestamps":0}]}}
        """
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object)
        let result = try XCTUnwrap(quality(doc))
        XCTAssertEqual(result.timestampAnomalies, 0)
        XCTAssertEqual(result.callbackArrivals, 1)
        XCTAssertNil(result.returnedIDs)
        for literal in ["true", "1.0", "1e0", "9223372036854775808"] {
            let invalid = Data("{\"signalStats\":{\"disconnects\":\(literal)}}".utf8)
            malformed(try XCTUnwrap(JSONSerialization.jsonObject(with: invalid) as? Object))
        }
    }

    func testSensitiveDetailsCannotChangeProjection() throws {
        let plain = try XCTUnwrap(quality(["signalStats": ["streams": [stream]]]))
        var decorated = stream
        decorated["property"] = "0x11600204"
        decorated["area"] = 0
        decorated["detail"] = "private"
        decorated["value"] = 7654321
        let doc: Object = ["signalStats": ["streams": [decorated]], "fieldReport": ["description": "private"],
                           "results": [["id": "0x11600204", "value": 7654321] as Object], "vin": "private"]
        let result = try XCTUnwrap(quality(doc))
        XCTAssertEqual(result, plain)
        for token in ["private", "0x11600204", "7654321"] {
            XCTAssertFalse(String(reflecting: result).contains(token))
        }
    }

    func testRefusesMalformedBlocksAndCounters() {
        malformed(["fieldReport": NSNull()])
        malformed(["signalStats": "untrusted"])
        malformed(["signalStats": ["streams": [1]]])
        malformed(["signalStats": ["streams": Array(repeating: Object(), count: 257)]])
        for invalid: Any in [true, false, "1", 1.0, 0.5, NSNull(), -1, UInt64.max] {
            malformed(["fieldReport": ["targets": invalid]])
            malformed(["signalStats": ["disconnects": invalid]])
            malformed(["signalStats": ["droppedEvents": invalid]])
            malformed(["signalStats": ["streams": [["regressedTimestamps": invalid]]]])
        }
    }

    func testRejectsImpossiblePropertyCounts() {
        for field in [["targets": 4097], ["targets": 1, "returnedIds": 2], ["targets": 0, "deniedIds": 1],
                      ["targets": 0, "returnedAreas": 1],
                      ["returnedIds": 3, "returnedAreas": 2], ["returnedIds": 0, "returnedAreas": 1],
                      ["returnedIds": 2, "climateIds": 3], ["climateIds": 23],
                      ["callbackIdsIncludingErrors": 2, "callbackAppliedIds": 3],
                      ["callbackIdsIncludingErrors": 3, "callbackAppliedIds": 1, "callbackRejectedOlderIds": 1]] {
            malformed(["fieldReport": field])
        }
    }

    func testCallbackSplitIsVersionedAndConsistent() throws {
        malformed(["fieldReport": split(1, 1, 0)], "0.5.0")
        malformed(["signalStats": ["streams": [split(1, 1, 0)]]], "0.5.0")
        malformed(["fieldReport": ["callbackAppliedIds": 1]], "0.5.0")
        malformed(["fieldReport": ["callbackArrivals": 1, "callbacksApplied": 1]], "0.6.0")
        malformed(["fieldReport": split(2, 1, 2)])
        malformed(["fieldReport": split(1, 2, -1)])
        var invalid = split(1, 1, 0)
        invalid["targets"] = 0
        malformed(["fieldReport": invalid])
        invalid["targets"] = 1
        invalid["callbackRejectedOlderIds"] = 1
        malformed(["fieldReport": invalid])
        malformed(["fieldReport": split(Int.max, Int.max, 0)])
        let limit = Int(Int32.max)
        XCTAssertEqual(try quality(["fieldReport": split(limit, limit - 1, 1)])?.callbackArrivals, limit)
        malformed(["fieldReport": split(limit + 1, limit, 1)])
        let overcount = stream.merging(split(6, 5, 1)) { _, new in new }
        malformed(["signalStats": ["streams": [overcount]]])
        malformed(["fieldReport": split(7, 7, 0), "signalStats": ["streams": [split(7, 6, 1)]]])
        malformed(["fieldReport": split(7, 6, 1), "signalStats": ["streams": [stream], "droppedEvents": 1] as Object])
    }

    func testStreamTotalsCannotOverflowOrExceedEligibleEvents() throws {
        for invalid in [["events": 4, "invalidTimestamps": 2, "duplicateTimestamps": 2, "invalidArrivals": 1],
                        ["events": 0, "errors": 1, "regressedTimestamps": 1],
                        ["events": Int.max, "errors": 1],
                        ["invalidTimestamps": Int.max, "regressedTimestamps": 1]] {
            malformed(["signalStats": ["streams": [invalid]]])
        }
        let large: Object = ["events": Int.max, "invalidTimestamps": Int.max,
                             "duplicateTimestamps": 0, "regressedTimestamps": 0]
        XCTAssertEqual(try quality(["signalStats": ["streams": [large]]])?.timestampAnomalies, Int.max)
        malformed(["signalStats": ["streams": [large, stream]]])
        malformed(["signalStats": ["streams": [split(Int.max, Int.max, 1)]]])
        malformed(["signalStats": ["streams": [stream], "droppedEvents": Int.max] as Object])
    }
}
