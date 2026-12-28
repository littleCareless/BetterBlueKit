import XCTest
@testable import BetterBlueKit

final class K5InspectionTests: XCTestCase {
    typealias Object = [String: Any]

    private func row(_ id: String, _ value: Any, area: Int = 0, kind: String = "INT32") -> Object {
        ["id": id, "area": area, "state": "OK", "source": "snapshot", "expected": kind,
         "timestampNs": "10900000000", "value": value, "callbacks": 0]
    }

    private func report(_ rows: [Object], overriding: Object = [:]) throws -> K5Inspection {
        let ids = Set(rows.compactMap { $0["id"] as? String })
        var doc: Object = ["schema": 2, "catalog": "T3113C-230717", "app": "HKCar Inspector 0.7.0",
                           "profile": "inspection-070", "stopped": true, "permissions": Object(),
                           "propertyConfigs": ids.map { ["id": $0, "access": 1] as Object }, "results": rows]
        doc.merge(overriding) { _, new in new }
        return try K5Inspection(data: JSONSerialization.data(withJSONObject: doc))
    }

    func testOfflineReferenceOnlyIncludesAllowedProperties() throws {
        let guide = K5Inspection.headUnitParameters
        XCTAssertEqual(guide.count, 125)
        XCTAssertEqual(guide.compactMap { $0.decimalID.flatMap(UInt32.init) }, K5Inspection.catalog.keys.sorted())
        XCTAssertEqual(Set(guide.map(\.id)).count, guide.count)
        XCTAssertFalse(guide.contains { $0.id == "0x11600204" })
        for field in guide {
            let key = try XCTUnwrap(field.decimalID.flatMap(UInt32.init))
            let source = try XCTUnwrap(K5Inspection.catalog[key])
            XCTAssertTrue(field.matches("  " + field.id.lowercased() + "\n"))
            XCTAssertTrue(field.matches(String(key)))
            XCTAssertEqual(field.group, source.group)
            XCTAssertEqual(field.title, source.title)
            XCTAssertTrue(field.format.contains(source.kind.rawValue))
            XCTAssertFalse(field.explanation.isEmpty || field.areas.isEmpty)
        }
        let cloud = K5Inspection.batteryParameters
        XCTAssertEqual(cloud.count, 7)
        XCTAssertTrue(cloud.allSatisfy { $0.decimalID == nil && $0.areas.isEmpty && $0.examples.isEmpty })
        XCTAssertTrue(Set(cloud.map(\.id)).isDisjoint(with: guide.map(\.id)))
        XCTAssertEqual(cloud.filter { $0.matches("batsoc") }.map(\.id), ["battery.batSoc"])
        XCTAssertEqual(cloud.filter { $0.matches("4007") }.map(\.title), ["放电保护"])
        XCTAssertTrue(guide.filter { $0.matches("soc") }.contains { $0.id == "0x2140A018" && $0.examples.isEmpty })
    }

    func testEvidenceSurvivesReportInterpretation() throws {
        let fields = K5Inspection.headUnitParameters
        XCTAssertEqual(fields.filter { $0.evidence == .documented }.count, 100)
        XCTAssertEqual(fields.filter { $0.evidence == .derived }.count, 9)
        XCTAssertEqual(fields.filter { $0.evidence == .unverified }.count, 16)
        XCTAssertTrue(K5Inspection.batteryParameters.allSatisfy { $0.evidence == nil })
        let result = try report([row("0x21402016", 1), row("0x25402018", 3, area: 1),
                                 row("0x21402007", 3), row("0x2140A018", 127)])
        func record(_ id: String) throws -> K5Inspection.Reading {
            try XCTUnwrap(result.readings.first { $0.id.hasPrefix(id) })
        }
        XCTAssertTrue(try record("0x21402016").note.contains("原值 1 · 车机支持或编码待核实"))
        XCTAssertTrue(try record("0x25402018").note.contains("原值 3 · 根据资料推断"))
        XCTAssertEqual(try record("0x21402007").value, "可能正在自诊断")
        XCTAssertEqual(try record("0x2140A018").value, "原值 127")
        XCTAssertTrue(try record("0x2140A018").note.contains("不代表电压或 SOC"))
    }

    func testBatterySignalDefinitionsDoNotSupplyReadingsOrCloudCodes() throws {
        let signals = K5Inspection.batterySignalDefinitions
        let ids = Set(signals.map(\.id))
        XCTAssertEqual(ids.count, 20)
        XCTAssertEqual(signals.count, ids.count)
        XCTAssertTrue(ids.isDisjoint(with: K5Inspection.headUnitParameters.map(\.id)))
        XCTAssertTrue(ids.isDisjoint(with: K5Inspection.batteryParameters.map(\.id)))
        XCTAssertTrue(signals.allSatisfy {
            $0.decimalID == nil && $0.examples.isEmpty && $0.areas.isEmpty &&
                $0.format.contains("无对应属性") && $0.group == .power && $0.matches($0.id.lowercased())
        })
        XCTAssertTrue(try XCTUnwrap(signals.first { $0.id == "BAT_SOH" }).explanation.contains("不能当作健康百分比"))
        XCTAssertTrue(try XCTUnwrap(signals.first { $0.id == "BS2_SOC" }).matches("荷电状态"))
        XCTAssertTrue(try XCTUnwrap(signals.first { $0.id == "Batt_SoC" }).matches("8 位"))
        let samples = ids.map { row($0, 72) } + [row("battery.batSoc", 72)]
        XCTAssertThrowsError(try report(samples)) { XCTAssertEqual($0 as? K5Inspection.Issue, .noReadings) }
        let power = try report(samples + [row("0x2140A018", 255)]).readings
        XCTAssertEqual(power.map(\.value), ["原值 255"])
        XCTAssertEqual(power.map(\.quality), [.raw])
    }

