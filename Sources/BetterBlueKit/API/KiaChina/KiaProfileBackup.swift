import Foundation

public struct KiaProfileBackup: Codable, Identifiable, Sendable {
    public let backupId: String
    public let vehicleId: String
    public let backupTitle: String
    public let memo: String?
    public let regDate: String?
    public var id: String { backupId }

    static func validate(_ json: [String: Any], status: Int) throws {
        guard status == 200, json["resultType"] as? String == "S" else {
            throw APIError(message: "未能确认用户设定服务已受理")
        }
    }

    static func list(_ json: [String: Any], status: Int, vehicleId: String) throws -> [Self] {
        try validate(json, status: status)
        guard let entity = json["responseEntity"] as? [String: Any],
              let list = entity["backupList"] as? [[String: Any]] else {
            throw APIError(message: "未收到备份列表")
        }
        let data = try JSONSerialization.data(withJSONObject: list.filter { $0["vehicleId"] as? String == vehicleId })
        return try JSONDecoder().decode([Self].self, from: data)
    }
}

extension KiaChinaAPIClient {
    public func profileBackups(vehicleId: String, accessToken: String) async throws -> [KiaProfileBackup] {
        _ = try cpwSettingsProfilePath(for: vehicleId)
        let (_, json, http) = try await performJSONRequest(url: baseURL + "/api/v1/cpw/backup",
            headers: cpwSettingsHeaders(accessToken), requestType: .fetchVehicleStatus)
        return try KiaProfileBackup.list(json, status: http.statusCode, vehicleId: vehicleId)
    }

    public func submitBackup(vehicleId: String, accessToken: String, title: String, memo: String,
                             send existing: KiaProfileBackup?) async throws {
        _ = try cpwSettingsProfilePath(for: vehicleId)
        let path: String
        if let existing {
            guard existing.vehicleId == vehicleId else { throw KiaCPWSettings.Failure.invalidVehicle }
            _ = try cpwSettingsProfilePath(for: existing.id)
            path = "/api/v1/cpw/backup/\(existing.id)/send"
        } else {
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw APIError(message: "请填写备份名称")
            }
            path = "/api/v1/cpw/backup/create/\(vehicleId)"
        }
        let (_, json, http) = try await performJSONRequest(url: baseURL + path, method: .POST,
            headers: cpwSettingsHeaders(accessToken),
            body: ["vehicleId": vehicleId, "backupTitle": existing?.backupTitle ?? title,
                   "memo": existing.map { $0.memo ?? "" } ?? memo], requestType: .sendCommand)
        try KiaProfileBackup.validate(json, status: http.statusCode)
    }
}
