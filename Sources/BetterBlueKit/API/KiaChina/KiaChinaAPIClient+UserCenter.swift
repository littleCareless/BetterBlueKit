//
//  KiaChinaAPIClient+UserCenter.swift
//  BetterBlueKit
//
//  用户中心（个人信息 + 账号与安全 + 退出登录）接口层。
//  依据 CODEX_USER_CENTER_HANDOFF.md 实现：
//    - GET  /api/v1/user/profile                           (当前实测 401，调用方需兜底)
//    - POST /api/v1/cpw/vehicles/{id}/profile/picture      (头像写入)
//    - POST /api/v1/cpw/picture                            (Step4 头像写入)
//    - PUT  /api/v1/user/pin?token=                        (PIN 校验/开关)
//    - POST /join/common/getWechatBindStatus.do            (微信绑定状态 — 严格只读，不调用解绑)
//    - POST /api/v1/spa/devices/logout                     (服务端设备登出)
//

import Foundation

extension KiaChinaAPIClient {

    // MARK: - 1. 用户资料 (GET /api/v1/user/profile)

    /// 读取用户资料（用户名 / 姓名 / 手机号）。
    /// 注意：当前实测仅带 CCSP Bearer token 可能返回 401 (`4010 Require authentication`)，
    /// 此时抛出 `.authenticationRequired`，由上层回退到本地账号信息。
    public func fetchUserProfile(authToken: AuthToken) async throws -> KiaUserProfile {
        let token = authToken.accessToken.hasPrefix("Bearer ")
            ? authToken.accessToken
            : "Bearer \(authToken.accessToken)"
        let headers = businessHeaders(deviceId: currentDeviceId.isEmpty ? nil : currentDeviceId, token: token)
        guard let url = URL(string: baseURL + "/api/v1/user/profile") else {
            throw KiaUserCenterError.endpointUnavailable("无效的 user/profile 地址")
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "GET"
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let (data, response) = try await DirectHTTPLog.data(for: request, account: accountId, type: .userCenter, destination: logSink, vehicle: true)
        await KiaResponseArchive.shared.record(data, response, request: request, account: accountId)
        guard let http = response as? HTTPURLResponse else {
            throw KiaUserCenterError.serverError(0, "无 HTTP 响应")
        }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if http.statusCode == 401 {
            let errMsg = (json["errMsg"] as? String) ?? (json["resMsg"] as? String) ?? "4010 Require authentication"
            throw KiaUserCenterError.authenticationRequired(errMsg)
        }
        guard (200...299).contains(http.statusCode) else {
            let errMsg = (json["errMsg"] as? String) ?? (json["resMsg"] as? String)
            throw KiaUserCenterError.serverError(http.statusCode, errMsg)
        }
        guard let profile = KiaUserProfile(response: json) else {
            throw KiaUserCenterError.serverError(http.statusCode, "未返回可解析的用户资料字段")
        }
        return profile
    }

    // MARK: - 2. 头像写入 (POST /api/v1/cpw/vehicles/{id}/profile/picture & /api/v1/cpw/picture)

    static func avatarBody(_ png: Data) throws -> Data {
        guard png.starts(with: [137,80,78,71,13,10,26,10]), png.count >= 24,
              png.count <= 2_000_000 else { throw KiaUserCenterError.invalidImageData }
        let width = png[16..<20].reduce(0) { $0 * 256 + Int($1) }
        let height = png[20..<24].reduce(0) { $0 * 256 + Int($1) }
        guard (1...620).contains(width), (1...620).contains(height),
              width * height <= 384_000 else { throw KiaUserCenterError.invalidImageData }
        return try JSONEncoder().encode(["profilePicture": png.base64EncodedString()])
    }

    /// Step4 is scoped by the authenticated account. Do not send a local account UUID.
    public func uploadCPWPicture(imageData: Data, accessToken: String) async throws {
        let path = "/api/v1/cpw/picture"
        guard let url = URL(string: baseURL + path) else {
            throw KiaUserCenterError.endpointUnavailable("无效的头像上传地址")
        }
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.httpMethod = "POST"
        for (key, value) in cpwSettingsHeaders(accessToken) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try Self.avatarBody(imageData)

        let (data, response) = try await DirectHTTPLog.data(for: request, account: accountId, type: .userCenter, destination: logSink)
        await KiaResponseArchive.shared.record(data, response, request: request, account: accountId)
        guard let http = response as? HTTPURLResponse else {
            throw KiaUserCenterError.serverError(0, "无 HTTP 响应")
        }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (200...299).contains(http.statusCode), json["resultType"] as? String != "F" else {
            throw KiaUserCenterError.serverError(http.statusCode, json["resultMessage"] as? String)
        }
    }

    // MARK: - 3. 手动校验远程控制 PIN (PUT /api/v1/user/pin?token=)

    /// 调用 `PUT /api/v1/user/pin?token=` 校验已保存的 PIN。
    /// 返回 controlToken（若服务端下发）供后续远控复用。
    @discardableResult
    public func verifyUserPin(pin: String, authToken: AuthToken) async throws -> String? {
        let trimmed = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw KiaUserCenterError.endpointUnavailable("请先填写远程控制 PIN")
        }
        let token = authToken.accessToken.hasPrefix("Bearer ")
            ? authToken.accessToken
            : "Bearer \(authToken.accessToken)"
        let headers = businessHeaders(deviceId: currentDeviceId.isEmpty ? nil : currentDeviceId, token: token)
        guard let url = URL(string: baseURL + "/api/v1/user/pin?token=") else {
            throw KiaUserCenterError.endpointUnavailable("无效的 PIN 接口地址")
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "PUT"
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "deviceId": currentDeviceId,
            "pin": trimmed
        ])

