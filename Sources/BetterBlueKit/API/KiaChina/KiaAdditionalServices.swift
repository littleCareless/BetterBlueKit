import Foundation

public struct KiaQuota: Sendable {
    public let host: String
    public let remaining: Int
    public let limit: Int
    public let reset: Date?
    public let observed: Date

    init?(_ response: HTTPURLResponse) {
        guard let host = response.url?.host,
              let limit = response.value(forHTTPHeaderField: "X-RateLimit-Limit").flatMap(Int.init),
              let left = response.value(forHTTPHeaderField: "X-RateLimit-Remaining").flatMap(Int.init),
              limit > 0, (0...limit).contains(left) else { return nil }
        self.host = host
        self.limit = limit
        remaining = left
        observed = Date()
        reset = response.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(Int64.init).flatMap {
            (1_000_000_000...9_999_999_999).contains($0) ? Date(timeIntervalSince1970: Double($0)) : nil
        }
    }
}

enum KiaIdleAlert {
    static func count(_ data: [String: Any]) -> Int? {
        guard let idle = data["idlevalue"] as? [String: Any], let n = idle["maxNotiCount"] as? NSNumber,
              CFGetTypeID(n) != CFBooleanGetTypeID(), let count = Int(n.stringValue), count >= 0 else { return nil }
        return count
    }

    static func update(_ data: [String: Any], old: Int, new: Int) throws -> [String: Any] {
        guard old != new, new > 0, count(data) == old, var idle = data["idlevalue"] as? [String: Any] else {
            throw APIError(message: "次数无效或设置已变化，请重新查询")
        }
        let keys = ["idlevalue","alertmodeValue","curfewvalue","geofencevalue","speedvalue","valetvalue"]
        var body = data.filter { keys.contains($0.key) }
        idle["maxNotiCount"] = new
        body["idlevalue"] = idle
        return body
    }
}

public enum KiaExtraAction: Sendable {
    case destination(String, Double, Double)
    case idle(Int, Int)
    case windows([Int], Int)

    public var title: String {
        switch self {
        case .destination: "发送目的地到车机"
        case .idle: "修改怠速提醒次数"
        case .windows(_, let mode): mode == 0 ? "关闭所选车窗" : mode == 1 ? "打开所选车窗" : "所选车窗微开通风"
        }
    }

    static func route(_ name: String, _ lat: Double, _ lon: Double, device: String) throws -> [String: Any] {
        guard !device.isEmpty, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (-90...90).contains(lat), (-180...180).contains(lon), lat != 0 || lon != 0 else {
            throw APIError(message: "请核对地点名称、经纬度和设备登记状态")
        }
        // Open-source HERE format only. No inferred value for the official app's encrypted src.
        let poi: [String: Any] = ["name": name, "addr": name, "phone": "", "zip": "", "placeid": "",
            "waypointID": 1, "lang": 1, "src": "HERE",
            "coord": ["lat": lat, "lon": lon, "alt": 0, "type": 0] as [String: Any]]
        return ["deviceID": device, "poiInfoList": [poi]]
    }
}

extension VehicleProfile {
    public var individualWindowCount: Int {
        guard remoteWindow == 1, let scope = vehicleOption["tmuInfo"]?.objectValue?["windowSafetyOption2"]?.intValue else { return 0 }
        return [1:1, 2:2, 3:4][scope] ?? 0
    }

    func windowFields(_ selected: [Int], mode: Int) throws -> [String: Any] {
        guard !selected.isEmpty, selected.allSatisfy({ (0..<individualWindowCount).contains($0) }),
              (0...2).contains(mode), mode != 2 || remoteVentilationMode == 1 else {
            throw APIError(message: "当前车辆不支持所选车窗操作")
        }
        let ccs = ccs2Supported == true
        let keys = ccs ? ["drvSeatWindow","psgSeatWindow","rlSeatWindow","rrSeatWindow"]
                       : ["frontLeft","frontRight","backLeft","backRight"]
        var result: [String: Any] = [:]
        for i in selected { result[keys[i]] = mode }
        if ccs {
            guard let position = driverSeatLocation, !position.isEmpty else { throw APIError(message: "未确认驾驶位") }
            result["drvSeatLoc"] = position
        }
        return result
    }
}

extension KiaChinaAPIClient {
    public func submitExtra(_ action: KiaExtraAction, vehicle: Vehicle, token: AuthToken,
                            profile: VehicleProfile?) async throws -> String {
        let id = vehicle.regId
        let alert = try KiaServiceQuery.alerts.request(id: id, month: "").path
        let path: String
        let body: [String: Any]
        let headers: [String: String]
        func readAlert() async throws -> [String: Any] {
            let (_, json, http) = try await performJSONRequest(url: baseURL + alert, headers: chinaUserHeaders(token),
                requestType: .fetchVehicleStatus, vin: vehicle.vin)
            return try KiaServiceQuery.payload(json, status: http.statusCode)
        }
        switch action {
        case .idle(let old, let new):
            body = try KiaIdleAlert.update(try await readAlert(), old: old, new: new)
            path = baseURL + alert + "value"
            headers = chinaUserHeaders(token)
        case .destination(let name, let lat, let lon):
            guard vehicle.marketOptions?.ccs2Supported != true else { throw APIError(message: "此导航格式仅适用于非 CCS2 车机") }
            body = try KiaExtraAction.route(name, lat, lon, device: currentDeviceId)
            path = spaAPIv2 + "vehicles/\(id)/location/routes"
            headers = try await controlHeaders(token, false)
        case .windows(let selection, let mode):
            guard let profile else { throw APIError(message: "未读取车窗能力") }
            let ccs = profile.ccs2Supported == true
            body = try profile.windowFields(selection, mode: mode)
            path = spaAPIv2 + "vehicles/\(id)/" + (ccs ? "ccs2/" : "") + "control/windowcurtain"
            headers = try await controlHeaders(token, ccs)
        }
        try Task.checkCancellation()
        let (_, json, http) = try await performJSONRequest(url: path, method: .POST, headers: headers,
            body: body, requestType: .sendCommand, vin: vehicle.vin)
        guard http.statusCode == 200, json["retCode"] as? String == "S", json["resCode"] as? String == "0000" else {
            throw APIError(message: "未能确认服务端受理，请先核对结果，勿重复发送")
        }
        if case .idle(_, let new) = action {
            guard let saved = try? await readAlert(), KiaIdleAlert.count(saved) == new else {
                throw APIError(message: "服务端已受理，但未能回读确认，请重新查询")
            }
            return "已回读确认，最大提醒次数为 \(new) 次"
        }
        let receiptID = try Self.acceptedIdentifier(json, status: http.statusCode)
        return receiptID.isEmpty ? "服务端已受理，尚未确认车辆执行" : "服务端已受理，正在核查执行记录"
    }
}
