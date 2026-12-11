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

import Foundation

@MainActor
public final class KiaChinaAPIClient: APIClientBase, APIClientProtocol {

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
    private var uarsToken: String? {
        get { ChinaCredentialStore.shared.string(for: .uarsToken) }
        set { ChinaCredentialStore.shared.set(newValue, for: .uarsToken) }
    }
    /// UARS tokenCode —— 存 Keychain
    private var tokenCode: String? {
        get { ChinaCredentialStore.shared.string(for: .tokenCode) }
        set { ChinaCredentialStore.shared.set(newValue, for: .tokenCode) }
    }
    /// 已注册设备 ID（服务端要求每次业务请求带 ccsp-device-id；必须持久化，否则重启后 4002）
    private var _currentDeviceId: String = ""
    private var currentDeviceId: String {
        get {
            if !_currentDeviceId.isEmpty { return _currentDeviceId }
            _currentDeviceId = ChinaCredentialStore.shared.string(for: .deviceId) ?? ""
            return _currentDeviceId
        }
        set {
            _currentDeviceId = newValue
            ChinaCredentialStore.shared.set(newValue, for: .deviceId)
        }
    }
    /// controlToken 缓存改为进程级共享：多个客户端实例（账号 / WebView 临时客户端）
    /// 各自持有一份会让 PIN 交换次数翻倍，进而触发服务端限流与瞬时 5001。
    private static let sharedTokenLock = NSLock()
    nonisolated(unsafe) private static var sharedControlToken: (pin: String, token: String, expiry: Date)?
    nonisolated(unsafe) private static var pendingControlToken: Task<String, Error>?
    private static let pendingControlTokenLock = NSLock()
    /// 同步取锁包装（NSLock 的 lock/unlock 在 async 上下文不可直接用）
    private static func withPendingLock<T>(_ body: () -> T) -> T {
        pendingControlTokenLock.lock()
        defer { pendingControlTokenLock.unlock() }
        return body()
    }
    /// 以 PIN 为键共享（同一账号的 controlToken 与 deviceId 无关；
    /// 以 deviceId 为键会在设备注册前后造成缓存失效，导致重复换 PIN）。
    private var cachedControlToken: (token: String, expiry: Date)? {
        get {
            guard let c = Self.withPendingLock({ Self.sharedControlToken }), c.pin == configuration.pin else { return nil }
            return (c.token, c.expiry)
        }
        set {
            let pin = configuration.pin
            Self.withPendingLock {
                if let n = newValue {
                    Self.sharedControlToken = (pin, n.token, n.expiry)
                } else {
                    Self.sharedControlToken = nil
                }
            }
        }
    }
    private var currentPhoneNo: String = ""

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
        let expiresIn = (ccsp["expiresIn"] as? Int) ?? 21600   // 6h
        let tokenType = (ccsp["tokenType"] as? String) ?? "Bearer"
        let refresh = (ccsp["refreshToken"] as? String) ?? ""

        // Step5: 注册设备拿 deviceId（业务请求 ccsp-device-id 必需）
        let deviceId = try await registerDeviceWith(token: "\(tokenType) \(access)")
        self.currentDeviceId = deviceId
        self.currentPhoneNo = username

