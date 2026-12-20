import Foundation

/// Only for static vehicle profile reads. Live status and CPW settings have separate freshness rules.
@MainActor
public final class KiaVehicleProfileCache {
    public static let shared = KiaVehicleProfileCache()

    public struct Scope: Hashable, Codable, Sendable {
        let account: UUID
        let vin: String
        let registration: String

        public init(account: UUID, vin: String, registration: String) {
            self.account = account
            self.vin = vin
            self.registration = registration
        }
    }

    private struct Snapshot: Codable {
        let scope: Scope
        let fetched: Date
        let payload: Data

        func read(for key: Scope, now: Date?) throws -> VehicleProfile? {
            if let now, !(0..<86400).contains(now.timeIntervalSince(fetched)) { return nil }
            guard scope == key,
                  let fields = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else { return nil }
            let profile = try VehicleProfile(response: fields)
            return profile.basic.fields.isEmpty ? nil : profile
        }
    }

    private var flights: [Scope: Task<VehicleProfile, Error>] = [:]

    /// Only migrate a successful response from this account and this exact vehicle endpoint.
    public func historicalSnapshot(for key: Scope, log: HTTPLog) -> Data? {
        guard log.accountId == key.account, !key.registration.isEmpty,
              log.url == "https://prd.cn-ccapi.kia.com/api/v1/spa/vehicles/\(key.registration)/profile",
              log.method == "GET", log.responseStatus == 200, log.error == nil,
              let body = log.responseBody, let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["retCode"] as? String == "S", json["resCode"] as? String == "0000",
              let profile = try? VehicleProfile(response: json), !profile.basic.fields.isEmpty,
              !profile.vehicleOption.fields.isEmpty || !profile.option.fields.isEmpty else { return nil }
        if let vin = profile.basic.string("vin"), !vin.contains("*"), !vin.contains("REDACTED"), vin != key.vin { return nil }
        var fields = profile.redactedDictionary()
        fields = fields.filter { ["basic", "device", "option", "serviceOption", "vehicleOption"].contains($0.key) }
        guard let payload = try? JSONSerialization.data(withJSONObject: fields) else { return nil }
        return try? JSONEncoder().encode(Snapshot(scope: key, fetched: log.timestamp, payload: payload))
    }

    /// Passive views may show last-known data, never initiate a fetch on a miss or expiry.
    public func lastKnown(for key: Scope, stored: Data?) -> VehicleProfile? {
        guard let stored, let snapshot = try? JSONDecoder().decode(Snapshot.self, from: stored) else { return nil }
        return try? snapshot.read(for: key, now: nil)
    }

    public func profile(
        for key: Scope, stored: Data?, force: Bool = false, now: Date = .now,
        fetch: @escaping @MainActor () async throws -> VehicleProfile,
        save: @escaping @MainActor (VehicleProfile, Data) throws -> Void
    ) async throws -> VehicleProfile {
        try Task.checkCancellation()
        if let flight = flights[key] { return try await flight.value }
        if !force, let stored, let snapshot = try? JSONDecoder().decode(Snapshot.self, from: stored),
           let cached = try? snapshot.read(for: key, now: now) {
            return cached
        }
        // A view disappearing must not cancel another page's read or prevent persistence.
        let task = Task { @MainActor in
            defer { flights[key] = nil }
            let profile = try await fetch()
            guard !profile.basic.fields.isEmpty else { throw APIError(message: "未获取到完整车辆档案") }
            let data = try JSONSerialization.data(withJSONObject: profile.redactedDictionary())
            let snapshot = Snapshot(scope: key, fetched: now, payload: data)
            try save(profile, JSONEncoder().encode(snapshot))
            return profile
        }
        flights[key] = task
        return try await task.value
    }
}
