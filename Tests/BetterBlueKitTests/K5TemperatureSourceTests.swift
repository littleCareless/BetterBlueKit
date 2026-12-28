import XCTest
@testable import BetterBlueKit

final class K5TemperatureSourceTests: XCTestCase {
    private typealias Object = [String: Any]
    private let car = ["COOLANT_PROPERTY", "OIL_PROPERTY", "COOLANT_DIAGNOSTIC", "OIL_DIAGNOSTIC"]
    private let obd = ["ECT", "ECT_1", "ECT_2", "K5_EOT", "EOT", "K5_ATF_T",
                       "K5_DUAL_CLU_ATF_T_1", "K5_DUAL_CLU_ATF_T_2"]

    private func sample(_ key: String, at ms: Int = 2_000) -> Object {
        var point: Object = ["key": key, "state": "OK", "timestampNs": 90_000_000_000 + ms * 1_000_000,
                             "elapsedMs": ms, "candidateC": 84]
        if obd.contains(key) { point["temperatureByte"] = key == "K5_EOT" ? 176 : 124 }
        return point
    }

    private func report(_ history: [Object], overriding changes: Object = [:]) throws -> K5Inspection {
        var latest = [String: Object]()
        var good = [String: Object]()
        var counts = [String: Int]()
        for point in history {
            let key = try XCTUnwrap(point["key"] as? String)
            latest[key] = point
            if point["state"] as? String == "OK" {
                good[key] = point
                counts[key, default: 0] += 1
            }
        }
        var block: Object = ["opened": 1, "car": "DISCONNECTED", "adapter": "STOPPED",
                             "latest": latest, "lastGood": good, "accepted": counts, "freshMs": 8_000,
                             "history": Array(history.suffix(240)), "dropped": max(0, history.count - 240)]
        block.merge(changes) { _, new in new }
        return try parse(block)
    }

    private func parse(_ block: Object) throws -> K5Inspection {
        let doc: Object = ["schema": 2, "catalog": "T3113C-230717", "app": "HKCar Inspector 0.7.0",
                           "profile": "inspection-070", "stopped": true, "permissions": Object(),
                           "propertyConfigs": [Object](), "results": [Object](), "powertrainTemperatures": block]
        return try K5Inspection(data: JSONSerialization.data(withJSONObject: doc))
    }

    func testStoppedSourcesKeepLastOKAsHistoryAcrossAllTwelveChannels() throws {
        let rows = try report((car + obd).map { sample($0) }).readings
        XCTAssertEqual(rows.map(\.id), car + obd)
        for row in rows {
            XCTAssertEqual(row.value, "84 °C")
            XCTAssertTrue(row.hasValue)
            XCTAssertTrue(row.note.contains("历史候选值"))
            XCTAssertEqual(row.note.contains("车机已断开"), car.contains(row.id))
            XCTAssertEqual(row.note.contains("OBD 已停止"), obd.contains(row.id))
            XCTAssertTrue(row.note.contains("开始后 2 秒"))
            XCTAssertFalse(row.note.contains("末次取得样本"))
            XCTAssertEqual(row.temperatureSamples.map(\.elapsedMilliseconds), [2_000])
        }
    }

    func testLastGoodTimeStaysSeparateFromStaleReceiptAndSourceClock() throws {
        let key = "K5_EOT"
        let stale: Object = ["key": key, "state": "STALE", "elapsedMs": 16_000,
                             "timestampNs": 100, "rejectedValue": 191]
        let noTime: Object = ["key": "OIL_PROPERTY", "state": "NO_TIME", "timestampNs": 0,
                              "elapsedMs": 18_000, "rejectedValue": 117]
        let rows = try report([sample(key), stale, noTime], overriding: ["adapter": "FINISHED"]).readings
        let oil = try XCTUnwrap(rows.first { $0.id == key })
        XCTAssertEqual(oil.value, "84 °C")
        XCTAssertTrue(oil.note.contains("过期"))
        XCTAssertTrue(oil.note.contains("OBD 采集结束"))
        XCTAssertTrue(oil.note.contains("开始后 2 秒"))
        XCTAssertFalse(oil.note.contains("16 秒"))
        XCTAssertEqual(oil.temperatureSamples.map(\.celsius), [84])
        let missing = try XCTUnwrap(rows.first { $0.id == "OIL_PROPERTY" })
        XCTAssertEqual(missing.value, "无时戳")
        XCTAssertTrue(missing.note.contains("车机已断开"))
        XCTAssertFalse(missing.hasValue)
        XCTAssertTrue(missing.temperatureSamples.isEmpty)
        XCTAssertFalse(missing.note.contains("末次有效"))
    }