        return AuthToken(accessToken: "\(tokenType) \(access)",
                         refreshToken: refresh,
                         expiresAt: Date().addingTimeInterval(TimeInterval(expiresIn)))
    }

    /// WebView 登录拿到 OAuth code（或 redirectUrl）后：换 token bundle → 注册设备 → AuthToken
    /// 供 KiaLoginWebView 在拦截到 loginCallback.do(code=..) 后调用
    public func loginWithWebCode(_ code: String) async throws -> AuthToken {
        // 若传入的是整条回调 URL（兜底），直接走 UARS bundle
        if code.hasPrefix("http") && code.contains("loginCallback.do") {
            return try await finishFromRedirect(code)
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
                return try await finishFromRedirect(redirectURL)
            }
            throw APIError(message: "换取 token 失败(code=\(code)): \(json) HTTP\(resp.statusCode)")
        }
        let tt = (json["token_type"] as? String) ?? "Bearer"
        let exp = (json["expires_in"] as? Int) ?? 21600
        let refresh = (json["refresh_token"] as? String) ?? ""
        self.currentDeviceId = try await registerDeviceWith(token: "\(tt) \(access)")
        return AuthToken(accessToken: "\(tt) \(access)", refreshToken: refresh,
                         expiresAt: Date().addingTimeInterval(TimeInterval(exp)))
    }

    /// 直接吃 JS bridge 传来的 bundle JSON（官方 Web 页 CommonResult/LoginResult 的载荷）
    public func finishFromBundleJSON(_ jsonString: String) async throws -> AuthToken {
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
        let exp = (ccsp["expiresIn"] as? Int) ?? 21600
        let refresh = (ccsp["refreshToken"] as? String) ?? ""
        self.currentDeviceId = try await registerDeviceWith(token: "\(tt) \(access)")
        return AuthToken(accessToken: "\(tt) \(access)", refreshToken: refresh,
                         expiresAt: Date().addingTimeInterval(TimeInterval(exp)))
    }

    /// 直接用回调页 HTML 解析 token bundle（WebView 路径；保留 WebView cookie，最稳）
    public func finishFromRedirectHTML(_ html: String) async throws -> AuthToken {
        let bundle = try Self.extractUARSBundle(html)
        guard let data = bundle["data"] as? [String: Any],
              let ccsp = data["ccspToken"] as? [String: Any],
              let access = ccsp["accessToken"] as? String else {
            throw APIError(message: "回调 HTML 无 token bundle")
        }
        self.uarsToken = data["uarsToken"] as? String
        self.tokenCode = data["tokenCode"] as? String
        let tt = (ccsp["tokenType"] as? String) ?? "Bearer"
        let exp = (ccsp["expiresIn"] as? Int) ?? 21600
        let refresh = (ccsp["refreshToken"] as? String) ?? ""
        self.currentDeviceId = try await registerDeviceWith(token: "\(tt) \(access)")
        return AuthToken(accessToken: "\(tt) \(access)", refreshToken: refresh,
                         expiresAt: Date().addingTimeInterval(TimeInterval(exp)))
    }

    /// 跟随 UARS redirectUrl → HTML 内嵌 token bundle（与 login Step4 同逻辑）
    public func finishFromRedirect(_ redirectURL: String) async throws -> AuthToken {
        let (htmlData, _) = try await performRequest(url: redirectURL, headers: ["User-Agent": Self.userAgent], requestType: .login)
        let bundle = try Self.extractUARSBundle(String(data: htmlData, encoding: .utf8) ?? "")
        guard let data = bundle["data"] as? [String: Any],
              let ccsp = data["ccspToken"] as? [String: Any],
              let access = ccsp["accessToken"] as? String else {
            throw APIError(message: "UARS callback 未返回 token bundle")
        }
        self.uarsToken = data["uarsToken"] as? String
        self.tokenCode = data["tokenCode"] as? String
        let tt = (ccsp["tokenType"] as? String) ?? "Bearer"
        let exp = (ccsp["expiresIn"] as? Int) ?? 21600
        let refresh = (ccsp["refreshToken"] as? String) ?? ""
        self.currentDeviceId = try await registerDeviceWith(token: "\(tt) \(access)")
        return AuthToken(accessToken: "\(tt) \(access)", refreshToken: refresh,
                         expiresAt: Date().addingTimeInterval(TimeInterval(exp)))
    }

    static func base64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }

    // MARK: - 刷新 token（silentsignin，会话 cookie 续期；失败回退完整登录）
    /// 用 refresh_token 走标准 OAuth 换发
    private func refreshWithToken(_ rt: String) async throws -> AuthToken {
        let basic = Self.base64("\(Self.serviceId):\(Self.secretID)")
        let body = "grant_type=refresh_token&refresh_token=\(rt)"
        var req = URLRequest(url: URL(string: baseURL + "/api/v1/user/oauth2/token")!)
        req.httpMethod = "POST"
        req.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(body.utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = obj["access_token"] as? String else {
            throw APIError(message: "refresh_token 换发失败")
        }
        let tt = (obj["token_type"] as? String) ?? "Bearer"
        let exp = (obj["expires_in"] as? Int) ?? 21600
        return AuthToken(accessToken: "\(tt) \(access)",
                         refreshToken: (obj["refresh_token"] as? String) ?? rt,
                         expiresAt: Date().addingTimeInterval(TimeInterval(exp)))
    }

    public func refresh(authToken: AuthToken) async throws -> AuthToken {
        // 优先标准 refresh_token 换发
        if !authToken.refreshToken.isEmpty {
            if let t = try? await refreshWithToken(authToken.refreshToken) { return t }
        }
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
            let expiresIn = (ccsp["expiresIn"] as? Int) ?? 21600
            let tt = (ccsp["tokenType"] as? String) ?? "Bearer"
            return AuthToken(accessToken: "\(tt) \(access)",
                             refreshToken: (ccsp["refreshToken"] as? String) ?? authToken.refreshToken,
                             expiresAt: Date().addingTimeInterval(TimeInterval(expiresIn)))
        } catch {
            // 回退完整登录（需有账号密码）
            return try await login()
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
        // 2) 之后的 token 获取同标准流程（UARS callback）。若验码响应含 redirectUrl 直接换，否则走完整 login
        if let redirectURL = resp["redirectUrl"] as? String {
            let (htmlData, _) = try await performRequest(url: redirectURL, headers: ["User-Agent": Self.userAgent], requestType: .login)
            let bundle = try Self.extractUARSBundle(String(data: htmlData, encoding: .utf8) ?? "")
            if let data = bundle["data"] as? [String: Any],
               let ccsp = data["ccspToken"] as? [String: Any],
               let access = ccsp["accessToken"] as? String {
                let tt = (ccsp["tokenType"] as? String) ?? "Bearer"
                let exp = (ccsp["expiresIn"] as? Int) ?? 21600
                self.currentDeviceId = try await registerDeviceWith(token: "\(tt) \(access)")
                self.currentPhoneNo = phone
                return AuthToken(accessToken: "\(tt) \(access)",
                                 refreshToken: (ccsp["refreshToken"] as? String) ?? "",
                                 expiresAt: Date().addingTimeInterval(TimeInterval(exp)))
            }
        }
        // 兜底：用手机号当 username 走密码登录（部分账号验码后直接可 signin）
        self.currentPhoneNo = phone
        return try await login()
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
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "notifications/register", method: .POST,
            headers: headers, body: payload, requestType: .login)
        if (resp["retCode"] as? String) == "F" {
            throw APIError(message: "APNs 注册失败: \(resp)")
        }
        guard let msg = resp["resMsg"] as? [String: Any], let did = msg["deviceId"] as? String else {
            throw APIError(message: "APNs 注册无 deviceId")
        }
        return did
    }

    // MARK: - 车辆列表（GET /api/v1/spa/vehicles）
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
        if list.isEmpty { self.lastRawResponse = resp; return [] }
        return list.map { e in
            let type = (e["fuelType"] as? String) ?? (e["type"] as? String) ?? ""
            let fuel: FuelType = switch type.uppercased() {
            case "EV", "ELECTRIC": .electric
            case "PHEV", "PE": .phev
            default: .gas
            }
            // CCS2 标志优先从 tmuInfo 取(权威), 兜底顶层
            let tmu = e["tmuInfo"] as? [String: Any]
            let ccs2 = (tmu?["ccuCCS2ProtocolSupport"] as? Int)
                    ?? (e["ccuCCS2ProtocolSupport"] as? Int)
                    ?? (e["ccs2ProtocolSupport"] as? Int) ?? 0
            let odo = (e["odometer"] as? [String: Any])?["value"] as? Double ?? 0
            return Vehicle(
                vin: (e["vin"] as? String) ?? "",
                regId: (e["carId"] as? String) ?? (e["vehicleId"] as? String) ?? "",
                model: (e["vehicleName"] as? String) ?? (e["carName"] as? String) ?? (e["nickname"] as? String) ?? "",
                accountId: configuration.accountId,
                fuelType: fuel,
                generation: 2,
                odometer: Distance(length: odo, units: .kilometers),
                vehicleKey: (e["vehicleKey"] as? String) ?? (e["carId"] as? String) ?? (e["vehicleId"] as? String),
                marketOptions: .kiaEurope(ccs2Supported: ccs2 != 0),
                modelYear: Int((e["modelYear"] as? String) ?? "") ?? nil)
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
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + "/api/v1/sbs-control/rdo/door/off/phone/ccsp", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["phoneNo": currentPhoneNo], requestType: .sendCommand)
        try Self.checkMsg(resp)
    }
    /// 单独解锁
    public func doorUnlock(authToken: AuthToken) async throws {
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + "/api/v1/sbs-control/rdo/door/on/phone/ccsp", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["phoneNo": currentPhoneNo], requestType: .sendCommand)
        try Self.checkMsg(resp)
    }
    /// 电动滑门 PSD 开/关（MPV/SUV）
    public func slidingDoor(open: Bool, authToken: AuthToken) async throws {
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + "/api/v1/sbs-control/rpsd/\(open ? "open" : "close")/phone/ccsp", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["phoneNo": currentPhoneNo], requestType: .sendCommand)
        try Self.checkMsg(resp)
    }
    /// 车灯开/关（CCS2 用 StringCommand，普通车无 body）
    public func light(on: Bool, vehicle: Vehicle, authToken: AuthToken) async throws {
        let ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        let url = ccs2 ? spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/control/light"
                       : spaAPIv2 + "vehicles/\(vehicle.regId)/control/light"
        let body: [String: Any] = ccs2 ? ["command": on ? "on" : "off"] : [:]
        let (_, resp, _) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, ccs2),
            body: body, requestType: .sendCommand, vin: vehicle.id)
        try Self.checkMsg(resp)
    }
    /// 闪灯鸣笛（喇叭 + 灯光同时触发，官方"寻车"功能）
    public func hornAndLight(vehicle: Vehicle, authToken: AuthToken) async throws {
        let ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        let url = ccs2 ? spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/control/hornlight"
                       : spaAPIv2 + "vehicles/\(vehicle.regId)/control/horn"
        let body: [String: Any] = ccs2 ? ["command": "on"] : [:]
        let (_, resp, _) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, ccs2),
            body: body, requestType: .sendCommand, vin: vehicle.id)
        try Self.checkMsg(resp)
    }

    /// 电动车窗 开/关
    /// 官方：CCS2 用 StringCommand{command}，普通车用 WindowControl{action}
    public func windowControl(open: Bool, vehicle: Vehicle, authToken: AuthToken) async throws {
        let ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        let url = ccs2 ? spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/control/window"
                       : spaAPIv2 + "vehicles/\(vehicle.regId)/control/window"
        let act = open ? "open" : "close"
        let body: [String: Any] = ccs2 ? ["command": act] : ["action": act]
        let (_, resp, _) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, ccs2),
            body: body, requestType: .sendCommand, vin: vehicle.id)
        try Self.checkMsg(resp)
    }

    /// 解锁后备箱
    public func trunkUnlock(vehicle: Vehicle, authToken: AuthToken) async throws {
        let ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        let url = spaAPIv2 + "vehicles/\(vehicle.regId)/control/trunk"
        let body: [String: Any] = ["action": "unlock"]
        let (_, resp, _) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, ccs2),
            body: body, requestType: .sendCommand, vin: vehicle.id)
        try Self.checkMsg(resp)
    }

    /// 双闪 开/关（含官方没有的"关"）
    public func hazard(on: Bool, vehicle: Vehicle, authToken: AuthToken) async throws {
        let ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        let url = ccs2 ? spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/control/lamp"
                       : spaAPIv2 + "vehicles/\(vehicle.regId)/control/lamp"
        let body: [String: Any] = ccs2 ? ["command": on ? "on" : "off"] : ["hazard": on ? 1 : 0]
        let (_, resp, _) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, ccs2),
            body: body, requestType: .sendCommand, vin: vehicle.id)
        try Self.checkMsg(resp)
    }
    /// 尾灯 开/关
    public func tailLamp(on: Bool, vehicle: Vehicle, authToken: AuthToken) async throws {
        let ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        let url = ccs2 ? spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/control/lamp"
                       : spaAPIv2 + "vehicles/\(vehicle.regId)/control/lamp"
        let body: [String: Any] = ccs2 ? ["command": on ? "on" : "off"] : ["tailLamp": on ? 1 : 0]
        let (_, resp, _) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, ccs2),
            body: body, requestType: .sendCommand, vin: vehicle.id)
        try Self.checkMsg(resp)
    }
    /// 宠物模式（官方 UI 无入口，独有能力）
    public func petCare(on: Bool, hvacTemp: String = "", tempUnit: String = "C", vehicle: Vehicle, authToken: AuthToken) async throws {
        let url = spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/control/petcare"
        let body: [String: Any] = ["hvacTemp": hvacTemp, "tempUnit": tempUnit]
        let (_, resp, _) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, true),
            body: body, requestType: .sendCommand, vin: vehicle.id)
        try Self.checkMsg(resp)
    }
    /// 充电电流设置（CCS2）
    public func setChargingCurrent(_ current: Int, vehicle: Vehicle, authToken: AuthToken) async throws {
        let url = spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/charge/chargingcurrent"
        let (_, resp, _) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, true),
            body: ["chargingCurrent": current], requestType: .sendCommand, vin: vehicle.id)
        try Self.checkMsg(resp)
    }
    /// 目标电量设置：levels = [(plugType, targetSOClevel)]（plugType 0=AC/1=DC）
    public func setTargetSOC(levels: [(plugType: Int, targetSOClevel: Int)], vehicle: Vehicle, authToken: AuthToken) async throws {
        let url = spaAPIv2 + "vehicles/\(vehicle.regId)/charge/target"
        let list = levels.map { ["plugType": $0.plugType, "targetSOClevel": $0.targetSOClevel] as [String: Any] }
        let (_, resp, _) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(authToken, true),
            body: ["targetSOClist": list], requestType: .sendCommand, vin: vehicle.id)
        try Self.checkMsg(resp)
    }
    /// 代客模式
    public func valetMode(_ action: String, vehicle: Vehicle, authToken: AuthToken) async throws {
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPIv2 + "vehicles/\(vehicle.regId)/control/valet", method: .POST,
            headers: try await controlHeaders(authToken, vehicle.marketOptions?.ccs2Supported ?? false),
            body: ["action": action], requestType: .sendCommand, vin: vehicle.id)
        try Self.checkMsg(resp)
    }

    // MARK: - 数据类暗桩（官方藏得深的数据页）
    /// 车辆档案（VIN 等）
    public func fetchVehicleProfile(vehicle: Vehicle, authToken: AuthToken) async throws -> [String: Any] {
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/profile",
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            requestType: .fetchVehicles, vin: vehicle.id)
        return resp
    }
    /// 驾驶汇总
    public func fetchTripSummary(vehicle: Vehicle, from: String, to: String, authToken: AuthToken) async throws -> [String: Any] {
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/tripinfo", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["startDate": from, "endDate": to], requestType: .fetchEVTripSummary, vin: vehicle.id)
        return resp
    }
    /// 驾驶明细
    public func fetchTripDetail(vehicle: Vehicle, date: String, authToken: AuthToken) async throws -> [String: Any] {
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/tripinfo/detail", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["date": date], requestType: .fetchEVTripInfo, vin: vehicle.id)
        return resp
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
        guard let (_, resp, _) = try? await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/monthlyreport/v2", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["setRptMonth": month], requestType: .fetchEVTripSummary, vin: vehicle.vin)
        else { return nil }
        guard let resMsg = resp["resMsg"] as? [String: Any] else { return nil }
        return (resMsg["monthlyReport"] as? [String: Any]) ?? resMsg
    }

    /// 行程汇总 POST /api/v1/spa/vehicles/{uuid}/tripinfo
    /// periodType: 0=按月(month=yyyyMM), 1=按日(day=yyyyMMdd)
    public func fetchChinaTripsRaw(for vehicle: Vehicle, authToken: AuthToken,
                                   periodType: Int, month: String, day: String,
                                   latest: Int = 10) async throws -> [String: Any] {
        let body: [String: Any] = [
            "tripPeriodType": periodType,
            "setTripMonth": periodType == 0 ? month : "",
            "setTripDay": periodType == 1 ? day : "",
            "setTripLatest": latest,
        ]
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/tripinfo", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: body, requestType: .fetchEVTripSummary, vin: vehicle.vin)
        return (resp["resMsg"] as? [String: Any]) ?? resp
    }

    /// 读取推送/提醒设置 GET /api/v1/spa/devices/{deviceId}/setting/noti
    public func fetchPushNotificationSettings(authToken: AuthToken) async throws -> [String: Any] {
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "devices/\(currentDeviceId)/setting/noti",
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            requestType: .fetchVehicleStatus)
        return (resp["resMsg"] as? [String: Any]) ?? resp
    }

    /// 保存推送/提醒设置 POST /api/v1/spa/devices/{deviceId}/setting/noti
    public func savePushNotificationSettings(_ settings: [String: Any], authToken: AuthToken) async throws {
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "devices/\(currentDeviceId)/setting/noti", method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: settings, requestType: .sendCommand)
        if (resp["retCode"] as? String) == "F" {
            throw APIError(message: "保存提醒设置失败: \(resp)")
        }
    }

    /// 编码空调温度 → 官方十六进制（摄氏：(t-16)*2；华氏：t-59），格式 "%02XH"
    static func encodeAirTemp(_ celsius: Double) -> String {
        let v = Int(((celsius - 16.0) * 2.0).rounded())
        return String(format: "%02XH", max(2, min(32, v)))
    }

    /// 读取预约启动 GET /api/v1/spa/vehicles/{uuid}/reservation/engine
    public func fetchEngineReservation(for vehicle: Vehicle, authToken: AuthToken) async throws -> [String: Any]? {
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/reservation/engine",
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            requestType: .fetchVehicleStatus, vin: vehicle.vin)
        guard let resMsg = resp["resMsg"] as? [String: Any] else { return nil }
        if (resMsg["retCode"] as? String) == "00" { return nil }   // No Data Found
        return resMsg
    }

    /// 设置预约启动 POST /api/v1/spa/vehicles/{uuid}/reservation/engine
    public func setEngineReservation(
        for vehicle: Vehicle, authToken: AuthToken,
        date: Date, temperatureCelsius: Double, durationMinutes: Int, defrost: Bool
    ) async throws {
        let df = DateFormatter(); df.dateFormat = "yyyyMMdd"; df.timeZone = TimeZone(identifier: "Asia/Shanghai")
        let tf = DateFormatter(); tf.dateFormat = "HHmm"; tf.timeZone = TimeZone(identifier: "Asia/Shanghai")
        let body: [String: Any] = [
            "airCtrl": 1,
            "airPurifierControl": 0,
            "airTemp": ["value": Self.encodeAirTemp(temperatureCelsius), "unit": 0, "hvacTempType": 0],
            "defrost": defrost ? "1" : "0",
            "heating1": 0,
            "igniOnDuration": max(1, durationMinutes / 10),
            "ims": 0,
            "prctIgniTime": ["reserveTime": tf.string(from: date), "startDate": df.string(from: date)],
            "seatHeaterVentInfo": ["drvSeatHeatState": 0, "astSeatHeatState": 0, "rlSeatHeatState": 0, "rrSeatHeatState": 0],
            "sideRearMirrorHeating": 0,
            "strgWhlHeating": 0,
        ]
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/reservation/engine", method: .POST,
            // 实测：/reservation/engine 是 v1 接口，必须用 accessToken；
            // 传 controlToken 会被网关拒绝（403 key not authorized: no matching policy）
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: body, requestType: .sendCommand, vin: vehicle.vin)
        if (resp["retCode"] as? String) == "F" {
            throw APIError(message: "预约启动失败: \(resp)")
        }
    }

    /// 取消预约 DELETE /api/v1/spa/vehicles/{uuid}/reservation/engine
    public func cancelEngineReservation(for vehicle: Vehicle, authToken: AuthToken) async throws {
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/reservation/engine", method: .DELETE,
            // 同上：v1 预约接口用 accessToken
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            requestType: .sendCommand, vin: vehicle.vin)
        if (resp["retCode"] as? String) == "F" {
            throw APIError(message: "取消预约失败: \(resp)")
        }
    }

    /// 原始状态（供 Auto Care 等读取 DTC 等未建模字段）
    public func fetchRawVehicleStatus(for vehicle: Vehicle, authToken: AuthToken) async throws -> [String: Any] {
        // v2 优先：只有 v2 才返回 dtcAutocare / windowOpen 等字段
        // v2 优先：只有 v2 才返回 dtcAutocare / windowOpen 等字段。
        // controlToken 冷启动可能瞬时失败（PIN 换 token 的瞬时 5xx），失败后清缓存重试一次，
        // 避免诊断页因一次性失败而降级到 v1（v1 无 DTC → 页面显示"暂无诊断"）。
        if !configuration.pin.isEmpty {
            for attempt in 0..<2 {
                if attempt == 1 { cachedControlToken = nil }   // 强制重新换 controlToken
                guard let h = try? await v2ControlHeaders(authToken),
                      let (_, v2resp, _) = try? await performJSONRequest(
                        url: "https://\(Self.baseDomain)/api/v2/spa/vehicles/\(vehicle.regId)/status",
                        headers: h, requestType: .fetchVehicleStatus, vin: vehicle.vin)
                else { continue }
                let m = (v2resp["resMsg"] as? [String: Any]) ?? v2resp
                let payload = (m["status"] as? [String: Any]) ?? m
                if payload["dtcAutocare"] != nil { return payload }
            }
        }
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/status/latest",
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            requestType: .fetchVehicleStatus, vin: vehicle.vin)
        let resMsg = (resp["resMsg"] as? [String: Any]) ?? resp
        return (resMsg["status"] as? [String: Any]) ?? resMsg
    }

    /// 车辆位置（独立接口）：GET /api/v1/spa/vehicles/{vehicleId}/location
    public func fetchLocation(for vehicle: Vehicle, authToken: AuthToken) async throws -> VehicleStatus.Location {
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "vehicles/\(vehicle.regId)/location",
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            requestType: .fetchVehicleStatus, vin: vehicle.vin)
        guard let resMsg = resp["resMsg"] as? [String: Any] else {
            throw APIError(message: "location 响应无 resMsg")
        }
        let locData = (resMsg["gpsDetail"] as? [String: Any]) ?? resMsg
        guard let coord = locData["coord"] as? [String: Any] else {
            throw APIError(message: "location 响应无 coord: \(resp)")
        }
        let lat = (coord["lat"] as? Double) ?? (coord["lat"] as? NSNumber)?.doubleValue ?? 0
        let lon = (coord["lon"] as? Double) ?? (coord["lon"] as? NSNumber)?.doubleValue ?? 0
        return VehicleStatus.Location(latitude: lat, longitude: lon)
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
    public func fetchWeather(callType: String = "", cityId: Int = 0, lat: Double = 0, lon: Double = 0,
                             ccs2: Bool = false, authToken: AuthToken) async throws -> [String: Any] {
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + (ccs2 ? "/api/v1/ispa2/app/weather" : "/api/v1/ispa/app/weather"), method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["callType": callType, "cityId": cityId, "lat": lat, "lon": lon], requestType: .fetchVehicles)
        return resp
    }
    /// 服务授权 POST /api/v1/ispa/app/getSvcAuthInfo
    public func fetchSvcAuthInfo(ccs2: Bool = false, authToken: AuthToken) async throws -> [String: Any] {
        let (_, resp, _) = try await performJSONRequest(
            url: baseURL + (ccs2 ? "/api/v1/ispa2/app/getSvcAuthInfo" : "/api/v1/ispa/app/getSvcAuthInfo"), method: .POST,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: [:], requestType: .fetchVehicles)
        return resp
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
        // 若尚未注册设备（重启后 deviceId 可能为空），先注册，否则服务端返回 4002
        if currentDeviceId.isEmpty {
            currentDeviceId = try await registerDeviceWith(token: authToken.accessToken)
        }
        // 优先 v2 实时状态（doorLock/空调/续航为车辆当前值，不是缓存）
        if let v2 = await fetchStatusV2(vehicle, authToken) { return v2 }
        let path = "vehicles/\(vehicle.regId)/status/latest"
        var resp: [String: Any]
        do {
            (_, resp, _) = try await performJSONRequest(
                url: spaAPI + path,
                headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
                requestType: .fetchVehicleStatus, vin: vehicle.vin)
        } catch let e as APIError where e.errorType == .invalidCredentials {
            // 4010：token 失效 → refresh 后重试一次
            let fresh = try await refresh(authToken: authToken)
            (_, resp, _) = try await performJSONRequest(
                url: spaAPI + path,
                headers: businessHeaders(deviceId: currentDeviceId, token: fresh.accessToken),
                requestType: .fetchVehicleStatus, vin: vehicle.vin)
        }
        guard let resMsg = resp["resMsg"] as? [String: Any] else {
            throw APIError(message: "status 响应无 resMsg: \(resp)")
        }
        // 中国区响应形如 resMsg{ result:1, status:{...} }，需解包 status
        let payload = (resMsg["status"] as? [String: Any]) ?? resMsg
        var status = try Self.parseVehicleStatus(payload, vin: vehicle.vin)
        // 位置不在 status 里：优先 v2 实时位置，回退 v1
        if let loc = await fetchLocationV2(vehicle, authToken) {
            status.location = loc
        } else if let loc = try? await fetchLocation(for: vehicle, authToken: authToken) {
            status.location = loc
        }
        return status
    }

    // MARK: - 远程命令
    public func sendCommand(for vehicle: Vehicle, command: VehicleCommand, authToken: AuthToken) async throws {
        let msgId: String
        switch command {
        case .lock:      msgId = try await doorCommand("close", vehicle: vehicle, token: authToken)
        case .unlock:    msgId = try await doorCommand("open",  vehicle: vehicle, token: authToken)
        case .startClimate(let opts): msgId = try await engineCommand(start: true, opts: opts, vehicle: vehicle, token: authToken)
        case .stopClimate:            msgId = try await engineCommand(start: false, opts: nil, vehicle: vehicle, token: authToken)
        case .startCharge: msgId = try await chargeCommand(start: true, vehicle: vehicle, token: authToken)
        case .stopCharge:  msgId = try await chargeCommand(start: false, vehicle: vehicle, token: authToken)
        case .hornAndLights:
            try await hornAndLight(vehicle: vehicle, authToken: authToken)
            msgId = "horn"
        case .flashLights:
            // 闪灯 = 双闪（hazard）短暂开启；官方没有独立"闪灯"命令，
            // 这里用 lamp 的 hazard 通道，与 APK 的 lamp 端点一致。
            try await hazard(on: true, vehicle: vehicle, authToken: authToken)
            msgId = "lamp"
        case .openWindows:
            try await windowControl(open: true, vehicle: vehicle, authToken: authToken)
            msgId = "window-open"
        case .closeWindows:
            try await windowControl(open: false, vehicle: vehicle, authToken: authToken)
            msgId = "window-close"
        case .unlockTrunk:
            try await trunkUnlock(vehicle: vehicle, authToken: authToken)
            msgId = "trunk"
        default:
            throw APIError(message: "中国区暂未实现该命令: \(command)")
        }
        // 异步确认执行结果（不阻塞 UI）；调用方也可自行 pollActionStatus。
        // 结果必须落日志，避免"命令发出去了但没人知道结局"。
        Task {
            do {
                let st = try await waitForCommand(msgId: msgId, vehicle: vehicle, authToken: authToken)
                NSLog("%@", "[KiaChina] command \(command) msgId=\(msgId) result=\(st.rawValue)")
            } catch {
                NSLog("%@", "[KiaChina] command \(command) msgId=\(msgId) poll failed: \(error.localizedDescription)")
            }
        }
    }

    public enum ActionStatus: String, Sendable { case pending = "PENDING", success = "SUCCESS", fail = "FAIL", timeout = "TIMEOUT" }

    /// 轮询 /notifications/{id}/records 直到命令有终态或超时
    public func waitForCommand(msgId: String, vehicle: Vehicle, authToken: AuthToken,
                               timeoutSeconds: Int = 120) async throws -> ActionStatus {
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        while Date() < deadline {
            let st = try await pollActionStatus(msgId: msgId, vehicle: vehicle, authToken: authToken)
            if st != .pending { return st }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
        return .timeout
    }

    public func pollActionStatus(msgId: String, vehicle: Vehicle, authToken: AuthToken) async throws -> ActionStatus {
        let (_, resp, _) = try await performJSONRequest(
            url: spaAPI + "notifications/\(vehicle.id)/records",
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            requestType: .sendCommand, vin: vehicle.id)
        guard let list = resp["resMsg"] as? [[String: Any]] else { return .pending }
        for rec in list where (rec["recordId"] as? String) == msgId {
            switch (rec["result"] as? String)?.lowercased() {
            case "success": return .success
            case "fail", "failure", "error": return .fail
            default: return .pending
            }
        }
        return .pending
    }

    // PIN -> controlToken（PUT /api/v1/user/pin {deviceId,pin}）
    private func controlToken(authToken: AuthToken) async throws -> String {
        if let cached = cachedControlToken, cached.expiry > Date() { return cached.token }

        // 单飞：status / location / rawStatus 等请求并发触发时，只做一次 PIN 交换
        let inflight = Self.withPendingLock { Self.pendingControlToken }
        if let inflight { return try await inflight.value }

        let task = Task<String, Error> { try await self.exchangeControlToken(authToken: authToken) }
        Self.withPendingLock { Self.pendingControlToken = task }
        defer { Self.withPendingLock { Self.pendingControlToken = nil } }
        return try await task.value
    }

    private func exchangeControlToken(authToken: AuthToken) async throws -> String {
        if let cached = cachedControlToken, cached.expiry > Date() { return cached.token }
        let pin = configuration.pin
        guard !pin.isEmpty else { throw APIError(message: "远程控制需要 PIN") }
        let (_, resp, _) = try await performJSONRequest(
            url: userAPI + "pin", method: .PUT,
            headers: businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken),
            body: ["deviceId": currentDeviceId, "pin": pin], requestType: .sendCommand)
        guard let data = resp["resMsg"] as? [String: Any] ?? resp as [String: Any]?,
              let raw = (data["controlToken"] as? String) else {
            throw APIError(message: "PIN 换 controlToken 失败: \(resp)")
        }
        // 官方要求带 Bearer 前缀（bluelinky PR#243: 'Bearer ' + controlToken）
        let token = raw.hasPrefix("Bearer ") ? raw : "Bearer " + raw
        // 实测 expiresTime 是「相对秒」（例：600），不是 epoch 毫秒。
        // 之前按 epoch 处理会导致缓存永远过期 → 每次请求都重新换 PIN（触发限流/5001）。
        let ttl: TimeInterval = (data["expiresTime"] as? Double).map { $0 > 100_000 ? $0 / 1000 : $0 } ?? 600
        let expires = Date().addingTimeInterval(max(30, ttl - 30))   // 提前 30s 续期
        cachedControlToken = (token, expires)
        return token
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
        h["offset"] = String(TimeZone.current.secondsFromGMT() / 3600)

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
                "savedTime": ["offset": TimeZone.current.secondsFromGMT() / 3600,
                              "utc": fmt.string(from: Date())],
                "setupFile": b64,
            ]]
        ]
        guard let (_, resp, _) = try? await performJSONRequest(
            url: baseURL + "/api/v1/cpw/vehicles/\(vehicleId)/profile",
            method: .POST, headers: h, body: body,
            requestType: .sendCommand, vin: vehicleId)
        else { return (false, "请求失败（网络或登录会话异常）") }

        let ok = (resp["resultType"] as? String) == "S"
        let code = (resp["resultCode"] as? String) ?? "-"
        let desc = (resp["resultDescription"] as? String) ?? ""
        return (ok, ok ? "已下发到车机，待车辆应用后生效" : "写入失败 \(code) \(desc)")
    }

    /// 读取车辆已保存的用户设定（CPW profile → setupFile base64 → JSON）
    /// 返回原始键值对；键名与取值语义见 APK UserProfileActivity。
    public func fetchCPWSetup(vehicleId: String, authToken: AuthToken) async -> [String: Any]? {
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
        return obj
    }

    /// CPW（用户设定 H5）预检：确认 token 能被 CPW 后端接受。
    /// H5 首屏会立刻请求 /api/v1/cpw/vehicles/{id}/profile，若 token 失效会 5003/4011 → 页面白屏。
    public func cpwPreflight(vehicleId: String, authToken: AuthToken) async -> Bool {
        var h = businessHeaders(deviceId: currentDeviceId, token: authToken.accessToken)
        h["ccsp-requester"] = "ccsp.cpw.web"
        h["offset"] = String(TimeZone.current.secondsFromGMT() / 3600)
        guard let (_, resp, _) = try? await performJSONRequest(
            url: baseURL + "/api/v1/cpw/vehicles/\(vehicleId)/profile?profileCategory=00,10,20",
            headers: h, requestType: .fetchVehicleStatus, vin: vehicleId)
        else { return false }
        return (resp["resultType"] as? String) == "S" || (resp["resultCode"] as? String) == "0000"
    }

    /// v2 实时状态（需要 PIN→controlToken）；失败返回 nil 以便回退 v1 缓存
    private func fetchStatusV2(_ vehicle: Vehicle, _ authToken: AuthToken) async -> VehicleStatus? {
        guard !configuration.pin.isEmpty else { return nil }
        guard let h = try? await v2ControlHeaders(authToken) else { return nil }
        guard let (_, resp, _) = try? await performJSONRequest(
            url: "https://\(Self.baseDomain)/api/v2/spa/vehicles/\(vehicle.regId)/status",
            headers: h, requestType: .fetchVehicleStatus, vin: vehicle.vin) else { return nil }
        guard let resMsg = resp["resMsg"] as? [String: Any] else { return nil }
        let payload = (resMsg["status"] as? [String: Any]) ?? resMsg
        guard var status = try? Self.parseVehicleStatus(payload, vin: vehicle.vin) else { return nil }
        // v2 状态成功后也要回填位置（否则提前 return 会导致收不到位置）
        if let loc = await fetchLocationV2(vehicle, authToken) {
            status.location = loc
        } else if let loc = try? await fetchLocation(for: vehicle, authToken: authToken) {
            status.location = loc
        }
        return status
    }

    /// v2 实时位置（需要 controlToken）
    private func fetchLocationV2(_ vehicle: Vehicle, _ authToken: AuthToken) async -> VehicleStatus.Location? {
        guard !configuration.pin.isEmpty else { return nil }
        guard let h = try? await v2ControlHeaders(authToken) else { return nil }
        guard let (_, resp, _) = try? await performJSONRequest(
            url: "https://\(Self.baseDomain)/api/v2/spa/vehicles/\(vehicle.regId)/location",
            headers: h, requestType: .fetchVehicleStatus, vin: vehicle.vin) else { return nil }
        guard let resMsg = resp["resMsg"] as? [String: Any],
              let coord = resMsg["coord"] as? [String: Any] else {
            NSLog("%@", "[KiaLoc] v2 no coord: \(resp)")
            return nil
        }
        let lat = (coord["lat"] as? Double) ?? (coord["lat"] as? NSNumber)?.doubleValue ?? 0
        let lon = (coord["lon"] as? Double) ?? (coord["lon"] as? NSNumber)?.doubleValue ?? 0
        NSLog("%@", "[KiaLoc] v2 coord=\(coord) -> \(lat),\(lon)")
        return VehicleStatus.Location(latitude: lat, longitude: lon)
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

    private func controlHeaders(_ authToken: AuthToken, _ ccs2: Bool) async throws -> [String: String] {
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
        let (_, resp, _) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(token, ccs2), body: body,
            requestType: .sendCommand, vin: vehicle.id)
        return try Self.checkMsg(resp)
    }

    private func engineCommand(start: Bool, opts: ClimateOptions?, vehicle: Vehicle, token: AuthToken) async throws -> String {
        let ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        let o = opts ?? ClimateOptions()
        let tempC = o.temperature.value > 0 ? o.temperature.value : 21.0
        let body: [String: Any]
        let url: String
        if ccs2 {
            // EngineStartCCS2 / StringCommand(stop)
            url = spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/control/engine"
            if start {
                body = [
                    "airPurifierControl": 0,
                    "command": "start",
                    "drvSeatLoc": "L",
                    "heating1": 0,
                    "hvacCtrl": 1,
                    "hvacTemp": String(Int(tempC)),
                    "hvacTempType": 1,
                    "ignitionDuration": o.duration,
                    "ims": 0,
                    "seatClimateInfo": ["drvSeatClimateState": o.frontLeftVentilation == true ? 2 : (o.frontLeftSeat),
                                        "psgSeatClimateState": o.frontRightVentilation == true ? 2 : (o.frontRightSeat),
                                        "rlSeatClimateState": o.rearLeftSeat, "rrSeatClimateState": o.rearRightSeat],
                    "sideRearMirrorHeating": 0,
                    "strgWhlHeating": o.steeringWheel,
                    "tempUnit": "C",
                    "windshieldFrontDefogState": o.defrost,
                    "windshieldFrontHeatState": 0]
            } else {
                body = ["command": "stop"]
            }
        } else {
            // 普通: EngineStart{action,hvacType,options,tempCode,unit} / EngineStop{action}
            url = spaAPIv2 + "vehicles/\(vehicle.regId)/control/engine"
            if start {
                body = [
                    "action": "start",
                    "hvacType": 1,
                    "options": [
                        "airCtrl": o.climate ? 1 : 0,
                        "airPurifierControl": 0,
                        "defrost": o.defrost,
                        "heating1": 0,
                        "igniOnDuration": o.duration,
                        "ims": 0,
                        "seatHeaterVentInfo": ["drvSeatHeatState": o.frontLeftSeat,
                                               "astSeatHeatState": o.frontRightSeat,
                                               "rlSeatHeatState": o.rearLeftSeat,
                                               "rrSeatHeatState": o.rearRightSeat]
                    ],
                    "tempCode": Self.cnTempCode(tempC),
                    "unit": "C"]
            } else {
                body = ["action": "stop"]
            }
        }
        let (_, resp, _) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(token, ccs2), body: body,
            requestType: .sendCommand, vin: vehicle.id)
        return try Self.checkMsg(resp)
    }

    private func chargeCommand(start: Bool, vehicle: Vehicle, token: AuthToken) async throws -> String {
        // 普通: ImmediateCharge{action}; CCS2: ImmediateChargeCCS2{command,chargeRatio}
        let ccs2 = vehicle.marketOptions?.ccs2Supported ?? false
        let url = ccs2 ? spaAPIv2 + "vehicles/\(vehicle.regId)/ccs2/control/charge"
                       : spaAPIv2 + "vehicles/\(vehicle.regId)/control/charge"
        let body: [String: Any] = ccs2
            ? ["command": start ? "start" : "stop", "chargeRatio": 100]
            : ["action": start ? "start" : "stop", "deviceId": currentDeviceId]
        let (_, resp, _) = try await performJSONRequest(
            url: url, method: .POST, headers: try await controlHeaders(token, ccs2),
            body: body, requestType: .sendCommand, vin: vehicle.id)
        return try Self.checkMsg(resp)
    }

    // MARK: - 解析状态（字段对应 VehicleStatusG2: doorLock/doorOpen/engine/airTemp/defrost/odometer/fuelLevel/evStatus）
    /// 解码官方 airTemp 十六进制值（如 "FEH"）：
    /// 取前两位 hex；0/1/255=无值；<=2 或 >=32 视为无效；摄氏=hex*0.5+16，华氏=hex+59
    static func decodeAirTemp(_ raw: String?, unit: Int) -> Double? {
        guard let raw = raw, raw.count >= 2 else { return nil }
        let hex = String(raw.prefix(2))
        guard let v = Int(hex, radix: 16) else { return nil }
        if v == 0 || v == 1 || v == 255 { return nil }
        if v <= 2 || v >= 32 { return nil }
        return unit == 0 ? Double(v) * 0.5 + 16.0 : Double(v) + 59.0
    }

    static func parseVehicleStatus(_ r: [String: Any], vin: String) throws -> VehicleStatus {
        func intVal(_ v: Any?) -> Int? { (v as? Int) ?? (v as? NSNumber)?.intValue ?? Int(v as? String ?? "") }
        func dblVal(_ v: Any?) -> Double? { (v as? Double) ?? (v as? NSNumber)?.doubleValue ?? Double(v as? String ?? "") }
        func boolVal(_ v: Any?) -> Bool? { (v as? Bool) ?? ((v as? Int).map { $0 != 0 }) }
        func dict(_ k: String) -> [String: Any]? { r[k] as? [String: Any] }

        let locked = boolVal(r["doorLock"])
        let engineOn = boolVal(r["engine"])
        let defrost = boolVal(r["defrost"]) ?? false
        let acc = boolVal(r["acc"])

        // 门开
        var door: VehicleStatus.DoorStatus? = nil
        if let d = dict("doorOpen") {
            door = VehicleStatus.DoorStatus(
                frontLeft: (intVal(d["frontLeft"]) ?? 0) != 0,
                frontRight: (intVal(d["frontRight"]) ?? 0) != 0,
                backLeft: (intVal(d["backLeft"]) ?? 0) != 0,
                backRight: (intVal(d["backRight"]) ?? 0) != 0)
        }
        // 空调 (airTemp{value,unit,hvacTempType})
        let air = dict("airTemp")
        let rawTemp = (air?["value"] as? String) ?? (air?["value"] as? NSNumber)?.stringValue
        let decodedTemp = Self.decodeAirTemp(rawTemp, unit: intVal(air?["unit"]) ?? 0)
        let tempVal = decodedTemp.map { String(format: "%.1f", $0) } ?? "0"
        // 温度无效（如 FE=254）时视为空调未运行，避免显示错误温度
        let airCtrlOn = (boolVal(r["airCtrlOn"]) ?? false) && (decodedTemp != nil)
        let climate = VehicleStatus.ClimateStatus(
            defrostOn: defrost,
            airControlOn: airCtrlOn,
            steeringWheelHeatingOn: (intVal(r["steerWheelHeat"]) ?? 0) != 0,
            temperature: Temperature(units: (intVal(air?["unit"]) ?? 0), value: tempVal))
        // 里程
        let odo = dblVal(dict("odometer")?["value"])
        // 油量 + 续航(dte)
        let fuelLevel = intVal(r["fuelLevel"])
        let dte = dblVal(dict("dte")?["value"])
        let gasRange = fuelLevel.map {
            VehicleStatus.FuelRange(range: Distance(length: dte ?? 0, units: .kilometers), percentage: Double($0))
        }
        // EV (batteryStatus%, batteryCharge, batteryPlugin, remainTime)
        let ev: VehicleStatus.EVStatus? = dict("evStatus").map { e in
            let batt = intVal(e["batteryStatus"]) ?? 0
            let charging = boolVal(e["batteryCharge"]) ?? false
            let plugin = intVal(e["batteryPlugin"]) ?? 0
            let plug: VehicleStatus.PlugType = plugin == 1 ? .dcCharger : (plugin >= 2 ? .acCharger : .unplugged)
            let rtMin = intVal(dict("remainTime")?["value"])
            let evR = (e["drvDistance"] as? [[String: Any]])?.first
            let evRangeVal = dblVal((evR?["rangeByFuel"] as? [String: Any])?["evModeRange"].flatMap { ($0 as? [String: Any])?["value"] })
            return VehicleStatus.EVStatus(
                charging: charging, chargeSpeed: 0,
                evRange: VehicleStatus.FuelRange(range: Distance(length: evRangeVal ?? 0, units: .kilometers), percentage: Double(batt)),
                plugType: plug,
                chargeTime: .seconds(Double((rtMin ?? 0) * 60)))
        }
        // 位置 GPSDetailG2.coord{lat,lon}
        var loc = VehicleStatus.Location(latitude: 0, longitude: 0)
        if let c = dict("gps")?["coord"] as? [String: Any] {
            loc = .init(latitude: dblVal(c["lat"]) ?? 0, longitude: dblVal(c["lon"]) ?? 0)
        }
        // 胎压警告 (tirePressureLamp any != 0)
        var tireWarn: VehicleStatus.TirePressureWarning? = nil
        if let tp = dict("tirePressureLamp") {
            tireWarn = VehicleStatus.TirePressureWarning(
                frontLeft: (intVal(tp["tirePressureLampFL"]) ?? 0) != 0,
                frontRight: (intVal(tp["tirePressureLampFR"]) ?? 0) != 0,
                rearLeft: (intVal(tp["tirePressureLampRL"]) ?? 0) != 0,
                rearRight: (intVal(tp["tirePressureLampRR"]) ?? 0) != 0,
                all: (intVal(tp["tirePressureLampAll"]) ?? 0) != 0)
        }
        // 电池12V (battery.batSoc 不是12V; batSignalReferenceValue->batAlert/warning)
        let batSoc = intVal(dict("battery")?["batSoc"])

        return VehicleStatus(
            vin: vin,
            gasRange: gasRange,
            evStatus: ev,
            location: loc,
            lockStatus: .init(locked: locked),
            climateStatus: climate,
            odometer: odo.map { Distance(length: $0, units: .kilometers) },
            battery12V: batSoc,
            doorOpen: door,
            trunkOpen: boolVal(r["trunkOpen"]),
            hoodOpen: boolVal(r["hoodOpen"]),
            tirePressureWarning: tireWarn,
            engineOn: engineOn,
            accessoryOn: acc)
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
        if let ec = errCode, ec != "S" && ec != "0" {
            throw APIError(message: Self.humanError(ec, resp), errorType: Self.errorType(for: ec))
        }
        return (resp["msgId"] as? String) ?? ""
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
    private func businessHeaders(deviceId: String?, token: String?) -> [String: String] {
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
