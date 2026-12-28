//
//  KiaChinaAPIClient.swift
//  BetterBlueKit
//
//  Kia China (Kia Connect CN) API Client — SKELETON / 移植骨架
//
//  移植自 hyundai_kia_connect_api/KiaUvoApiCN.py（逆向 iOS 5.05/build109，Hyundai 实车验证）。
//  对应我们自己的抓包：Android 5.06 build425，prd.cn-ccapi.kia.com。
//
//  ⚠️ 状态：骨架（登录/设备注册/状态查询已按 Python 流程落地；命令需接通用 sendCommand）。
//  ⚠️ 中国区是"UARS 服务端换 code，返回 HTML 嵌 token bundle"，不是标准 oauth2/token。
//  ⚠️ 待实车验证点标 [VERIFY]。
//

import CryptoKit
import Foundation

@MainActor
public final class KiaChinaAPIClient: APIClientBase, APIClientProtocol {

    public internal(set) var latestQuota: KiaQuota?

    // MARK: - 常量（中国区 Kia）
    // 来自我们 APK 资源 AppConfigAuthClientId（与 Python SDK 完全一致）
    static let serviceId = "9d5df92a-06ae-435f-b459-8304f2efcc67"   // ccsp-service-id = client_id
    // ⚠️ [VERIFY] APP_ID 分歧：我们 APK(Android5.06)=eea8762c...，SDK(iOS)=5519a969...
    //    先用 APK 真值；若报 4002 再换 SDK 值。
    static let secretID = "tsXdkUg08Av2ZZzXOgWzJyxUT6yeSnNNQkXXPRdKWEANwl1p"
    static let appId = "eea8762c-adfc-4ee4-8d7a-6e2452ddf342"
    static let appIdSDKAlt = "5519a969-295f-4c5a-a27e-9d9fab2bd50c"

    static let baseDomain = "prd.cn-ccapi.kia.com"
    static let uarsDomain = "uars-k.hmgmobility.com.cn"

    // 真机/抓包 UA 形态（iOS 端为 CFNetwork；Android 端可保留 okhttp 形态）
    static let userAgent = "Kia Connect/5.06 (Android; Build/425)"

    // MARK: - 三种登录入口 URL（实测 200/302，直接嵌 WebView）
    public static func deviceUuid() -> String { UUID().uuidString.uppercased() }
    /// ① 验证码登录页 (实测 200, title CCS2.0-短信登录)
    public func smsLoginURL(deviceUuid: String) -> URL? {
        URL(string: "\(uarsBase)/join/sms/loginInit.do?cocd=K&deviceUuid=\(deviceUuid)")
    }
    /// ② 密码登录入口 (实测 302 → 官方账号 SPA)
    public func passwordLoginURL(deviceUuid: String) -> URL? {
        URL(string: "\(uarsBase)/join/account/loginInit.do?cocd=K&deviceUuid=\(deviceUuid)&redirect=")
    }
    /// ③ 微信登录入口
    public func wechatLoginURL(deviceUuid: String) -> URL? {
        URL(string: "\(uarsBase)/join/wechat/loginInit.do?cocd=K&deviceUuid=\(deviceUuid)")
    }
    /// 微信开放平台 AppId（APK 资源确证）
    public static let wechatAppId = "wxb158bd581363c75f"

    var baseURL: String { "https://\(Self.baseDomain)" }
    var userAPI:  String { baseURL + "/api/v1/user/" }
    var spaAPI:   String { baseURL + "/api/v1/spa/" }
    var spaAPIv2: String { baseURL + "/api/v2/spa/" }
    var uarsBase: String { "https://\(Self.uarsDomain)" }

    public override var apiName: String { "KiaChina" }

    // 会话级状态（对应 Python self._uars_state）
    /// UARS 会话 token（与 ccsp accessToken 是不同凭证）—— 存 Keychain
    var uarsToken: String? {
        get { ChinaCredentialStore.shared.string(for: .uarsToken) }
        set { ChinaCredentialStore.shared.set(newValue, for: .uarsToken) }
    }
    /// UARS tokenCode —— 存 Keychain
    private var tokenCode: String? {
        get { ChinaCredentialStore.shared.string(for: .tokenCode) }
        set { ChinaCredentialStore.shared.set(newValue, for: .tokenCode) }
    }
    /// 已注册设备 ID（服务端要求每次业务请求带 ccsp-device-id；必须持久化，否则重启后 4002）
    // The generic implementation creates a local UUID, which CCSP rejects.
    public override func registerDevice() async throws -> String? {
        currentDeviceId.isEmpty ? nil : currentDeviceId
    }

    private var _currentDeviceId: String = ""
    var currentDeviceId: String {
        get {
            if !_currentDeviceId.isEmpty { return _currentDeviceId }
            return configuration.deviceId ?? ChinaCredentialStore.shared.string(for: .deviceId) ?? ""
        }
        set {
            _currentDeviceId = newValue
            ChinaCredentialStore.shared.set(newValue, for: .deviceId)
        }
    }

    // Account and temporary clients can share a login, even across device registration.
    // Compare process-local tags so the cache needs neither the access token nor the PIN.
    private static let controlKey = SymmetricKey(size: .bits256)
    private struct ControlOwner: Equatable {
        let accountId: UUID
        let session: HMAC<SHA256>.MAC
        let pin: HMAC<SHA256>.MAC
    }

    private func controlOwner(_ authToken: AuthToken) -> ControlOwner {
        ControlOwner(accountId: accountId,
                     session: HMAC<SHA256>.authenticationCode(for: Data(authToken.accessToken.utf8), using: Self.controlKey),
                     pin: HMAC<SHA256>.authenticationCode(for: Data(pin.utf8), using: Self.controlKey))
    }

    @MainActor private final class ControlEntry {
        let owner: ControlOwner
        var grant: ControlGrant?
        var task: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<String, Error>] = [:]

        init(_ owner: ControlOwner) { self.owner = owner }