    func testDiscardedEventsAreGlobalAndDoNotProduceChartPoints() throws {
        let rejected: Object = ["key": "ECT", "state": "DENIED", "elapsedMs": 0]
        let old = sample("OIL_DIAGNOSTIC", at: 1_000)
        let retained = (0..<240).map { sample("ECT", at: 2_000 + $0) }
        let history = [rejected, old] + retained
        let rows = try report(history).readings
        let oil = try XCTUnwrap(rows.first { $0.id == "OIL_DIAGNOSTIC" })
        XCTAssertTrue(oil.temperatureSamples.isEmpty)
        XCTAssertTrue(oil.note.contains("开始后 1 秒"))
        XCTAssertTrue(oil.note.contains("各温度通道共淘汰 2 条"))
        let water = try XCTUnwrap(rows.first { $0.id == "ECT" })
        XCTAssertEqual(water.temperatureSamples.count, 240)
        XCTAssertTrue(water.note.contains("各温度通道共淘汰 2 条"))
        XCTAssertThrowsError(try report(history, overriding: ["dropped": 0]))
        XCTAssertThrowsError(try report(history, overriding: ["accepted": ["OIL_DIAGNOSTIC": 2, "ECT": 241]]))
        XCTAssertThrowsError(try report([old], overriding: ["dropped": 1]))
        XCTAssertThrowsError(try report([old], overriding: ["accepted": ["OIL_DIAGNOSTIC": 2]]))
    }

    func testEvictedLastGoodCannotPostdateRetainedFailures() throws {
        let key = "OIL_PROPERTY"
        let failures: [Object] = (0..<240).map { ["key": key, "state": "STALE", "elapsedMs": 2_000 + $0] }
        let history = [sample(key, at: 1_000)] + failures
        let row = try XCTUnwrap(report(history).readings.first)
        XCTAssertTrue(row.note.contains("开始后 1 秒"))
        XCTAssertTrue(row.note.contains("过期"))
        XCTAssertTrue(row.temperatureSamples.isEmpty)
        XCTAssertThrowsError(try report(history, overriding: ["lastGood": [key: sample(key, at: 2_100)]]))
    }

    func testNoSamplesCanDescribeAttemptedCollectionWithoutInventingTemperatures() throws {
        let result = try report([], overriding: ["car": "LIMITED", "adapter": "NO_DEVICE"])
        let summary = try XCTUnwrap(result.readings.first)
        XCTAssertEqual(result.readings.count, 1)
        XCTAssertFalse(summary.hasValue)
        XCTAssertTrue(summary.temperatureSamples.isEmpty)
        XCTAssertTrue(summary.note.contains("车机接口受限"))
        XCTAssertTrue(summary.note.contains("OBD 未配对"))
        XCTAssertFalse(summary.value.contains("°C"))
        XCTAssertThrowsError(try report([], overriding: ["opened": 0, "car": "IDLE", "adapter": "IDLE"])) { error in
            XCTAssertEqual(error as? K5Inspection.Issue, .noReadings)
        }
    }

