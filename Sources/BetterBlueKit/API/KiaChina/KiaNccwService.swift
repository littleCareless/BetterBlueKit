import Foundation

/// Read-only vehicle care requests to the Kia China NCCW service.
public struct KiaNccwService: Sendable {
    public enum Endpoint: String, CaseIterable, Sendable {
        case score = "getSafeDrivingPoint"
        case history = "getSafeDrivingHistory"
        case diagnosis = "getDiagnosisResult"

        var payloadKey: String {
            switch self {
            case .score: "safeDrivingPointVO"
            case .history: "safeDrivingHistoryVO"
            case .diagnosis: "diagnosisResultVO"
            }
        }
    }

    public enum Failure: LocalizedError, Sendable {
        case invalidVehicle, missingSession, invalidResponse
        case http(Int)
        case business(String)

        public var errorDescription: String? {
            switch self {
            case .invalidVehicle: "车辆识别码无效"
            case .missingSession: "起亚账号会话不可用"
            case .invalidResponse: "车辆关怀响应格式不正确"
            case .http(let status): "车辆关怀请求失败（HTTP \(status)）"
            case .business(let code): "车辆关怀服务返回错误（\(code)）"
            }
        }
    }

    public struct DrivingScore: Codable, Sendable {
        public let score: Double?
        public let userPercentile: Double?
        public let vehiclePercentile: Double?
        public let driverCount: Double?
        public let reportMonth: String?
        public let drivingHours: Double?
        public let distance: Double?

        init(_ fields: [String: KiaJSONValue]) {
            score = fields["rptMonthPercentage"]?.numberValue
            userPercentile = fields["currPcnt"]?.numberValue
            vehiclePercentile = fields["currVhclPcnt"]?.numberValue
            driverCount = fields["driverCnt"]?.numberValue
            reportMonth = fields["rptYearMonth"]?.stringValue
            drivingHours = fields["rptMonthDrvTime"]?.numberValue.map { $0 / 3600 }
            distance = fields["rptMonthDrvDistance"]?.numberValue
        }
    }

    public struct Month: Codable, Sendable, Identifiable {
        public var id: Int { index }
        public let index: Int
        public let label: String
        public let hours: Double?
        public let distance: Double?
        public let hardBraking: Double?
        public let hardAcceleration: Double?
        public let hardCornering: Double?
        public let riskyDriving: Double?
    }

    public struct SystemStatus: Sendable {
        public let name: String
        public let stable: Bool?
    }

    private let accountId: UUID?
    public init(accountId: UUID? = nil) { self.accountId = accountId }

    public func score(vin: String, accessToken: String) async throws -> DrivingScore? {
        let result = try await read(.score, vin: vin, accessToken: accessToken)
        return result["report"]?.objectValue.map(DrivingScore.init)
    }

    public func history(vin: String, accessToken: String) async throws -> [Month] {
        let result = try await read(.history, vin: vin, accessToken: accessToken)
        var series: [String: [KiaJSONValue]] = [:]
        for entry in result["history"]?.arrayValue ?? [] {
            guard let data = entry.objectValue, let key = data["dataType"]?.stringValue,
                  let values = data["dataValues"]?.arrayValue else { continue }
            series[key] = values
        }
        let count = series.filter { $0.key != "07" }.values.map(\.count).max() ?? 0
        func value(_ type: String, _ index: Int) -> KiaJSONValue? {
            guard let values = series[type], values.indices.contains(index) else { return nil }
            return values[index]
        }
        return (0..<count).map { index in
            Month(index: index, label: value("07", index)?.stringValue ?? Self.completedMonthLabel(offset: index - count),
                  hours: value("01", index)?.numberValue.map { $0 / 3600 },
                  distance: value("02", index)?.numberValue, hardBraking: value("03", index)?.numberValue,
                  hardAcceleration: value("04", index)?.numberValue, hardCornering: value("05", index)?.numberValue,
                  riskyDriving: value("06", index)?.numberValue)
        }
    }

    /// The H5 labels unlabeled history buckets as consecutive completed months.
    private static func completedMonthLabel(offset: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .gmt
        guard let date = calendar.date(byAdding: .month, value: offset, to: Date()) else { return "—" }
        let parts = calendar.dateComponents([.year, .month], from: date)
        guard let year = parts.year, let month = parts.month else { return "—" }
        return String(format: "%04d-%02d", year, month)
    }

    public func diagnosis(vin: String, accessToken: String) async throws -> [SystemStatus] {
        let result = try await read(.diagnosis, vin: vin, accessToken: accessToken)
        return (result["diagnosisRst"]?.arrayValue ?? []).compactMap { entry in
            guard let item = entry.objectValue, let name = item["name"]?.stringValue, !name.isEmpty else { return nil }
            let stable: Bool? = switch item["isStable"]?.stringValue?.lowercased() {
            case "true": true
            case "false": false
            default: nil
            }
            return SystemStatus(name: name, stable: stable)
        }
    }

    private static let callback = "cb"
    private static let base = "https://nccw.hyundaibluelink.com.cn:8091/nccw/"

    private func read(_ endpoint: Endpoint, vin: String, accessToken: String) async throws -> [String: KiaJSONValue] {
        let canonicalVIN = vin.uppercased()
        guard canonicalVIN.range(of: #"^[A-HJ-NPR-Z0-9]{17}$"#, options: .regularExpression) != nil else {
            throw Failure.invalidVehicle
        }
        let token = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = token.lowercased().hasPrefix("bearer ") ? String(token.dropFirst(7)) : token
        guard !bare.isEmpty, bare.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              bare.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure.missingSession }

        let url = URL(string: Self.base + endpoint.rawValue + ".do?callback=" + Self.callback)!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpShouldHandleCookies = false
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let encoded = ("Bearer " + bare).addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw Failure.missingSession
        }
        request.httpBody = Data("vin=\(canonicalVIN)&token=\(encoded)&brand=K".utf8)

        let (bytes, response) = try await DirectHTTPLog.data(for: request, account: accountId, type: .drivingCare, vehicle: true, delegate: NoRedirects())
        await KiaResponseArchive.shared.record(bytes, response, request: request, account: accountId)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard http.statusCode == 200 else { throw Failure.http(http.statusCode) }
        let json = try Self.unwrapJSONP(bytes)
        guard let root = try? JSONDecoder().decode([String: KiaJSONValue].self, from: json),
              let payload = root[endpoint.payloadKey]?.objectValue,
              let code = payload["resultInfo"]?.objectValue?["resultCode"]?.stringValue else {
            throw Failure.invalidResponse
        }
        guard code == "0" else {
            throw Failure.business(code.range(of: #"^[0-9]{1,6}$"#, options: .regularExpression) == nil ? "未知" : code)
        }
        return payload
    }

    static func unwrapJSONP(_ bytes: Data) throws -> Data {
        guard var wrapper = String(data: bytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw Failure.invalidResponse
        }
        if wrapper.hasPrefix("/**/") { wrapper.removeFirst(4) }
        if wrapper.hasSuffix(";") { wrapper.removeLast() }
        let prefix = callback + "("
        guard wrapper.hasPrefix(prefix), wrapper.hasSuffix(")") else { throw Failure.invalidResponse }
        return Data(wrapper.dropFirst(prefix.count).dropLast().utf8)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

private extension KiaJSONValue {
    var numberValue: Double? {
        let number = stringValue.flatMap(Double.init)
        return number?.isFinite == true ? number : nil
    }
}