    func testReferenceExamplesRespectAreasAndDecoder() throws {
        let guide = K5Inspection.headUnitParameters
        func entry(_ id: String) throws -> K5Inspection.Parameter {
            try XCTUnwrap(guide.first { $0.id == id })
        }
        let driver = try entry("0x25402001")
        XCTAssertTrue(driver.matches("主驾") && driver.matches("空调设定") && driver.matches("25402001"))
        XCTAssertEqual(driver.areas, ["主驾 1", "副驾 4"])
        XCTAssertTrue(driver.examples.contains("1 → 最低温") && driver.examples.contains("254 → 最高温"))
        XCTAssertEqual(try entry("0x23402008").areas, ["前挡 1", "后窗 2"])
        XCTAssertEqual(try entry("0x23403018").areas, ["左前 16", "右前 64", "左后 256", "右后 1024"])
        XCTAssertEqual(try entry("0x26403001").areas.last, "后备箱 536870912")
        XCTAssertTrue(try entry("0x25402017").examples.contains("2 → 仅加热"))
        XCTAssertTrue(try entry("0x25402018").examples.contains("2 → 关闭"))
        XCTAssertTrue(try entry("0x25402018").explanation.contains("只适用于前排"))
        XCTAssertTrue(try entry("0x11200405").examples.contains("true → 低油量提示"))
        for key in ["0x11200402", "0x11400400", "0x11600207", "0x21406003", "0x26403001", "0x23403018"] {
            XCTAssertTrue(try entry(key).examples.isEmpty)
        }
    }

    func testFullInspectorCatalogPreservesDistinctAreasAndIgnoresPrivateFields() throws {
        let areas: [UInt32: [Int]] = [
            0x15200505: [117], 0x15200508: [117], 0x1520050A: [117], 0x15400500: [117],
            0x23402008: [1, 2], 0x25402001: [1, 4], 0x25402002: [1, 4],
            0x25402017: [1, 4, 16, 64], 0x25402018: [1, 4, 16, 64],
            0x26403001: [1, 4, 16, 64, 536870912], 0x23403018: [16, 64, 256, 1024]
        ]
        var samples = [Object]()
        var configs = [Object]()
        XCTAssertEqual(K5Inspection.catalog.count, 125)
        for (key, definition) in K5Inspection.catalog {
            let id = String(format: "0x%08X", key)
            let positions = areas[key] ?? [0]
            configs.append(["id": id, "access": 1, "areaIdsKnown": true,
                            "areaIds": positions == [0] ? [] : positions])
            let value: Any
            switch definition.kind {
            case .int: value = 0
            case .flag: value = false
            case .float: value = key == 0x11600207 ? 10 : 10.5
            }
            for position in positions {
                var sample = row(id, value, area: position, kind: definition.kind.rawValue)
                sample["callbackArrivals"] = 0
                sample["callbacksApplied"] = 0
                sample["callbacksRejectedOlder"] = 0
                sample["detail"] = "private note"
                samples.append(sample)
            }
        }
        let hidden = [row("0x11600204", "[里程已隐藏]", kind: "FLOAT"),
                      row("0x2E705003", "private frame", kind: "BYTES"),
                      row("0xDEADBEEF", "private metadata")]
        let result = try report(samples + hidden, overriding: ["propertyConfigs": configs])
        XCTAssertEqual(result.readings.count, samples.count)
        XCTAssertEqual(Set(result.readings.map(\.id)).count, samples.count)
        XCTAssertTrue(result.readings.allSatisfy(\.hasValue))
        XCTAssertFalse(String(describing: result).contains("private"))
    }

    func testSupportedVersionPairsAndStoppedOnly() throws {
        let r = [row("0x2140A018", 127)]
        for minor in 4...7 {
            let sample = try report(r, overriding: ["profile": "inspection-0\(minor)0", "app": "HKCar Inspector 0.\(minor).0"])
            XCTAssertEqual(sample.version, "0.\(minor).0")
            XCTAssertEqual(sample.title, "HKCar Inspector 0.\(minor).0")
            XCTAssertFalse(sample.isSelfCheck)
            XCTAssertEqual(sample.readings.first?.value, "原值 127")
        }
        for invalid: Object in [["profile":"inspection-050"], ["catalog":"T3113C-221018"],
                                ["stopped": 1], ["stopped": false], ["schema": true], ["permissions": "private"]] {
            XCTAssertThrowsError(try report(r, overriding: invalid))
        }
        XCTAssertThrowsError(try K5Inspection(data: Data()))
        XCTAssertThrowsError(try K5Inspection(data: Data(count: K5Inspection.maximumBytes + 1)))
        XCTAssertThrowsError(try K5Inspection(data: Data([0x01,0xFF])))
    }

