import Foundation

public struct BleKeyCount: Decodable, Sendable {
    public let ownerShareKeyCnt, ownerRequestKeyAcceptCnt, userRequestKeyCnt, userShareKeyAcceptCnt: Int
}

public struct KiaBLEKeys: Sendable {
    public typealias Row = [String: KiaJSONValue]
    public enum Query: CaseIterable, Sendable {
        // LIVE_VERIFIED per handoff (not an iOS live run).
        case count, keys, devices
        // STATIC_VERIFIED. Sharing path follows DkcServerApi + handoff.
        case incoming, outgoing, shared, status
    }
    public enum Payload: Sendable {
        case counts(BleKeyCount)
        case rows([Row])
    }
    // STATIC_VERIFIED. Asset ID for rename is supplied by SharedKey only.
    public enum Change: Sendable {
        case rename(asset: String, alias: String)
        case cancel(request: String)
        case refuse(request: String)
    }

    private let accountId: UUID?
    private let headers: [String: String]
    private let device, uid, car, vin: String

    init(accountId: UUID? = nil, headers: [String: String], uid: String, car: String, vin: String) throws {
        guard let device = headers["ccsp-device-id"], headers["SID"]?.isEmpty == false,
              [device, uid, car, vin].allSatisfy({ !$0.isEmpty && $0.allSatisfy {
                  $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
              } }) else { throw APIError(message: "蓝牙钥匙登录信息不完整，请重新登录") }
        self.accountId = accountId
        self.device = device
        self.headers = headers
        self.uid = uid
        self.car = car
        self.vin = vin
    }

    private func request(_ path: String) throws -> URLRequest {
        let url = try URL("https://prd.cn-ccapi.kia.com/api/v1/apps/dkc/dkcsa/" + path,
                          strategy: .url)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.allHTTPHeaderFields = headers
        request.setValue("8", forHTTPHeaderField: "offset")
        return request
    }

    func readRequest(_ query: Query) throws -> URLRequest {
        let owner = "owner/\(device)/\(uid)"
        let user = "user/\(device)/\(uid)"
        let path = switch query {
        case .count: "\(owner)/sharekeycnt"
        case .keys: "\(user)/sharekey"
        case .devices: "\(owner)/\(car)/device"
        case .incoming: "\(owner)/req/sharekey"
        case .outgoing: "\(user)/req/sharekey"
        case .shared: "\(owner)/\(car)/sharekey"
        case .status: "car/\(device)/\(uid)/\(vin)/status"
        }
        return try request("data/" + path)
    }

    func writeRequest(_ change: Change) throws -> URLRequest {
        var body = ["deviceId": device, "userId": uid]
        let path: String
        switch change {
        case let .rename(asset, alias):
            path = "nick/sharekey"
            body["virtualKeyAssetId"] = asset
            body["vehicleAlias"] = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        case let .cancel(id):
            path = "cancel/sharekey"
            body["requestId"] = id
            body["divType"] = "S"
        case let .refuse(id):
            path = "refusal/owner/req/sharekey"
            body["requestId"] = id
        }
        guard body.values.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              let auth = headers["Authorization"], auth.hasPrefix("Bearer "), auth.count > 7
        else { throw APIError(message: "缺少钥匙或请求信息") }
        var req = try request("mod/" + path)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(String(auth.dropFirst(7)), forHTTPHeaderField: "controlToken")
        req.httpBody = try JSONEncoder().encode(body)
        return req
    }

    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await DirectHTTPLog.data(for: request, account: accountId, type: .bluetoothKey, session: Self.session, vehicle: true)
        await KiaResponseArchive.shared.record(data, response, request: request, account: accountId)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw APIError(message: "蓝牙钥匙服务返回 HTTP \(code)") }
        return data
    }

    static func checked(_ data: Data) throws -> Row {
        let row = try JSONDecoder().decode(Row.self, from: data)
        for field in ["errorCode", "errCode", "resultCode"] {
            if let code = row[field]?.stringValue, !["", "0", "0000"].contains(code) {
                throw APIError(message: "蓝牙钥匙服务错误（\(code)）")
            }
        }
        guard row["retCode"]?.stringValue != "F", row["resultType"]?.stringValue != "F",
              (row["errorMsg"]?.stringValue ?? "").isEmpty else {
            throw APIError(message: "蓝牙钥匙服务未确认请求")
        }
        return row
    }

    // The management view recursively displays every field it receives. Keep SDK
    // objects out of that tree and never coerce numbers or booleans into write IDs.
    private static func managementRow(_ raw: Row, for query: Query) -> Row {
        func strings(_ source: Row, _ names: [String]) -> Row {
            source.filter { key, value in
                guard names.contains(key), case let .string(text) = value else { return false }
                return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }

        var row = strings(raw, ["vehicleAlias", "vehicleModelNm", "plateNo", "vin", "modelName",
                                "osName", "requestDate", "requestMsg", "status"])
        let identifier = query == .keys ? "virtualKeyAssetId" : "requestId"
        if query == .keys || query == .incoming || query == .outgoing {
            row[identifier] = strings(raw, [identifier])[identifier]
        }
        for name in ["ownerUserInfo", "requestUserInfo"] {
            if let person = raw[name]?.objectValue {
                row[name] = .object(strings(person, ["userName", "userPhoneNum"]))
            }
        }
        if let period = raw["period"]?.objectValue {
            row["period"] = .object(strings(period, ["startDate", "endDate"]))
        }
        if let permissions = raw["permission"]?.arrayValue {
            row["permission"] = .array(permissions.compactMap { item in
                guard let permission = item.objectValue else { return nil }
                return .object(strings(permission, ["actionName"]))
            })
        }
        return row
    }

    static func decode(_ data: Data, for query: Query) throws -> Payload {
        let root = try checked(data)
        switch query {
        case .count: return .counts(try JSONDecoder().decode(BleKeyCount.self, from: data))
        case .status:
            guard let status = root["vehicleStatus"]?.objectValue ?? root["status"]?.objectValue ??
                root["resMsg"]?.objectValue ?? (root["engine"] != nil ? root : nil), !status.isEmpty
            else { throw APIError(message: "未返回车辆状态") }
            return .rows([status])
        default:
            let key = query == .keys || query == .shared ? "sharingList" : "requestSharingList"
            guard let items = root[key]?.arrayValue else { throw APIError(message: "未返回钥匙列表") }
            return .rows(try items.map {
                guard let row = $0.objectValue else { throw APIError(message: "钥匙记录格式异常") }
                return managementRow(row, for: query)
            })
        }
    }

    public func read(_ query: Query) async throws -> Payload {
        try Self.decode(await send(readRequest(query)), for: query)
    }

    public func submit(_ change: Change) async throws {
        _ = try Self.checked(await send(writeRequest(change)))
    }
}
