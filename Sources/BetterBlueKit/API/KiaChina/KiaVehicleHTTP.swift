import Foundation

/// Scene-scoped vehicle traffic. Never invalidate URLSession.shared or cancel other accounts' sessions.
@MainActor
public final class KiaVehicleHTTP {
    public static let shared = KiaVehicleHTTP()
    @TaskLocal public static var userControl = false
    @TaskLocal public static var receiptRegistration: String?
    private var receiptRequests = Set<UUID>()
    private var background = false
    private var requests: [UUID: Task<(Data, URLResponse), Error>] = [:]

    public func setBackground(_ value: Bool) {
        background = value
        if value {
            for (id, task) in requests where !receiptRequests.contains(id) { task.cancel() }
        }
    }

    func data(for request: URLRequest, session: URLSession, isControl: Bool = false, delegate: URLSessionTaskDelegate? = nil) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        // An authenticated, user-invoked lock screen command can run without a foreground scene.
        // Only the current start receipt can outlive the foreground scene.
        let receipt = Self.receiptRegistration.map { id in
            !id.isEmpty && request.httpMethod == "GET" && request.url?.scheme == "https"
                && request.url?.host == "prd.cn-ccapi.kia.com"
                && request.url?.path == "/api/v1/spa/notifications/\(id)/records"
                && request.url?.query == nil
        } ?? false
        guard !background || receipt || (isControl && Self.userControl) else { throw CancellationError() }
        let id = UUID()
        if receipt { receiptRequests.insert(id) }
        let task = Task {
            try Task.checkCancellation()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-AuditPassiveReads") {
                NSLog("[K5Audit] transport started")
            }
            #endif
            return try await session.data(for: request, delegate: delegate)
        }
        requests[id] = task
        defer {
            requests.removeValue(forKey: id)
            receiptRequests.remove(id)
        }
        return try await withTaskCancellationHandler {
            do {
                let result = try await task.value
                guard !task.isCancelled else { throw CancellationError() }
                return result
            } catch {
                if task.isCancelled { throw CancellationError() }
                throw error
            }
        } onCancel: {
            task.cancel()
        }
    }
}

/// Direct transports outside APIClientBase. Keep credentials, pictures and form bodies out of logs.
@MainActor
public enum DirectHTTPLog {
    public static var sink: HTTPLogSink?
    private static let unscoped = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    public static func record(_ request: URLRequest, account: UUID?, type: HTTPRequestType,
                              start: Date, status: Int?, failure: String?, destination: HTTPLogSink? = nil) {
        let host = request.url?.host ?? "unknown"
        let path = request.url?.path ?? ""
        let safePath: String
        if type == .webNavigation {
            safePath = "/"
        } else if type == .bluetoothKey, path.contains("/data/") {
            let fields = path.split(separator: "/")
            safePath = "/api/v1/apps/dkc/dkcsa/data/" + fields.dropFirst(6).map {
                ["user", "owner", "car", "req", "device", "sharekey", "sharekeycnt", "status"].contains($0) ? String($0) : "_"
            }.joined(separator: "/")
        } else {
            safePath = path.replacingOccurrences(of: #"/[A-Za-z0-9_-]{16,}(?=/|$)"#, with: "/_", options: .regularExpression)
        }
        (destination ?? sink)?(HTTPLog(timestamp: start, accountId: account ?? unscoped, requestType: type,
            method: request.httpMethod ?? "GET", url: (request.url?.scheme ?? "https") + "://" + host + safePath,
            requestHeaders: [:], requestBody: nil, responseStatus: status, responseHeaders: [:],
            responseBody: nil, error: failure, duration: Date().timeIntervalSince(start)))
    }

    public static func data(for request: URLRequest, account: UUID?, type: HTTPRequestType,
                            destination: HTTPLogSink? = nil, session: URLSession = .shared,
                            vehicle: Bool = false, delegate: URLSessionTaskDelegate? = nil) async throws -> (Data, URLResponse) {
        let start = Date()
        do {
            let result: (Data, URLResponse)
            if vehicle {
                result = try await KiaVehicleHTTP.shared.data(for: request, session: session, delegate: delegate)
            } else {
                result = try await session.data(for: request, delegate: delegate)
            }
            let status = (result.1 as? HTTPURLResponse)?.statusCode
            record(request, account: account, type: type, start: start, status: status,
                   failure: status == nil ? "无效响应" : nil, destination: destination)
            return result
        } catch {
            let code = (error as NSError).code
            let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
            record(request, account: account, type: type, start: start, status: nil,
                   failure: cancelled ? "已取消" : "网络错误（\(code)）", destination: destination)
            throw error
        }
    }
}
