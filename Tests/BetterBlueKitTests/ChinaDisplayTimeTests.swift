import Foundation
import Testing
@testable import BetterBlueKit

struct ChinaDisplayTimeTests {
    @Test func calendarBoundaries() throws {
        let iso = ISO8601DateFormatter()
        let now = try #require(iso.date(from: "2026-12-31T16:05:01Z"))
        let before = now.addingTimeInterval(-360)
        #expect(ChinaDisplayTime.record(now, seconds: true) == "2027年1月1日 00:05:01")
        #expect(ChinaDisplayTime.compact(now, now: now) == "今天 00:05")
        #expect(ChinaDisplayTime.compact(before, now: now) == "昨天 23:59")
        #expect(ChinaDisplayTime.compact(before.addingTimeInterval(-86400), now: now) == "2026年12月30日 23:59")
        #expect(ChinaDisplayTime.month("2026-07") == "2026年7月")
        #expect(ChinaDisplayTime.month("202611") == "2026年11月")
    }

    @Test func serverTimestamps() {
        #expect(KiaPageDetails.date("2026-12-31T16:05:01.025Z") == "2027年1月1日 00:05")
        #expect(KiaPageDetails.date("2026-12-31T16:05:01+08:00") == "2026年12月31日 16:05")
        #expect(KiaPageDetails.date("20261231160501") == "2026年12月31日 16:05")
        #expect(KiaPageDetails.date("2026-02-29") == nil)
        #expect(KiaPageDetails.date("20240229") == "2024年2月29日")
        #expect(KiaPageDetails.date("20260201250100") == nil)
    }
}