    private func selfCheck(overrides: Object = [:]) throws -> K5Inspection {
        let keys = ["baseline", "compat", "carplay", "codecs", "effects", "bluetooth", "settings", "nodes", "trust", "gnss"]
        var modules = Dictionary(uniqueKeysWithValues: keys.map { ($0, ["status": "ok"]) })
        modules["nodes"] = ["status": "limit", "summary": "private SoC 64°C"]
        modules["gnss"] = ["status": "idle"]
        var doc: Object = ["schema": 2, "app": "HKCar Inspector 0.4.0", "edition": "youth-ui-040",
                           "catalog": "T3113C-230717", "androidApi": 28, "stopped": true, "modules": modules,
                           "fieldReport": Object(), "permissions": Object(),
                           "probes040": ["B01": "limit", "B05": "pass", "B24": "missing"]]
        doc.merge(overrides) { _, value in value }
        return try K5Inspection(data: JSONSerialization.data(withJSONObject: doc))
    }

    func testDesktopSelfCheckRetainsOnlyModuleStatesAndCounts() throws {
        let result = try selfCheck()
        XCTAssertTrue(result.isSelfCheck)
        XCTAssertEqual(result.readings.count, 11)
        XCTAssertTrue(result.readings.allSatisfy { $0.group == .headUnit })
        XCTAssertEqual(result.readings.first?.note, "通过 1 项 · 受限 1 项 · 缺样 1 项")
        XCTAssertEqual(result.readings.first { $0.id == "nodes" }?.value, "受限")
        XCTAssertEqual(result.readings.first { $0.id == "gnss" }?.hasValue, false)
        XCTAssertFalse(String(describing: result).contains("private"))
        XCTAssertFalse(String(describing: result).contains("64°C"))
    }

    func testDesktopSelfCheckCannotMasqueradeAsVehicleReport() {
        for overrides: Object in [["stopped": 1], ["androidApi": 33], ["edition": "foreign"], ["modules": [:]],
                                  ["probes040": ["B02": "pass"]], ["probes040": ["B01": "private"]],
                                  ["profile": "inspection-070"], ["results": [row("0x2140A018", 42)]]] {
            XCTAssertThrowsError(try selfCheck(overrides: overrides))
        }
    }

    func testTextLimitHasDedicatedMessage() {
        var data = Data("凯酷桌面 · 只读诊断".utf8)
        data.append(Data(count: K5Inspection.maximumTextBytes))
        XCTAssertThrowsError(try K5Inspection(data: data)) { error in
            XCTAssertEqual(error as? K5Inspection.Issue, .textSize)
        }
    }

    func testNoUntrustedTextMetadataOrHiddenMileage() throws {
        var r = row("0x2140A018", -1)
        r["label"] = "private"
        r["detail"] = "private"
        let valid = try report([r, row("0x11600204", "private"), row("0x21401005", 80),
                                row("0x21407003", 81), row("sysprop.serial", "private")])
        XCTAssertEqual(valid.readings.count, 1)
        XCTAssertFalse(String(describing: valid).contains("private"))
        XCTAssertEqual(valid.readings[0].title, "蓄电池电源态")
        XCTAssertFalse(valid.readings[0].value.contains("%"))
        XCTAssertThrowsError(try report([row("0x11600204", 123456)]))
    }

    func testConfigAndProvenance() throws {
        var r = row("0x21402016", 1)
        XCTAssertFalse(try report([r], overriding: ["propertyConfigs": []]).readings[0].hasValue)
        XCTAssertThrowsError(try report([r, r]))
        XCTAssertThrowsError(try report([r], overriding: ["propertyConfigs": [
            ["id":"0x21402016", "access":1], ["id":"0x21402016", "access":3]
        ]]))
        r["source"] = "event"
        XCTAssertFalse(try report([r]).readings[0].hasValue)
        r["callbacks"] = 1
        r["subscription"] = "registered"
        r["callbackArrivals"] = 1
        r["callbacksApplied"] = 1
        r["callbacksRejectedOlder"] = 0
        XCTAssertEqual(try report([r]).readings[0].value, "开启")
        r["callbacksRejectedOlder"] = 1
        XCTAssertThrowsError(try report([r]))
    }

    func testInvalidTypeValuesAndUnavailable() throws {
        for invalid: Any in [true, "1", NSNull(), 4.5, Int.max] {
            XCTAssertThrowsError(try report([row("0x21402016", invalid)]))
        }
        XCTAssertThrowsError(try report([row("0x15200505", 1, area: 117, kind: "BOOLEAN")]))
        XCTAssertThrowsError(try report([row("0x11600207", true, kind: "FLOAT")]))
        XCTAssertThrowsError(try report([row("0x21402016", 1, kind: "FLOAT")]))
        var r = row("0x21402016", 1)
        r["timestampNs"] = "0"
        XCTAssertEqual(try report([r]).readings[0].value, "原值 1")
        r["state"] = "DENIED"
        XCTAssertEqual(try report([r]).readings[0].value, "读取被拒")
        r["state"] = "private"
        XCTAssertEqual(try report([r]).readings[0].value, "未取得读数")
    }

