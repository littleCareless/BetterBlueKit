import Foundation
import Testing
@testable import BetterBlueKit

@MainActor
struct Kia506Tests {
    @Test func faults() throws {
        #expect(KiaDiagnostic.allCases.count == 17)
        for item in KiaDiagnostic.allCases {
            let status = try KiaChinaAPIClient.parseVehicleStatus(["dtcAutocare": [item.rawValue: 1]], vin: "fixture")
            let saved = try JSONDecoder().decode(VehicleStatus.self, from: JSONEncoder().encode(status))
            #expect(saved.cabinStatus?.kiaFaults == [item])
        }
        #expect(KiaDiagnostic.faults(.object(["dtcEPS": .bool(true), "dtcAT": .string("1")])) == nil)
        #expect(KiaDiagnostic.faults(.object(["dtcEPS": .integer(2), "dtcAT": .integer(0)])) == [])
        #expect(KiaDiagnostic.dtcMOTOR.title == "发动机")
    }

    @Test func strictEnvelope() throws {
        let ok: [String: Any] = ["retCode": "S", "resCode": "0000", "resMsg": ["key": 1]]
        _ = try KiaServiceQuery.payload(ok, status: 200)
        for key in ok.keys {
            let missing = ok.filter { $0.key != key }
            #expect(throws: APIError.self) { try KiaServiceQuery.payload(missing, status: 200) }
        }
        #expect(throws: APIError.self) { try KiaServiceQuery.payload(ok, status: 201) }
        #expect(throws: APIError.self) { try KiaServiceQuery.payload(["retCode":"S","resCode":0,"resMsg":[:]], status: 200) }
    }

    @Test func queries() throws {
        for query in KiaServiceQuery.allCases {
            let request = try query.request(id: "fixture", month: "202612")
            if query == .notices {
                #expect(request.path == "/api/v1/ispa/app/fotaNoticeList")
                #expect(request.body?["pageIndex"] as? Int == 1)
                continue
            }
            #expect(request.path.contains("/vehicles/fixture/"))
            #expect((request.body != nil) == (query == .monthly))
            #expect(throws: APIError.self) { try query.request(id: "../bad", month: "202612") }
        }
        #expect(throws: APIError.self) { try KiaServiceQuery.monthly.request(id: "car", month: "202613") }
        let monthly = try KiaServiceQuery.monthly.sections(["monthlyReport":["breakdown":[["systemName":"ABS","failureStatus":1]]]])
        #expect(monthly.first?.rows.count == 2)
        #expect(throws: APIError.self) { try KiaServiceQuery.monthly.sections([:]) }
        #expect(throws: APIError.self) { try KiaServiceQuery.destination.sections(["fdgURL":"file:///etc"]) }
        let destination = try KiaServiceQuery.destination.sections(["fdgURL":"https://example.invalid/"])
        #expect(destination.first?.destination?.host == "example.invalid")
        let versions = try KiaServiceQuery.version.sections(["currentMapVersion":"A","needUpdate":false])
        #expect(versions.first?.rows.count == 2)
        #expect(versions.first?.rows.last?.1 == "无需更新")
    }

    @Test func backupScope() throws {
        let data: [String: Any] = ["resultType":"S","responseEntity":["backupList":[
            ["vehicleId":"mine","backupId":"a","backupTitle":"A"],["vehicleId":"another","backupId":"b"]]]]
        let list = try KiaProfileBackup.list(data, status: 200, vehicleId: "mine")
        #expect(list.map(\.id) == ["a"])
        #expect(throws: APIError.self) { try KiaProfileBackup.validate(["resultCode":"0000"], status: 200) }
        #expect(throws: APIError.self) { try KiaProfileBackup.validate(data, status: 204) }
    }
}
