import Foundation

public extension Notification.Name {
    static let kiaCommandRejected = Notification.Name("KiaCommandRejected")
}

public enum KiaRemoteFeedback {
    public static func sent(pushRegistered: Bool) -> String {
        pushRegistered ? "传送成功 远程控制结果将以通知方式传达" : "传送成功 远程控制结果将以短信方式传达"
    }

    static let prompts: [String: (key: String, message: String)] = [
        "4004": ("duplicate_request_msg", "上一指令还在执行中，请稍后再试"),
        "4006": ("FAIL_LONGTIMEREST", "因车辆长时间没有运行，无法使用远程控制服务 请启动车辆后再使用"),
        "4007": ("FAIL_BATTERYWARNING", "因电池放电保护功能已启用，无法使用远程控制服务 请启动车辆后再使用"),
        "4008": ("network_error_remote_control_resCode_4008", "车辆系统(CCU)正在更新中,无法进行远程控制，请在更新完成后重试"),
        "4009": ("network_error_remote_control_resCode_4009", "车辆系统(HU)正在更新中,无法进行远程控制，请在更新完成后重试")
    ]

    static func rejection(status: Int, data: Data, apiName: String) -> APIError? {
        guard status == 400,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = json["resCode"] as? String, let prompt = prompts[code] else { return nil }
        return APIError(message: prompt.message, code: status, apiName: apiName,
                        userInfo: ["resCode": code, "promptKey": prompt.key])
    }

    static func failure(_ status: Int) -> String {
        switch status {
        case 1: "您的请求失败"
        case 401: "未授权"
        case 403: "密码输入有误，暂时无法访问，请20分钟后重试"
        case 408, 504, 533, 597: "请求超时"
        case 450: "请先完成短信认证"
        case 455: "请求超时，请重新登录"
        case 458, 461: "请开通服务后使用"
        case 462: "请开通增值服务包"
        case 464: "登陆错误次数过多，请稍后再试"
        case 465: "服务口令错误"
        case 530, 531: "正在追踪被盗车辆，服务无法使用"
        case 554: "当前车辆状态下，暂时无法使用该功能 请确认车辆状态"
        case 556: "车辆网络信号弱"
        case 999: "连接没有成功，请尝试重新登录"
        default: "暂时无法使用服务，请稍后再试"
        }
    }
}
