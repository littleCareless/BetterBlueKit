import XCTest
@testable import BetterBlueKit

final class KiaChinaTripTests: XCTestCase {
    func testUnreportedMetricsStayDistinctFromRealZeroes() throws {
        let input: [String: Any] = ["dayTripCnt": true, "tripDrvTime": 2.8, "tripIdleTime": 0, "tripDist": " 0.0 ",
                                    "tripAvgSpeed": "NaN", "tripMaxSpeed": "inf", "tripHardBreakingTime": "0"]
        let detail = ChinaTripDetail(dictionary: input)
        XCTAssertEqual(detail.dayTripCnt, -1)
        XCTAssertEqual(detail.tripDrvTime, -1)
        XCTAssertEqual(detail.tripIdleTime, 0)
        XCTAssertEqual(detail.tripDist, 0)
        XCTAssertEqual(detail.tripAvgSpeed, -1)
        XCTAssertEqual(detail.tripMaxSpeed, -1)
        XCTAssertEqual(detail.tripHardBreakingTime, 0)
        XCTAssertEqual(detail.tripRapidAccelationTime, -1)
        XCTAssertEqual(try JSONDecoder().decode(ChinaTripDetail.self, from: JSONEncoder().encode(detail)), detail)
    }

    func testMissingSegmentMetricsDoNotPlotAsZero() throws {
        let day: [String: Any] = ["tripDay": "20261211", "tripList": [["tripDist": "3.4"], ["tripDrvTime": "0"]]]
        let summary = try XCTUnwrap(ChinaTripSummary.parse(from: ["resMsg": ["dayTripList": [day]]]))
        XCTAssertEqual(summary.dayTripList.first?.tripList.map(\.tripDist), [3.4, -1])
        XCTAssertEqual(summary.dayTripList.first?.tripList.map(\.tripDrvTime), [-1, 0])
        XCTAssertNil(ChinaTripSummary.parse(from: ["resMsg": ["tripDist": "NaN", "tripDrvTime": false]]))
    }

    func testTripDetailRequestAlwaysFillsFourNonEmptyFields() {
        let req = ChinaTripDetailRequest(setTripDay: "20261211", setServiceTID: "", tripStartTime: "", tripEndTime: "")
        let dict = req.jsonDictionary
        XCTAssertEqual(dict["setTripDay"] as? String, "20261211")
        XCTAssertEqual(dict["setServiceTID"] as? String, "1")
        XCTAssertEqual(dict["tripStartTime"] as? String, "000000")
        XCTAssertEqual(dict["tripEndTime"] as? String, "235959")
    }

    func testTripDetailParsesAllTenFieldsIncludingServerTypo() {
        let response: [String: Any] = [
            "retCode": "S",
            "resMsg": [
                "tripInfo": [
                    [
                        "dayTripCnt": 2,
                        "tripDay": "20261211",
                        "tripDist": 12.3,
                        "tripDrvTime": 45,
                        "tripIdleTime": 6,
                        "tripAvgSpeed": 24.5,
                        "tripMaxSpeed": 87.0,
                        "tripHardBreakingTime": 3.0,
                        "tripRapidAccelationTime": 4.5,
                        "tripExcessiveSpeedTime": 1.0
                    ]
                ]
            ]
        ]
        let list = ChinaTripDetail.parseList(from: response)
        XCTAssertEqual(list.count, 1)
        let first = list[0]
        XCTAssertEqual(first.dayTripCnt, 2)
        XCTAssertEqual(first.tripDay, "20261211")
        XCTAssertEqual(first.tripDist, 12.3, accuracy: 0.001)
        XCTAssertEqual(first.tripDrvTime, 45)
        XCTAssertEqual(first.tripIdleTime, 6)
        XCTAssertEqual(first.tripAvgSpeed, 24.5, accuracy: 0.001)
        XCTAssertEqual(first.tripMaxSpeed, 87.0, accuracy: 0.001)
        XCTAssertEqual(first.tripHardBreakingTime, 3.0, accuracy: 0.001)
        XCTAssertEqual(first.tripRapidAccelationTime, 4.5, accuracy: 0.001)
        XCTAssertEqual(first.tripExcessiveSpeedTime, 1.0, accuracy: 0.001)
    }

    func testEmpty200WithoutResMsgReturnsEmptyListAndNilSummary() {
        let emptyResponse: [String: Any] = ["retCode": "S", "resCode": "0000"]
        XCTAssertTrue(ChinaTripDetail.parseList(from: emptyResponse).isEmpty)
        XCTAssertNil(ChinaTripSummary.parse(from: emptyResponse))
        XCTAssertNil(ChinaTripSummary.parse(from: [:]))
    }

    func testTripSummaryParsesMonthAndDayLists() {
        let response: [String: Any] = [
            "retCode": "S",
            "resMsg": [
                "tripPeriodType": 1,
                "monthTripDayCnt": 10,
                "tripDist": 28.4,
                "tripDrvTime": 62,
                "tripIdleTime": 8,
                "tripAvgSpeed": 27.5,
                "tripMaxSpeed": 92.0,
                "tripDayList": [
                    ["tripDayInMonth": "20261211", "tripCntDay": 2]
                ],
                "dayTripList": [
                    [
                        "tripDay": "20261211",
                        "dayTripCnt": 2,
                        "tripDist": 28.4,
                        "tripDrvTime": 62,
                        "tripIdleTime": 8,
                        "tripAvgSpeed": 27.5,
                        "tripMaxSpeed": 92.0,
                        "tripList": [
                            [
                                "serviceTID": 1,
                                "tripStartTime": "083000",
                                "tripEndTime": "091500",
                                "tripDist": 14.2,
                                "tripDrvTime": 31,
                                "tripIdleTime": 4,
                                "tripAvgSpeed": 27.5,
                                "tripMaxSpeed": 85.0
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let summary = ChinaTripSummary.parse(from: response)
        XCTAssertNotNil(summary)
        XCTAssertEqual(summary?.monthTripDayCnt, 10)
        XCTAssertEqual(summary?.tripDayList.count, 1)
        XCTAssertEqual(summary?.tripDayList.first?.tripDayInMonth, "20261211")
        XCTAssertEqual(summary?.dayTripList.count, 1)
        XCTAssertEqual(summary?.dayTripList.first?.tripList.count, 1)
        XCTAssertEqual(summary?.dayTripList.first?.tripList.first?.serviceTID, "1")
        XCTAssertEqual(summary?.dayTripList.first?.tripList.first?.tripStartTime, "083000")
    }
}