    func testAreasAndUnknownOpenCodes() throws {
        let reports = try report([row("0x26403001", 0, area: 16), row("0x23403018", 1, area: 16),
                                  row("0x26403001", 3, area: 536870912), row("0x23403018", 1, area: 1)])
        let rows = reports.readings
        XCTAssertEqual(rows[0].title, "左后门开闭信号")
        XCTAssertEqual(rows[1].title, "左前车窗开合信号")
        XCTAssertEqual(rows[2].title, "后备箱开闭信号")
        XCTAssertEqual(rows[0].value, "原值 0")
        XCTAssertEqual(rows[1].value, "原值 1")
        XCTAssertFalse(rows[3].hasValue)
        let cfg: Object = ["id":"0x26403001", "access":1, "areaIdsKnown":true, "areaIds":[1,4]]
        let wrong = try report([row("0x26403001", 2, area: 16)], overriding: ["propertyConfigs":[cfg]])
        XCTAssertFalse(wrong.readings[0].hasValue)
    }

    func testHVACAndSeatConfigurationAreNotCloudStates() throws {
        let rows = try report([row("0x25402001", 16, area: 1), row("0x25402001", 254, area: 4),
                               row("0x21402003", 70), row("0x25402017", 2, area: 1),
                               row("0x25402018", 2, area: 1), row("0x25402018", 8, area: 4),
                               row("0x25402018", 8, area: 16), row("0x15400500", 9, area: 117),
                               row("0x15200505", false, area: 117, kind: "BOOLEAN"),
                               row("0x25402017", 6, area: 4)]).readings
        XCTAssertEqual(rows.map(\.value), ["22 °C", "最高温", "30 °C", "仅加热", "关闭", "加热 3 挡", "原值 8", "8 挡", "关闭", "加热和通风"])
    }

    func testSeatAndWheelNeedUsableMatchingEquipmentInSameReport() throws {
        let driver = row("0x25402018", 5, area: 1)
        let passenger = row("0x25402018", 6, area: 4)
        let wheel = row("0x1140050D", 1)
        let rows = try report([driver, passenger, wheel, row("0x25402017", 2, area: 1),
                               row("0x25402017", 3, area: 4), row("0x21402022", 0)]).readings
        XCTAssertEqual(rows.prefix(3).map(\.quality), [.raw, .raw, .raw])
        XCTAssertTrue(rows[0].note.contains("冲突"))
        XCTAssertTrue(rows[1].note.contains("冲突"))
        var stale = row("0x25402017", 5, area: 1)
        stale["timestampNs"] = "0"
        var denied = row("0x21402022", 1)
        denied["state"] = "DENIED"
        let staleRows = try report([driver, passenger, wheel, stale, denied]).readings
        XCTAssertEqual(staleRows.map(\.quality), [.raw, .raw, .raw, .raw, .missing])
        let valid = try report([driver, passenger, wheel, row("0x25402017", 4, area: 1),
                                row("0x21402022", 1)]).readings
        XCTAssertEqual(valid.prefix(3).map(\.value), ["通风 3 挡", "原值 6", "开启"])
        XCTAssertEqual(try report([driver, wheel]).readings.map(\.quality), [.raw, .raw])
    }

    func testPurifierAndPreferredUnitsDoNotModifyOtherMeasurements() throws {
        let rows = try report([row("0x21402006", 2), row("0x21408001", 2), row("0x21402003", 62)]).readings
        XCTAssertEqual(rows.map(\.value), ["报告标为不支持", "华氏", "22 °C"])
        XCTAssertEqual(try report([row("0x21402006", 3), row("0x21408001", 0)]).readings.map(\.quality), [.raw, .raw])
    }

    func testReservedOrOutOfRangeSignalsStayVisibleButAreNotReadings() throws {
        let invalid: [Object] = [row("0x11600207", 511, kind: "FLOAT"), row("0x11600207", 10.5, kind: "FLOAT"),
                                 row("0x11600207", -1, kind: "FLOAT"), row("0x21406003", 256),
                                 row("0x21406005", 4), row("0x11400400", 16), row("0x26403001", 4, area: 1)]
        for sample in invalid + [16383.5, 16383.75, 16384, 10.3, -1].map({ row("0x11600305", $0, kind: "FLOAT") }) {
            let stored = try report([sample]).readings[0]
            XCTAssertEqual(stored.quality, .invalid, stored.id)
            XCTAssertFalse(stored.hasValue)
            XCTAssertTrue(stored.value.hasPrefix("原值 "))
            XCTAssertFalse(stored.value.contains("rpm"))
        }
        let valid = try report([row("0x11600305", 16383.25, kind: "FLOAT"), row("0x11600207", 510, kind: "FLOAT"),
                                row("0x21406003", 255), row("0x21406005", 3)]).readings
        XCTAssertEqual(valid.map(\.quality), [.interpreted, .raw, .raw, .raw])
        XCTAssertEqual(valid[0].value, "16383.25 rpm")
    }

    func testNoParkedOrSpeedInference() throws {
        let rows = try report([row("0x11600207", 511, kind: "FLOAT"), row("0x11400400", 7),
                               row("0x21408035", 1), row("0x21408042", 2)], overriding: [
                                "propertyConfigs": [["id":"0x21408035", "access":3], ["id":"0x21408042", "access":1]]
                               ]).readings
        XCTAssertTrue(rows[0].note.contains("疑似无效"))
        XCTAssertEqual(rows[1].value, "原值 7")
        XCTAssertEqual(rows[2].title, "胎压显示单位")
        XCTAssertEqual(rows[3].title, "油耗自动重置设置")
    }