        func finish(_ result: Result<String, Error>) {
            task = nil
            for waiter in waiters.values { waiter.resume(with: result) }
            waiters.removeAll()
        }
    }

    private static var controlEntries: [UUID: ControlEntry] = [:]

    /// Call on local account removal, session reset or a committed PIN change.
    public static func invalidateControlToken(accountId: UUID) {
        guard let entry = controlEntries.removeValue(forKey: accountId) else { return }
        entry.task?.cancel()
        entry.finish(.failure(CancellationError()))
    }

    func invalidateControlToken(authToken: AuthToken) {
        guard Self.controlEntries[accountId]?.owner == controlOwner(authToken) else { return }
        Self.invalidateControlToken(accountId: accountId)
    }

    private var currentPhoneNo: String = ""
    private var cachedApplicationToken: AuthToken?

    /// 注入现成 access_token（已有会话时跳过登录，直接调业务接口）
    public func injectToken(_ jwt: String, deviceId: String = "") {
        self.presetToken = jwt.hasPrefix("Bearer ") ? jwt : "Bearer \(jwt)"
        if !deviceId.isEmpty { self.currentDeviceId = deviceId }
    }
    private var presetToken: String?
    // APP_ID 自动 fallback：优先 APK 值(ea8...)，遇 4002 切 SDK 值(5519...)
    private var currentAppId: String = KiaChinaAPIClient.appId
    private var appIdFallbackUsed: Bool = false
    /// 最近一次业务响应原文（诊断用，首次真机跑把真实结构暴露出来）
    public private(set) var lastRawResponse: [String: Any] = [:]

    // MARK: - 登录（Python login 五步流程）
    // 智能登录：password 若是 6 位纯数字，视为"短信验证码"，username 视为手机号，走短信登录；
    // 否则走账号密码 signin。
    public func login() async throws -> AuthToken {
        if let preset = presetToken {
            return AuthToken(accessToken: preset, refreshToken: "",
                             expiresAt: Date().addingTimeInterval(21600))
        }
        // 中国区没有可用的 refreshToken 且无密码 → 必须重新走官方 Web 登录，
        // 不要用空账号密码去撞 /signin（会连续 401）
        if configuration.refreshToken?.isEmpty != false, password.isEmpty {
            throw APIError(message: "登录已过期，请重新使用官方账号登录")
        }
        // 优先用已存 refreshToken 续期（避免重新走 Web 登录）
        if let rt = configuration.refreshToken, !rt.isEmpty {
            do {
                let seed = AuthToken(accessToken: "", refreshToken: rt, expiresAt: .distantPast)
                return try await refresh(authToken: seed)
            } catch {
                // 续期也失败：没有密码就无法重登，直接给出明确提示，避免 401 死循环
                if password.isEmpty {
                    throw APIError(message: "登录已过期，请重新使用官方账号登录")
                }
            }
        }
        return try await loginWithCredentials()
    }

    private func loginWithCredentials() async throws -> AuthToken {
        guard !password.isEmpty else {
            throw APIError(message: "登录已过期，请重新使用官方账号登录", errorType: .invalidCredentials)
        }
        let isSmsCode = password.count == 6 && password.allSatisfy { $0.isNumber }
        if isSmsCode {
            return try await loginWithSMS(phone: username, code: password)
        }
        let deviceUuid = UUID().uuidString.uppercased()

        // Step1: 引导 UARS web 会话（302 进入授权流）
        _ = try await performRequest(
            url: "\(uarsBase)/join/account/loginInit.do?cocd=K&deviceUuid=\(deviceUuid)&redirect=",
            headers: ["User-Agent": Self.userAgent], requestType: .login)

        // Step2: authorize，redirect_uri 指向 UARS callback（关键差异）
        let state = Self.makeStateParam(deviceUuid: deviceUuid, interfaceId: "UARS-COM-040")
        let redirect = "\(uarsBase)%2Fjoin%2Fccsp%2FloginCallback.do".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let authorizeURL = "\(baseURL)/api/v1/user/oauth2/authorize?response_type=code"
            + "&client_id=\(Self.serviceId)&redirect_uri=\(redirect)&state=\(state)&lang=zh&scope=url.login"
        _ = try await performRequest(url: authorizeURL, headers: ["User-Agent": Self.userAgent], requestType: .login)

        // Step3: 提交账号密码（mobileNum 必带，可为空）
        let signinBody: [String: Any] = ["email": username, "password": password, "mobileNum": ""]
        var (_, signinResp, _) = try await performJSONRequest(
            url: "\(baseURL)/api/v1/user/signin", method: .POST,
            headers: businessHeaders(deviceId: nil, token: nil),
            body: signinBody, requestType: .login)
        // APP_ID fallback：4002/鉴权失败时切 SDK 值重试一次
        if Self.isParamError(signinResp) && !appIdFallbackUsed {
            appIdFallbackUsed = true
            currentAppId = Self.appIdSDKAlt
            (_, signinResp, _) = try await performJSONRequest(
                url: "\(baseURL)/api/v1/user/signin", method: .POST,
                headers: businessHeaders(deviceId: nil, token: nil),
                body: signinBody, requestType: .login)
        }
        guard let redirectURL = signinResp["redirectUrl"] as? String else {
            throw APIError(message: "signin 无 redirectUrl（账号可能要求短信/微信登录）: \(signinResp)")
        }

        // Step4: 跟随 redirectUrl，UARS 服务端换 code 并返回 HTML 内嵌 token bundle
        let (htmlData, _) = try await performRequest(
            url: redirectURL, headers: ["User-Agent": Self.userAgent], requestType: .login)
        let html = String(data: htmlData, encoding: .utf8) ?? ""
        let bundle = try Self.extractUARSBundle(html)
        guard let data = bundle["data"] as? [String: Any],
              let ccsp = data["ccspToken"] as? [String: Any],
              let access = ccsp["accessToken"] as? String else {
            throw APIError(message: "UARS callback 未返回 token bundle")
        }
        self.uarsToken = data["uarsToken"] as? String
        self.tokenCode = data["tokenCode"] as? String
        let expiresIn = Int(String(describing: ccsp["expiresIn"] ?? "")) ?? 21600   // 6h
        let tokenType = (ccsp["tokenType"] as? String) ?? "Bearer"
        let refresh = (ccsp["refreshToken"] as? String) ?? ""

        // Step5: 注册设备拿 deviceId（业务请求 ccsp-device-id 必需）
        let deviceId = try await registerDeviceWith(token: "\(tokenType) \(access)")
        self.currentDeviceId = deviceId
        self.currentPhoneNo = username
        bindRenewal(data, uuid: deviceUuid, access: "\(tokenType) \(access)")

        return AuthToken(accessToken: "\(tokenType) \(access)",
                         refreshToken: refresh,
                         expiresAt: Date().addingTimeInterval(TimeInterval(expiresIn)))
    }

    /// WebView 登录拿到 OAuth code（或 redirectUrl）后：换 token bundle → 注册设备 → AuthToken
    /// 供 KiaLoginWebView 在拦截到 loginCallback.do(code=..) 后调用
    public func loginWithWebCode(_ code: String, loginUUID: String? = nil) async throws -> AuthToken {
        // 若传入的是整条回调 URL（兜底），直接走 UARS bundle
        if code.hasPrefix("http") && code.contains("loginCallback.do") {
            return try await finishFromRedirect(code, loginUUID: loginUUID)
        }
        // 用 code 走标准 OAuth token 端点（Basic Auth）
        let basic = Self.base64("\(Self.serviceId):\(Self.secretID)")
        let redirect = "\(uarsBase)/join/ccsp/loginCallback.do"
        var form = "grant_type=authorization_code&code=\(code)&redirect_uri=\(redirect)"
        // token 端点走 x-www-form-urlencoded
        let (data, resp) = try await performRequest(
            url: "\(baseURL)/api/v1/user/oauth2/token", method: .POST,
            headers: ["Authorization": "Basic \(basic)", "Content-Type": "application/x-www-form-urlencoded"],
            body: form.data(using: .utf8), requestType: .login)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard let access = json["access_token"] as? String else {
            // 兜底：若返回 redirectUrl，走 UARS bundle
            if let redirectURL = json["redirectUrl"] as? String {
                return try await finishFromRedirect(redirectURL, loginUUID: loginUUID)
            }
            throw APIError(message: "换取 token 失败(code=\(code)): \(json) HTTP\(resp.statusCode)")
        }
        let tt = (json["token_type"] as? String) ?? "Bearer"
        let exp = Int(String(describing: json["expires_in"] ?? "")) ?? 21600
        let refresh = (json["refresh_token"] as? String) ?? ""
        self.currentDeviceId = try await registerDeviceWith(token: "\(tt) \(access)")
        return AuthToken(accessToken: "\(tt) \(access)", refreshToken: refresh,
                         expiresAt: Date().addingTimeInterval(TimeInterval(exp)))
    }

    /// 直接吃 JS bridge 传来的 bundle JSON（官方 Web 页 CommonResult/LoginResult 的载荷）
    public func finishFromBundleJSON(_ jsonString: String, loginUUID: String? = nil) async throws -> AuthToken {
        guard let data = jsonString.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw APIError(message: "bridge payload 不是合法 JSON")
        }
        // 可能直接是 bundle，也可能外面包了一层
        let bundle: [String: Any]
        if let d = obj["data"] as? [String: Any], d["uarsToken"] != nil || d["ccspToken"] != nil {
            bundle = obj
        } else if let nested = obj["result"] as? [String: Any],
                  let d = nested["data"] as? [String: Any], d["uarsToken"] != nil {
            bundle = nested
        } else {
            throw APIError(message: "bridge payload 无 token bundle: \(jsonString.prefix(200))")
        }
        guard let dataObj = bundle["data"] as? [String: Any],
              let ccsp = dataObj["ccspToken"] as? [String: Any],
              let access = ccsp["accessToken"] as? String else {
            throw APIError(message: "bundle 无 ccspToken.accessToken")
        }
        self.uarsToken = dataObj["uarsToken"] as? String
        self.tokenCode = dataObj["tokenCode"] as? String
        let tt = (ccsp["tokenType"] as? String) ?? "Bearer"
        let exp = Int(String(describing: ccsp["expiresIn"] ?? "")) ?? 21600
        let refresh = (ccsp["refreshToken"] as? String) ?? ""
        self.currentDeviceId = try await registerDeviceWith(token: "\(tt) \(access)")
        bindRenewal(dataObj, uuid: loginUUID, access: "\(tt) \(access)")
        return AuthToken(accessToken: "\(tt) \(access)", refreshToken: refresh,
                         expiresAt: Date().addingTimeInterval(TimeInterval(exp)))
    }

    /// 直接用回调页 HTML 解析 token bundle（WebView 路径；保留 WebView cookie，最稳）
    public func finishFromRedirectHTML(_ html: String, loginUUID: String? = nil) async throws -> AuthToken {
        let bundle = try Self.extractUARSBundle(html)
        guard let data = bundle["data"] as? [String: Any],
              let ccsp = data["ccspToken"] as? [String: Any],
              let access = ccsp["accessToken"] as? String else {
            throw APIError(message: "回调 HTML 无 token bundle")
        }
        self.uarsToken = data["uarsToken"] as? String
        self.tokenCode = data["tokenCode"] as? String
        let tt = (ccsp["tokenType"] as? String) ?? "Bearer"
        let exp = Int(String(describing: ccsp["expiresIn"] ?? "")) ?? 21600
        let refresh = (ccsp["refreshToken"] as? String) ?? ""
        self.currentDeviceId = try await registerDeviceWith(token: "\(tt) \(access)")
        bindRenewal(data, uuid: loginUUID, access: "\(tt) \(access)")
        return AuthToken(accessToken: "\(tt) \(access)", refreshToken: refresh,
                         expiresAt: Date().addingTimeInterval(TimeInterval(exp)))
    }

    /// 跟随 UARS redirectUrl → HTML 内嵌 token bundle（与 login Step4 同逻辑）
    public func finishFromRedirect(_ redirectURL: String, loginUUID: String? = nil) async throws -> AuthToken {
        let (htmlData, _) = try await performRequest(url: redirectURL, headers: ["User-Agent": Self.userAgent], requestType: .login)
        return try await finishFromRedirectHTML(String(decoding: htmlData, as: UTF8.self), loginUUID: loginUUID)
    }

    static func base64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }

    // MARK: - 刷新 token（silentsignin，会话 cookie 续期；失败回退完整登录）
    /// 用 refresh_token 走标准 OAuth 换发
    private func refreshWithToken(_ rt: String) async throws -> AuthToken {
        let basic = Self.base64("\(Self.serviceId):\(Self.secretID)")
        let formValueCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let encoded = rt.addingPercentEncoding(withAllowedCharacters: formValueCharacters) else {
            throw APIError(message: "refresh_token 编码失败")
        }
        let body = "grant_type=refresh_token&refresh_token=\(encoded)"
        var req = URLRequest(url: URL(string: baseURL + "/api/v1/user/oauth2/token")!)
        req.httpMethod = "POST"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 15
        req.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(body.utf8)
        let (data, resp) = try await DirectHTTPLog.data(for: req, account: accountId, type: .login, destination: logSink, session: urlSession)
        await KiaResponseArchive.shared.record(data, resp, request: req, account: accountId)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = obj["access_token"] as? String, !access.isEmpty else {
            throw APIError(message: "refresh_token 换发失败")
        }
        let tt = (obj["token_type"] as? String) ?? "Bearer"
        let exp = Int(String(describing: obj["expires_in"] ?? "")) ?? 21600
        return AuthToken(accessToken: "\(tt) \(access)",
                         refreshToken: (obj["refresh_token"] as? String) ?? rt,
                         expiresAt: Date().addingTimeInterval(TimeInterval(exp)))
    }

    // Web login and subsequent launches use different clients. Restore only an
    // exact session match, never combine a login UUID with another user's JWT.
    struct Renewal: Codable {
        let uuid: String
        let jwt: String
        var access: String
    }

    var renewalStore = ChinaCredentialStore.shared
    private var renewal: Renewal? {
        didSet {
            guard let renewal, let data = try? JSONEncoder().encode(renewal) else { return }
            renewalStore.set(String(decoding: data, as: UTF8.self), for: .renewalSession)
        }
    }

    private func restoreRenewal(for token: AuthToken) {
        guard !token.accessToken.isEmpty, renewal?.access != token.accessToken,
              let value = renewalStore.stringRaw(for: .renewalSession),
              let saved = try? JSONDecoder().decode(Renewal.self, from: Data(value.utf8)),
              saved.access == token.accessToken else { return }
        renewal = saved
    }

    private func bindRenewal(_ bundle: [String: Any], uuid: String?, access: String) {
        renewal = nil
        guard let uuid, UUID(uuidString: uuid) != nil, let jwt = bundle["uarsToken"] as? String,
              !jwt.isEmpty, jwt.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return }
        renewal = Renewal(uuid: uuid, jwt: jwt, access: access)
    }

    func renewUARS(uuid: String, jwt: String) async throws -> AuthToken {
        guard let url = URL(string: uarsBase + "/join/common/refreshToken.do") else {
            throw APIError(message: "账号续期地址无效")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("K", forHTTPHeaderField: "code")
        request.setValue(uuid, forHTTPHeaderField: "device-uuid")
        request.setValue(jwt, forHTTPHeaderField: "uars-token")
        let (data, response) = try await DirectHTTPLog.data(for: request, account: accountId, type: .login, destination: logSink, session: urlSession, delegate: HandoffNoRedirects())
        await KiaResponseArchive.shared.record(data, response, request: request, account: accountId)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["retCode"] as? String == "S", root["resCode"] as? String == "0000",
              let fields = root["data"] as? [String: Any],
              let access = fields["accessToken"] as? String, !access.isEmpty,
              let refresh = fields["refreshToken"] as? String, !refresh.isEmpty,
              let type = fields["tokenType"] as? String, type.lowercased() == "bearer",
              let lifetime = fields["expiresIn"], let seconds = Int(String(describing: lifetime)), seconds > 0 else {
            throw APIError(message: "未确认账号续期成功")
        }
        return AuthToken(accessToken: "Bearer " + access, refreshToken: refresh,
                         expiresAt: Date().addingTimeInterval(TimeInterval(seconds)))
    }

    public func refresh(authToken: AuthToken) async throws -> AuthToken {
        restoreRenewal(for: authToken)
        // 优先标准 refresh_token 换发
        if !authToken.refreshToken.isEmpty {
            do {
                let fresh = try await refreshWithToken(authToken.refreshToken)
                if renewal?.access == authToken.accessToken { renewal?.access = fresh.accessToken }
                return fresh
            } catch is APIError {
                // A rejected refresh grant can still have a valid paired UARS session.
            }
        }
        try Task.checkCancellation()
        if let session = renewal, session.access == authToken.accessToken {
            do {
                let fresh = try await renewUARS(uuid: session.uuid, jwt: session.jwt)
                guard renewal?.access == session.access else { throw CancellationError() }
                renewal?.access = fresh.accessToken
                return fresh
            } catch is APIError {
                // Continue with silent sign-in only after an explicit rejection.
            }
        }
        try Task.checkCancellation()
        do {
            let (_, resp, _) = try await performJSONRequest(
                url: baseURL + "/api/v1/user/silentsignin", method: .POST,
                headers: businessHeaders(deviceId: nil, token: nil),
                body: ["intUserId": ""], requestType: .login)
            guard let redirectURL = resp["redirectUrl"] as? String else {
                throw APIError(message: "silentsignin 无 redirectUrl")
            }
            let (htmlData, _) = try await performRequest(url: redirectURL, headers: ["User-Agent": Self.userAgent], requestType: .login)
            let bundle = try Self.extractUARSBundle(String(data: htmlData, encoding: .utf8) ?? "")
            guard let data = bundle["data"] as? [String: Any],
                  let ccsp = data["ccspToken"] as? [String: Any],
                  let access = ccsp["accessToken"] as? String else {
                throw APIError(message: "silentsignin token bundle 无效")
            }
            self.uarsToken = data["uarsToken"] as? String
            self.tokenCode = data["tokenCode"] as? String
            let expiresIn = Int(String(describing: ccsp["expiresIn"] ?? "")) ?? 21600
            let tt = (ccsp["tokenType"] as? String) ?? "Bearer"
            if let session = renewal, session.access == authToken.accessToken {
                bindRenewal(data, uuid: session.uuid, access: "\(tt) \(access)")
            }
            return AuthToken(accessToken: "\(tt) \(access)",
                             refreshToken: (ccsp["refreshToken"] as? String) ?? authToken.refreshToken,
                             expiresAt: Date().addingTimeInterval(TimeInterval(expiresIn)))
        } catch {
            // 回退完整登录（需有账号密码）
            try Task.checkCancellation()
            return try await loginWithCredentials()
        }
    }

    // MARK: - 短信验证码登录（中国区常用，走 sbs-sps auth）
    /// 请求短信验证码（原 CN 原生 App 用 /api/v1/sbs-sps/auth/certReq/ccsp）
    public func requestSMSCode(phone: String) async throws {
        let body: [String: Any] = [
            "appInfo": Self.appInfo(),
            "deviceInfo": Self.deviceInfo(phoneOrCode: phone),
            "userAuth": ["authType": 3, "userAuth": "", "userID": ""],
        ]
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + "/api/v1/sbs-sps/auth/certReq/ccsp", method: .POST,
            headers: businessHeaders(deviceId: nil, token: nil), body: body, requestType: .login)
        if let code = resp["retCode"] as? String, code != "S" && code != "0" {
            throw APIError(message: "请求验证码失败: \(resp)")
        }
    }
    /// 短信验证码登录：验码(code) + 走 UARS 换 token
    public func loginWithSMS(phone: String, code: String) async throws -> AuthToken {
        // 1) 验码
        let body: [String: Any] = [
            "appInfo": Self.appInfo(),
            "deviceInfo": Self.deviceInfo(phoneOrCode: code),
        ]
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + "/api/v1/sbs-sps/auth/codeReq/ccsp", method: .POST,
            headers: businessHeaders(deviceId: nil, token: nil), body: body, requestType: .login)
        if let rc = resp["retCode"] as? String, rc != "S" && rc != "0" {
            throw APIError(message: "验证码校验失败: \(resp)")
        }
        // 验码响应必须能完成 UARS 回调，不重复提交一次性验证码。
        if let redirectURL = resp["redirectUrl"] as? String {
            let (htmlData, _) = try await performRequest(url: redirectURL, headers: ["User-Agent": Self.userAgent], requestType: .login)
            let bundle = try Self.extractUARSBundle(String(data: htmlData, encoding: .utf8) ?? "")
            if let data = bundle["data"] as? [String: Any],
               let ccsp = data["ccspToken"] as? [String: Any],
               let access = ccsp["accessToken"] as? String {
                let tt = (ccsp["tokenType"] as? String) ?? "Bearer"
                let exp = Int(String(describing: ccsp["expiresIn"] ?? "")) ?? 21600
                self.currentDeviceId = try await registerDeviceWith(token: "\(tt) \(access)")
                self.currentPhoneNo = phone
                return AuthToken(accessToken: "\(tt) \(access)",
                                 refreshToken: (ccsp["refreshToken"] as? String) ?? "",
                                 expiresAt: Date().addingTimeInterval(TimeInterval(exp)))
            }
        }
        throw APIError(message: "验证码登录未返回有效会话，请重新登录")
    }

    static func appInfo() -> [String: Any] {
        ["firmCode": "KMGC", "osType": 2, "swVer": "5.06"]
    }
    static func deviceInfo(phoneOrCode: String) -> [String: Any] {
        ["phoneNum": phoneOrCode,
         "deviceInfos": ["deviceType": "phone", "hwName": "iPhone",
                         "osName": "android", "osVer": "15"]]
    }

    // MARK: - 设备注册（POST /api/v1/spa/notifications/register, APNS）
    /// 稳定的本机设备标识（首次生成后持久化；对应官方 android_id）
    /// 每次随机会导致服务端判为非法设备（resCode 4002）
    static var stableDeviceUUID: String {
        if let v = ChinaCredentialStore.shared.string(for: .deviceUuid), !v.isEmpty { return v }
        let v = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        ChinaCredentialStore.shared.set(v, for: .deviceUuid)
        return v
    }

    private func registerDeviceWith(token: String) async throws -> String {
        let stable = Self.stableDeviceUUID
        let payload: [String: Any] = [
            "uuid": stable,                 // 稳定设备标识（官方=android_id）
            "pushRegId": stable,            // app UID
            "providerDeviceId": stable,     // push device id
            "pushType": "GCM",              // 官方 Android 用 GCM
        ]
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "notifications/register", method: .POST,
            headers: businessHeaders(deviceId: nil, token: token),
            body: payload, requestType: .login)
        if (resp["retCode"] as? String) == "F" { throw APIError(message: "设备注册失败: \(resp)") }
        guard let msg = resp["resMsg"] as? [String: Any], let did = msg["deviceId"] as? String else {
            throw APIError(message: "设备注册无 deviceId")
        }
        return did
    }

    // MARK: - iOS 推送注册（APNs）
    //
    // 关键实测结论（见 CONTROL_COMMAND_VERIFICATION.md §13）：
    //   appId=eea8762c（Android）  → pushType 只接受 "GCM"，传 "APNS" 报 400
    //   appId=5519a969（iOS/SDK）  → pushType 只接受 "APNS"，传 "GCM" 报 400
    // 因此 iOS 推送必须用 appIdSDKAlt + pushType=APNS + 真实 APNs token。
    public func registerAPNs(apnsToken: String, authToken: AuthToken) async throws -> String {
        let stable = Self.stableDeviceUUID
        let payload: [String: Any] = [
            "uuid": stable,
            "pushRegId": stable,
            "providerDeviceId": apnsToken,   // 真实 APNs device token（hex）
            "pushType": "APNS",
        ]
        var headers = businessHeaders(deviceId: nil, token: "Bearer \(authToken.accessToken)")
        headers["ccsp-application-id"] = Self.appIdSDKAlt   // iOS 通道专用 appId
        let (_, resp, http) = try await performJSONRequest(
            url: spaAPI + "notifications/register", method: .POST,
            headers: headers, body: payload, requestType: .login)
        try Self.requireCommandSuccess(resp, status: http.statusCode)
        guard let msg = resp["resMsg"] as? [String: Any], let did = msg["deviceId"] as? String else {
            throw APIError(message: "APNs 注册无 deviceId")
        }
        return did
    }

    // MARK: - 车辆列表（GET /api/v1/spa/vehicles）
    /// Check binding before onboarding. Only an explicit successful empty array means unbound.
    public func hasBoundCars(authToken: AuthToken) async throws -> Bool {
        guard let uid = Self.jwtClaims(authToken.accessToken)["uid"] as? String,
              !uid.isEmpty, uid.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else {
            throw APIError(message: "登录信息缺少有效的用户标识，请重新登录。")
        }
        let (_, response, http) = try await performJSONRequest(
            url: baseURL + "/api/v1/profile/users/\(uid)/cars",
            headers: chinaUserHeaders(authToken), requestType: .fetchVehicles)
        guard http.statusCode == 200, Self.validListResponse(response),
              let cars = response["cars"] as? [[String: Any]] else {
            throw APIError(message: "无法确认车辆绑定状态，请稍后重新检查。")
        }
        return !cars.isEmpty
    }

    public func fetchBoundVehicles(authToken: AuthToken) async throws -> [Vehicle] {
        guard try await hasBoundCars(authToken: authToken) else { return [] }
        return try await fetchVehicles(authToken: authToken)
    }

    private static func validListResponse(_ response: [String: Any]) -> Bool {
        if let code = response["errCode"], !(code is NSNull),
           !["", "0", "0000"].contains(String(describing: code)) { return false }
        if let code = response["retCode"] { return code as? String == "S" }
        return true
    }

    public func fetchVehicles(authToken: AuthToken) async throws -> [Vehicle] {
        // 中国区车辆列表: GET /api/v1/vehicles → resMsg/vehicles: [CCSPCarInfo/CCSPCar/NewCarInfo]
        // 兼容 base_url 两种：CCSP_ACCOUNT 下 /api/v1/vehicles
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + "/api/v1/vehicles",
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            requestType: .fetchVehicles)
        // 容错多结构: resp.vehicles / resp.resMsg.vehicles / resp.cars / resp.resMsg.cars
        var list: [[String: Any]] = []
        for arr in [resp["vehicles"] as? [[String: Any]],
                    (resp["resMsg"] as? [String: Any])?["vehicles"] as? [[String: Any]],
                    resp["cars"] as? [[String: Any]],
                    (resp["resMsg"] as? [String: Any])?["cars"] as? [[String: Any]]] {
            if let arr = arr, !arr.isEmpty { list = arr; break }
        }
        // Detail errors must never remove persisted vehicles or imply an unbound account.
        guard Self.validListResponse(resp), !list.isEmpty, list.allSatisfy({ row in
            (row["vin"] as? String).flatMap(Self.handoffIdentifier) != nil &&
                (Self.handoffIdentifier(row["carId"]) ?? Self.handoffIdentifier(row["vehicleId"])) != nil
        }) else {
            throw APIError(message: "暂时无法获取车辆详情，请稍后重试。")
        }
        return list.map { e in
            // CCS2 标志优先从 tmuInfo 取(权威), 兜底顶层
            let tmu = e["tmuInfo"] as? [String: Any]
            let ccs2 = (tmu?["ccuCCS2ProtocolSupport"] as? Int)
                    ?? (e["ccuCCS2ProtocolSupport"] as? Int)
                    ?? (e["ccs2ProtocolSupport"] as? Int) ?? 0
            let odo = (e["odometer"] as? [String: Any])?["value"] as? Double ?? 0
            let nickname = e["nickname"] as? String ?? ""
            let name = (e["vehicleName"] as? String) ?? (e["carName"] as? String) ?? nickname
            var vehicle = Vehicle(
                vin: (e["vin"] as? String) ?? "",
                regId: Self.handoffIdentifier(e["carId"]) ?? Self.handoffIdentifier(e["vehicleId"]) ?? "",
                model: name,
                accountId: configuration.accountId,
                fuelType: .gas,
                generation: 2,
                odometer: Distance(length: odo, units: .kilometers),
                vehicleKey: (e["vehicleKey"] as? String) ?? (e["carId"] as? String) ?? (e["vehicleId"] as? String),
                marketOptions: .kiaEurope(ccs2Supported: ccs2 != 0),
                modelYear: Int((e["modelYear"] as? String) ?? "") ?? nil)
            vehicle.bleFunc = (e["detailInfo"] as? [String: Any])?["bleFunc"] as? String
            vehicle.nicknamePlate = VehicleProfile.nicknamePlate(nickname)
            return vehicle
        }

    }

    // MARK: - 首次运行诊断（真机一次跑，暴露真实 resMsg 结构）
    /// 依次拉 vehicles/status，把原始 resMsg 原样打印，用于校准字段映射
    public func diagnose(authToken: AuthToken) async throws -> String {
        var out = "=== Kia China Diagnose ===\n"
        let (_, vresp, _) = try await performJSONRequest(url: spaAPI + "vehicles",
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken), requestType: .fetchVehicles)
        out += "[vehicles] raw:\n\(Self.pretty(vresp))\n"
        let vehicles = try await fetchVehicles(authToken: authToken)
        out += "parsed vehicles: \(vehicles.count) → \(vehicles.map{$0.vin})\n"
        if let first = vehicles.first {
            let (_, sresp, _) = try await performJSONRequest(url: spaAPI + "vehicles/\(first.id)/status/latest",
                headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken), requestType: .fetchVehicleStatus, vin: first.id)
            out += "[status] raw:\n\(Self.pretty(sresp))\n"
        }
        return out
    }
    static func pretty(_ o: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]) else { return "\(o)" }
        return String(data: d, encoding: .utf8) ?? "\(o)"
    }

    // MARK: - 隐藏能力 / 暗桩接口（官方 UI 无入口，替代客户端增值）
    // 说明：以下接口在反编译中存在并有完整实现，但官方 Activity 未调用。
    // sbs-control（门/滑门）走 v1 特殊路径，车身件（灯/双闪/尾灯）走 v2 /control/*。

    /// 单独锁门（官方 UI 只用组合 lockUnlock）
    public func doorLock(authToken: AuthToken) async throws {
        _ = try await performJSONRequest(
            url: baseURL + "/api/v1/sbs-control/rdo/door/off/phone/ccsp", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["phoneNo": currentPhoneNo], requestType: .sendCommand)
    }
    /// 单独解锁
    public func doorUnlock(authToken: AuthToken) async throws {
        _ = try await performJSONRequest(
            url: baseURL + "/api/v1/sbs-control/rdo/door/on/phone/ccsp", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["phoneNo": currentPhoneNo], requestType: .sendCommand)
    }
    /// 电动滑门 PSD 开/关（MPV/SUV）
    public func slidingDoor(open: Bool, authToken: AuthToken) async throws {
        _ = try await performJSONRequest(
            url: baseURL + "/api/v1/sbs-control/rpsd/\(open ? "open" : "close")/phone/ccsp", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["phoneNo": currentPhoneNo], requestType: .sendCommand)
    }
    /// 车灯开/关（CCS2 用 StringCommand，普通车无 body）
    public func light(on: Bool, vehicle: Vehicle, authToken: AuthToken) async throws {
        let ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        let url = ccs2 ? spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/control/light"
                       : spaAPIv2 + "vehicles/\(vehicle.regId)/control/light"
        let body: [String: Any] = ccs2 ? ["command": on ? "on" : "off"] : [:]
        let (_, resp, http) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, ccs2),
            body: body, requestType: .sendCommand, vin: vehicle.id)
        _ = try Self.acceptedIdentifier(resp, status: http.statusCode)
    }
    /// 闪灯鸣笛（喇叭 + 灯光同时触发，官方"寻车"功能）
    @discardableResult
    public func hornAndLight(vehicle: Vehicle, authToken: AuthToken, lowBeam: Bool = false) async throws -> String {
        var ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        if lowBeam {
            let profile = try await fetchVehicleProfile(vehicle: vehicle, authToken: authToken)
            let options = profile.vehicleOption["tmuInfo"]?.objectValue?["remoteServiceOption"]?.objectValue
            guard options?["remoteLightControlOption"]?.stringValue == "0" else {
                throw APIError(message: "当前车辆未开通近光灯鸣笛", errorType: .featureNotSupported)
            }
            ccs2 = profile.ccs2Supported ?? ccs2
        }
        let url = ccs2 ? spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/control/hornlight"
                       : spaAPIv2 + "vehicles/\(vehicle.regId)/control/horn"
        let body: [String: Any] = ccs2 ? ["command": lowBeam ? "lowbeam" : "on"] : [:]
        let (_, resp, http) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, ccs2),
            body: body, requestType: .sendCommand, vin: vehicle.id)
        return try Self.acceptedIdentifier(resp, status: http.statusCode)
    }

    /// 电动车窗 开/关
    /// 官方：CCS2 用 StringCommand{command}，普通车用 WindowControl{action}
    @discardableResult
    public func windowControl(open: Bool, vehicle: Vehicle, authToken: AuthToken) async throws -> String {
        let ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        let url = ccs2 ? spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/control/window"
                       : spaAPIv2 + "vehicles/\(vehicle.regId)/control/window"
        let act = open ? "open" : "close"
        let body: [String: Any] = ccs2 ? ["command": act] : ["action": act]
        let (_, resp, http) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, ccs2),
            body: body, requestType: .sendCommand, vin: vehicle.id)
        return try Self.acceptedIdentifier(resp, status: http.statusCode)
    }

    /// 解锁后备箱
    @discardableResult
    public func trunkUnlock(vehicle: Vehicle, authToken: AuthToken) async throws -> String {
        let ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        let url = spaAPIv2 + "vehicles/\(vehicle.regId)/control/trunk"
        let body: [String: Any] = ["action": "unlock"]
        let (_, resp, http) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, ccs2),
            body: body, requestType: .sendCommand, vin: vehicle.id)
        return try Self.acceptedIdentifier(resp, status: http.statusCode)
    }

    /// 双闪 开/关（含官方没有的"关"）
    @discardableResult
    public func hazard(on: Bool, vehicle: Vehicle, authToken: AuthToken) async throws -> String {
        let ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        let url = ccs2 ? spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/control/lamp"
                       : spaAPIv2 + "vehicles/\(vehicle.regId)/control/lamp"
        let body: [String: Any] = ccs2 ? ["command": on ? "on" : "off"] : ["hazard": on ? 1 : 0]
        let (_, resp, _) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, ccs2),
            body: body, requestType: .sendCommand, vin: vehicle.id)
        return Self.commandID(resp)
    }
    /// 尾灯 开/关
    public func tailLamp(on: Bool, vehicle: Vehicle, authToken: AuthToken) async throws {
        let ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        let url = ccs2 ? spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/control/lamp"
                       : spaAPIv2 + "vehicles/\(vehicle.regId)/control/lamp"
        let body: [String: Any] = ccs2 ? ["command": on ? "on" : "off"] : ["tailLamp": on ? 1 : 0]
        _ = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, ccs2),
            body: body, requestType: .sendCommand, vin: vehicle.id)
    }
    /// 宠物模式（官方 UI 无入口，独有能力）
    public func petCare(on: Bool, hvacTemp: String = "", tempUnit: String = "C", vehicle: Vehicle, authToken: AuthToken) async throws {
        let url = spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/control/petcare"
        let body: [String: Any] = ["hvacTemp": hvacTemp, "tempUnit": tempUnit]
        _ = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, true),
            body: body, requestType: .sendCommand, vin: vehicle.id)
    }
    /// 代客模式
    public func valetMode(_ action: String, vehicle: Vehicle, authToken: AuthToken) async throws {
        _ = try await performJSONRequest(
            url: spaAPIv2 + "vehicles/\(vehicle.regId)/control/valet", method: .POST,
            headers: try await controlHeaders(authToken, vehicle.marketOptions?.ccs2Supported ?? false),
            body: ["action": action], requestType: .sendCommand, vin: vehicle.id)
    }

    // MARK: - 数据类暗桩（官方藏得深的数据页）
    /// 车辆档案（VIN 等）
    public func fetchVehicleProfile(vehicle: Vehicle, authToken: AuthToken) async throws -> VehicleProfile {
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/profile",
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            requestType: .fetchVehicles, vin: vehicle.id)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("k5-status-evidence") {
            let data = try? JSONSerialization.data(withJSONObject: Self.handoffEvidence(resp), options: [.prettyPrinted, .sortedKeys])
            try? data?.write(to: URL.documentsDirectory.appendingPathComponent("k5-profile-sanitized.json"), options: .atomic)
        }
        #endif
        return try VehicleProfile(response: resp)
    }
    /// 驾驶汇总
    public func fetchTripSummary(vehicle: Vehicle, from: String, to: String, authToken: AuthToken) async throws -> [String: Any] {
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/tripinfo", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["startDate": from, "endDate": to], requestType: .fetchEVTripSummary, vin: vehicle.id)
        return resp
    }
    /// 驾驶明细（POST /api/v1/spa/vehicles/{id}/tripinfo/detail，四字段必填且非空）
    public func fetchTripDetail(
        vehicle: Vehicle,
        date: String,
        serviceTID: String = "1",
        startTime: String = "000000",
        endTime: String = "235959",
        authToken: AuthToken
    ) async throws -> [String: Any] {
        let request = ChinaTripDetailRequest(
            setTripDay: date,
            setServiceTID: serviceTID,
            tripStartTime: startTime,
            tripEndTime: endTime
        )
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/tripinfo/detail", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: request.jsonDictionary, requestType: .fetchEVTripInfo, vin: vehicle.vin)
        return resp
    }

    /// 逐日行程明细（强类型）：无数据（200 但无 resMsg）时返回空数组
    public func fetchChinaTripDetail(
        for vehicle: Vehicle,
        authToken: AuthToken,
        day: String,
        serviceTID: String = "1",
        startTime: String = "000000",
        endTime: String = "235959"
    ) async throws -> [ChinaTripDetail] {
        let resp = try await fetchTripDetail(
            vehicle: vehicle,
            date: day,
            serviceTID: serviceTID,
            startTime: startTime,
            endTime: endTime,
            authToken: authToken
        )
        return ChinaTripDetail.parseList(from: resp)
    }
    /// 违章查询
    public func fetchTrafficViolation(vin: String, authToken: AuthToken) async throws -> [String: Any] {
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + "/api/app/dkcViolation", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["vin": vin], requestType: .fetchVehicles)
        return resp
    }
    /// 远程服务历史
    public func fetchRemoteServiceHistory(authToken: AuthToken) async throws -> [String: Any] {
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + "/api/v1/ispa/his/remoteServiceHis", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: [:], requestType: .fetchVehicles)
        return resp
    }

    /// 驾驶历史（周期汇总）POST /api/v1/spa/vehicles/{uuid}/drvhistory  body {"periodTarget":N}
    public func fetchChinaDriveHistory(for vehicle: Vehicle, authToken: AuthToken,
                                       periodTarget: Int = 1) async throws -> [String: Any] {
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/drvhistory", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["periodTarget": periodTarget], requestType: .fetchEVTripSummary, vin: vehicle.vin)
        return (resp["resMsg"] as? [String: Any]) ?? resp
    }

    /// 车辆唤醒（最佳努力）：官方在启动时调用，失败可忽略
    public func prewakeup(for vehicle: Vehicle, authToken: AuthToken) async {
        _ = try? await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/control/engine", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["action": "prewakeup"], requestType: .sendCommand, vin: vehicle.vin)
    }

    /// 月度驾驶报告（安全驾驶分数来源）
    public func fetchMonthlyReport(for vehicle: Vehicle, authToken: AuthToken, month: String) async -> [String: Any]? {
        guard let (_, resp, http) = try? await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/monthlyreport/v2", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["setRptMonth": month], requestType: .fetchEVTripSummary, vin: vehicle.vin)
        else { return nil }
        guard let resMsg = try? KiaServiceQuery.payload(resp, status: http.statusCode) else { return nil }
        return (resMsg["monthlyReport"] as? [String: Any]) ?? resMsg
    }

    /// 行程汇总 POST /api/v1/spa/vehicles/{uuid}/tripinfo
    /// periodType: 0=按月(setTripMonth=yyyyMM), 1=按日(setTripDay=yyyyMMdd)
    /// 只传 tripPeriodType + 对应的单个日期字段即可（不传 latest）
    public func fetchChinaTripsRaw(for vehicle: Vehicle, authToken: AuthToken,
                                   periodType: Int, month: String, day: String) async throws -> [String: Any] {
        let body: [String: Any] = periodType == 0
            ? ["tripPeriodType": 0, "setTripMonth": month]
            : ["tripPeriodType": 1, "setTripDay": day]
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/tripinfo", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: body, requestType: .fetchEVTripSummary, vin: vehicle.vin)
        return (resp["resMsg"] as? [String: Any]) ?? resp
    }

    /// 行程汇总（强类型）：月模式（periodType=0）或日模式（periodType=1），无 resMsg 时返回 nil
    public func fetchChinaTripSummary(
        for vehicle: Vehicle,
        authToken: AuthToken,
        periodType: Int,
        month: String = "",
        day: String = ""
    ) async throws -> ChinaTripSummary? {
        let resp = try await fetchChinaTripsRaw(
            for: vehicle,
            authToken: authToken,
            periodType: periodType,
            month: month,
            day: day
        )
        return ChinaTripSummary.parse(from: resp)
    }

    /// 读取推送/提醒设置 GET /api/v1/spa/devices/{deviceId}/setting/noti
    public func fetchPushNotificationSettings(authToken: AuthToken) async throws -> [String: Any] {
        let (_, resp, http) = try await performJSONRequest(
            url: spaAPI + "devices/\(currentDeviceId)/setting/noti",
            headers: chinaUserHeaders(authToken),
            requestType: .fetchVehicleStatus)
        return try KiaServiceQuery.payload(resp, status: http.statusCode)
    }

    /// 保存推送/提醒设置 POST /api/v1/spa/devices/{deviceId}/setting/noti
    public func savePushNotificationSettings(_ settings: [String: Any], authToken: AuthToken) async throws {
        let (_, resp, http) = try await performJSONRequest(
            url: spaAPI + "devices/\(currentDeviceId)/setting/noti", method: .POST,
            headers: chinaUserHeaders(authToken),
            body: settings, requestType: .sendCommand)
        guard http.statusCode == 200, resp["retCode"] as? String == "S", resp["resCode"] as? String == "0000" else {
            throw APIError(message: "未确认提醒设置保存成功")
        }
    }

    /// 编码空调温度 → 官方十六进制（摄氏：(t-16)*2；华氏：t-59），格式 "%02XH"
    static func encodeAirTemp(_ celsius: Double) -> String {
        let v = Int(((celsius - 16.0) * 2.0).rounded())
        return String(format: "%02XH", max(2, min(32, v)))
    }

    /// 读取预约启动 GET /api/v1/spa/vehicles/{uuid}/reservation/engine
    public func fetchEngineReservation(for vehicle: Vehicle, authToken: AuthToken) async throws -> KiaEngineReservation? {
        let (_, response, http) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/reservation/engine",
            headers: chinaUserHeaders(authToken),
            requestType: .fetchVehicleStatus, vin: vehicle.vin)
        try Self.checkReservationResponse(response, status: http.statusCode)
        guard let payload = response["resMsg"] as? [String: Any], payload["retCode"] as? String == "00" else {
            throw APIError(message: "无法读取预约状态")
        }
        if payload["prctIgniTime"] == nil, payload["retMsg"] as? String == "No Data Found" { return nil }
        do {
            let data = try JSONSerialization.data(withJSONObject: payload)
            return try JSONDecoder().decode(KiaEngineReservation.self, from: data)
        } catch {
            throw APIError(message: "服务端返回的预约格式有误")
        }
    }

    /// 设置预约启动，回读并确认服务端保存了本次提交的设置。
    public func setEngineReservation(
        for vehicle: Vehicle, authToken: AuthToken, draft: KiaEngineReservation.Draft, profile: VehicleProfile?,
        onSubmission: (String?) -> Void = { _ in }
    ) async throws -> KiaEngineReservation {
        let body = try draft.requestBody(profile: profile)
        let (_, response, http) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/reservation/engine", method: .POST,
            headers: chinaUserHeaders(authToken), body: body, requestType: .sendCommand, vin: vehicle.vin)
        try Self.checkReservationResponse(response, status: http.statusCode)
        guard let saved = try await fetchEngineReservation(for: vehicle, authToken: authToken) else {
            throw APIError(message: "服务端未保存预约")
        }
        guard draft.matches(saved, body: body) else {
            throw APIError(message: "服务端回读的预约与本次提交不一致")
        }
        onSubmission(Self.recordID(response["msgId"]))
        return saved
    }

    /// 取消预约 DELETE /api/v1/spa/vehicles/{uuid}/reservation/engine
    public func cancelEngineReservation(for vehicle: Vehicle, authToken: AuthToken) async throws {
        let (_, response, http) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/reservation/engine", method: .DELETE,
            headers: chinaUserHeaders(authToken), requestType: .sendCommand, vin: vehicle.vin)
        try Self.checkReservationResponse(response, status: http.statusCode)
        guard try await fetchEngineReservation(for: vehicle, authToken: authToken) == nil else {
            throw APIError(message: "服务端仍有预约")
        }
    }

    private static func checkReservationResponse(_ response: [String: Any], status: Int) throws {
        guard status == 200, response["retCode"] as? String == "S", response["resCode"] as? String == "0000" else {
            throw APIError(message: "预约请求失败（\(response["resCode"] as? String ?? "未知响应")）")
        }
    }

    func chinaUserHeaders(_ authToken: AuthToken) -> [String: String] {
        let token = authToken.accessToken
        var headers = ccspUserHeaders(token.lowercased().hasPrefix("bearer ") ? token : "Bearer " + token)
        headers["offset"] = "8"
        return headers
    }

    private static func bindingDeviceUUID() -> UUID? {
        let raw = stableDeviceUUID.replacingOccurrences(of: "-", with: "")
        guard raw.count == 32 else { return nil }
        var formatted = ""
        for (offset, character) in raw.enumerated() {
            if [8, 12, 16, 20].contains(offset) { formatted.append("-") }
            formatted.append(character)
        }
        return UUID(uuidString: formatted)
    }

    public static func vehicleBindingURL(accessToken: String) -> URL? {
        // UARS storage is shared. Only offer the session matching this account.
        guard let token = ChinaCredentialStore.shared.string(for: .uarsToken),
              let uid = jwtClaims(accessToken)["uid"] as? String, !uid.isEmpty else { return nil }
        let claims = jwtClaims(token)
        guard claims["COCD"] as? String == "K",
              claims["MASTER_ID"] as? String == uid,
              let expiry = claims["exp"] as? Double, expiry > Date().timeIntervalSince1970,
              let uuid = bindingDeviceUUID(),
              var url = URLComponents(string: "https://oaas-k.hmgmobility.com.cn/open/one.do")
        else { return nil }
        url.queryItems = [
            URLQueryItem(name: "cocd", value: "K"),
            URLQueryItem(name: "deviceUuid", value: uuid.uuidString.lowercased()),
            URLQueryItem(name: "uarsToken", value: token),
        ]
        return url.url
    }

    private static func jwtClaims(_ authorization: String) -> [String: Any] {
        let jwt = authorization.split(separator: " ").last ?? ""
        let fields = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3 else { return [:] }
        var payload = fields[1].replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        return claims
    }

    public func bleKeys(for vehicle: Vehicle, authToken: AuthToken) throws -> KiaBLEKeys {
        let token = authToken.accessToken.split(separator: " ").last.map(String.init) ?? ""
        let uid = Self.jwtClaims(token)["uid"] as? String ?? ""
        return try KiaBLEKeys(accountId: accountId, headers: ccspUserHeaders("Bearer " + token), uid: uid,
                              car: vehicle.regId, vin: vehicle.vin)
    }

    private func ccspUserHeaders(_ authorization: String) -> [String: String] {
        var headers = businessHeaders(deviceId: currentDeviceId, token: authorization)
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(secondsFromGMT: 0)
        date.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        headers["Date"] = date.string(from: Date())
        if let sid = Self.jwtClaims(authorization)["sid"] as? String,
           !sid.isEmpty, sid.rangeOfCharacter(from: .controlCharacters) == nil {
            headers["SID"] = sid
        }
        return headers
    }

    /// 原始状态（供 Auto Care 等读取 DTC 等未建模字段）
    public func fetchRawVehicleStatus(for vehicle: Vehicle, authToken: AuthToken) async throws -> [String: Any] {
        // Only CCS2 diagnostics use the extended DTC payload. CCS1 reads a single snapshot.
        if vehicle.marketOptions?.ccs2Supported == true, !configuration.pin.isEmpty {
            var previous: ControlEntry?
            for _ in 0..<2 {
                try Task.checkCancellation()
                if let previous {
                    // Only retire the grant used by this diagnostic, never a newer exchange.
                    guard let current = Self.controlEntries[accountId], current.owner == previous.owner,
                          current.owner == controlOwner(authToken) else { throw CancellationError() }
                    if current === previous { Self.invalidateControlToken(accountId: accountId) }
                }
                do {
                    let h = try await v2ControlHeaders(authToken)
                    previous = Self.controlEntries[accountId]
                    let (_, v2resp, _) = try await performJSONRequest(
                        url: "https://\(Self.baseDomain)/api/v2/spa/vehicles/\(vehicle.regId)/status",
                        headers: h, requestType: .fetchVehicleStatus, vin: vehicle.vin)
                    let m = (v2resp["resMsg"] as? [String: Any]) ?? v2resp
                    let payload = (m["status"] as? [String: Any]) ?? m
                    if payload["dtcAutocare"] != nil { return payload }
                } catch is CancellationError {
                    throw CancellationError()
                } catch { continue }
            }
        }
        let (_, resp, http) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/status/latest",
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            requestType: .fetchVehicleStatus, vin: vehicle.vin)
        let resMsg = try KiaServiceQuery.payload(resp, status: http.statusCode)
        return (resMsg["status"] as? [String: Any]) ?? resMsg
    }

    /// 车辆位置（独立接口）：GET /api/v1/spa/vehicles/{vehicleId}/location
    public func fetchLocation(for vehicle: Vehicle, authToken: AuthToken) async throws -> VehicleStatus.Location {
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/location",
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            requestType: .fetchVehicleStatus, vin: vehicle.vin)
        try Self.checkMsg(resp)
        guard let point = Self.locationPoint(resp["resMsg"] as? [String: Any]) else {
            throw APIError(message: "未取得有效车辆位置")
        }
        return point
    }

    static func locationPoint(_ data: [String: Any]?) -> VehicleStatus.Location? {
        guard let data else { return nil }
        let gps = data["gpsDetail"] as? [String: Any] ?? data["gps"] as? [String: Any] ?? data
        func number(_ value: Any?) -> Double? {
            guard let value, !(value is Bool) else { return nil }
            return Double(String(describing: value))
        }
        guard let coord = gps["coord"] as? [String: Any],
              let lat = number(coord["lat"]), let lon = number(coord["lon"]),
              (-90...90).contains(lat), (-180...180).contains(lon), lat != 0, lon != 0 else { return nil }
        return .init(latitude: lat, longitude: lon)
    }

    // MARK: - 其余数据接口（公告/天气/服务授权/分享/驾驶历史）
    /// 公告列表 POST /api/v1/ispa/app/noticeList (ccs2: ispa2)
    public func fetchNoticeList(categoryType: String = "", pageIndex: Int = 1,
                                ccs2: Bool = false, authToken: AuthToken) async throws -> [String: Any] {
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + (ccs2 ? "/api/v1/ispa2/app/noticeList" : "/api/v1/ispa/app/noticeList"), method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["categoryType": categoryType, "pageIndex": pageIndex], requestType: .fetchVehicles)
        return resp
    }
    /// 紧急公告 POST /api/v1/ispa/app/noticeUrgentRecent (ccs2: ispa2)
    public func fetchUrgentNotice(ccs2: Bool = false, authToken: AuthToken) async throws -> [String: Any] {
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + (ccs2 ? "/api/v1/ispa2/app/noticeUrgentRecent" : "/api/v1/ispa/app/noticeUrgentRecent"), method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: [:], requestType: .fetchVehicles)
        return resp
    }
    /// 天气 POST /api/v1/ispa/app/weather  body{callType,cityId,lat,lon}
    public func fetchWeather(callType: String = "1", cityId: Int = 2, lat: Double = 0, lon: Double = 0,
                             ccs2: Bool = false, authToken: AuthToken) async throws -> [String: Any] {
        let callTypeValue: Any = ccs2 ? (Int(callType) ?? 1) : callType
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + (ccs2 ? "/api/v1/ispa2/app/weather" : "/api/v1/ispa/app/weather"), method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["callType": callTypeValue, "cityId": cityId, "lat": lat, "lon": lon], requestType: .fetchVehicles)
        return resp
    }

    /// 结构化天气查询 POST /api/v1/ispa/app/weather
    public func fetchWeatherSnapshot(lat: Double, lon: Double, cityId: Int = 2,
                                     ccs2: Bool = false, authToken: AuthToken) async throws -> KiaWeatherSnapshot? {
        let callTypeValue: Any = ccs2 ? 1 : "1"
        let (data, _, _) = try await performJSONRequest(
            url: baseURL + (ccs2 ? "/api/v1/ispa2/app/weather" : "/api/v1/ispa/app/weather"), method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["callType": callTypeValue, "cityId": cityId, "lat": lat, "lon": lon], requestType: .fetchVehicles)
        let decoded = try JSONDecoder().decode(KiaWeatherResponse.self, from: data)
        return KiaWeatherSnapshot(response: decoded)
    }
    /// 服务授权 POST /api/v1/ispa/app/getSvcAuthInfo
    public func fetchSvcAuthInfo(vin: String, ccs2: Bool = false) async throws -> [String: Any] {
        let appToken = try await fetchApplicationToken()
        var headers = businessHeaders(deviceId: currentDeviceId, token: appToken.accessToken)
        headers["VIN"] = vin
        let (data, resp, _) = try await performJSONRequest(
            url: baseURL + (ccs2 ? "/api/v1/ispa2/app/getSvcAuthInfo" : "/api/v1/ispa/app/getSvcAuthInfo"), method: .POST,
            headers: headers,
            body: [:], requestType: .fetchVehicles, vin: vin)
        _ = try JSONDecoder().decode(ServiceAuthorization.self, from: data)
        return resp
    }

    /// OAuth client_credentials token for app-scoped read endpoints such as ispa.
    /// Kept in memory only; user-domain endpoints continue to use the logged-in user token.
    private func fetchApplicationToken() async throws -> AuthToken {
        if let cachedApplicationToken, cachedApplicationToken.isValid { return cachedApplicationToken }
        let basic = Self.base64("\(Self.serviceId):\(Self.secretID)")
        let (data, response) = try await performRequest(
            url: baseURL + "/api/v1/user/oauth2/token", method: .POST,
            headers: ["Authorization": "Basic \(basic)",
                      "Content-Type": "application/x-www-form-urlencoded"],
            body: Data("grant_type=client_credentials".utf8), requestType: .login)
        let payload = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard response.statusCode == 200, let accessToken = payload["access_token"] as? String else {
            throw APIError(message: "Kia application token request failed (HTTP \(response.statusCode))")
        }
        let tokenType = payload["token_type"] as? String ?? "Bearer"
        let expiresIn = (payload["expires_in"] as? Int) ?? 3600
        let token = AuthToken(accessToken: "\(tokenType) \(accessToken)", refreshToken: "",
                              expiresAt: Date().addingTimeInterval(TimeInterval(expiresIn)))
        cachedApplicationToken = token
        return token
    }
    /// Gen2 能力开关 GET /g2/tmu/feature（只读；TmuInfoG2 20 字段含 remoteServiceOption 等）
    public func fetchTmuFeature(authToken: AuthToken) async throws -> [String: Any] {
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + "/g2/tmu/feature", method: .GET,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: nil, requestType: .fetchVehicles)
        return resp
    }

    /// 分享成员 GET /api/v1/profile/users/{uid}/cars/{cid}/share/members
    public func fetchSharedMembers(userId: String, carId: String, authToken: AuthToken) async throws -> [String: Any] {
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + "/api/v1/profile/users/\(userId)/cars/\(carId)/share/members",
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            requestType: .fetchVehicles)
        return resp
    }
    /// 驾驶历史 POST /api/v1/ispa/his/drvHis
    public func fetchDrivingHistory(authToken: AuthToken) async throws -> [String: Any] {
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + "/api/v1/ispa/his/drvHis", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: [:], requestType: .fetchEVTripSummary)
        return resp
    }

    // MARK: - 状态查询（GET /api/v1/spa/vehicles/{id}/status/latest）
    public func fetchVehicleStatus(for vehicle: Vehicle, authToken: AuthToken, cached: Bool) async throws -> VehicleStatus {
        try await fetchVehicleStatus(for: vehicle, authToken: authToken, cached: cached, allowDeviceRetry: true)
    }

    public func fetchVehicleStatus(for vehicle: Vehicle, authToken: AuthToken, cached: Bool,
                                   allowDeviceRetry: Bool) async throws -> VehicleStatus {
        // 若尚未注册设备（重启后 deviceId 可能为空），先注册，否则服务端返回 4002
        if currentDeviceId.isEmpty {
            currentDeviceId = try await registerDeviceWith(token: authToken.accessToken)
        }
        // Passive reads use the cloud snapshot and never exchange a PIN or call v2.
        let extended = !cached && vehicle.marketOptions?.ccs2Supported == true
        if extended { return try await refreshChinaVehicle(vehicle, authToken: authToken) }
        try Task.checkCancellation()
        let path = "vehicles/\(vehicle.regId)/status/latest"
        func latestStatus() async throws -> [String: Any] {
            let (_, response, http) = try await performJSONRequest(
                url: spaAPI + path,
                headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
                requestType: .fetchVehicleStatus, vin: vehicle.vin)
            try Self.checkMsg(response)
            _ = try KiaServiceQuery.payload(response, status: http.statusCode)
            return response
        }
        let resp: [String: Any]
        do {
            resp = try await latestStatus()
        } catch let error as APIError where allowDeviceRetry && [.kiaInvalidRequest, .invalidVehicleSession].contains(error.errorType) {
            try Task.checkCancellation()
            currentDeviceId = try await registerDeviceWith(token: authToken.accessToken)
            resp = try await latestStatus()
        }
        guard let resMsg = resp["resMsg"] as? [String: Any] else {
            throw APIError(message: "status 响应无 resMsg: \(resp)")
        }
        // 中国区响应形如 resMsg{ result:1, status:{...} }，需解包 status
        let status = try Self.parseVehicleStatus(resMsg, vin: vehicle.vin)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("k5-status-evidence"),
           let fields = resMsg["status"] as? [String: Any] {
            let allowed = ["breakOilStatus", "engineOilStatus", "washerFluidStatus", "systemCutOffAlert"]
            var evidence: [String: Any] = [
                "capturedAt": ISO8601DateFormatter().string(from: Date()),
                "keys": fields.keys.sorted(),
                "flags": fields.filter { allowed.contains($0.key) && $0.value is NSNumber },
                "hasTirePressureValue": fields["tirePressureValue"] != nil
            ]
            if let raw = resMsg["latestUpdateTime"], String(describing: raw).count == 14,
               String(describing: raw).allSatisfy({ $0.isNumber }) { evidence["latestUpdateTime"] = raw }
            if let date = status.syncDate { evidence["parsedUTC"] = ISO8601DateFormatter().string(from: date) }
            if let battery = status.cabinStatus?.kiaBattery, let bytes = try? JSONEncoder().encode(battery) {
                evidence["battery"] = try? JSONSerialization.jsonObject(with: bytes)
            }
            let data = try? JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys])
            try? data?.write(to: URL.documentsDirectory.appendingPathComponent("k5-status-evidence.json"), options: .atomic)
        }
        #endif
        return status
    }

    // MARK: - 远程命令
    public func sendCommand(for vehicle: Vehicle, command: VehicleCommand, authToken: AuthToken) async throws {
        _ = try await sendCommandWithOutcome(for: vehicle, command: command, authToken: authToken)
    }

    /// Scoped to one user action. Concurrent commands never share an identifier.
    @MainActor public final class Submission {
        public private(set) var id = ""
        public init() {}
        fileprivate func receive(_ value: String) { id = value }
    }
    @TaskLocal public static var submission: Submission?

    public func sendCommandWithOutcome(for vehicle: Vehicle, command: VehicleCommand, authToken: AuthToken) async throws -> VehicleCommandOutcome {
        switch command {
        case .lock:      _ = try await doorCommand("close", vehicle: vehicle, token: authToken)
        case .unlock:    _ = try await doorCommand("open",  vehicle: vehicle, token: authToken)
        case .startClimate(let opts): _ = try await engineCommand(start: true, opts: opts, vehicle: vehicle, token: authToken)
        case .stopClimate:            _ = try await engineCommand(start: false, opts: nil, vehicle: vehicle, token: authToken)
        case .hornAndLights: _ = try await hornAndLight(vehicle: vehicle, authToken: authToken)
        case .flashLights:   try await light(on: true, vehicle: vehicle, authToken: authToken)
        case .openWindows:   _ = try await windowControl(open: true, vehicle: vehicle, authToken: authToken)
        case .closeWindows:  _ = try await windowControl(open: false, vehicle: vehicle, authToken: authToken)
        case .unlockTrunk:   _ = try await trunkUnlock(vehicle: vehicle, authToken: authToken)
        default:
            throw APIError(message: "中国区暂未实现该命令: \(command)")
        }
        return .accepted
    }

    public enum ActionStatus: String, Sendable { case pending = "PENDING", success = "SUCCESS", fail = "FAIL", timeout = "TIMEOUT" }

    public func waitForCommand(msgId: String, vehicle: Vehicle, authToken: AuthToken,
                               timeoutSeconds: Int = 45, stillValid: @MainActor () -> Bool = { true }) async throws -> ActionStatus {
        try await waitForCommandReport(msgId: msgId, vehicle: vehicle, authToken: authToken,
                                       timeoutSeconds: timeoutSeconds, stillValid: stillValid).status
    }

    public struct CommandReport: Sendable {
        public let status: ActionStatus
        public var record: String? = nil
    }

    public func waitForCommandReport(msgId: String, vehicle: Vehicle, authToken: AuthToken,
                               timeoutSeconds: Int = 45, stillValid: @MainActor () -> Bool = { true }) async throws -> CommandReport {
        guard !msgId.isEmpty, timeoutSeconds > 0 else { return CommandReport(status: .timeout) }
        let deadline = ContinuousClock.now + .seconds(min(timeoutSeconds, 45))
        while ContinuousClock.now + .seconds(5) <= deadline {
            try await Task.sleep(for: .seconds(5))
            try Task.checkCancellation()
            guard stillValid() else { throw CancellationError() }
            guard ContinuousClock.now < deadline else { break }
            let result = try await pollActionReport(msgId: msgId, vehicle: vehicle, authToken: authToken)
            if result.status != .pending { return result }
        }
        return CommandReport(status: .timeout)
    }

    @discardableResult
    static func acceptedIdentifier(_ json: [String: Any], status: Int) throws -> String {
        try requireCommandSuccess(json, status: status)
        let id = recordID(json["msgId"] ?? (json["resMsg"] as? [String: Any])?["msgId"]) ?? ""
        submission?.receive(id)
        return id
    }

    static func requireCommandSuccess(_ json: [String: Any], status: Int) throws {
        guard status == 200, json["retCode"] as? String == "S", json["resCode"] as? String == "0000" else {
            throw APIError(message: "服务端未确认成功")
        }
    }

    public func checkReservationReceipt(_ receipt: KiaReservationReceipt?, vehicle: Vehicle,
                                        authToken: AuthToken) async throws -> KiaReservationReceipt.Evidence {
        try await reservationReport(receipt, vehicle: vehicle, authToken: authToken).evidence
    }

    public func reservationReport(_ receipt: KiaReservationReceipt?, vehicle: Vehicle,
                                        authToken: AuthToken) async throws -> KiaReservationReceipt.Report {
        let rows = try await notificationRecords(vehicle: vehicle, authToken: authToken)
        return KiaReservationReceipt.report(rows, vehicle: vehicle.regId, receipt: receipt, now: .now)
    }

    private func notificationRecords(vehicle: Vehicle, authToken: AuthToken) async throws -> [[String: Any]] {
        let id = vehicle.regId
        guard !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            throw APIError(message: "缺少有效的车辆或指令编号")
        }
        let (_, resp, http) = try await performJSONRequest(
            url: spaAPI + "notifications/\(id)/records",
            headers: chinaUserHeaders(authToken),
            requestType: .fetchVehicleStatus, vin: vehicle.vin)
        try Self.requireCommandSuccess(resp, status: http.statusCode)
        guard let list = resp["resMsg"] as? [[String: Any]] else {
            throw APIError(message: "未能解析指令记录")
        }
        return list
    }

    public func pollActionStatus(msgId: String, vehicle: Vehicle, authToken: AuthToken) async throws -> ActionStatus {
        try await pollActionReport(msgId: msgId, vehicle: vehicle, authToken: authToken).status
    }

    func pollActionReport(msgId: String, vehicle: Vehicle, authToken: AuthToken) async throws -> CommandReport {
        guard !msgId.isEmpty else { throw APIError(message: "缺少指令编号") }
        let list = try await notificationRecords(vehicle: vehicle, authToken: authToken)
        for rec in list where Self.recordID(rec["recordId"]) == msgId {
            if let other = rec["vehicleId"] as? String, other != vehicle.regId { continue }
            let record = rec["record"] as? String
            switch (rec["result"] as? String)?.lowercased() {
            case "success": return CommandReport(status: .success)
            case "fail", "failure", "error": return CommandReport(status: .fail, record: record)
            case "non-response": return CommandReport(status: .timeout, record: record)
            default: return CommandReport(status: .pending)
            }
        }
        return CommandReport(status: .pending)
    }

    private static func recordID(_ value: Any?) -> String? {
        if let text = value as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.stringValue
    }

    struct ControlGrant {
        let token: String
        let expiry: Date

        /// Manual verification and command authorization must agree on the same reply.
        /// Preserve the server's token format for the public verification API.
        static func validatedToken(_ response: [String: Any], status: Int) throws -> String {
            let data = response["resMsg"] as? [String: Any] ?? response
            let raw = data["controlToken"] as? String ?? ""
            let value = raw.hasPrefix("Bearer ") ? String(raw.dropFirst(7)) : raw
            func accepted(_ fields: [String: Any]) -> Bool {
                if fields["resultType"] as? String == "F" || fields["success"] as? Bool == false { return false }
                return ["retCode", "resCode", "errCode"].allSatisfy { key in
                    guard let code = fields[key] else { return true }
                    if let number = code as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return false }
                    return ["S", "0", "0000"].contains(String(describing: code))
                }
            }
            guard (200..<300).contains(status),
                  accepted(response), accepted(data),
                  !value.isEmpty, value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
            else { throw APIError(message: "未能确认 PIN 授权成功") }
            return raw
        }

        init(_ response: [String: Any], status: Int, now: Date = .now) throws {
            let data = response["resMsg"] as? [String: Any] ?? response
            let raw = try Self.validatedToken(response, status: status)
            token = raw.hasPrefix("Bearer ") ? raw : "Bearer " + raw
            // Relative lifetime, in seconds or milliseconds. Renew 30 seconds early.
            let ttl = (data["expiresTime"] as? Double).map { $0 > 100_000 ? $0 / 1000 : $0 } ?? 600
            expiry = now.addingTimeInterval(max(30, ttl - 30))
        }
    }

    // The lookup and registration run together on MainActor. The entry's identity
    // distinguishes a late response even after logout and reusing identical credentials.
    func authorizedControlToken(authToken: AuthToken, now: Date = .now,
                                exchange: @escaping @MainActor () async throws -> ControlGrant) async throws -> String {
        try Task.checkCancellation()
        guard !pin.isEmpty else { throw APIError.missingChinaPIN }
        guard !authToken.accessToken.isEmpty else {
            throw APIError(message: "缺少有效登录会话", errorType: .invalidCredentials)
        }
        let owner = controlOwner(authToken)
        let entry: ControlEntry
        if let current = Self.controlEntries[owner.accountId], current.owner == owner,
           (current.grant?.expiry ?? .distantFuture) > now {
            if let grant = current.grant { return grant.token }
            entry = current
        } else {
            Self.invalidateControlToken(accountId: owner.accountId)
            entry = ControlEntry(owner)
            Self.controlEntries[owner.accountId] = entry
        }

        let waiter = UUID()
        let token = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                entry.waiters[waiter] = continuation
                guard entry.task == nil else { return }
                entry.task = Task {
                    do {
                        try Task.checkCancellation()
                        let grant = try await exchange()
                        guard Self.controlEntries[owner.accountId] === entry else { return }
                        entry.grant = grant
                        entry.finish(.success(grant.token))
                    } catch {
                        guard Self.controlEntries[owner.accountId] === entry else { return }
                        Self.controlEntries.removeValue(forKey: owner.accountId)
                        entry.finish(.failure(error))
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in
                guard let cancelled = entry.waiters.removeValue(forKey: waiter) else { return }
                cancelled.resume(throwing: CancellationError())
                if entry.waiters.isEmpty, Self.controlEntries[owner.accountId] === entry {
                    Self.invalidateControlToken(accountId: owner.accountId)
                }
            }
        }
        try Task.checkCancellation()
        guard Self.controlEntries[owner.accountId] === entry, controlOwner(authToken) == owner else {
            throw CancellationError()
        }
        return token
    }

    private func controlToken(authToken: AuthToken) async throws -> String {
        let pin = configuration.pin
        return try await authorizedControlToken(authToken: authToken) {
            let (_, response, http) = try await self.performJSONRequest(
                url: self.userAPI + "pin", method: .PUT,
                headers: self.businessHeaders(deviceId: self.currentDeviceId, token: authToken.accessToken),
                body: ["deviceId": self.currentDeviceId, "pin": pin], requestType: .sendCommand)
            return try ControlGrant(response, status: http.statusCode)
        }
    }

    public func fetchCPWIdentity(vehicleId: String, accessToken: String) async throws
        -> (index: Int?, picture: Data?) {
        let entity = try await readCPWSettingsEntity(cpwSettingsProfilePath(for: vehicleId),
                                                     headers: cpwSettingsHeaders(accessToken))
        let info = entity["profileInfo"] as? [String: Any] ?? [:]
        let index = info["profileIndex"] as? Int ?? (info["profileIndex"] as? String).flatMap(Int.init)
        return (index, Self.pictureData(info) ?? Self.pictureData(entity))
    }

    /// A nil vehicle selects the account picture. Keep image payloads out of HTTP logs.
    public func fetchCPWPicture(vehicleId: String?, accessToken: String) async throws -> Data? {
        var path = "/api/v1/cpw/picture"
        if let vehicleId {
            _ = try cpwSettingsProfilePath(for: vehicleId)
            path = "/api/v1/cpw/vehicles/\(vehicleId)/profile/picture"
        }
        guard let url = URL(string: baseURL + path) else { throw KiaUserCenterError.invalidImageData }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.allHTTPHeaderFields = cpwSettingsHeaders(accessToken)
        let (data, response) = try await DirectHTTPLog.data(for: request, account: accountId, type: .userCenter, destination: logSink, vehicle: true)
        await KiaResponseArchive.shared.record(data, response, request: request, account: accountId)
        return try Self.avatarResponse(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func avatarResponse(_ data: Data, status: Int) throws -> Data? {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let code = root["resultCode"].map { String(describing: $0) }
        if code == "5017" { return nil }
        if code == "5003" { throw KiaUserCenterError.serverError(status, "车辆头像服务暂不可用（5003）") }
        guard status == 200, root["resultType"] as? String == "S" else {
            throw KiaUserCenterError.serverError(status, nil)
        }
        let entity = root["responseEntity"] as? [String: Any] ?? ["profilePicture": root["responseEntity"] as? String ?? ""]
        guard let image = pictureData(entity) else { throw KiaUserCenterError.invalidImageData }
        return image
    }

    static func pictureData(_ entity: [String: Any]) -> Data? {
        for key in ["profilePicture", "profileImage", "picture", "image", "avatar", "imageData"] {
            guard let value = entity[key] as? String, !value.isEmpty, value.utf8.count <= 5_000_000 else { continue }
            let encoded = value.hasPrefix("data:image/") ? value.components(separatedBy: ";base64,").last : value
            if let encoded, let data = Data(base64Encoded: encoded.filter { !$0.isWhitespace }), !data.isEmpty { return data }
        }
        return nil
    }

    /// Only GETs the profile and metadata. Keep the multi-megabyte menu out of HTTP logs.
    public func fetchCPWSettings(vehicleId: String, accessToken: String) async throws -> KiaCPWSettings {
        let path = try cpwSettingsProfilePath(for: vehicleId)
        let headers = cpwSettingsHeaders(accessToken)
        let profile = try await readCPWSettingsEntity(path, headers: headers)
        let native = KiaCPWSettings.categoryEntry("presentSetupList", in: profile)?["metaDataVersion"] as? String == "1.0.0"
        let metadata = native ? nil : try? await readCPWSettingsEntity("/api/v1/cpw/metadata/latest", headers: headers)
        try Task.checkCancellation()
        return try KiaCPWSettings.make(profile: profile, metadata: metadata)
    }

    public func updateCPWSettings(vehicleId: String, accessToken: String,
                                  baseline: KiaCPWSettings, changes: [String: String]) async throws -> KiaCPWSettings {
        guard !changes.isEmpty else { return baseline }
        let path = try cpwSettingsProfilePath(for: vehicleId)
        let headers = cpwSettingsHeaders(accessToken)
        let profile = try await readCPWSettingsEntity(path, headers: headers)
        let metadata = baseline.usesNativeProfile ? nil : try await readCPWSettingsEntity("/api/v1/cpw/metadata/latest", headers: headers)
        let current = try KiaCPWSettings.make(profile: profile, metadata: metadata)
        guard current.usesNativeProfile || !current.metadataUnavailable, current.profileVersion == baseline.profileVersion,
              current.metadataVersion == baseline.metadataVersion else {
            throw KiaCPWSettings.Failure.staleSettings
        }
        guard let present = KiaCPWSettings.categoryEntry("presentSetupList", in: profile),
              let version = current.profileVersion, let fileName = present["fileName"] as? String,
              !fileName.isEmpty else { throw KiaCPWSettings.Failure.missingProfile }
        let profileIndex = (profile["profileInfo"] as? [String: Any])?["profileIndex"] as? Int
        guard let profileIndex else { throw KiaCPWSettings.Failure.missingProfile }
        var payload: [String: Any] = current.usesNativeProfile
            ? try current.nativePayload(changes: changes, profileIndex: profileIndex)
            : ["profileIndex": profileIndex, "unixTimeStamp": 0]
        for (key, code) in changes {
            guard let row = current.rows.first(where: { $0.key == key }),
                  row.rawValue == baseline.rows.first(where: { $0.key == key })?.rawValue else {
                throw KiaCPWSettings.Failure.staleSettings
            }
            let allowed = row.options.filter { $0.code == code && $0.title != nil }
            guard allowed.count == 1, !row.isNotApplicable, let value = Int(code) else {
                throw KiaCPWSettings.Failure.invalidSelection
            }
            payload[key] = value
        }

        try Task.checkCancellation()
        let token = AuthToken(accessToken: "Bearer " + accessToken, refreshToken: "", expiresAt: .distantFuture)
        let (accepted, _) = await saveCPWSetup(vehicleId: vehicleId, authToken: token,
                                               values: payload, metaDataVersion: version, fileName: fileName)
        guard accepted,
              let data = try? await readCPWSettingsEntity(path, headers: headers),
              let saved = try? KiaCPWSettings.make(profile: data, metadata: metadata) else {
            throw KiaCPWSettings.Failure.unconfirmedSave
        }
        guard let queued = KiaCPWSettings.categoryEntry("changedSetupList", in: data),
              let queuedValues = try? KiaCPWSettings.rawSettings(from: queued),
              changes.allSatisfy({ key, code in
                  (queuedValues[key] as? NSNumber)?.stringValue == code || (queuedValues[key] as? String) == code
              }) else {
            throw KiaCPWSettings.Failure.rejectedSave
        }
        return saved
    }

    func cpwSettingsProfilePath(for vehicleId: String) throws -> String {
        guard vehicleId.range(of: #"^[A-Za-z0-9_-]{1,80}$"#, options: .regularExpression) != nil else {
            throw KiaCPWSettings.Failure.invalidVehicle
        }
        return "/api/v1/cpw/vehicles/\(vehicleId)/profile?profileCategory=00,10,20"
    }

    func cpwSettingsHeaders(_ accessToken: String) -> [String: String] {
        var headers = businessHeaders(deviceId: currentDeviceId, token: "Bearer " + accessToken)
        headers["ccsp-requester"] = "ccsp.cpw.web"
        headers["Offset"] = "8"
        return headers
    }

    private func readCPWSettingsEntity(_ path: String, headers: [String: String]) async throws -> [String: Any] {
        guard let url = URL(string: baseURL + path) else { throw KiaCPWSettings.Failure.invalidResponse }
        var request = URLRequest(url: url, timeoutInterval: 25)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let (data, response) = try await DirectHTTPLog.data(for: request, account: accountId, type: .userCenter, destination: logSink, vehicle: true)
        await KiaResponseArchive.shared.record(data, response, request: request, account: accountId)
        guard let http = response as? HTTPURLResponse else { throw KiaCPWSettings.Failure.invalidResponse }
        guard http.statusCode == 200 else { throw KiaCPWSettings.Failure.http(http.statusCode) }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw KiaCPWSettings.Failure.invalidResponse
        }
        if root["resultCode"] as? String == "5016" { throw KiaCPWSettings.Failure.missingProfile }
        guard root["resultType"] as? String == "S", let entity = root["responseEntity"] as? [String: Any] else {
            throw KiaCPWSettings.Failure.invalidResponse
        }
        return entity
    }

    /// 读取 profile 原始条目（含 metaDataVersion / fileName / 解码后的 setupFile）
    public func cpwProfileEntry(vehicleId: String, authToken: AuthToken)
        async -> (values: [String: Any], version: String, fileName: String, pending: [String: Any])? {
        var h = businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken)
        h["ccsp-requester"] = "ccsp.cpw.web"
        h["offset"] = String(TimeZone.current.secondsFromGMT() / 3600)
        guard let (_, resp, _) = try? await performJSONRequest(
            url: baseURL + "/api/v1/cpw/vehicles/\(vehicleId)/profile?profileCategory=00,10,20",
            headers: h, requestType: .fetchVehicleStatus, vin: vehicleId),
              let entity = resp["responseEntity"] as? [String: Any],
              let list = entity["presentSetupList"] as? [[String: Any]],
              let first = list.first,
              let b64 = first["setupFile"] as? String,
              let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        // 待应用变更（车机尚未同步）：其值才是"用户当前选择"
        var pending: [String: Any] = [:]
        if let changed = entity["changedSetupList"] as? [[String: Any]],
           let c0 = changed.first,
           let cb64 = c0["setupFile"] as? String,
           let cdata = Data(base64Encoded: cb64),
           let cobj = try? JSONSerialization.jsonObject(with: cdata) as? [String: Any] {
            pending = cobj
        }
        return (obj,
                first["metaDataVersion"] as? String ?? "1.0.0",
                first["fileName"] as? String ?? "vehicleSetup.json",
                pending)
    }

    /// 写回车辆用户设定（1.0 扁平格式）
    /// 服务端行为：写入 changedSetupList（待应用），present profile 待车机应用后更新。
    public func saveCPWSetup(vehicleId: String, authToken: AuthToken,
                             values: [String: Any], metaDataVersion: String,
                             fileName: String) async -> (ok: Bool, message: String) {
        var h = businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken)
        h["ccsp-requester"] = "ccsp.cpw.web"
        h["Offset"] = "8"

        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else {
            return (false, "设定序列化失败")
        }
        let b64 = data.base64EncodedString()
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMddHHmmss"
        fmt.timeZone = TimeZone(identifier: "UTC")
        let body: [String: Any] = [
            "changedSetupList": [[
                "category": "00",
                "fileName": fileName,
                "metaDataVersion": metaDataVersion,
                "savedTime": ["offset": 8,
                              "utc": fmt.string(from: Date())],
                "setupFile": b64,
            ]]
        ]
        guard let (_, resp, http) = try? await performJSONRequest(
            url: baseURL + "/api/v1/cpw/vehicles/\(vehicleId)/profile",
            method: .POST, headers: h, body: body,
            requestType: .sendCommand, vin: vehicleId)
        else { return (false, "请求失败（网络或登录会话异常）") }

        let ok = http.statusCode == 200 && (resp["resultType"] as? String) == "S"
        let code = (resp["resultCode"] as? String) ?? "-"
        let desc = (resp["resultDescription"] as? String) ?? ""
        return (ok, ok ? "服务端已受理，尚未确认车辆应用" : "写入失败 \(code) \(desc)")
    }

    /// 读取车辆已保存的用户设定（CPW profile → setupFile base64 → JSON）
    /// 返回原始键值对；键名与取值语义见 APK UserProfileActivity。
    public func fetchCPWSetup(vehicleId: String, authToken: AuthToken) async -> [String: Any]? {
        var h = businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken)
        h["ccsp-requester"] = "ccsp.cpw.web"
        h["offset"] = String(TimeZone.current.secondsFromGMT() / 3600)
        guard let (_, resp, http) = try? await performJSONRequest(
            url: baseURL + "/api/v1/cpw/vehicles/\(vehicleId)/profile?profileCategory=00,10,20",
            headers: h, requestType: .fetchVehicleStatus, vin: vehicleId),
              http.statusCode == 200, resp["resultType"] as? String == "S",
              let entity = resp["responseEntity"] as? [String: Any],
              let list = entity["presentSetupList"] as? [[String: Any]],
              let first = list.first,
              let b64 = first["setupFile"] as? String,
              let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return obj
    }

    /// CPW（用户设定 H5）预检：确认 token 能被 CPW 后端接受。
    /// H5 首屏会立刻请求 /api/v1/cpw/vehicles/{id}/profile，若 token 失效会 5003/4011 → 页面白屏。
    public func cpwPreflight(vehicleId: String, authToken: AuthToken) async -> Bool {
        var h = businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken)
        h["ccsp-requester"] = "ccsp.cpw.web"
        h["offset"] = String(TimeZone.current.secondsFromGMT() / 3600)
        guard let (_, resp, http) = try? await performJSONRequest(
            url: baseURL + "/api/v1/cpw/vehicles/\(vehicleId)/profile?profileCategory=00,10,20",
            headers: h, requestType: .fetchVehicleStatus, vin: vehicleId)
        else { return false }
        return http.statusCode == 200 && resp["resultType"] as? String == "S"
    }

    /// Explicit refresh on China vehicles, including non-CCS2 DL3C.
    /// A failed live read must not be replaced by a successful stale /status/latest response.
    public func refreshChinaVehicle(_ vehicle: Vehicle, authToken: AuthToken) async throws -> VehicleStatus {
        if currentDeviceId.isEmpty {
            currentDeviceId = try await registerDeviceWith(token: authToken.accessToken)
        }
        let headers = try await v2ControlHeaders(authToken)
        try Task.checkCancellation()
        async let point = try? liveLocation(vehicle, headers: headers)
        let (_, response, http) = try await performJSONRequest(
            url: spaAPIv2 + "vehicles/\(vehicle.regId)/status", headers: headers,
            requestType: .fetchVehicleStatus, vin: vehicle.vin, statusTimeout: 28)
        try Self.checkMsg(response)
        let payload = try KiaServiceQuery.payload(response, status: http.statusCode)
        var status = try Self.parseVehicleStatus(payload, vin: vehicle.vin)
        if let location = await point { status.location = location }
        try Task.checkCancellation()
        return status
    }

    private func liveLocation(_ vehicle: Vehicle, headers: [String: String]) async throws -> VehicleStatus.Location? {
        let (_, response, http) = try await performJSONRequest(
            url: spaAPIv2 + "vehicles/\(vehicle.regId)/location", headers: headers,
            requestType: .fetchVehicleStatus, vin: vehicle.vin, statusTimeout: 28)
        try Self.checkMsg(response)
        return Self.locationPoint(try KiaServiceQuery.payload(response, status: http.statusCode))
    }

    /// v2 接口专用头：Authorization/AuthorizationCCSP 都用 PIN 换来的 controlToken
    /// （依据 bluelinky PR#243 的 getVehicleHttpService，普通 accessToken 会被网关 403）
    private func v2ControlHeaders(_ authToken: AuthToken) async throws -> [String: String] {
        var h = businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken)
        let ct = try await controlToken(authToken: authToken)
        h["Authorization"] = ct
        h["AuthorizationCCSP"] = ct
        h["offset"] = String(TimeZone.current.secondsFromGMT() / 3600)
        h["User-Agent"] = "okhttp/4.4.0"
        return h
    }

    func controlHeaders(_ authToken: AuthToken, _ ccs2: Bool) async throws -> [String: String] {
        // 中国区控车全部走 v2，必须带 PIN 换来的 controlToken（PR#243 getVehicleHttpService）
        return try await v2ControlHeaders(authToken)
    }

    private func doorCommand(_ action: String, vehicle: Vehicle, token: AuthToken) async throws -> String {
        // 普通车: CCSPRemoteDoorRequest{action:"open"/"close"}; CCS2: StringCommand{command}
        let ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        let url = ccs2 ? spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/control/door"
                       : spaAPIv2 + "vehicles/\(vehicle.regId)/control/door"
        let body: [String: Any] = ccs2 ? ["command": action]
            : ["action": action, "deviceId": currentDeviceId]
        let (_, resp, http) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(token, ccs2), body: body,
            requestType: .sendCommand, vin: vehicle.id)
        return try Self.acceptedIdentifier(resp, status: http.statusCode)
    }

    static func engineBody(start: Bool, opts: ClimateOptions?, ccs2: Bool) -> [String: Any] {
        let o = opts ?? ClimateOptions()
        let tempC: Double = if case .celsius(let c) = o.kiaSceneLevel { Double(c) } else { 22 }
        let body: [String: Any]
        if ccs2 {
            // EngineStartCCS2 / StringCommand(stop)
            if start {
                body = [
                    "airPurifierControl": 0,
                    "command": "start",
                    "drvSeatLoc": "L",
                    "heating1": o.climate && o.rearDefrostEnabled ? 1 : 0,
                    "hvacCtrl": o.climate ? 1 : 0,
                    "hvacTemp": o.kiaExtreme.map { $0 == .low ? "Low" : "High" } ?? String(Int(tempC)),
                    "hvacTempType": 1,
                    "ignitionDuration": o.duration,
                    "ims": 0,
                    "seatClimateInfo": ["drvSeatClimateState": o.frontLeftVentilation == true ? 2 : (o.frontLeftSeat),
                                        "psgSeatClimateState": o.frontRightVentilation == true ? 2 : (o.frontRightSeat),
                                        "rlSeatClimateState": o.rearLeftSeat, "rrSeatClimateState": o.rearRightSeat],
                    "sideRearMirrorHeating": 0,
                    "strgWhlHeating": o.steeringWheel,
                    "tempUnit": "C",
                    "windshieldFrontDefogState": o.climate && o.defrost,
                    "windshieldFrontHeatState": 0]
            } else {
                body = ["command": "stop"]
            }
        } else {
            // 普通: EngineStart{action,hvacType,options,tempCode,unit} / EngineStop{action}
            if start {
                body = [
                    "action": "start",
                    "hvacType": 1,
                    "options": [
                        "airCtrl": o.climate ? 1 : 0,
                        "airPurifierControl": 0,
                        "defrost": o.climate && o.defrost,
                        "heating1": o.climate && o.rearDefrostEnabled ? 1 : 0,
                        "igniOnDuration": o.duration,
                        "ims": 0,
                        "seatHeaterVentInfo": ["drvSeatHeatState": o.frontLeftSeat,
                                               "astSeatHeatState": o.frontRightSeat,
                                               "rlSeatHeatState": o.rearLeftSeat,
                                               "rrSeatHeatState": o.rearRightSeat]
                    ],
                    "tempCode": o.kiaExtreme.map { $0 == .low ? KiaEngineReservation.TemperatureLevel.low.hexValue : KiaEngineReservation.TemperatureLevel.high.hexValue } ?? Self.cnTempCode(tempC),
                    "unit": "C"]
            } else {
                body = ["action": "stop"]
            }
        }
        return body
    }

    public func startWithReceipt(vehicle: Vehicle, options: ClimateOptions, token: AuthToken) async throws -> String {
        try await engineCommand(start: true, opts: options, vehicle: vehicle, token: token)
    }

    private func engineCommand(start: Bool, opts: ClimateOptions?, vehicle: Vehicle, token: AuthToken) async throws -> String {
        let ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        let body = Self.engineBody(start: start, opts: opts, ccs2: ccs2)
        let path = ccs2 ? "ccs2/control/engine" : "control/engine"
        let url = spaAPIv2 + "vehicles/\(vehicle.regId)/\(path)"
        let (_, resp, http) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(token, ccs2), body: body,
            requestType: .sendCommand, vin: vehicle.id)
        return try Self.acceptedIdentifier(resp, status: http.statusCode)
    }


    // MARK: - 解析状态（字段对应 VehicleStatusG2: doorLock/doorOpen/engine/airTemp/defrost/odometer/fuelLevel）
    /// 解码官方 airTemp 十六进制值（如 "FEH"）：
    /// 取前两位 hex；0/1/255=无值；<=2 或 >=32 视为无效；摄氏=hex*0.5+16，华氏=hex+59
    nonisolated static func decodeAirTemp(_ raw: String?, unit: Int) -> Double? {
        guard let raw = raw, raw.count >= 2 else { return nil }
        guard unit == 0 || unit == 1 else { return nil }
        if !raw.uppercased().hasSuffix("H"), let degrees = Double(raw) {
            let bounds: ClosedRange<Double> = unit == 0 ? 16...32 : 59...90
            return bounds.contains(degrees) ? degrees : nil
        }
        guard raw.count == 3, raw.uppercased().hasSuffix("H") else { return nil }
        let hex = String(raw.prefix(2))
        guard let v = Int(hex, radix: 16) else { return nil }
        if v == 0 || v == 1 || v == 255 { return nil }
        if v <= 2 || v >= 32 { return nil }
        return unit == 0 ? Double(v) * 0.5 + 16.0 : Double(v) + 59.0
    }

    static func parseVehicleStatus(_ envelope: [String: Any], vin: String) throws -> VehicleStatus {
        let r = envelope["status"] as? [String: Any] ?? envelope
        func intVal(_ v: Any?) -> Int? { (v as? Int) ?? (v as? NSNumber)?.intValue ?? Int(v as? String ?? "") }
        func dblVal(_ v: Any?) -> Double? { (v as? Double) ?? (v as? NSNumber)?.doubleValue ?? Double(v as? String ?? "") }
        func boolVal(_ v: Any?) -> Bool? { (v as? Bool) ?? ((v as? Int).map { $0 != 0 }) }
        func dict(_ k: String) -> [String: Any]? { r[k] as? [String: Any] }

        let fields = KiaVehicleReading.decodedFields(r)
        let report = KiaCabinReport(fields, reportedAt: parseReportTimestamp(envelope) ?? parseReportTimestamp(r))
        let body = report.body
        func switchValue(_ value: Any?) -> Bool? {
            switch value.map({ String(describing: $0).lowercased() }) {
            case "true", "1": true
            case "false", "0": false
            default: nil
            }
        }
        let engineOn = switchValue(r["engine"])
        let defrost = boolVal(r["defrost"]) ?? false
        let acc = boolVal(r["acc"])

        // The shared ClimateStatus requires a temperature. Its zero placeholder
        // is ignored when hasClimateReading is false. CabinStatus has no such default.
        let climate = VehicleStatus.ClimateStatus(
            defrostOn: defrost,
            airControlOn: report.airControlOn ?? false,
            steeringWheelHeatingOn: (intVal(r["steerWheelHeat"]) ?? 0) != 0,
            temperature: report.setPoint ?? Temperature(value: 0, units: report.temperatureUnit ?? .celsius))
        // 里程
        let odo = dblVal(dict("odometer")?["value"])
        // 油量 + 续航(dte)
        let fuelLevel = intVal(r["fuelLevel"]).flatMap { (0...100).contains($0) ? $0 : nil }
        let dte = dblVal(dict("dte")?["value"])
        let gasRange: VehicleStatus.FuelRange? = if let fuelLevel, let dte, fuelLevel >= 0, dte >= 0 {
            .init(range: .init(length: dte, units: .kilometers), percentage: Double(fuelLevel))
        } else { nil }
        // 位置 GPSDetailG2.coord{lat,lon}
        let loc = locationPoint(r) ?? .init(latitude: 0, longitude: 0)
        // 胎压灯只有 1 表示告警。全车灯与逐轮灯独立。
        var tireWarn: VehicleStatus.TirePressureWarning? = nil
        if let tp = dict("tirePressureLamp"),
           let frontLeft = switchValue(tp["tirePressureLampFL"]), let frontRight = switchValue(tp["tirePressureLampFR"]),
           let rearLeft = switchValue(tp["tirePressureLampRL"]), let rearRight = switchValue(tp["tirePressureLampRR"]) {
            tireWarn = .init(frontLeft: frontLeft, frontRight: frontRight, rearLeft: rearLeft, rearRight: rearRight,
                             all: switchValue(tp["tirePressureLampAll"]) ?? false)
        }
        // China batSoc is an unscaled byte. Do not feed it into percentage displays.

        var status = VehicleStatus(
            vin: vin,
            gasRange: gasRange,
            evStatus: nil,
            location: loc,
            lockStatus: body.lockStatus,
            climateStatus: climate,
            odometer: odo.map { Distance(length: $0, units: .kilometers) },
            syncDate: body.reportedAt,
            doorOpen: body.doors.completeDoors,
            windowOpen: body.windows.completeWindows,
            trunkOpen: body.trunkOpen,
            hoodOpen: body.hoodOpen,
            sunroofOpen: body.sunroofOpen,
            tirePressureWarning: tireWarn,
            engineOn: engineOn,
            accessoryOn: acc)
        status.reportedOnline = boolVal(r["vehicleOnline"] ?? r["online"])
        status.cabinStatus = .init(
            kiaBody: body,
            engineOn: engineOn,
            airControlOn: report.airControlOn,
            setPoint: report.setPoint,
            fuelPercent: fuelLevel.map(Double.init),
            defrostOn: boolVal(r["defrost"]),
            steeringWheelHeatingOn: intVal(r["steerWheelHeat"]).map { $0 != 0 },
            mirrorHeating: boolVal(r["sideRearMirrorHeating"]),
            rearWindowHeating: boolVal(r["sideBackWindowHeat"]),
            seatHeatStates: dict("seatHeaterVentInfo")?.compactMapValues { intVal($0) },
            windowsOpen: body.windows.anyOpen)
        status.cabinStatus?.kiaFaults = KiaDiagnostic.faults(fields["dtcAutocare"])
        status.cabinStatus?.kiaBattery = KiaAuxiliaryBattery(fields["battery"])
        status.cabinStatus?.kiaReadings = KiaVehicleReading.status(fields, report: report)
        status.hasClimateReading = report.airControlOn != nil && report.setPoint != nil
        guard body.lockStatus != .unknown || engineOn != nil || acc != nil || body.doors.hasReading || body.windows.hasReading || gasRange != nil ||
              odo != nil || status.trunkOpen != nil || status.hoodOpen != nil || status.sunroofOpen != nil ||
              report.airControlOn != nil || fuelLevel != nil || status.reportedOnline != nil || loc.hasCoordinates ||
              status.cabinStatus?.kiaFaults != nil || status.cabinStatus?.kiaBattery != nil || status.cabinStatus?.kiaReadings?.isEmpty == false else {
            throw APIError(message: "中国区状态响应缺少有效车辆字段")
        }
        return status
    }

    private static func parseReportTimestamp(_ payload: [String: Any]) -> Date? {
        guard let raw = payload["latestUpdateTime"] ?? payload["lastUpdateTime"] ?? payload["vehicleStatusTime"] else { return nil }
        let value = String(describing: raw)
        if let date = ISO8601DateFormatter().date(from: value) { return date }
        guard value.count == 14, value.utf8.allSatisfy({ (48 ... 57).contains($0) }) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter.date(from: value)
    }

    /// CN 温度范围 14.0~29.5°C，步长0.5；tempCode = index 的十六进制大写补3位(如 "00H","0AH")
    static func cnTempCode(_ tempC: Double) -> String {
        let range = stride(from: 28, to: 60, by: 1).map { Double($0) * 0.5 }  // 14.0 ... 29.5
        let idx = range.firstIndex(where: { abs($0 - tempC) < 0.25 }) ?? 14  // 默认 ~21°C (idx14)
        return String(format: "%02XH", idx)
    }

    static func isParamError(_ resp: [String: Any]) -> Bool {
        if let ec = resp["errCode"] as? String, ec == "4002" { return true }
        if let msg = resp["errMsg"] as? String, msg.lowercased().contains("invalid parameter") { return true }
        if let e = resp["error"] as? String, e.lowercased().contains("authorization") || e.lowercased().contains("key not") { return true }
        return false
    }

    @discardableResult
    static func checkMsg(_ resp: [String: Any]) throws -> String {
        // 统一错误码 → 可操作提示
        let errCode = (resp["errCode"] as? String) ?? (resp["retCode"] as? String)
        if let ec = errCode, !["S", "0", "0000"].contains(ec) {
            throw APIError(message: Self.humanError(ec, resp), errorType: Self.errorType(for: ec))
        }
        return commandID(resp)
    }

    private static func commandID(_ resp: [String: Any]) -> String {
        let messageID = resp["msgId"] ?? (resp["resMsg"] as? [String: Any])?["msgId"]
        return (messageID as? String) ?? (messageID as? NSNumber)?.stringValue ?? ""
    }

    /// 错误码 → 用户可读提示
    static func humanError(_ code: String, _ resp: [String: Any]) -> String {
        switch code {
        case "4002": return "参数错误(4002)：可能 APP_ID/设备注册不匹配。已尝试自动切换 APP_ID；若仍失败请实车核对。原始: \(resp)"
        case "4010": return "需要重新认证(4010)：登录会话失效，请重新登录。"
        case "5091": return "请求过于频繁(5091)：已触发限流，请稍后再试。"
        case "4001": return "请求非法(4001)。原始: \(resp)"
        case "4030": return "无权限(4030)：该操作需要更高权限或已过期。"
        default:     return "命令失败(\(code)): \(resp)"
        }
    }
    static func errorType(for code: String) -> APIError.ErrorType {
        switch code {
        case "4010": return .invalidCredentials   // 4010=Require authentication，应走 refresh
        case "4002": return .kiaInvalidRequest
        default:     return .general
        }
    }

    // MARK: - Headers / State（对应 Python）
    func businessHeaders(deviceId: String?, token: String?) -> [String: String] {
        var h = [
            "ccsp-service-id": Self.serviceId,
            "ccsp-application-id": currentAppId,
            "Content-Type": "application/json;charset=UTF-8",
            "Accept-Encoding": "gzip",
            "User-Agent": Self.userAgent,
        ]
        if let t = token { h["Authorization"] = t }
        if let d = deviceId, !d.isEmpty { h["ccsp-device-id"] = d }
        return h
    }

    static func makeStateParam(deviceUuid: String, interfaceId: String) -> String {
        let blob: [String: String] = ["interfaceId": interfaceId, "accUnqNo": "", "deviceUuid": deviceUuid, "webRedirect": ""]
        let data = (try? JSONSerialization.data(withJSONObject: blob, options: [])) ?? Data()
        let b64 = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return b64
    }

    // HTML 里 `var x = \`{...}\`` 模板字面量里的 JSON
    static func extractUARSBundle(_ html: String) throws -> [String: Any] {
        // 兼容多种形态:  var x = `{json}`  /  var x = {json}  /  JSON.parse("...")
        let patterns = [
            "=\\s*`(\\{[\\s\\S]*?\\})\\s*`",
            "[=:(]\\s*(\\{\\s*\"data\"[\\s\\S]*?\\})\\s*[;)\\n]",
        ]
        for pattern in patterns {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = html as NSString
            for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                if let r = Range(m.range(at: 1), in: html),
                   let obj = try? JSONSerialization.jsonObject(with: Data(html[r].utf8)) as? [String: Any],
                   (obj["data"] as? [String: Any])?["uarsToken"] != nil {
                    return obj
                }
            }
        }
        throw APIError(message: "未在 callback HTML 中找到 token bundle")
    }

}

