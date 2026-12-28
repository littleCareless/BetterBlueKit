import XCTest
@testable import BetterBlueKit

final class K5DesktopReportTests: XCTestCase {
    // VehicleDiagnosticsActivity.Readings.snapshot() and prepareReport().
    // All values, clocks and identifiers below are synthetic.
    private func report(_ snapshot: String, history: String = "") throws -> [K5Inspection.Reading] {
        let text = """
        凯酷桌面 · 只读诊断  2026-12-28 15:00:00 +0800
        最近本机读取 14:59:59
        仅供停车核对 · 未标源时间的读数时效未知 · 按键为累计次数
        性能图未接入连续数据，暂无水温、机油温度、变速箱油温、胎压或加速成绩。
        \(snapshot)

        最近变化（新到旧）
        \(history)
        """
        return try K5Inspection(data: Data(text.utf8)).readings
    }

    func testIndependentServicesAndUnavailableClimateData() throws {
        let rows = try report("""
        车辆服务　　 连接或授权已变化，等待读取
        空调服务　　 已连接
        协议会话状态　　 private
        空调数据　　 未取得或已过期
        """, history: """
        14:59:58  车辆服务　　 已连接
        空调运行　　 正常 · 1
        """)
        XCTAssertEqual(rows.map(\.title), ["车辆服务", "空调服务", "空调数据"])
        XCTAssertEqual(rows.map(\.value), ["连接或授权已变化，等待读取", "已连接", "未取得或已过期"])
        XCTAssertEqual(rows.map(\.hasValue), [false, true, false])
        XCTAssertEqual(Set(rows.map(\.id)).count, 3)
        let offline = try report("车辆服务　　 已连接\n空调服务　　 未连接")
        XCTAssertEqual(offline.map(\.hasValue), [true, false])
        for state in ["连接中", "连接超时", "连接中断", "连接失效", "服务未提供连接", "车型不支持",
                      "不可用 · 拒绝访问", "不可用 · 接口不存在", "拒绝访问", "接口不存在"] {
            let row = try XCTUnwrap(report("车辆服务　　 " + state).first)
            XCTAssertEqual(row.value, state)
            XCTAssertFalse(row.hasValue)
        }
    }

    func testOperateStatusRequiresMatchingEnumAndHasNoSourceTime() throws {
        let modes = ["断电", "正常模式", "风机关闭", "可能正在自诊断"]
        for (code, text) in ["掉电", "正常", "停风", "自诊断"].enumerated() {
            let row = try XCTUnwrap(report("空调运行　　 \(text) · \(code)").first)
            XCTAssertEqual(row.id, "CarEx · 0x21402007")
            XCTAssertEqual(row.group, .climate)
            XCTAssertEqual(row.value, "原值 \(code)")
            XCTAssertTrue(row.note.contains("源时间未知"))
            XCTAssertTrue(row.note.contains(modes[code]))
        }
        let unknown = try XCTUnwrap(report("空调运行　　 未知 · 12").first)
        XCTAssertEqual(unknown.value, "原值 12")
        XCTAssertFalse(try XCTUnwrap(report("空调运行　　 未知").first).hasValue)
        XCTAssertFalse(try XCTUnwrap(report("空调运行　　 正常 · 3").first).hasValue)
        XCTAssertThrowsError(try report("空调运行　　 正常 · 1 · 源时间 42 ms"))
        XCTAssertThrowsError(try report("空调运行　　 未知 · 2147483648"))
    }

    func testMissingReasonsBelongToTheSnapshot() throws {
        let rows = try report("""
        平台车速 · 0x11600207　　 未授权 · CAR_SPEED
        仪表车速 · 0x21406003　　 拒绝访问 · 无读位
        车门 · 0x26403001　　 开闭极性未知，不能判断门锁 · 跳过组合或未知区域 5
        车门 · 左前 [1]　　 配置未列出该区域
        车门 · 右前 [4]　　 无法核验区域
        车窗 · 右后 [1024]　　 区域不符
        低油量提醒 · 0x11200405　　 配置类型不符
        点火 · 0x11400409　　 接口不存在
        昼夜 · 0x21405001　　 仅快照 · 类型不符
        无线充电 · 0x21401026　　 订阅 · 拒绝访问 · 快照 · 无数据
        车道保持 LKA · 0x21408058　　 订阅接口不存在 · 快照 · 不可用 · 状态 1
        速度单位码 · 0x21406005　　 快照过期 · 源时间 1345 ms
        选挡（候选） · 0x11400400　　 无效 · 选挡原码越界
        """)
        XCTAssertEqual(rows.map(\.value), [
            "未授权", "拒绝访问 · 无读位", "配置未列出该区域", "无法核验区域", "区域不符", "配置类型不符",
            "接口不存在", "类型不符", "无数据", "不可用", "快照过期", "无效 · 选挡原码越界"
        ])
        XCTAssertTrue(rows.allSatisfy { !$0.hasValue })
        XCTAssertFalse(String(describing: rows).contains("CAR_SPEED"))
    }