    private func climateRow(_ code: Any, time: Int, area: Int = 1, key: String = "0x25402001",
                            freshness: String = "FIRST", eligible: Bool = true) -> Object {
        ["id": key, "area": area, "value": code, "timestampNs": String(time), "state": "OK",
         "eligible": eligible, "freshness": freshness, "detail": "private"]
    }

    private func stage(_ phase: String, _ rows: [Object], epoch: Int = 0, ms: Int = 0,
                       compared: Int = 0, changed: Int = 0) -> Object {
        ["stage": phase, "epoch": epoch, "results": rows, "elapsedMs": ms,
         "comparable": compared, "changed": changed]
    }

    func testStandalone040CannotMixWithSelfCheckOrClaimVerifiedComparisons() throws {
        let old: Object = ["profile": "inspection-040", "app": "HKCar Inspector 0.4.0"]
        var temp = row("0x25402001", 16, area: 1)
        temp.removeValue(forKey: "timestampNs")
        let fan = row("0x15200505", true, area: 117, kind: "BOOLEAN")
        let frames: [Object] = [
            ["stage": "基线", "results": [temp, fan], "comparable": 75, "changed": 99],
            ["stage": "调整后", "elapsedMs": 800, "results": [row("0x25402001", 254, area: 1)]],
            ["stage": "恢复后", "results": [row("0x25402001", 255, area: 1)]]
        ]
        let stages = try report([], overriding: old.merging(["climateStages": frames]) { _, v in v }).climateStages
        XCTAssertEqual(stages.map(\.elapsedMilliseconds), [nil, 800, nil])
        XCTAssertTrue(stages.allSatisfy { $0.isHistoricalOnly && $0.baselineID == nil && $0.compared == 0 && $0.changed == 0 })
        XCTAssertEqual(stages.flatMap(\.observations).map(\.comparison), [.historical, .historical, .historical, .unavailable])
        XCTAssertEqual(stages[0].observations.map(\.value), ["22 °C", "开启"])
        XCTAssertTrue(stages[0].observations[1].interpretationNote?.contains("true") == true)
        XCTAssertEqual(stages[2].observations[0].interpretationNote, "原值 255")
        for extra: Object in [["edition": "youth-ui-040"], ["edition": "other"], ["profile": "inspection-050"],
                              ["modules": Object()], ["probes040": Object()], ["stopped": false],
                              ["powertrainTemperatures": Object()]] {
            XCTAssertThrowsError(try report([temp], overriding: old.merging(extra) { _, v in v }))
        }
    }

    func testLegacyClimateRejectsInvalidSamplesWithoutExposingFileText() throws {
        let r = row("0x25402001", 16, area: 1)
        let invalid = [r.merging(["value": false]) { _, v in v }, r.merging(["value": "private"]) { _, v in v },
                       r.merging(["value": Int64.max]) { _, v in v }, r.merging(["area": 117]) { _, v in v },
                       r.merging(["timestampNs": true]) { _, v in v }, r.merging(["freshness": "FIRST"]) { _, v in v },
                       r.merging(["eligible": true]) { _, v in v }, r.merging(["id": "0x2140A018", "area": 0]) { _, v in v }]
        let frame: Object = ["stage": "基线", "results": [r]]
        for invalidRows in invalid.map({ [$0] }) + [[r, r], [], Array(repeating: r, count: 12)] {
            let bad = frame.merging(["results": invalidRows]) { _, v in v }
            XCTAssertThrowsError(try K5Inspection.climateHistory([bad], legacy: true))
        }
        for extra: Object in [["epoch": 0], ["stage": "unknown"], ["elapsedMs": -1], ["elapsedMs": false]] {
            XCTAssertThrowsError(try K5Inspection.climateHistory([frame.merging(extra) { _, v in v }], legacy: true))
        }
        XCTAssertThrowsError(try K5Inspection.climateHistory(Array(repeating: frame, count: 25), legacy: true))
    }

    func testClimateStagesKeepZonesSeparateAndCompareOnlyAgainstBaseline() throws {
        let frames = [
            stage("基线", [climateRow(16, time: 1), climateRow(18, time: 1, area: 4)]),
            stage("调整后", [climateRow(1, time: 20, freshness: "ADVANCED"),
                           climateRow(18, time: 19, area: 4, freshness: "ADVANCED")],
                  ms: 1200, compared: 2, changed: 1),
            stage("恢复后", [climateRow(16, time: 30, freshness: "ADVANCED"),
                           climateRow(254, time: 31, area: 4, freshness: "ADVANCED")],
                  ms: 1400, compared: 2, changed: 1)
        ]
        for minor in 5...7 {
            let result = try report([row("0x25402001", 14, area: 1)], overriding: [
                "profile": "inspection-0\(minor)0", "app": "HKCar Inspector 0.\(minor).0", "climateStages": frames])
            XCTAssertEqual(result.readings.count, 1)
            XCTAssertEqual(result.readings[0].value, "21 °C")
            let stages = result.climateStages
            XCTAssertEqual(stages.map(\.baselineID), [1, 1, 1])
            XCTAssertEqual(stages.map(\.elapsedMilliseconds), [0, 1200, 1400])
            XCTAssertEqual(stages[1].observations.map(\.title), ["主驾空调设定", "副驾空调设定"])
            XCTAssertEqual(stages[1].observations.map(\.value), ["最低温", "23 °C"])
            XCTAssertEqual(stages[1].observations.map(\.comparison), [.changed(from: "22 °C"), .unchanged])
            XCTAssertEqual(stages[2].observations.map(\.comparison), [.unchanged, .changed(from: "23 °C")])
            XCTAssertEqual(stages[2].observations.map(\.adjustedValueBeforeReturn), ["最低温", nil])
            XCTAssertFalse(stages.contains(where: \.isHistoricalOnly))
            XCTAssertEqual(stages[2].observations.last?.value, "最高温")
            XCTAssertFalse(String(describing: result).contains("private"))
        }
    }

