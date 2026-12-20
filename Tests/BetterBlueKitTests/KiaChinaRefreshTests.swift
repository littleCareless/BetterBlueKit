import Foundation
import Testing
@testable import BetterBlueKit

@Suite("Kia China passive refresh", .serialized)
@MainActor
struct KiaChinaRefreshTests {
    @Test("Reservation keeps POST ID only after matching readback and checks records without car reads")
    func reservationReceiptRoundTrip() async throws {
        let client = makeClient()
        let path = "/api/v1/spa/vehicles/fixture-registration/reservation/engine"
        let records = "/api/v1/spa/notifications/fixture-registration/records"
        let date = try #require(ISO8601DateFormatter().date(from: "2099-12-13T01:30:00Z"))
        FixtureURLProtocol.reset([
            "POST " + path: (200, #"{"retCode":"S","resCode":"0000","resMsg":"SUCCESS","msgId":"posted"}"#),
            path: (200, #"{"retCode":"S","resCode":"0000","msgId":"read","resMsg":{"retCode":"00","retMsg":"SUCCESS","prctIgniTime":{"startDate":"20991213","reserveTime":"0930"},"igniOnDuration":5,"airCtrl":0,"airTemp":{"unit":0,"hvacTempType":0}}}"#),
            records: (200, #"{"retCode":"S","resCode":"0000","resMsg":[]}"#)
        ])
        var submission: String?
        let saved = try await client.setEngineReservation(for: vehicle, authToken: token,
            draft: .init(date: date, durationMinutes: 5, climate: .off), profile: nil) { submission = $0 }
        #expect(submission == "posted")
        let receipt = KiaReservationReceipt(scheduled: date, minutes: saved.igniOnDuration, submission: submission)
        let result = try await client.checkReservationReceipt(receipt, vehicle: vehicle, authToken: token)
        #expect(result == .empty)
        #expect(FixtureURLProtocol.requests.map { $0.url?.path } == [path, path, records])
        #expect(FixtureURLProtocol.requests.map(\.httpMethod) == ["POST", "GET", "GET"])
        FixtureURLProtocol.reset([records: (200, #"{"retCode":"S","resCode":"4002","resMsg":[]}"#)])
        await #expect(throws: APIError.self) {
            try await client.checkReservationReceipt(receipt, vehicle: vehicle, authToken: token)
        }
    }

    @Test("An accepted schedule, stale event or different vehicle cannot confirm execution")
    func reservationEvidence() throws {
        let date = try #require(ISO8601DateFormatter().date(from: "2026-12-16T07:57:00Z"))
        var receipt = KiaReservationReceipt(scheduled: date, minutes: 10, submission: "fixture")
        let row = ["vehicleId":"car", "recordId":"fixture", "createdAt":"2026-12-16T07:57:03Z",
                   "record":"预约启动执行成功", "result":"success"]
        func assess(_ changes: [String:String]) -> KiaReservationReceipt.Evidence {
            KiaReservationReceipt.assess([row.merging(changes) { _, new in new }], vehicle: "car",
                                         receipt: receipt, now: date.addingTimeInterval(100))
        }
        #expect(assess([:]) == .success)
        #expect(assess(["record":"预约成功"]) == .ambiguous)
        #expect(assess(["record":"预约启动设置成功"]) == .ambiguous)
        #expect(assess(["recordId":"other"]) == .unrelated)
        #expect(assess(["vehicleId":"other"]) == .unrelated)
        #expect(assess(["createdAt":"2026-12-16T07:45:34Z"]) == .ambiguous)
        #expect(assess(["record":"预约启动失败","result":"fail"]) == .failure)
        #expect(assess(["record":"预约启动失败","result":"success"]) == .ambiguous)
        #expect(assess(["record":"预约启动无响应","result":"non-response"]) == .noResponse)
        receipt.observe(.success)
        receipt.observe(.empty)
        #expect(receipt.evidence == .success)
        receipt.cancelled = true
        #expect(assess([:]) == .unrelated)
    }

    @Test("One engine POST yields the exact ID for one result GET without a vehicle read")
    func startReceipt() async throws {
        let client = makeClient()
        let pin = "/api/v1/user/pin"
        let start = "/api/v2/spa/vehicles/fixture-registration/control/engine"
        let records = "/api/v1/spa/notifications/fixture-registration/records"
        FixtureURLProtocol.reset([
            pin: (200, #"{"resMsg":{"controlToken":"fixture-control","expiresTime":600}}"#),
            start: (200, #"{"retCode":"S","resCode":"0000","resMsg":{"msgId":47}}"#),
            records: (200, #"{"retCode":"S","resCode":"0000","resMsg":[{"recordId":"47","result":"success"}]}"#)
        ])
        let id = try await client.startWithReceipt(vehicle: vehicle, options: .init(preferredUnits: .celsius), token: token)
        #expect(id == "47")
        let result = try await client.waitForCommand(msgId: id, vehicle: vehicle, authToken: token)
        #expect(result == .success)
        #expect(FixtureURLProtocol.requests.map { $0.url?.path } == [pin, start, records])
    }

    @Test("China start result reads only notification records and matches the exact receipt")
    func commandRecords() async throws {
        let client = makeClient()
        let path = "/api/v1/spa/notifications/fixture-registration/records"
        for (value, expected) in [("success", KiaChinaAPIClient.ActionStatus.success), ("fail", .fail),
                                  ("non-response", .timeout), ("other", .pending)] {
            FixtureURLProtocol.reset([path: (200, #"{"retCode":"S","resCode":"0000","resMsg":[{"recordId":"999","result":"success"},{"recordId":47,"result":"\#(value)"}]}"#)])
            let result = try await client.pollActionStatus(msgId: "47", vehicle: vehicle, authToken: token)
            #expect(result == expected)
            #expect(FixtureURLProtocol.requests.map(\.httpMethod) == ["GET"])
            #expect(FixtureURLProtocol.requests.map { $0.url?.path } == [path])
        }
        FixtureURLProtocol.reset([path: (200, #"{"retCode":"S","resMsg":[{"recordId":"47","result":"success"}]}"#)])
        await #expect(throws: APIError.self) {
            try await client.pollActionStatus(msgId: "47", vehicle: vehicle, authToken: token)
        }
    }

    @Test("Pending records wait five seconds per read, cancellation prevents later reads")
    func timedCommandRecords() async throws {
        let client = makeClient()
        let path = "/api/v1/spa/notifications/fixture-registration/records"
        FixtureURLProtocol.reset([path: (200, #"{"retCode":"S","resCode":"0000","resMsg":[{"recordId":"47","result":null}]}"#)])
        let start = ContinuousClock.now
        let result = try await client.waitForCommand(msgId: "47", vehicle: vehicle, authToken: token, timeoutSeconds: 13)
        #expect(result == .timeout)
        #expect(start.duration(to: .now) >= .seconds(10))
        #expect(FixtureURLProtocol.requests.map { $0.url?.path } == [path, path])
        let job = Task { try await client.waitForCommand(msgId: "47", vehicle: vehicle, authToken: token) }
        job.cancel()
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(FixtureURLProtocol.requests.count == 2)
    }

    @Test("OAuth rotation uses the returned lifetime and never requests vehicle data")
    func oauthRotation() async throws {
        let client = makeClient()
        FixtureURLProtocol.reset(["/api/v1/user/oauth2/token": (200, #"{"access_token":"fresh","refresh_token":"rotated","expires_in":"7200"}"#)])
        let fresh = try await client.refresh(authToken: token)
        #expect(fresh.refreshToken == "rotated" && fresh.accessToken == "Bearer fresh")
        #expect(abs(fresh.expiresAt.timeIntervalSinceNow - 7200) < 5)
        #expect(FixtureURLProtocol.requests.count == 1)
    }

    @Test("Cold launch restores only the paired session and rotates it after refresh")
    func coldRenewal() async throws {
        let store = ChinaCredentialStore(service: "test.renewal." + UUID().uuidString)
        defer { store.delete(.renewalSession) }
        let uuid = UUID().uuidString
        let seed = KiaChinaAPIClient.Renewal(uuid: uuid, jwt: "fixture", access: token.accessToken)
        let value = String(decoding: try JSONEncoder().encode(seed), as: UTF8.self)
        try #require(store.set(value, for: .renewalSession))
        let client = makeClient()
        client.renewalStore = store
        FixtureURLProtocol.reset([
            "/api/v1/user/oauth2/token": (400, "{}"),
            "/join/common/refreshToken.do": (200, #"{"retCode":"S","resCode":"0000","data":{"accessToken":"new","refreshToken":"next","expiresIn":3600,"tokenType":"Bearer"}}"#)
        ])
        let fresh = try await client.refresh(authToken: token)
        #expect(fresh.accessToken == "Bearer new" && fresh.refreshToken == "next")
        let saved = try #require(store.stringRaw(for: .renewalSession))
        #expect(try JSONDecoder().decode(KiaChinaAPIClient.Renewal.self, from: Data(saved.utf8)).access == fresh.accessToken)
        #expect(FixtureURLProtocol.requests.last?.value(forHTTPHeaderField: "device-uuid") == uuid)
        #expect(try await client.registerDevice() == "fixture-device")
        let other = makeClient()
        other.renewalStore = store
        FixtureURLProtocol.reset(["/api/v1/user/oauth2/token": (400, "{}"), "/api/v1/user/silentsignin": (400, "{}")])
        await #expect(throws: APIError.self) { try await other.refresh(authToken: token) }
        #expect(!FixtureURLProtocol.requests.contains { $0.url?.path == "/join/common/refreshToken.do" })
    }

    @Test("UARS refresh keeps credentials in headers and rejects missing business codes")
    func renewalEnvelope() async throws {
        let client = makeClient()
        let path = "/join/common/refreshToken.do"
        let uuid = UUID().uuidString
        let fields = #"{"accessToken":"new","refreshToken":"next","expiresIn":"3600","tokenType":"Bearer"}"#
        FixtureURLProtocol.reset([path: (200, #"{"retCode":"S","resCode":"0000","data":\#(fields)}"#)])
        let fresh = try await client.renewUARS(uuid: uuid, jwt: "fixture")
        #expect(fresh.accessToken == "Bearer new")
        let request = try #require(FixtureURLProtocol.requests.first)
        #expect(request.url?.host == "uars-k.hmgmobility.com.cn")
        #expect(request.httpMethod == "POST" && request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "device-uuid") == uuid)
        #expect(request.value(forHTTPHeaderField: "code") == "K")
        #expect(request.value(forHTTPHeaderField: "uars-token") == "fixture")
        FixtureURLProtocol.reset([path: (200, #"{"data":\#(fields)}"#)])
        await #expect(throws: APIError.self) { try await client.renewUARS(uuid: uuid, jwt: "fixture") }
    }

    @Test("CPW backups target the selected vehicle and require resultType")
    func backupRequests() async throws {
        let client = makeClient()
        let path = "/api/v1/cpw/backup"
        FixtureURLProtocol.reset([
            path: (200, #"{"resultType":"S","responseEntity":{"backupList":[{"vehicleId":"car","backupId":"one","backupTitle":"Test"}]}}"#),
            path + "/create/car": (200, #"{"resultType":"S"}"#),
            path + "/one/send": (200, #"{"resultType":"F","resultCode":"0000"}"#)
        ])
        let list = try await client.profileBackups(vehicleId: "car", accessToken: "fixture")
        let item = try #require(list.first)
        try await client.submitBackup(vehicleId: "car", accessToken: "fixture", title: "Test", memo: "", send: nil)
        await #expect(throws: APIError.self) {
            try await client.submitBackup(vehicleId: "car", accessToken: "fixture", title: "", memo: "", send: item)
        }
        await #expect(throws: KiaCPWSettings.Failure.self) {
            try await client.submitBackup(vehicleId: "other", accessToken: "fixture", title: "", memo: "", send: item)
        }
        #expect(FixtureURLProtocol.requests.map(\.httpMethod) == ["GET", "POST", "POST"])
    }

    @Test("Read queries use one explicit request with the expected vehicle and a single Bearer prefix")
    func serviceQueries() async throws {
        let client = makeClient()
        for (service, path, method, payload) in [
            (KiaServiceQuery.monthly, "v1/spa/vehicles/fixture-registration/monthlyreport/v2", "POST", #"{"breakdown":[]}"#),
            (.version, "v1/spa/vehicles/fixture-registration/status/huversion", "GET", #"{"currentMapVersion":"A"}"#),
            (.notices, "v1/ispa/app/fotaNoticeList", "POST", #"{"noticeInfo":[{"contents":"upgrade"}]}"#),
            (.valet, "v2/spa/vehicles/fixture-registration/status/valet", "GET", #"{"valetMode":1}"#),
            (.alerts, "v1/spa/vehicles/fixture-registration/setting/alert", "GET", #"{"idlevalue":{"maxNotiCount":2}}"#),
            (.destination, "v1/spa/vehicles/fixture-registration/finaldestination", "GET", #"{"fdgURL":"https://example.invalid"}"#)
        ] {
            FixtureURLProtocol.reset(["/api/" + path: (200, #"{"retCode":"S","resCode":"0000","resMsg":\#(payload)}"#)])
            let result = try await client.query(service, vehicle: vehicle, token: token, month: "202612")
            #expect(result.count == 1)
            #expect(FixtureURLProtocol.requests.count == 1)
            let request = try #require(FixtureURLProtocol.requests.first)
            #expect(request.httpMethod == method)
            let header = try #require(request.value(forHTTPHeaderField: "Authorization"))
            #expect(header.hasPrefix("Bearer ") && !header.hasPrefix("Bearer Bearer "))
        }
    }

    @Test("Status with a usable payload still needs business success")
    func incompleteSnapshot() async {
        let path = "/api/v1/spa/vehicles/fixture-registration/status/latest"
        FixtureURLProtocol.reset([path: (200, #"{"retCode":"S","resMsg":{"status":{"doorLock":true}}}"#)])
        await #expect(throws: APIError.self) {
            try await makeClient().fetchVehicleStatus(for: vehicle, authToken: token, cached: true)
        }
    }

    @Test("Notification writes require both business codes even on HTTP 200")
    func notificationWrites() async throws {
        let client = makeClient()
        let path = "/api/v1/spa/devices/\(client.currentDeviceId)/setting/noti"
        FixtureURLProtocol.reset([path: (200, #"{"retCode":"S"}"#)])
        await #expect(throws: APIError.self) {
            try await client.savePushNotificationSettings([:], authToken: token)
        }
        FixtureURLProtocol.reset([path: (200, #"{"retCode":"S","resCode":"0000","resMsg":{"notice":1}}"#)])
        let settings = try await client.fetchPushNotificationSettings(authToken: token)
        #expect(settings["notice"] as? Int == 1)
        try await client.savePushNotificationSettings(settings, authToken: token)
        #expect(FixtureURLProtocol.requests.map(\.httpMethod) == ["GET","POST"])
    }

    @Test("Cloud refresh reads only status/latest and keeps transport caching disabled")
    func passiveStatus() async throws {
        FixtureURLProtocol.reset([
            "/api/v1/spa/vehicles/fixture-registration/status/latest": (200, """
            {"retCode":"S","resCode":"0000","resMsg":{"latestUpdateTime":"20261216161229","status":{"doorLock":true,"engine":false,"fuelLevel":41,
             "dte":{"value":360},"lastUpdateTime":"2026-12-10T04:00:00Z","online":false}}}
            """),
            "/api/v1/spa/vehicles/fixture-registration/location": (200, """
            {"retCode":"S","resMsg":{"coord":{"lat":30.0,"lon":120.0}}}
            """)
        ])
        let status = try await makeClient().fetchVehicleStatus(for: vehicle, authToken: token, cached: true)
        #expect(status.lockStatus == .locked)
        #expect(status.gasRange?.percentage == 41)
        #expect(status.syncDate == ISO8601DateFormatter().date(from: "2026-12-16T08:12:29Z"))
        #expect(status.reportedOnline == false)
        #expect(!status.location.hasCoordinates)
        let requests = FixtureURLProtocol.requests
        #expect(requests.map { $0.url?.path } == ["/api/v1/spa/vehicles/fixture-registration/status/latest"])
        #expect(requests.allSatisfy { $0.cachePolicy == .reloadIgnoringLocalCacheData && $0.timeoutInterval == 15 })
        #expect(requests.allSatisfy { $0.url?.path.hasPrefix("/api/v1/spa/vehicles/") == true })
    }

    @Test("Foreground activation cannot retry the status endpoint after device rejection")
    func singleAttempt() async throws {
        let path = "/api/v1/spa/vehicles/fixture-registration/status/latest"
        FixtureURLProtocol.reset([path: (400, #"{"retCode":"F","resCode":"4002"}"#)])
        await #expect(throws: APIError.self) {
            try await makeClient().fetchVehicleStatus(for: vehicle, authToken: token, cached: true, allowDeviceRetry: false)
        }
        #expect(FixtureURLProtocol.requests.compactMap { $0.url?.path } == [path])
    }

    @Test("China business 4010 supports a token refresh followed by a passive status retry")
    func expiredSession() async throws {
        let statusPath = "/api/v1/spa/vehicles/fixture-registration/status/latest"
        let client = makeClient()
        FixtureURLProtocol.reset([
            statusPath:
                (200, #"{"retCode":"F","resCode":"4010","resMsg":"Require authentication"}"#)
        ])
        do {
            _ = try await client.fetchVehicleStatus(for: vehicle, authToken: token, cached: true)
            Issue.record("Expired session should throw")
        } catch let error as APIError {
            #expect(error.errorType == .invalidCredentials)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(FixtureURLProtocol.requests.count == 1)

        let tokenPath = "/api/v1/user/oauth2/token"
        FixtureURLProtocol.reset([
            tokenPath: (200, #"{"access_token":"fixture-new-access","refresh_token":"fixture-new-refresh","expires_in":3600}"#),
            statusPath: (200, #"{"retCode":"S","resCode":"0000","resMsg":{"status":{"doorLock":false}}}"#),
            "/api/v1/spa/vehicles/fixture-registration/location": (200, #"{"resMsg":{"coord":{"lat":30,"lon":120}}}"#)
        ])
        let fresh = try await client.refresh(authToken: token)
        #expect(fresh.isValid)
        #expect(fresh.refreshToken == "fixture-new-refresh")
        let status = try await client.fetchVehicleStatus(for: vehicle, authToken: fresh, cached: true)
        #expect(status.lockStatus == .unlocked)
        let requests = FixtureURLProtocol.requests
        #expect(requests.map { $0.url?.path } == [tokenPath, statusPath])
        #expect(requests.first?.httpMethod == "POST")
        #expect(requests.first?.timeoutInterval == 15)
        #expect(requests.first(where: { $0.url?.path == statusPath })?
                   .value(forHTTPHeaderField: "Authorization")?.contains("fixture-new-access") == true)
    }

    @Test("Partial status does not manufacture range, closed doors or normal tire pressure")
    func partialFields() throws {
        let status = try KiaChinaAPIClient.parseVehicleStatus(
            ["engine": true, "fuelLevel": 25, "doorOpen": ["frontLeft": 1],
             "tirePressureLamp": ["tirePressureLampAll": 0]], vin: "fixture"
        )
        #expect(status.engineOn == true)
        #expect(status.gasRange == nil)
        #expect(status.doorOpen == nil)
        #expect(status.tirePressureWarning == nil)
        #expect(status.syncDate == nil)
        #expect(status.hasClimateReading == false)
    }

    @Test("Empty status is rejected")
    func emptyStatus() {
        #expect(throws: APIError.self) {
            try KiaChinaAPIClient.parseVehicleStatus([:], vin: "fixture")
        }
    }

    @Test("DL3C battery fields survive persistence without implying protection or a percentage")
    func batteryReport() async throws {
        let path = "/api/v1/spa/vehicles/fixture-registration/status/latest"
        let json = """
        {"retCode":"S","resCode":"0000","resMsg":{"status":{"battery":{"batSoc":48,"batState":0,"powerAutoCutMode":2,"sjbDeliveryMode":1,
        "batSignalReferenceValue":{"batWarning":65,"batAlert":0}},"smartKeyBatteryWarning":true,
        "evStatus":{"batteryStatus":1},"battVoltH":15,"battVoltL":10,"lastUpdateTime":"2026-12-10T04:00:00Z"}}}
        """
        let client = makeClient()
        for cached in [true, false] {
            FixtureURLProtocol.reset([path: (200, json)])
            let status = try await client.fetchVehicleStatus(for: vehicle, authToken: token, cached: cached)
            #expect(FixtureURLProtocol.requests.compactMap { $0.url?.path } == [path])
            let saved = try JSONDecoder().decode(VehicleStatus.self, from: JSONEncoder().encode(status))
            let cabin = try #require(saved.cabinStatus)
            let battery = try #require(cabin.kiaBattery)
            #expect(cabin.kiaRawSOC == 48)
            #expect(battery.batState == 0)
            #expect(battery.powerAutoCutMode == 2)
            #expect(battery.sjbDeliveryMode == 1)
            #expect(battery.batWarning == 65)
            #expect(battery.batAlert == 0)
            #expect(saved.battery12V == nil && saved.evStatus == nil)
            #expect(saved.syncDate == ISO8601DateFormatter().date(from: "2026-12-10T04:00:00Z"))
            let rows = try #require(cabin.kiaReadings)
            #expect(rows.map(\.title) == ["蓄电池 SOC", "智能钥匙电池"])
            #expect(rows.map(\.value) == ["48", "电量低"])
            #expect(rows.compactMap(\.warningIcon) == ["key.fill"])
        }
        FixtureURLProtocol.reset([path: (200, json)])
        _ = try await client.fetchRawVehicleStatus(for: vehicle, authToken: token)
        #expect(FixtureURLProtocol.requests.compactMap { $0.url?.path } == [path])
    }

    @Test("No inferred SOC or alert from voltage, modes, thresholds or malformed values")
    func batteryIsolation() throws {
        for invalid: Any in [true, false, -1, 256, 0.5, "48%", NSNull()] {
            let input: [String: Any] = ["battery": ["batSoc": invalid, "powerAutoCutMode": 2,
                                                    "batSignalReferenceValue": ["batWarning": 65, "batAlert": 1]],
                                        "battVoltL": 12, "evStatus": ["batteryStatus": 5]]
            let status = try KiaChinaAPIClient.parseVehicleStatus(input, vin: "fixture")
            #expect(status.cabinStatus?.kiaRawSOC == nil)
            #expect(status.cabinStatus?.kiaReadings?.isEmpty == true)
        }
        let raw = try KiaChinaAPIClient.parseVehicleStatus(["battery": ["batSoc": 127]], vin: "fixture")
        #expect(raw.cabinStatus?.kiaRawSOC == 127 && raw.battery12V == nil)
        let legacy = #"{"kiaReadings":[{"id":"蓄电池 SOC","title":"蓄电池 SOC","value":"48","technical":false}]}"#
        let cabin = try JSONDecoder().decode(VehicleStatus.CabinStatus.self, from: Data(legacy.utf8))
        #expect(cabin.kiaRawSOC == 48)
    }

    @Test("A background start receipt grants one vehicle's record path only")
    func backgroundReceiptScope() async throws {
        let client = makeClient()
        let path = "/api/v1/spa/notifications/fixture-registration/records"
        FixtureURLProtocol.reset([path: (200, #"{"retCode":"S","resCode":"0000","resMsg":[{"recordId":"47","result":"success"}]}"#)])
        KiaVehicleHTTP.shared.setBackground(true)
        defer { KiaVehicleHTTP.shared.setBackground(false) }
        for id: String? in [nil, "other"] {
            await #expect(throws: CancellationError.self) {
                try await KiaVehicleHTTP.$receiptRegistration.withValue(id) {
                    try await client.pollActionStatus(msgId: "47", vehicle: vehicle, authToken: token)
                }
            }
        }
        try await KiaVehicleHTTP.$receiptRegistration.withValue(vehicle.regId) {
            await #expect(throws: CancellationError.self) {
                try await client.fetchVehicleStatus(for: vehicle, authToken: token, cached: true)
            }
            await #expect(throws: CancellationError.self) {
                try await client.fetchLocation(for: vehicle, authToken: token)
            }
            let result = try await client.pollActionStatus(msgId: "47", vehicle: vehicle, authToken: token)
            #expect(result == .success)
        }
        #expect(FixtureURLProtocol.requests.map { $0.url?.path } == [path])
    }

    @Test("Background denies vehicle reads even under a user control intent")
    func backgroundSuspension() async throws {
        let client = makeClient()
        let path = "/api/v1/spa/vehicles/fixture-registration/status/latest"
        FixtureURLProtocol.reset([path: (200, #"{"retCode":"S","resCode":"0000","resMsg":{"status":{"battery":{"batSoc":0}}}}"#)])
        KiaVehicleHTTP.shared.setBackground(true)
        defer { KiaVehicleHTTP.shared.setBackground(false) }
        await #expect(throws: CancellationError.self) {
            try await KiaVehicleHTTP.$userControl.withValue(true) {
                try await client.fetchVehicleStatus(for: vehicle, authToken: token, cached: true)
            }
        }
        await #expect(throws: CancellationError.self) {
            try await client.fetchLocation(for: vehicle, authToken: token)
        }
        await #expect(throws: CancellationError.self) {
            try await client.fetchVehicleProfile(vehicle: vehicle, authToken: token)
        }
        #expect(FixtureURLProtocol.requests.isEmpty)
        KiaVehicleHTTP.shared.setBackground(false)
        #expect(FixtureURLProtocol.requests.isEmpty)
        let result = try await client.fetchVehicleStatus(for: vehicle, authToken: token, cached: true)
        #expect(result.cabinStatus?.kiaRawSOC == 0)
        #expect(FixtureURLProtocol.requests.count == 1)
    }

    @Test("Entering background interrupts an already started vehicle request")
    func cancelInFlight() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SuspendDuringRead.self]
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let url = try #require(URL(string: "https://example.invalid/status/latest"))
        await #expect(throws: CancellationError.self) {
            _ = try await SuspendDuringRead.transport.data(for: URLRequest(url: url), session: session)
        }
    }

    @Test("One protection event per rejected request, never for an integer or different status")
    func protectionEvent() throws {
        let client = makeClient()
        let center = NotificationCenter.default
        var events: [String] = []
        let observer = center.addObserver(forName: .kiaCommandRejected, object: nil, queue: nil) { note in
            let message = (note.object as? APIError)?.userInfo?["promptKey"]
            MainActor.assumeIsolated { if let message { events.append(message) } }
        }
        defer { center.removeObserver(observer) }
        for path in ["control/engine", "control/door", "ccs2/control/hornlight", "control/window", "control/trunk", "sbs-control/rdo"] {
            let url = try #require(URL(string: "https://example.invalid/" + path))
            for (code, body) in [(400, #"{"resCode":"4007"}"#), (400, #"{"resCode":4007}"#),
                                 (403, #"{"resCode":"4007"}"#), (400, #"{"nested":{"resCode":"4007"}}"#)] {
                let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
                #expect(throws: APIError.self) {
                    try client.validateHTTPResponse(response, data: Data(body.utf8), responseBody: nil)
                }
            }
        }
        #expect(events == Array(repeating: "FAIL_BATTERYWARNING", count: 6))
    }

    @Test("Only HTTP 400 with 4007 blocks remote control for battery protection")
    func batteryProtection() throws {
        let client = makeClient()
        let url = try #require(URL(string: "https://example.invalid/control/door"))
        defer { UserDefaults.standard.removeObject(forKey: "kia.protectedUntil." + client.accountId.uuidString) }
        let warning = "因电池放电保护功能已启用，无法使用远程控制服务 请启动车辆后再使用"
        for (status, code) in [(403, "4007"), (400, "4008"), (400, "4007")] {
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            let data = Data(#"{"resCode":"\#(code)"}"#.utf8)
            do {
                try client.validateHTTPResponse(response, data: data, responseBody: nil)
                Issue.record("Expected rejection")
            } catch let error as APIError {
                #expect(KiaChinaAPIClient.isBatteryProtected(accountId: client.accountId) == error.isKiaBatteryProtection)
                #expect(!KiaChinaAPIClient.isBatteryProtected(accountId: client.accountId, now: Date().addingTimeInterval(1801)))
                #expect(error.isKiaBatteryProtection == (status == 400 && code == "4007"))
                #expect((error.localizedDescription == warning) == (status == 400 && code == "4007"))
            }
        }
    }

    @Test("Only business success supplies a command receipt, never HTTP 204 alone")
    func commandOutcome() async throws {
        let path = "/api/v2/spa/vehicles/fixture-registration/control/door"
        let client = makeClient()
        for status in [200, 204, 202, 408, 455, 458, 461, 462, 464, 500, 530, 597] {
            FixtureURLProtocol.reset([
                "/api/v1/user/pin": (200, #"{"resMsg":{"controlToken":"fixture-control","expiresTime":600}}"#),
                path: (status, status == 204 ? "" : #"{"retCode":"S","resCode":"0000","resMsg":{"msgId":47}}"#)
            ])
            do {
                let capture = KiaChinaAPIClient.Submission()
                let outcome = try await KiaChinaAPIClient.$submission.withValue(capture) {
                    try await client.sendCommandWithOutcome(for: vehicle, command: .lock, authToken: token)
                }
                #expect(status == 200)
                #expect(capture.id == "47")
                #expect(outcome == .accepted)
            } catch let error as APIError {
                #expect(status != 200)
                if status == 204 {
                    #expect(error.message.contains("未确认"))
                } else {
                    #expect(error.code == status)
                    #expect(error.message == KiaRemoteFeedback.failure(status))
                }
            }
            let paths = FixtureURLProtocol.requests.compactMap { $0.url?.path }
            #expect(paths.filter { $0 != "/api/v1/user/pin" } == [path])
        }
    }

    @Test("Common control errors use the localized resource copy")
    func commonPrompts() {
        for (status, message) in [408: "请求超时", 455: "请求超时，请重新登录", 458: "请开通服务后使用",
                                  461: "请开通服务后使用", 462: "请开通增值服务包", 464: "登陆错误次数过多，请稍后再试",
                                  465: "服务口令错误", 556: "车辆网络信号弱", 500: "暂时无法使用服务，请稍后再试"] {
            #expect(KiaRemoteFeedback.failure(status) == message)
        }
    }

    @Test("Only HTTP 400 and an exact string code select an iOS prompt")
    func rejectionMatrix() throws {
        let client = makeClient()
        let url = try #require(URL(string: "https://example.invalid/control/engine"))
        let keys = ["4004": "duplicate_request_msg", "4006": "FAIL_LONGTIMEREST",
                    "4007": "FAIL_BATTERYWARNING", "4008": "network_error_remote_control_resCode_4008",
                    "4009": "network_error_remote_control_resCode_4009"]
        for (code, key) in keys {
            for status in [200, 400, 403] {
                let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
                for value: Any in [code, Int(code)!] {
                    let data = try JSONSerialization.data(withJSONObject: ["retCode": "F", "resCode": value])
                    do {
                        try client.validateHTTPResponse(response, data: data, responseBody: nil)
                        #expect(status == 200)
                    } catch let error as APIError {
                        #expect(status != 200)
                        let expected: String? = status == 400 && value is String ? key : nil
                        #expect(error.userInfo?["promptKey"] == expected)
                    }
                }
            }
        }
        #expect(KiaRemoteFeedback.sent(pushRegistered: true) == "传送成功 远程控制结果将以通知方式传达")
        #expect(KiaRemoteFeedback.sent(pushRegistered: false) == "传送成功 远程控制结果将以短信方式传达")
    }

    @Test("Low beam is capability gated and only CCS2 uses the lowbeam body")
    func lowBeamRouting() async throws {
        let client = makeClient()
        let profilePath = "/api/v1/spa/vehicles/fixture-registration/profile"
        let control = "/api/v2/spa/vehicles/fixture-registration/"
        FixtureURLProtocol.reset([profilePath: (200, #"{"vehicleOption":{}}"#)])
        await #expect(throws: APIError.self) {
            try await client.hornAndLight(vehicle: vehicle, authToken: token, lowBeam: true)
        }
        #expect(FixtureURLProtocol.requests.compactMap { $0.url?.path } == [profilePath])
        for ccs2 in [1, 0] {
            let path = control + (ccs2 == 1 ? "ccs2/control/hornlight" : "control/horn")
            let profile = #"{"vehicleOption":{"tmuInfo":{"ccuCCS2ProtocolSupport":\#(ccs2),"remoteServiceOption":{"remoteLightControlOption":0}}}}"#
            FixtureURLProtocol.reset([
                profilePath: (200, profile), path: (200, #"{"retCode":"S","resCode":"0000","msgId":"light"}"#),
                "/api/v1/user/pin": (200, #"{"resMsg":{"controlToken":"fixture-control","expiresTime":600}}"#)
            ])
            try await client.hornAndLight(vehicle: vehicle, authToken: token, lowBeam: true)
            let request = try #require(FixtureURLProtocol.requests.last)
            #expect(request.url?.path == path)
            var body = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 1024)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count > 0 else { break }
                    body.append(contentsOf: buffer.prefix(count))
                }
            }
            let json = try JSONDecoder().decode([String:String].self, from: body)
            #expect(json == (ccs2 == 1 ? ["command":"lowbeam"] : [:]))
        }
    }

    @Test("A partial warning snapshot survives the China parser and storage")
    func partialWarning() throws {
        let status = try KiaChinaAPIClient.parseVehicleStatus(["tirePressureLamp": ["tirePressureLampRR": 1]], vin: "fixture")
        let data = try JSONEncoder().encode(status)
        let saved = try JSONDecoder().decode(VehicleStatus.self, from: data)
        #expect(saved.cabinStatus?.kiaReadings?.first?.title == "右后胎压")
        #expect(saved.cabinStatus?.kiaReadings?.first?.warningIcon == "tirepressure")
    }

    @Test("Reservation rejects elapsed minutes and serializes Beijing time and supported controls")
    func reservationDraft() throws {
        let formatter = ISO8601DateFormatter()
        let now = try #require(formatter.date(from: "2036-12-12T15:59:45Z"))
        let midnight = try #require(formatter.date(from: "2036-12-12T16:00:00Z"))
        let profile = try VehicleProfile(response: ["option": ["heating1": "1", "hvacTempType": "1"]])
        var draft = KiaEngineReservation.Draft(
            date: midnight, durationMinutes: 0, climate: .on, temperatureLevel: .celsius(22), defrost: false, heating: true)
        let body = try draft.requestBody(profile: profile, asOf: now)
        #expect(body["prctIgniTime"] as? [String: String] == ["startDate": "20361213", "reserveTime": "0000"])
        #expect(body["igniOnDuration"] as? Int == 0)
        #expect(body["heating1"] as? Int == 1)
        #expect((body["airTemp"] as? [String: Any])?["value"] as? String == "10H")
        #expect((body["airTemp"] as? [String: Any])?["hvacTempType"] as? Int == 1)
        #expect(try draft.requestBody(asOf: now)["heating1"] == nil)

        draft.temperatureLevel = .low
        #expect((try draft.requestBody(profile: profile, asOf: now)["airTemp"] as? [String: Any])?["value"] as? String == "01H")
        draft.temperatureLevel = .high
        #expect((try draft.requestBody(profile: profile, asOf: now)["airTemp"] as? [String: Any])?["value"] as? String == "FEH")
        #expect(KiaEngineReservation.TemperatureLevel.from(hex: "01H") == .low)
        #expect(KiaEngineReservation.TemperatureLevel.from(hex: "08H") == .celsius(18))
        #expect(KiaEngineReservation.TemperatureLevel.from(hex: "10H") == .celsius(22))
        #expect(KiaEngineReservation.TemperatureLevel.from(hex: "18H") == .celsius(26))
        #expect(KiaEngineReservation.TemperatureLevel.from(hex: "FEH") == .high)
        #expect(KiaEngineReservation.TemperatureLevel.from(hex: "00H") == nil)
        #expect(KiaEngineReservation.TemperatureLevel.from(hex: "FFH") == nil)

        draft.temperatureLevel = .celsius(17)
        #expect(throws: APIError.self) { try draft.requestBody(profile: profile, asOf: now) }
        draft.temperatureLevel = .celsius(22)

        draft.durationMinutes = 999
        #expect(throws: APIError.self) { try draft.requestBody(asOf: now) }
        draft.durationMinutes = 5
        draft.date = now.addingTimeInterval(10)
        #expect(throws: APIError.self) { try draft.requestBody(asOf: now) }
    }

    @Test("Reservation checks the actual GET after POST and DELETE")
    func reservationRoundTrip() async throws {
        let path = "/api/v1/spa/vehicles/fixture-registration/reservation/engine"
        let success = (200, #"{"retCode":"S","resCode":"0000","resMsg":"SUCCESS"}"#)
        let empty = (200, #"{"retCode":"S","resCode":"0000","resMsg":{"retCode":"00","retMsg":"No Data Found"}}"#)
        let saved = (200, #"{"retCode":"S","resCode":"0000","resMsg":{"retCode":"00","retMsg":"SUCCESS","prctIgniTime":{"startDate":"20991213","reserveTime":"0930"},"igniOnDuration":5,"airCtrl":0,"airTemp":{"unit":0,"hvacTempType":0}}}"#)
        let date = try #require(ISO8601DateFormatter().date(from: "2099-12-13T01:30:00Z"))
        let draft = KiaEngineReservation.Draft(date: date, durationMinutes: 5, climate: .off)
        let client = makeClient()
        let jwtPayload = Data(#"{"sid":"fixture-sid"}"#.utf8).base64EncodedString()
        let session = AuthToken(accessToken: "header.\(jwtPayload).signature", refreshToken: "",
                                expiresAt: .now.addingTimeInterval(1800))

        FixtureURLProtocol.reset(["POST " + path: success, path: saved])
        let result = try await client.setEngineReservation(for: vehicle, authToken: session, draft: draft, profile: nil)
        #expect(result.prctIgniTime.date == date)
        let requests = FixtureURLProtocol.requests
        #expect(requests.map(\.httpMethod) == ["POST", "GET"])
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "offset") == "8" })
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "SID") == "fixture-sid" })
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Date")?.hasSuffix("GMT") == true })
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true })
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "ccsp-requester") == nil })

        FixtureURLProtocol.reset(["POST " + path: success, path: empty])
        await #expect(throws: APIError.self) {
            try await client.setEngineReservation(for: vehicle, authToken: session, draft: draft, profile: nil)
        }
        FixtureURLProtocol.reset(["POST " + path: success, path: saved])
        let changed = KiaEngineReservation.Draft(date: date, durationMinutes: 10, climate: .off)
        await #expect(throws: APIError.self) {
            try await client.setEngineReservation(for: vehicle, authToken: session, draft: changed, profile: nil)
        }

        FixtureURLProtocol.reset(["DELETE " + path: success, path: empty])
        try await client.cancelEngineReservation(for: vehicle, authToken: session)
        #expect(FixtureURLProtocol.requests.map(\.httpMethod) == ["DELETE", "GET"])
        #expect(FixtureURLProtocol.requests.first?.httpBody == nil)

        FixtureURLProtocol.reset([path: (200, #"{"retCode":"S","resCode":"0000","resMsg":{"retCode":"00","retMsg":"SUCCESS"}}"#)])
        await #expect(throws: APIError.self) {
            try await client.fetchEngineReservation(for: vehicle, authToken: session)
        }
    }

    @Test("Only confirmed empty cars skips vehicle details")
    func bindingCheck() async throws {
        let path = "/api/v1/profile/users/fixture-user/cars"
        let payload = Data(#"{"uid":"fixture-user","sid":"fixture-sid"}"#.utf8).base64EncodedString()
        let session = AuthToken(accessToken: "header.\(payload).signature", refreshToken: "",
                                expiresAt: .now.addingTimeInterval(1800))
        let client = makeClient()
        FixtureURLProtocol.reset([path: (200, #"{"cars":[]}"#)])
        let empty = try await client.fetchBoundVehicles(authToken: session)
        #expect(empty.isEmpty)
        #expect(FixtureURLProtocol.requests.count == 1)
        let request = try #require(FixtureURLProtocol.requests.first)
        #expect(request.value(forHTTPHeaderField: "SID") == "fixture-sid")
        #expect(request.value(forHTTPHeaderField: "offset") == "8")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + session.accessToken)
        for key in ["Date", "ccsp-device-id", "ccsp-application-id", "ccsp-service-id"] {
            #expect(request.value(forHTTPHeaderField: key)?.isEmpty == false)
        }
        for response in [(400, #"{"errCode":"4002"}"#), (200, #"{"vehicles":[]}"#),
                         (200, #"{"errCode":"4002","cars":[]}"#), (200, #"{"cars":null}"#)] {
            FixtureURLProtocol.reset([path: response])
            await #expect(throws: APIError.self) { try await client.fetchBoundVehicles(authToken: session) }
            #expect(FixtureURLProtocol.requests.count == 1)
        }
        FixtureURLProtocol.reset([path: (200, #"{"cars":[{"carId":"abc"}]}"#),
            "/api/v1/vehicles": (200, #"{"vehicles":[{"vin":"fixture-vin","carId":"abc"}]}"#)])
        let bound = try await client.fetchBoundVehicles(authToken: session)
        #expect(bound.map(\.vin) == ["fixture-vin"])
        #expect(FixtureURLProtocol.requests.compactMap { $0.url?.path } == [path, "/api/v1/vehicles"])
        FixtureURLProtocol.reset([:])
        await #expect(throws: APIError.self) { try await client.fetchBoundVehicles(authToken: token) }
        #expect(FixtureURLProtocol.requests.isEmpty)
    }

    @Test("Manual DL3C refresh reads live lock and coordinates, never the stale snapshot")
    func manualLockAndPosition() async throws {
        let client = makeClient()
        let root = "/api/v2/spa/vehicles/fixture-registration/"
        let pin = #"{"retCode":"S","resCode":"0000","resMsg":{"controlToken":"test-control","expiresTime":600}}"#
        let locked = #"{"retCode":"S","resCode":"0000","resMsg":{"status":{"doorLock":"1","engine":false}}}"#
        FixtureURLProtocol.reset(["/api/v1/user/pin":(200,pin), root+"status":(200,locked),
            root+"location":(200,#"{"retCode":"S","resCode":"0000","resMsg":{"gpsDetail":{"coord":{"lat":"31.25","lon":121.5}}}}"#)])
        let status = try await client.refreshChinaVehicle(vehicle, authToken: token)
        #expect(status.lockStatus == .locked)
        #expect(FixtureURLProtocol.requests.filter { $0.httpMethod == "GET" }.allSatisfy { $0.timeoutInterval == 28 })
        #expect(status.location == .init(latitude:31.25,longitude:121.5))
        #expect(Set(FixtureURLProtocol.requests.filter { $0.httpMethod == "GET" }.compactMap { $0.url?.path }) == [root+"status",root+"location"])
        FixtureURLProtocol.reset([root+"status":(200,locked),root+"location":(500,"{}")])
        let partial = try await client.refreshChinaVehicle(vehicle, authToken: token)
        #expect(partial.lockStatus == .locked && !partial.location.hasCoordinates)
        FixtureURLProtocol.reset([root+"status":(500,"{}"),root+"location":(500,"{}")])
        await #expect(throws: (any Error).self) { try await client.refreshChinaVehicle(vehicle, authToken: token) }
        #expect(!FixtureURLProtocol.requests.contains { $0.url?.path.hasSuffix("/latest") == true })
    }

    @Test("Invalid GPS and absent lock flags do not imply a location or an unlocked car")
    func missingManualData() throws {
        for coord in [["lat":0,"lon":0],["lat":31],["lat":92,"lon":127],["lat":32,"lon":190]] {
            #expect(KiaChinaAPIClient.locationPoint(["coord":coord]) == nil)
        }
        let absent = try KiaChinaAPIClient.parseVehicleStatus(["engine":false], vin:"fixture")
        #expect(absent.lockStatus == .unknown)
        let unlocked = try KiaChinaAPIClient.parseVehicleStatus(["doorLock":"false"], vin:"fixture")
        #expect(unlocked.lockStatus == .unlocked)
    }

    @Test("Missing local PIN is distinct from a wrong PIN and transport errors")
    func missingPIN() async throws {
        FixtureURLProtocol.reset([:])
        let client = makeClient(pin: "")
        do {
            _ = try await client.refreshChinaVehicle(vehicle, authToken: token)
            Issue.record("Expected a PIN setup request")
        } catch let error as APIError {
            #expect(error.requiresChinaPINSetup)
            #expect(error.code == nil)
            #expect(error.errorType == .invalidPin)
        }
        #expect(FixtureURLProtocol.requests.isEmpty)
        #expect(!APIError(message: "远程控制需要 PIN").requiresChinaPINSetup)
        #expect(!APIError(message: "PIN 错误", code: 403, errorType: .invalidPin).requiresChinaPINSetup)
    }

    private var token: AuthToken {
        .init(accessToken: "fixture-access", refreshToken: "fixture-refresh", expiresAt: .now.addingTimeInterval(1800))
    }

    private var vehicle: Vehicle {
        .init(vin: "fixture-vin", regId: "fixture-registration", model: "K5",
              accountId: UUID(), fuelType: .gas, generation: 3,
              odometer: .init(length: 5000, units: .kilometers))
    }

    private func makeClient(pin: String = "0000") -> KiaChinaAPIClient {
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [FixtureURLProtocol.self]
        return KiaChinaAPIClient(
            configuration: .init(region: .china, brand: .kia, username: "fixture", password: "",
                                 pin: pin, accountId: UUID(), deviceId: "fixture-device"),
            urlSession: URLSession(configuration: session)
        )
    }
}

private final class FixtureURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var responses: [String: (Int, String)] = [:]
    nonisolated(unsafe) private static var recorded: [URLRequest] = []

    static var requests: [URLRequest] { lock.withLock { recorded } }

    static func reset(_ fixtures: [String: (Int, String)]) {
        lock.withLock {
            responses = fixtures
            recorded = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let (code, body) = Self.lock.withLock {
            Self.recorded.append(request)
            return Self.responses[(request.httpMethod ?? "GET") + " " + url.path]
                ?? Self.responses[url.path] ?? (404, "{}")
        }
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

// Cancel only after URLSession has started loading. No real vehicle or timer is involved.
private final class SuspendDuringRead: URLProtocol, @unchecked Sendable {
    @MainActor static let transport = KiaVehicleHTTP()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Task { @MainActor in SuspendDuringRead.transport.setBackground(true) }
    }
    override func stopLoading() {}
}