    func testFallbackSnapshotDoesNotInheritCallbackFailure() throws {
        let rows = try report("""
        无线充电 · 0x21401026　　 订阅 · 拒绝访问 · 快照 · 原值 3 · 源时间 3000 ms
        车道保持 LKA · 0x21408058　　 首次事件（可能为初值） · 原值 2 · 源时间 3000 ms
        平台车速 · 0x11600207　　 未授权 · CAR_SPEED · 快照 · 原值 1 · 源时间 3000 ms
        """)
        XCTAssertEqual(rows.map(\.value), ["原值 3", "原值 2", "未授权"])
        XCTAssertEqual(rows.map(\.hasValue), [true, true, false])
        XCTAssertFalse(try XCTUnwrap(rows.first).note.contains("采样质量待确认"))
        XCTAssertTrue(try XCTUnwrap(rows.first { $0.value == "原值 2" }).note.contains("采样质量待确认"))
    }

    func testSeatDecodingChecksSupportedAndUnsupportedChannelsPerArea() throws {
        let expected = ["关闭", "通风 1 挡", "通风 2 挡", "通风 3 挡", "加热 1 挡", "加热 2 挡", "加热 3 挡"]
        for code in 2...8 {
            let heat = code >= 6 ? code - 5 : 0
            let vent = (3...5).contains(code) ? code - 2 : 0
            let rows = try report("""
            主驾加热　　 \(heat) 档   原值 \(code) · 源时间 8000 ms
            主驾通风　　 \(vent) 档   原值 \(code) · 源时间 8000 ms
            """)
            XCTAssertEqual(rows.map(\.value), [expected[code - 2]])
        }
        let rows = try report("""
        副驾通风　　 2 档   原值 4 · 源时间 7001 ms
        主驾加热　　 1 档   原值 6 · 源时间 7000 ms
        副驾加热　　 未知   原值 4 · 源时间 7001 ms
        主驾通风　　 未知   原值 6 · 源时间 7000 ms
        """)
        XCTAssertEqual(rows.map(\.id), ["CarEx · 0x25402018 · 4", "CarEx · 0x25402018 · 1"])
        XCTAssertEqual(rows.map(\.value), ["通风 2 挡", "加热 1 挡"])
    }

    func testMissingOrContradictorySeatEvidenceKeepsOnlyRawCode() throws {
        for (heat, vent) in [("未知", "未知"), ("0 档", "未知"), ("1 档", "0 档"), ("3 档", "1 档"),
                             ("未知", "3 档"), ("private", "0 档")] {
            let rows = try report("""
            配置 · S1 前排加热与通风配置　　 已确认 · 主驾:加热+通风；副驾:无区域
            主驾加热　　 \(heat)   原值 8 · 源时间 8800 ms
            主驾通风　　 \(vent)   原值 8 · 源时间 8800 ms
            """)
            XCTAssertEqual(rows.map(\.value), ["原值 8"])
            XCTAssertFalse(String(describing: rows).contains("private"))
        }
        let incomplete = try report("""
        主驾加热　　 3 档   原值 8 · 源时间 8800 ms
        副驾通风　　 0 档   原值 8 · 源时间 8800 ms
        """, history: "主驾通风　　 0 档   原值 8 · 源时间 8800 ms")
        XCTAssertEqual(incomplete.map(\.value), ["原值 8", "原值 8"])
        let undated = try report("""
        主驾加热　　 0 档   原值 2 · 源时间未知
        主驾通风　　 0 档   原值 2 · 源时间未知
        副驾加热　　 未知   原值 2 · 源时间 4000 ms
        副驾通风　　 未知   原值 2 · 源时间 4000 ms
        """)
        XCTAssertEqual(undated.map(\.value), ["原值 2", "原值 2"])
        let absent = try report("主驾加热　　 无数据\n主驾通风　　 无数据")
        XCTAssertEqual(absent.map(\.hasValue), [false])
    }