    func testClimateIntervalsDoNotBridgeReconnectionOrInvalidReference() throws {
        let frames = [
            stage("基线", [climateRow(16, time: 10)]),
            stage("调整后", [climateRow(6, time: 10, freshness: "DUPLICATE", eligible: false)]),
            stage("调整后", [climateRow(1, time: 8, freshness: "REGRESSED", eligible: false)]),
            stage("基线", [climateRow(255, time: 12, freshness: "ADVANCED", eligible: false)]),
            stage("恢复后", [climateRow(16, time: 13, freshness: "ADVANCED")]),
            stage("基线", [climateRow(16, time: 14, freshness: "ADVANCED")]),
            stage("调整后", [climateRow(254, time: 1)], epoch: 1),
            stage("基线", [climateRow(1, time: 0, freshness: "MISSING", eligible: false)], epoch: 1)
        ]
        let history = try report([], overriding: ["climateStages": frames]).climateStages
        XCTAssertEqual(history.map(\.baselineID), [1, 1, 1, 4, 4, 6, nil, 8])
        XCTAssertTrue(history.allSatisfy { $0.changed == 0 && $0.compared == 0 })
        XCTAssertEqual(history.flatMap(\.observations).map(\.comparison), [
            .reference, .unavailable, .unavailable, .unavailable, .noReference, .reference, .noReference, .unavailable])
        XCTAssertEqual(history[1].observations.first?.value, "时间戳重复")
        XCTAssertEqual(history[2].observations.first?.value, "时间戳回退")
        XCTAssertEqual(history[1].observations.first?.interpretationNote, "原值 6")
        XCTAssertEqual(history[3].observations.first?.interpretationNote, "原值 255")
        XCTAssertTrue(history.flatMap(\.observations).allSatisfy { $0.adjustedValueBeforeReturn == nil })
    }

    func testClimateHistoryIncludesAllElevenProbeChannelsAndHandlesDeniedReads() throws {
        let inputs: [(String, Int, Any)] = [
            ("0x25402001", 1, 1), ("0x25402001", 4, 254), ("0x21402016", 0, 2), ("0x15400500", 117, 9),
            ("0x21402005", 0, 4), ("0x15200508", 117, false), ("0x23402008", 1, 1), ("0x23402008", 2, 0),
            ("0x1520050A", 117, true), ("0x15200505", 117, true), ("0x21402007", 0, 2)]
        let rows = inputs.map { climateRow($0.2, time: 20, area: $0.1, key: $0.0) }
        var denied = climateRow(1, time: 0, freshness: "NO_VALUE", eligible: false)
        denied["state"] = "DENIED"
        denied.removeValue(forKey: "value")
        let frames = [stage("基线", rows), stage("调整后", [denied])]
        let history = try report([], overriding: ["climateStages": frames]).climateStages
        XCTAssertEqual(history[0].observations.map(\.value), [
            "最低温", "最高温", "关闭", "8 挡", "吹脚和前挡", "关闭", "开启", "关闭", "开启", "开启", "风机关闭"])
        XCTAssertEqual(history[0].observations.compactMap(\.interpretationNote).count, 4)
        XCTAssertEqual(history[0].observations[2].interpretationNote, "原值 2 · 车机支持或编码待核实")
        XCTAssertNil(history[1].observations.first?.interpretationNote)
        XCTAssertEqual(history[1].observations.first?.value, "读取被拒")
        XCTAssertEqual(history[1].observations.first?.comparison, .unavailable)
    }

    func testClimateHistoryRejectsImpersonatedFreshnessCountsAndUnknownChannels() throws {
        let first = climateRow(6, time: 10)
        let base = stage("基线", [first], ms: 100)
        let fakeTime = climateRow(9, time: 9, freshness: "ADVANCED")
        let invalid: [[Object]] = [
            [stage("基线", [first, first])], [stage("基线", [])], [stage("private", [first])],
            [stage("基线", [climateRow(1, time: 0)])], [stage("基线", [climateRow(255, time: 2)])],
            [stage("基线", [climateRow(16, time: 3, area: 64)])],
            [stage("基线", [climateRow(true, time: 3)])],
            [stage("基线", [climateRow(1, time: 3, area: 117, key: "0x15200505")])],
            [stage("基线", [climateRow(0, time: 7, area: 0, key: "0x2140A018")])],
            [base, stage("调整后", [fakeTime], ms: 200, compared: 1, changed: 1)],
            [base, stage("调整后", [climateRow(6, time: 11, freshness: "ADVANCED")], ms: 101)],
            [base, stage("调整后", [first], epoch: 1, ms: 80)],
            [stage("基线", [first], epoch: 1), stage("调整后", [first])],
            Array(repeating: base, count: 25)
        ]
        for frames in invalid {
            XCTAssertThrowsError(try report([], overriding: ["climateStages": frames]))
        }
        let full = (0..<24).map { stage("基线", [first], epoch: $0) }
        XCTAssertEqual(try report([], overriding: ["climateStages": full]).climateStages.count, 24)
    }