    func testUnknownSourceAndUnrelatedIdentityFieldsCannotReachReadings() throws {
        var point = sample("ECT")
        point["deviceName"] = "private-name"
        point["address"] = "private-address"
        let result = try report([point], overriding: ["adapter": "private-status", "vin": "private-vin",
                                                      "description": "private-description"])
        let water = try XCTUnwrap(result.readings.first)
        XCTAssertTrue(water.note.contains("OBD 状态未知"))
        XCTAssertFalse(String(describing: result).contains("private-"))
    }

    func testCompactSummaryDoesNotInferReceiptTimeFromTimestampOrLastFailure() throws {
        let key = "COOLANT_PROPERTY"
        var good = sample(key)
        good.removeValue(forKey: "elapsedMs")
        let latest: Object = ["key": key, "state": "NO_DATA", "elapsedMs": 8_000]
        let block: Object = ["latest": [key: latest], "lastGood": [key: good], "accepted": [key: 4]]
        let row = try XCTUnwrap(parse(block).readings.first)
        XCTAssertEqual(row.value, "84 °C")
        XCTAssertTrue(row.note.contains("历史候选值"))
        XCTAssertTrue(row.note.contains("无数据"))
        XCTAssertFalse(row.note.contains("秒"))
        XCTAssertFalse(row.note.contains("淘汰"))
        XCTAssertFalse(row.note.contains("断开"))
        XCTAssertTrue(row.temperatureSamples.isEmpty)

        // With no evictions, the last failure also takes one of the 240 slots.
        var bounded = block
        bounded["dropped"] = 0
        bounded["accepted"] = [key: 239]
        XCTAssertNoThrow(try parse(bounded))
        bounded["accepted"] = [key: 240]
        XCTAssertThrowsError(try parse(bounded))
    }

    func testOmittedSummaryTimeCanOnlyUseMatchingHistoricalEvidence() throws {
        let key = "ECT_1"
        let point = sample(key)
        var compact = point
        compact.removeValue(forKey: "elapsedMs")
        let row = try XCTUnwrap(report([point], overriding: ["latest": [key: compact],
                                                           "lastGood": [key: compact], "adapter": "OK"]).readings.first)
        XCTAssertTrue(row.note.contains("开始后 2 秒"))
        XCTAssertTrue(row.note.contains("OBD 曾有候选值"))
        compact["timestampNs"] = 1
        XCTAssertThrowsError(try report([point], overriding: ["latest": [key: compact], "lastGood": [key: compact]]))
    }

    func testInvalidCountersTimesStatesAndConflictingCopiesAreRejected() throws {
        let key = "ECT"
        let good = sample(key)
        let stale: Object = ["key": key, "state": "STALE", "elapsedMs": 3_000]
        let changes: [Object] = [
            ["dropped": -1], ["dropped": false], ["opened": Int(Int32.max) + 1], ["opened": 1.5],
            ["freshMs": 8_001], ["freshMs": true], ["car": false], ["adapter": ["name": "private"]],
            ["accepted": [key: true]], ["accepted": [key: Int(Int32.max) + 1]],
            ["latest": [key: ["key": key, "state": "STALE", "elapsedMs": 5_000] as Object]],
            ["latest": [key: ["key": key, "state": "STALE", "elapsedMs": 1_000] as Object],
             "history": [Object](), "dropped": 0]
        ]
        for invalid in changes {
            XCTAssertThrowsError(try report([good, stale], overriding: invalid)) { error in
                XCTAssertEqual(error as? K5Inspection.Issue, .malformed)
            }
        }
        let invalidTimes: [Any] = [-1, true, Int.max, 0.5]
        for elapsed in invalidTimes {
            var failure = stale
            failure["elapsedMs"] = elapsed
            XCTAssertThrowsError(try report([good, failure]))
        }
        let unknown: Object = ["key": key, "state": "private-state"]
        let fake: Object = ["key": key, "state": "DENIED", "candidateC": 100]
        XCTAssertThrowsError(try report([unknown, good]))
        XCTAssertThrowsError(try report([fake, good]))
        XCTAssertThrowsError(try report([stale, good]))
    }
}