// MARK: - 说明 / 待办
// 1. [VERIFY] appId: eea8762c(APK) vs 5519a969(SDK)，实车验证后二选一。
// 2. 命令控制需 PIN→controlToken（POST /api/v1/user/pin），再调 /control/*。
// 3. 状态/车辆解析映射到 BetterBlueKit 的 VehicleStatus/Vehicle 模型（字段见项目 07-docs/DATA_MODELS.md）。
// 4. HTTP get/postJSON/getRaw 等底层需接 APIClientBase/URLSession（本骨架省略实现）。
// 5. 需要在 APIClientFactory 注册 case (brand:.kia, region:.china) -> KiaChinaAPIClient()。


extension KiaChinaAPIClient {
    #if DEBUG
    /// Runs only the reads in DSH Phase A using the selected BetterBlue vehicle.
    public func runK5HandoffReads(vehicle: Vehicle, authToken: AuthToken, nccwOnly: Bool = false) async -> [[String: Any]] {
        let vin = vehicle.vin
        guard !vin.isEmpty, !currentDeviceId.isEmpty,
              !authToken.accessToken.isEmpty else {
            return [["business": "prerequisites", "status": "NOT_RUN",
                     "reason": "Missing vehicle, session or registered BetterBlue device"]]
        }
        let userHeaders = businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken)
        let claims = Self.jwtClaims(authToken.accessToken)
        let ccspHeaders = ccspUserHeaders(authToken.accessToken)
        var cpwHeaders = userHeaders
        cpwHeaders["ccsp-requester"] = "ccsp.cpw.web"
        cpwHeaders["Offset"] = "8"
        var rows: [[String: Any]] = []