    func testServiceAndSeatDuplicateAndLengthChecks() {
        for snapshot in [
            "车辆服务　　 已连接\n车辆服务　　 已连接",
            "空调数据　　 未取得或已过期\n空调数据　　 未取得或已过期",
            "空调运行　　 正常 · 1\n空调运行　　 未知",
            "主驾加热　　 无数据\n主驾加热　　 无数据",
            "主驾加热　　 1 档   原值 6 · 源时间 101 ms\n主驾通风　　 0 档   原值 6 · 源时间 102 ms",
            "主驾加热　　 1 档   原值 6 · 源时间 101 ms\n主驾通风　　 0 档   原值 7 · 源时间 101 ms",
            "主驾加热　　 无数据\n主驾通风　　 未知   原值 8 · 源时间 101 ms"
        ] {
            XCTAssertThrowsError(try report(snapshot)) { error in
                XCTAssertEqual(error as? K5Inspection.Issue, .duplicate)
            }
        }
        XCTAssertThrowsError(try report("车辆服务　　 " + String(repeating: "字", count: 1400)))
        XCTAssertThrowsError(try report("车辆服务　　 数字孪生 · 已隔离实车诊断"))
    }

    func testDiscardFreeTextIdentifiersAndHistory() throws {
        let rows = try report("""
        车辆服务　　 不可用 · 读取失败 · privateException
        只读快照　　 会话 private · 未标区域的车辆属性为全局区 0
        高低配识别汇总（15 项只读）　　 private
        配置 · M1 车型　　 private
        协议会话状态　　 private
        空调写入　　 private
        空调服务　　 已连接 private
        空调运行　　 private · 1
        平台车速 · 0x11600207　　 未授权 · private
        发动机 · 0x21401002　　 读取失败 · private
        """, history: "14:59:58  空调服务　　 已连接\n空调运行　　 正常 · 1")
        XCTAssertEqual(rows.map(\.value), ["不可用 · 读取失败", "状态未知", "状态与原码不符", "未授权", "读取失败"])
        XCTAssertFalse(String(describing: rows).contains("private"))
        XCTAssertTrue(rows.allSatisfy { !$0.hasValue })
    }

    func testOutOfRangeDoorAndSpeedCodesNeverBecomeValidSamples() throws {
        let rows = try report("""
        车门 · 左前 [1]　　 原值 4 · 源时间 2222 ms
        车门 · 右前 [4]　　 原值 3 · 源时间 2222 ms
        车窗 · 左前 [16]　　 原值 17 · 源时间 2222 ms
        平台车速 · 0x11600207　　 原值 511.0 · 特殊码待核，不能当作零速 · 源时间 2222 ms
        仪表车速 · 0x21406003　　 原值 256 · 单位待标定 · 源时间 2222 ms
        """)
        XCTAssertEqual(rows.map(\.value), ["原值 4", "原值 3", "原值 17", "原值 511", "原值 256"])
        XCTAssertEqual(rows.map(\.hasValue), [false, true, true, false, false])
        XCTAssertTrue(try XCTUnwrap(rows.first { $0.value == "原值 511" }).note.contains("无效"))
        let boundaries = try report("""
        平台车速 · 0x11600207　　 原值 510.0 · 单位待标定 · 源时间 2222 ms
        仪表车速 · 0x21406003　　 原值 255 · 单位待标定 · 源时间 2222 ms
        """)
        XCTAssertEqual(boundaries.map(\.hasValue), [true, true])
        XCTAssertThrowsError(try report("平台车速 · 0x11600207　　 原值 3.5"))
        XCTAssertThrowsError(try report("平台车速 · 0x11600207　　 原值 512.0"))
        XCTAssertThrowsError(try report("平台车速 · 0x11600207　　 原值 510.00000000000001"))
    }

    func testRawRpmAndSteeringAreDifferentFromPlatformSpeed() throws {
        let rows = try report("""
        发动机转速 · 0x11600305　　 原值 1000.25 · 平台浮点值，实车待核 · 源时间 2222 ms
        方向盘转角 · 0x21404022　　 原值 -1234 · 符号与比例待核 · 源时间 2222 ms
        """)
        XCTAssertEqual(rows.map(\.value), ["原值 1000.25", "原值 -1234"])
        XCTAssertEqual(rows.map(\.hasValue), [true, true])
        for raw in ["16383.5", "16383.75"] {
            let row = try XCTUnwrap(report("发动机转速 · 0x11600305　　 原值 \(raw) · 高位码含义待核 · 源时间 2222 ms").first)
            XCTAssertEqual(row.value, "原值 " + raw)
            XCTAssertFalse(row.hasValue)
        }
        for raw in ["nan", "inf", "16384.0", "1000.125", "0x1f", "999.9", "1000.2500000000001"] {
            XCTAssertThrowsError(try report("发动机转速 · 0x11600305　　 原值 " + raw))
        }
        XCTAssertThrowsError(try report("方向盘转角 · 0x21404022　　 原值 2147483648"))
    }
}
