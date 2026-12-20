import Foundation
import Testing
@testable import BetterBlueKit

@MainActor
struct KiaVehicleProfileCacheTests {
    typealias Cache = KiaVehicleProfileCache

    @MainActor
    final class Store {
        var stored: Data?
        var requests = 0
        var saves = 0
        var invalid = false
        var cache = Cache()
        let account = UUID()
        func read(age: Double = 0, force: Bool = false, account: UUID? = nil,
                  vin: String = "car", registration: String = "id") async throws -> VehicleProfile {
            let key = Cache.Scope(account: account ?? self.account, vin: vin, registration: registration)
            return try await cache.profile(for: key, stored: stored, force: force,
                                           now: Date(timeIntervalSince1970: 100000 + age)) { [self] in
                requests += 1
                await Task.yield()
                return try VehicleProfile(response: invalid ? [:] : [
                    "basic": ["modelYear": 2023], "option": ["trim": "A"],
                    "vehicleOption": ["tmuInfo": ["remoteServiceOption": ["remoteWindow": 1]]]
                ])
            } save: { [self] _, data in
                stored = data
                saves += 1
            }
        }
    }

    @Test func passiveReadsNeverFetchEvenWhenStale() async throws {
        let store = Store()
        let key = Cache.Scope(account: store.account, vin: "car", registration: "id")
        #expect(store.cache.lastKnown(for: key, stored: nil) == nil)
        #expect(store.cache.lastKnown(for: key, stored: Data([1])) == nil)
        #expect(store.requests == 0)
        _ = try await store.read()
        for _ in 0..<20 {
            #expect(store.cache.lastKnown(for: key, stored: store.stored)?.remoteWindow == 1)
        }
        let other = Cache.Scope(account: UUID(), vin: "car", registration: "id")
        #expect(store.cache.lastKnown(for: other, stored: store.stored) == nil)
        #expect(store.requests == 1 && store.saves == 1)
    }

    @Test func restartAndExpiry() async throws {
        let store = Store()
        _ = try await store.read()
        store.cache = Cache()
        let cached = try await store.read(age: 86399)
        #expect(cached.remoteWindow == 1 && cached.option.string("trim") == "A")
        #expect(store.requests == 1 && store.saves == 1)
        _ = try await store.read(age: 86400)
        #expect(store.requests == 2)
        _ = try await store.read(age: 86401, force: true)
        #expect(store.requests == 3)
        _ = try await store.read(age: 2)
        #expect(store.requests == 4)
    }

    @Test func isolationAndRecovery() async throws {
        let store = Store()
        _ = try await store.read()
        _ = try await store.read(account: UUID())
        _ = try await store.read(vin: "other")
        _ = try await store.read(vin: "other", registration: "rebound")
        store.stored = Data([1])
        _ = try await store.read()
        #expect(store.requests == 5)
        store.invalid = true
        await #expect(throws: APIError.self) { try await store.read(force: true) }
        _ = try await store.read()
        #expect(store.requests == 6 && store.saves == 5)
        store.invalid = false
        _ = try await store.read(force: true)
        #expect(store.requests == 7 && store.saves == 6)
    }

    @Test func simultaneousPages() async throws {
        let store = Store()
        let first = Task { try await store.read() }
        let second = Task { try await store.read(force: true) }
        _ = try await first.value
        _ = try await second.value
        #expect(store.requests == 1 && store.saves == 1)
    }
}

extension KiaVehicleProfileCacheTests {
    @Test func migrationRequiresExactVehicleAndAccount() throws {
        let account = UUID()
        let cache = Cache()
        let key = Cache.Scope(account: account, vin: "car", registration: "first")
        func migrate(_ owner: UUID, _ registration: String, vin: String = "car") -> Data? {
            let log = HTTPLog(timestamp: .distantPast, accountId: owner, requestType: .fetchVehicles, method: "GET",
                              url: "https://prd.cn-ccapi.kia.com/api/v1/spa/vehicles/\(registration)/profile",
                              requestHeaders: [:], requestBody: nil, responseStatus: 200, responseHeaders: [:],
                              responseBody: #"{"retCode":"S","resCode":"0000","resMsg":{"vinInfo":[{"basic":{"vin":"\#(vin)"},"option":{"trim":"A"}}]}}"#,
                              error: nil, duration: 1)
            return cache.historicalSnapshot(for: key, log: log)
        }
        #expect(migrate(UUID(), "first") == nil)
        #expect(migrate(account, "other") == nil)
        #expect(migrate(account, "first", vin: "other") == nil)
        let saved = try #require(migrate(account, "first"))
        #expect(cache.lastKnown(for: key, stored: saved)?.option.string("trim") == "A")
    }
}