        @discardableResult
        func read(_ name: String, _ path: String, method: HTTPMethod = .GET,
                  headers: [String: String], query: [URLQueryItem] = [],
                  form: [URLQueryItem] = []) async -> [String: Any] {
            guard !Task.isCancelled, var url = URLComponents(string: baseURL) else { return [:] }
            url.path = path
            url.queryItems = query.isEmpty ? nil : query
            guard let requestURL = url.url else { return [:] }
            var request = URLRequest(url: requestURL, timeoutInterval: 18)
            request.httpMethod = method.rawValue
            if !form.isEmpty {
                let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._*")
                func encode(_ value: String) -> String {
                    value.addingPercentEncoding(withAllowedCharacters: allowed)?
                        .replacingOccurrences(of: "%20", with: "+") ?? ""
                }
                request.httpBody = Data(form.map { encode($0.name) + "=" + encode($0.value ?? "") }
                    .joined(separator: "&").utf8)
            } else if method == .POST {
                request.httpBody = Data("{}".utf8)
            }
            for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
            var row: [String: Any] = ["business": name, "method": method.rawValue]
            if !form.isEmpty {
                row["requestEncoding"] = "application/x-www-form-urlencoded"
                row["bodyKeys"] = form.map(\.name)
                row["tokenSource"] = "bare BetterBlue access token (probe)"
            }
            defer { rows.append(row) }
            do {
                let (data, response): (Data, URLResponse)
                if name == "vehicle_status" {
                    (data, response) = try await DirectHTTPLog.data(for: request, account: accountId, type: .userCenter, destination: logSink, vehicle: true)
                } else {
                    (data, response) = try await DirectHTTPLog.data(for: request, account: accountId, type: .userCenter, destination: logSink, delegate: form.isEmpty ? nil : HandoffNoRedirects())
                }
                await KiaResponseArchive.shared.record(data, response, request: request, account: accountId)
                guard let http = response as? HTTPURLResponse else {
                    row["status"] = "FAIL_TRANSPORT"
                    return [:]
                }
                let decoded = try? JSONSerialization.jsonObject(with: data)
                let body = (decoded as? [String: Any]) ?? (decoded as? [[String: Any]]).map { ["items": $0] } ?? [:]
                if name == "vehicle_status", let error = body["error"] as? String {
                    row["gatewayReportedEmptyUID"] = error.localizedCaseInsensitiveContains("empty user ID")
                }
                let contentType = http.mimeType ?? ""
                row["httpStatus"] = http.statusCode
                row["contentType"] = contentType
                row["bytes"] = data.count
                row["response"] = Self.handoffEvidence(body)
                switch http.statusCode {
                case 401, 403: row["status"] = "FAIL_AUTH"
                case 400, 405, 422: row["status"] = "FAIL_PARAM"
                case 404: row["status"] = "FAIL_ROUTE"
                case 204: row["status"] = "EMPTY"
                case 200..<300:
                    row["status"] = contentType == "text/html" ? "HTML" : (body.isEmpty ? "EMPTY" : "RESPONSE")
                default: row["status"] = "FAIL_HTTP"
                }
                return body
            } catch {
                row["status"] = "FAIL_TRANSPORT"
                row["errorCode"] = (error as NSError).code
                return [:]
            }
        }