    func testRecoveredReportsRetainTheirIncompleteCaptureWarning() throws {
        let rows = [row("0x2140A018", 127)]
        XCTAssertNil(try report(rows).recoveryNotice)
        for flag in [true, false] {
            let recovery = try report(rows, overriding: ["recovered": true, "stoppedAtSave": flag])
            XCTAssertTrue(recovery.recoveryNotice?.contains(flag ? "已停止采集" : "仍在采集") == true)
        }
        XCTAssertTrue(try report(rows, overriding: ["recovered": true]).recoveryNotice?.contains("状态未知") == true)
        XCTAssertThrowsError(try report(rows, overriding: ["recovered": true, "stoppedAtSave": 1]))
        XCTAssertThrowsError(try report(rows, overriding: ["recovered": true, "stopped": false]))
        XCTAssertThrowsError(try selfCheck(overrides: ["climateStages": []]))
    }

    func testTemperatureHistoryAndStaleLatestAreSeparate() throws {
        let latest: Object = ["key": "K5_EOT", "state": "STALE"]
        var candidate: Object = ["key": "K5_EOT", "state": "OK", "timestampNs": 98765432100,
                                 "candidateC": 87, "temperatureByte": 180]
        func snapshot() throws -> K5Inspection {
            let block: Object = ["latest":["K5_EOT":latest], "lastGood":["K5_EOT":candidate], "accepted":["K5_EOT":4]]
            return try report([], overriding: ["powertrainTemperatures":block])
        }
        let rows = try snapshot().readings
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].value, "87 °C")
        XCTAssertTrue(rows[0].note.contains("过期"))
        candidate["candidateC"] = 88
        XCTAssertThrowsError(try snapshot())
        candidate["temperatureByte"] = 255
        XCTAssertThrowsError(try snapshot())
        candidate["temperatureByte"] = nil
        candidate["timestampNs"] = 0
        XCTAssertThrowsError(try snapshot())
    }

    private func temperature(_ key: String, _ ms: Int, _ celsius: Double, byte: Int? = nil) -> Object {
        var record: Object = ["key": key, "state": "OK", "elapsedMs": ms,
                              "timestampNs": 10_000_000_000 + ms * 1_000_000, "candidateC": celsius]
        if let byte { record["temperatureByte"] = byte }
        return record
    }

    private func temperatureReport(_ history: [Object], latest: [String: Object],
                                   good: [String: Object], totals: [String: Int]) throws -> K5Inspection {
        let block: Object = ["history": history, "latest": latest, "lastGood": good, "accepted": totals]
        return try report([], overriding: ["powertrainTemperatures": block])
    }

    func testTemperaturePointsAreScopedToTheirOwnSourceAndElapsedTime() throws {
        let first = temperature("K5_EOT", 0, -3, byte: 60)
        let second = temperature("K5_EOT", 5250, 12.75, byte: 81)
        let other = temperature("OIL_PROPERTY", 450, 40)
        let old: Object = ["key": "K5_EOT", "state": "STALE", "elapsedMs": 6000,
                           "rejectedValue": 165, "extra": "private"]
        let missing: Object = ["key": "ECT", "state": "NO_TIME", "elapsedMs": 2000]
        let latest = ["K5_EOT": old, "OIL_PROPERTY": other, "ECT": missing]
        let valid = ["K5_EOT": second, "OIL_PROPERTY": other]
        let parsed = try temperatureReport([first, other, missing, second, old], latest: latest, good: valid,
                                           totals: ["K5_EOT": 16, "OIL_PROPERTY": 1])
        let rows = Dictionary(uniqueKeysWithValues: parsed.readings.map { ($0.id, $0) })
        let oil = try XCTUnwrap(rows["K5_EOT"])
        XCTAssertEqual(oil.temperatureSamples.map(\.celsius), [-3, 12.75])
        XCTAssertEqual(oil.temperatureSamples.map(\.elapsedMilliseconds), [0, 5250])
        XCTAssertTrue(oil.note.contains("16") && oil.note.contains("过期"))
        XCTAssertEqual(rows["OIL_PROPERTY"]?.temperatureSamples.map(\.celsius), [40])
        XCTAssertEqual(rows["ECT"]?.temperatureSamples, [])
        XCTAssertEqual(rows["ECT"]?.hasValue, false)
        XCTAssertFalse(String(describing: parsed).contains("private"))
    }

    func testTemperatureConflictsAndImpossibleHistoryAreRejected() throws {
        let key = "K5_ATF_T"
        let first = temperature(key, 500, 55, byte: 95)
        let last = temperature(key, 2000, 65, byte: 105)
        func parse(_ history: [Object], latest: Object? = nil, count: Int = 2) throws -> K5Inspection {
            try temperatureReport(history, latest: [key: latest ?? last], good: [key: last], totals: [key: count])
        }
        XCTAssertEqual(try parse([first, last]).readings.first?.temperatureSamples.count, 2)
        XCTAssertThrowsError(try parse([first, last], count: 1))
        XCTAssertThrowsError(try parse([first, last], latest: first))
        XCTAssertThrowsError(try parse([first]))
        XCTAssertThrowsError(try parse([last, first, last], count: 3))
        XCTAssertThrowsError(try parse([temperature(key, 500, 90, byte: 95), last]))
        XCTAssertThrowsError(try parse([temperature(key, 500, 55), last]))
        XCTAssertThrowsError(try parse([temperature(key, -5, 55, byte: 95), last]))
        XCTAssertThrowsError(try parse([temperature("ECT", 5, 55, byte: 95), last]))
        XCTAssertThrowsError(try parse(Array(repeating: last, count: 241), count: 241))
        XCTAssertThrowsError(try parse([last, last]))
    }

    func testBoundedTemperatureHistoryDoesNotInventDiscardedSamples() throws {
        let key = "COOLANT_DIAGNOSTIC"
        let points = (0..<240).map { temperature(key, $0 * 50, 80 + Double($0 % 5)) }
        let good = try XCTUnwrap(points.last)
        let parsed = try temperatureReport(points, latest: [key: good], good: [key: good], totals: [key: 1000])
        let series = try XCTUnwrap(parsed.readings.first?.temperatureSamples)
        XCTAssertEqual(series.count, 240)
        XCTAssertEqual(Set(series.map(\.id)).count, 240)
        XCTAssertEqual(series.first?.elapsedMilliseconds, 0)
        XCTAssertEqual(series.last?.elapsedMilliseconds, 11950)
        XCTAssertTrue(parsed.readings[0].note.contains("1000"))
    }

    private func desktop(_ body: String, history: String = "") throws -> K5Inspection {
        let text = """
        凯酷桌面 · 只读诊断  2026-12-25 15:00:00 +0800
        最近本机读取 14:59:59
        仅供停车核对 · 未标源时间的读数时效未知 · 按键为累计次数
        \(body)
        最近变化（新到旧）
        \(history)
        """
        return try K5Inspection(data: Data(text.utf8))
    }

    func testDesktopOnlyAcceptsSnapshotAndKeepsChannelsSeparate() throws {
        let valid = try desktop("""
        点火 · 0x11400409　　 原值 3 · ACC · 源时间 12345 ms
        CarEx · 点火　　 ON   原值 4
        主驾温度　　 99.5 ℃   原值 17 · 源时间 12100 ms
        主驾加热　　 3 档   原值 8 · 源时间 12200 ms
        主驾通风　　 0 档   原值 8 · 源时间 12200 ms
        车门 · 左后 [16]　　 原值 1 · 源时间 12200 ms
        车窗 · 左前 [16]　　 原值 2 · 源时间 12200 ms
        平台车速 · 0x11600207　　 原值 511.0 · 特殊码待核，单位未知，不能当作零速 · 源时间 12200 ms
        未知　　 private
        """, history: "点火 · 0x11400409　　 原值 5 · 源时间 12346 ms")
        XCTAssertNotNil(valid.exportedAt)
        XCTAssertEqual(valid.readings.count, 7)
        XCTAssertEqual(valid.readings[0].value, "ACC")
        XCTAssertEqual(valid.readings[1].value, "原值 4")
        XCTAssertNotEqual(valid.readings[0].id, valid.readings[1].id)
        XCTAssertEqual(valid.readings[2].value, 22.5.formatted() + " °C")
        XCTAssertEqual(valid.readings[3].value, "加热 3 挡")
        XCTAssertEqual(valid.readings[4].title, "左后门开闭信号")
        XCTAssertEqual(valid.readings[5].title, "左前车窗开合信号")
        XCTAssertEqual(valid.readings[6].value, "原值 511")
        XCTAssertFalse(String(describing: valid).contains("private"))
    }

    func testDesktopRejectsSimulationsConflictsAndMalformedRecords() {
        XCTAssertThrowsError(try desktop("调试模拟数据 · 未读取实车信号\n主驾温度　　 原值 18"))
        XCTAssertThrowsError(try desktop("车门 · 左前 [1]　　 原值 0\n车门 · 左前 [1]　　 原值 1"))
        XCTAssertThrowsError(try desktop("主驾加热　　 原值 2\n主驾通风　　 原值 7"))
        XCTAssertThrowsError(try desktop("低油量提醒 · 0x11200405　　 原值 1"))
        XCTAssertThrowsError(try desktop("平台车速 · 0x11600207　　 原值 nan"))
        XCTAssertThrowsError(try desktop("VIN　　 private"))
    }

    func testDesktopQualityIsNotUpgradedBySourceTime() throws {
        let valid = try desktop("""
        副驾温度　　 26 ℃   原值 24 · 源时间过期 · 源时间 12345 ms
        车门 · 右后 [64]　　 无数据
        A/C　　 开   原值 true · 源时间 12345 ms
        """)
        XCTAssertEqual(valid.readings[0].value, "原值 24")
        XCTAssertFalse(valid.readings[1].hasValue)
        XCTAssertEqual(valid.readings[2].value, "开启")
    }
}
