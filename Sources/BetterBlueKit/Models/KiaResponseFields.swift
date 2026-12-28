import Foundation
import CryptoKit

/// Display-only snapshots. Never replay these as vehicle state or command input.
public struct KiaResponseFields: Identifiable, Codable, Sendable {
    public struct Field: Codable, Sendable {
        public let path: String
        public let title: String
        public let value: String
    }
    public let id: String
    public let endpoint: String
    public let date: Date
    public let status: Int
    public let fields: [Field]
    let vehicleScope: String?

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public init?(url: URL, method: String, status: Int, data: Data, date: Date) {
        let bytes = data.first == 123 || data.first == 91 ? data : (try? KiaNccwService.unwrapJSONP(data)) ?? data
        guard let root = try? JSONDecoder().decode(KiaJSONValue.self, from: bytes) else { return nil }
        let route = url.path.split(separator: "/").map { part in
            part.count >= 32 || part.filter(\.isNumber).count >= 7 ||
            part.range(of: #"^[A-HJ-NPR-Z0-9]{17}$"#, options: .regularExpression) != nil ? "…" : String(part)
        }.joined(separator: "/")
        let parts = url.pathComponents
        if let pos = parts.firstIndex(of: "vehicles"), parts.indices.contains(pos + 1) {
            vehicleScope = Self.digest(parts[pos + 1])
        } else {
            vehicleScope = nil
        }
        endpoint = method + " /" + route
        let key = method + (url.host ?? "") + url.path + ((200..<300).contains(status) ? "-ok" : "-error")
        id = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        self.status = status
        self.date = date
        var rows: [Field] = []
        let authentication = route.lowercased().contains("oauth") || route.hasSuffix("/pin") ||
            route.contains("/login") || route.contains("/signin") || route.contains("/token")
        func visit(_ node: KiaJSONValue, path: String, key: String, hidden: Bool) {
            let name = key.lowercased().filter(\.isLetter)
            let mask = hidden || (name != "passworddate" && Self.protected.contains(where: { name.contains($0) })) ||
                ["pin","sid","jwt","otp","pwd","vin","uid","auth","idtoken","codeverifier"].contains(name) ||
                (authentication && node.objectValue == nil && node.arrayValue == nil && !["retcode","rescode","expiresin","expirestime","tokentype"].contains(name))
            switch node {
            case .object(let object) where !object.isEmpty:
                for (child, value) in object.sorted(by: { $0.key < $1.key }) {
                    visit(value, path: path.isEmpty ? child : path + "." + child, key: child, hidden: mask)
                }
            case .array(let items) where !items.isEmpty:
                for (index, value) in items.enumerated() {
                    visit(value, path: path + "[\(index)]", key: key, hidden: mask)
                }
            default:
                let raw = node.stringValue ?? ""
                let value: String
                switch node {
                case .null: value = "空值（null）"
                case .array: value = "空列表 []"
                case .object: value = "空对象 {}"
                case .string(""): value = "空字符串"
                case _ where mask: value = "已隐藏"
                case _ where key == "setupFile" || key == "metaDataFile": value = "编码文件（\(raw.utf8.count) 字节）"
                case .bool(let flag):
                    if ["breakOilStatus","engineOilStatus","washerFluidStatus"].contains(key) {
                        value = flag ? "请检查（true）" : "无报警（false）"
                    } else if key == "doorLock" {
                        value = flag ? "已上锁（true）" : "已解锁（false）"
                    } else { value = flag ? "是（true）" : "否（false）" }
                case .string where raw.lowercased().contains("bearer ") || raw.contains("eyJ") ||
                    raw.contains("://") && raw.contains("?") || raw.contains("@"):
                    value = "已隐藏"
                default: value = raw
                }
                let label: String
                switch key {
                case "frontLeft", "frontRight", "backLeft", "backRight":
                    let position = ["frontLeft":"左前","frontRight":"右前","backLeft":"左后","backRight":"右后"][key] ?? ""
                    let window = path.contains("windowOpen.") || path.contains("windowOpen2.")
                    label = position + (path.contains("doorOpen.") ? "车门" : window ? "车窗" : "")
                case "value" where path.contains("odometer."): label = "累计里程"
                case "value" where path.contains("dte."): label = "剩余续航"
                default: label = Self.labels[key] ?? KiaVehicleReading.fieldTitle(key) ?? key
                }
                rows.append(Field(path: path.isEmpty ? "$" : path,
                                  title: label, value: value))
                if !mask, ["setupFile","metaDataFile"].contains(key), let decoded = Data(base64Encoded: raw),
                   let payload = try? JSONDecoder().decode(KiaJSONValue.self, from: decoded), path.count < 256 {
                    visit(payload, path: path, key: "解码内容", hidden: false)
                }
            }
        }
        visit(root, path: "", key: "返回值", hidden: false)
        fields = rows
    }

    private static let protected = ["token","password","passcode","secret","cookie","authorization","session",
        "credential","signature","privatekey","apikey","authkey","authcode","verificationcode","smscode",
        "securitycode","pincode","userpin","accesskey","refreshtoken","passphrase","authkey","phone","mobile","email","usertel","identitynumber","picture","avatar","plate","virtualkeyassetid"]
    private static let labels = [
        "retCode":"处理结果","resCode":"响应代码","msgId":"消息标识","retMsg":"返回信息","errorMsg":"错误说明",
        "errorCode":"错误代码","resultCode":"结果代码","name":"名称","mobileNum":"手机号码","email":"邮箱",
        "birthdate":"出生日期","signUpDate":"注册时间","country":"国家或地区","lang":"语言","vehicleName":"车辆名称",
        "vin":"车架号","vehicleId":"车辆标识","doorLock":"车门锁","engine":"发动机运行","airCtrlOn":"空调开启",
        "breakOilStatus":"制动液报警","engineOilStatus":"机油报警","washerFluidStatus":"玻璃水报警",
        "batSoc":"电池原始读数（单位未确认）","lat":"纬度","lon":"经度","lng":"经度","alt":"海拔",
        "latestUpdateTime":"上报时间","fuelLevel":"燃油余量","odometer":"累计里程","sharingList":"分享列表",
        "ownerShareKeyCnt":"已分享钥匙数","userRequestKeyCnt":"发出的申请数","profileIndex":"设定档案编号",
        "setupFile":"设定文件","metaDataFile":"配置定义文件","modelName":"车型名称","modelYear":"年款"
    ]
}

actor KiaResponseArchive {
    static let shared = KiaResponseArchive()
    func record(_ data: Data, _ response: URLResponse, request: URLRequest, account: UUID?) {
        guard let account, let url = request.url, let http = response as? HTTPURLResponse,
              !SensitiveDataRedactor.isControlAuthorization(url),
              let snapshot = KiaResponseFields(url: url, method: request.httpMethod ?? "GET",
                                               status: http.statusCode, data: data, date: .now) else { return }
        if KiaPageCache(account: account).save(snapshot, as: "response-" + snapshot.id) {
            NotificationCenter.default.post(name: KiaResponseFields.updated, object: account,
                                            userInfo: ["endpoint": snapshot.endpoint])
        }
    }
}
