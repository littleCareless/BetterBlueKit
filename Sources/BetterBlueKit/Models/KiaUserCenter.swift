import Foundation

/// User profile returned by `GET /api/v1/user/profile` (or UARS login profile).
public struct KiaUserProfile: Codable, Sendable, Equatable {
    public let userId: String?
    public let name: String?
    public let nickName: String?
    public let phone: String?
    public let email: String?
    public let birthdate: String?
    public let country: String?
    public let language: String?
    public let signUpDate: String?
    public let avatarSource: String?

    public init(
        userId: String? = nil,
        name: String? = nil,
        nickName: String? = nil,
        phone: String? = nil,
        email: String? = nil,
        birthdate: String? = nil,
        country: String? = nil, language: String? = nil, signUpDate: String? = nil
    ) {
        self.userId = userId
        self.name = name
        self.nickName = nickName
        self.phone = phone
        self.email = email
        self.country = country
        self.language = language
        self.signUpDate = signUpDate
        self.avatarSource = nil
        self.birthdate = birthdate
    }

    /// Parses either a top-level dictionary or a `{ "resMsg": { ... } }` / `{ "data": { ... } }` wrapper.
    public init?(response: [String: Any]) {
        let root: [String: Any]
        if let entity = response["responseEntity"] as? [String: Any] {
            root = entity
        } else if let resMsg = response["resMsg"] as? [String: Any] {
            root = resMsg
        } else if let data = response["data"] as? [String: Any] {
            root = data
        } else {
            root = response
        }

        func firstString(_ keys: [String]) -> String? {
            for key in keys {
                if let value = root[key] as? String {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
            }
            return nil
        }

        let userId = firstString(["userId", "userID", "loginId", "id", "email"])
        let name = firstString(["name", "userName", "realName"])
        let nickName = firstString(["nickName", "nickname"])
        let phone = firstString(["phone", "mobileNum", "phoneNumber", "mobile"])
        let email = firstString(["email", "mail"])
        let birthdate = firstString(["birthdate", "birthDate", "birthday"])

        country = firstString(["country"])
        language = firstString(["lang"])
        signUpDate = firstString(["signUpDate"])
        avatarSource = firstString(["avatarUrl", "avatar", "headImgUrl", "headImg", "profileImageUrl",
                                    "profileImage", "profilePicture", "picture", "photoUrl"])
        guard avatarSource != nil || userId != nil || name != nil || nickName != nil || phone != nil || email != nil else {
            return nil
        }

        self.userId = userId
        self.name = name
        self.nickName = nickName
        self.phone = phone
        self.email = email
        self.birthdate = birthdate
    }

    public var displayName: String? {
        if let nickName, !nickName.isEmpty { return nickName }
        if let name, !name.isEmpty { return name }
        return nil
    }
}

/// Read-only WeChat binding status from `POST /join/common/getWechatBindStatus.do`.
public struct KiaWechatBindStatus: Sendable, Equatable {
    public let isBound: Bool
    public let nickName: String?
    public let openId: String?
    public let rawCode: String?
    public let rawMessage: String?

    public init(
        isBound: Bool,
        nickName: String? = nil,
        openId: String? = nil,
        rawCode: String? = nil,
        rawMessage: String? = nil
    ) {
        self.isBound = isBound
        self.nickName = nickName
        self.openId = openId
        self.rawCode = rawCode
        self.rawMessage = rawMessage
    }

    public init(response: [String: Any]) {
        let data = (response["data"] as? [String: Any]) ?? response
        let rawCode = (response["code"] as? String)
            ?? (response["resultCode"] as? String)
            ?? (response["retCode"] as? String)
        let rawMessage = (response["msg"] as? String)
            ?? (response["message"] as? String)
            ?? (response["resultMsg"] as? String)

        let nickName = (data["nickName"] as? String)
            ?? (data["nickname"] as? String)
            ?? (data["wechatName"] as? String)
        let openId = (data["openId"] as? String)
            ?? (data["openid"] as? String)
            ?? (data["unionId"] as? String)

        let boundFlag: Bool
        if let boolVal = data["bind"] as? Bool {
            boundFlag = boolVal
        } else if let boolVal = data["isBind"] as? Bool {
            boundFlag = boolVal
        } else if let boolVal = data["bound"] as? Bool {
            boundFlag = boolVal
        } else if let strVal = (data["bind"] as? String ?? data["bindStatus"] as? String ?? data["status"] as? String)?.uppercased() {
            boundFlag = ["Y", "1", "TRUE", "BOUND", "BIND"].contains(strVal)
        } else if let intVal = (data["bind"] as? Int ?? data["bindStatus"] as? Int) {
            boundFlag = intVal == 1
        } else {
            boundFlag = (openId?.isEmpty == false) || (nickName?.isEmpty == false)
        }

        self.isBound = boundFlag
        self.nickName = nickName?.isEmpty == true ? nil : nickName
        self.openId = openId?.isEmpty == true ? nil : openId
        self.rawCode = rawCode
        self.rawMessage = rawMessage
    }
}

/// Errors specific to user-center operations that may require further capture verification.
public enum KiaUserCenterError: LocalizedError, Equatable, Sendable {
    case authenticationRequired(String)
    case invalidImageData
    case endpointUnavailable(String)
    case serverError(Int, String?)

    public var errorDescription: String? {
        switch self {
        case .authenticationRequired(let detail):
            return "需要额外认证（\(detail)）"
        case .invalidImageData:
            return "图片数据无效或超过大小限制"
        case .endpointUnavailable(let detail):
            return detail
        case .serverError(let code, let message):
            if let message, !message.isEmpty {
                return "服务端返回 HTTP \(code)：\(message)"
            }
            return "服务端返回 HTTP \(code)"
        }
    }
}