        let (data, response) = try await DirectHTTPLog.data(for: request, account: accountId, type: .userCenter, destination: logSink)
        await KiaResponseArchive.shared.record(data, response, request: request, account: accountId)
        guard let http = response as? HTTPURLResponse else {
            throw KiaUserCenterError.serverError(0, "无 HTTP 响应")
        }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (200...299).contains(http.statusCode) else {
            let msg = (json["errMsg"] as? String) ?? (json["resMsg"] as? String)
            throw KiaUserCenterError.serverError(http.statusCode, msg)
        }
        let payload = (json["resMsg"] as? [String: Any]) ?? json
        return payload["controlToken"] as? String
    }

    // MARK: - 4. 微信绑定状态（严格只读，不提供解绑调用）

    /// 查询微信绑定状态：`POST /join/common/getWechatBindStatus.do`。
    /// 遵循约束：只读查询，绝不调用 `bindWechat.do` 解绑。
    public func fetchWechatBindStatus() async throws -> KiaWechatBindStatus {
        guard let url = URL(string: "\(uarsBase)/join/common/getWechatBindStatus.do") else {
            throw KiaUserCenterError.endpointUnavailable("无效的微信状态查询地址")
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        if let uars = uarsToken, !uars.isEmpty {
            request.setValue(uars, forHTTPHeaderField: "uarsToken")
            request.setValue("Bearer \(uars)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = Data("{}".utf8)

        let (data, response) = try await DirectHTTPLog.data(for: request, account: accountId, type: .userCenter, destination: logSink, vehicle: true)
        await KiaResponseArchive.shared.record(data, response, request: request, account: accountId)
        guard let http = response as? HTTPURLResponse else {
            throw KiaUserCenterError.serverError(0, "无 HTTP 响应")
        }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if http.statusCode == 401 {
            throw KiaUserCenterError.authenticationRequired("UARS 会话未认证")
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = (json["msg"] as? String) ?? (json["message"] as? String)
            throw KiaUserCenterError.serverError(http.statusCode, msg)
        }
        return KiaWechatBindStatus(response: json)
    }

    // MARK: - 5. 退出登录 (POST /api/v1/spa/devices/logout)

    /// 服务端设备登出：`POST /api/v1/spa/devices/logout`。
    /// 带完整 CCSP 业务头（Authorization / ccsp-service-id / ccsp-application-id / ccsp-device-id / Date / SID / offset）。
    public func deviceLogout(authToken: AuthToken) async throws {
        let token = authToken.accessToken.hasPrefix("Bearer ")
            ? authToken.accessToken
            : "Bearer \(authToken.accessToken)"
        var headers = businessHeaders(deviceId: currentDeviceId.isEmpty ? nil : currentDeviceId, token: token)
        headers["offset"] = "8"

        guard let url = URL(string: spaAPI + "devices/logout") else {
            throw KiaUserCenterError.endpointUnavailable("无效的登出地址")
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let (data, response) = try await DirectHTTPLog.data(for: request, account: accountId, type: .userCenter, destination: logSink)
        await KiaResponseArchive.shared.record(data, response, request: request, account: accountId)
        guard let http = response as? HTTPURLResponse else {
            throw KiaUserCenterError.serverError(0, "无 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw KiaUserCenterError.serverError(http.statusCode, nil)
        }
    }
}