        func skipped(_ name: String, _ reason: String) {
            rows.append(["business": name, "status": "NOT_RUN", "reason": reason])
        }

        let vehicles = await read("vehicle_list", "/api/v1/vehicles", headers: userHeaders)
        let payload = vehicles["resMsg"] as? [String: Any] ?? vehicles
        let matches = ["vehicles", "cars"]
            .compactMap { payload[$0] as? [[String: Any]] }
            .flatMap { $0 }
            .filter { ($0["vin"] as? String)?.caseInsensitiveCompare(vin) == .orderedSame }
        let vehicleIDs = Set(matches.compactMap { Self.handoffIdentifier($0["vehicleId"]) })
        let cpwId = vehicleIDs.count == 1 ? vehicleIDs.first : Self.handoffIdentifier(vehicle.regId)
        let carList = (vehicles["carList"] ?? payload["carList"]) as? [[String: Any]] ?? []
        let listedCarIDs = Set(carList.compactMap { Self.handoffIdentifier($0["carId"]) })
        var matchedCarIDs = Set(matches.compactMap { Self.handoffIdentifier($0["carId"]) })
        if let cpwId, listedCarIDs.contains(cpwId) {
            matchedCarIDs.insert(cpwId)
        }
        let carId = matchedCarIDs.count == 1 ? matchedCarIDs.first : nil
        if Task.isCancelled { return rows }
        guard !rows.isEmpty else { return rows }
        rows[rows.count - 1]["matchedVINCount"] = matches.count
        rows[rows.count - 1]["carListCount"] = carList.count
        rows[rows.count - 1]["hasExplicitCarId"] = carId != nil
        rows[rows.count - 1]["hasExplicitVehicleId"] = vehicleIDs.count == 1
        if let carId, let cpwId {
            rows[rows.count - 1]["identifiersDiffer"] = carId != cpwId
        }
        if !nccwOnly {
            if let carId {
                await read("vehicle_profile", "/api/v1/spa/vehicles/\(carId)/profile", headers: ccspHeaders)
                await read("vehicle_status", "/api/v1/spa/vehicles/\(carId)/status/latest", headers: ccspHeaders)
            } else {
                skipped("vehicle_profile", "Vehicle list did not supply a unique carId for the selected VIN")
                skipped("vehicle_status", "Vehicle list did not supply a unique carId for the selected VIN")
            }
            for i in rows.indices where ["vehicle_profile", "vehicle_status"].contains(rows[i]["business"] as? String ?? "") {
                rows[i]["ccspRequestHeaders"] = ccspHeaders.keys.sorted()
                rows[i]["jwtHasUID"] = (claims["uid"] as? String)?.isEmpty == false
                rows[i]["brandHeaderVerified"] = false
            }
            let metadata = await read("cpw_metadata", "/api/v1/cpw/metadata/latest", headers: cpwHeaders)
            if let entity = metadata["responseEntity"] as? [String: Any],
               let encoded = entity["metaDataFile"] as? String,
               let data = Data(base64Encoded: encoded),
               let menu = try? JSONSerialization.jsonObject(with: data) {
                rows[rows.count - 1]["metadataDecodedBytes"] = data.count
                rows[rows.count - 1]["dynamicMenuRuleSamples"] = Self.handoffRuleSamples(menu)
            }

        }
        let endpoints = ["getDiagnosisResult", "getSafeDrivingPoint", "getSafeDrivingHistory", "getPolicy"]
        if let carId, let rawToken = authToken.accessToken.split(separator: " ").last {
            var headers = userHeaders
            headers["Content-Type"] = "application/x-www-form-urlencoded"
            let form: [URLQueryItem] = [
                .init(name: "brand", value: "K"), .init(name: "token", value: String(rawToken)),
                .init(name: "vin", value: carId)
            ]
            for endpoint in endpoints {
                await read("nccw_\(endpoint)", "/api/v1/nccw/\(endpoint).do",
                           method: .POST, headers: headers, form: form)
            }
        } else {
            for endpoint in endpoints {
                skipped("nccw_\(endpoint)", "Matched carId or user token unavailable")
            }
        }
        return rows
    }
    #endif
    private final class HandoffNoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func handoffIdentifier(_ value: Any?) -> String? {
        guard let text = (value as? String) ?? (value as? Int).map(String.init),
              text.range(of: #"^[A-Za-z0-9_.-]{1,80}$"#, options: .regularExpression) != nil,
              text != ".", text != ".." else { return nil }
        return text
    }
    #if DEBUG
    /// The menu file is vendor configuration. Export only rules made of menu keys
    /// and short option numbers, never the opaque file or vehicle setup values.
    private static func handoffRuleSamples(_ menu: Any) -> [String] {
        var samples: [String] = []
        func visit(_ item: Any, depth: Int) {
            guard samples.count < 5, depth < 32 else { return }
            if let items = item as? [Any] {
                for item in items { visit(item, depth: depth + 1) }
            } else if let object = item as? [String: Any] {
                if let dynamic = object["dynamicMenu"] as? [String: Any],
                   let rule = dynamic["rule"] as? String, !rule.isEmpty, rule.count <= 1024,
                   rule.range(of: #"^(?:[0-9]{1,4}|[A-Z]{1,4}[0-9]{1,6}|[\s:;,{}\[\]"“”'_-])+$"#,
                              options: .regularExpression) != nil,
                   rule.range(of: #"[0-9]{7,}"#, options: .regularExpression) == nil,
                   !samples.contains(rule) {
                    samples.append(rule)
                }
                for key in object.keys.sorted() {
                    if let child = object[key] { visit(child, depth: depth + 1) }
                }
            }
        }
        visit(menu, depth: 0)
        return samples
    }

    /// Export schema and selected evidence. Omit arbitrary text, opaque blobs and personal values.
    private static func handoffEvidence(_ body: [String: Any]) -> [String: Any] {
        let scalarKeys: Set<String> = [
            "resultCode", "resultType", "retCode", "resCode", "code", "statusCode", "protocolType",
            "brand", "localeNm", "category", "metaDataVersion",
            "vehicleType", "hvacTempType", "heating1", "seatHeaterVentOption", "projectNm", "bodyType",
            "remoteIGN", "remotePreIGN", "remoteClimate", "remoteTrunk", "bleFunc", "userProfileOption",
            "ccuCCS2ProtocolSupport", "remoteVentilationMode", "remoteWindow", "windowSafetyOption2",
            "rearWindowCurtainOption", "autoCare", "modelName", "ccsSvcAuth", "weatherAuth",
            "realNmAuth", "drivingLicense", "otaAuth", "rvpAuth", "fleetinAuth", "fleetin", "fineAuth", "rfcAuth"
        ]
        func sanitize(_ value: Any, key: String = "", depth: Int = 0) -> Any {
            guard depth < 12 else { return "<omitted>" }
            if let dictionary = value as? [String: Any] {
                var safe: [String: Any] = [:]
                for (key, value) in dictionary {
                    guard key.range(of: #"^[A-Za-z][A-Za-z0-9_]{0,70}$"#, options: .regularExpression) != nil else { continue }
                    let normalized = key.lowercased().filter(\.isLetter)
                    if ["authorization", "cookie", "setcookie", "deviceid", "ccspdeviceid"].contains(normalized) {
                        safe[key] = "<redacted>"
                    } else if ["vin", "vehicleid", "carid"].contains(normalized), let s = value as? String {
                        safe[key] = normalized == "vin"
                            ? (s.count > 10 ? s.prefix(6) + "**" + s.suffix(4) : "<redacted>")
                            : (s.count > 6 ? String(s.prefix(6)) + "…" : "<redacted>")
                    } else if !["token", "password", "pin", "secret", "phone", "address", "email"].contains(where: normalized.contains) {
                        safe[key] = sanitize(value, key: key, depth: depth + 1)
                    }
                }
                return safe
            }
            if let array = value as? [Any] { return array.prefix(12).map { sanitize($0, key: key, depth: depth + 1) } }
            if scalarKeys.contains(key), let n = value as? NSNumber { return n }
            if scalarKeys.contains(key), let s = value as? String,
               s.range(of: #"^[A-Za-z0-9_-]{1,24}$"#, options: .regularExpression) != nil { return s }
            if key == "webManualUrl", let s = value as? String, var url = URLComponents(string: s),
               url.scheme == "https", url.host != nil, url.user == nil, url.password == nil {
                url.query = nil
                url.fragment = nil
                return url.string ?? "<omitted>"
            }
            if value is NSNull { return NSNull() }
            return "<omitted>"
        }
        return sanitize(body) as? [String: Any] ?? [:]
    }
    #endif
}
