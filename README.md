# BetterBlueKit · 驰弦中国区分支

本仓库是 **Mark Schmidt** 与社区贡献者的 [BetterBlueKit](https://github.com/schmidtwmark/BetterBlueKit) 的二次开发版本，为[驰弦 K5Garage](https://github.com/littleCareless/BetterBlue) 提供车辆模型和服务接口。客户端源自 [BetterBlue](https://github.com/schmidtwmark/BetterBlue)。感谢原作者和贡献者以 MIT 许可分享这两个项目。

当前主要适配中国区 Kia Connect 与燃油版起亚 K5 凯酷（DL3C）。其他地区客户端与通用车型数据结构仍保留在包内，各地区服务能力和验证范围不同。

## 从哪里开始

| 目录 | 内容 |
| --- | --- |
| [KiaChina](Sources/BetterBlueKit/API/KiaChina) | 中国区登录会话、车辆能力、车况、远程控制、预约、服务和用户中心 |
| [Models](Sources/BetterBlueKit/Models) | 车辆档案、行程、座舱、12V 电池、诊断、时间显示与响应解析 |
| [Tests](Tests/BetterBlueKitTests) | 字段解析、错误处理、脱敏及请求行为测试 |
| [BBCLI](Sources/BBCLI) | 上游命令行工具，真实账号操作可能访问在线服务 |

## 构建和测试

Swift Package Manager 工具版本为 6.2，最低平台版本为 iOS 17、watchOS 11 和 macOS 14。客户端工程的系统要求另见[主仓库](https://github.com/littleCareless/BetterBlue#开始构建)。

```sh
git clone https://github.com/littleCareless/BetterBlueKit.git
cd BetterBlueKit
swift build --target BetterBlueKit
swift test --filter ChinaDisplayTimeTests
```

开发驰弦时，请在主仓库执行 `git submodule update --init --recursive`，使用其固定的子模块版本。单独集成时可在 Xcode 添加本仓库 URL，选择产品 `BetterBlueKit`，并固定经过验证的提交。

## 使用边界

本项目由社区独立维护，与厂商无隶属关系。仅访问自己获授权的车辆和账号。服务受理不保证车辆已执行指令，频繁刷新可能消耗 12V 电池。不要把账号、PIN、VIN、位置、令牌或原始响应上传到公开仓库。

## 致谢与许可

感谢 [Hyundai-Kia-Connect](https://github.com/Hyundai-Kia-Connect/hyundai_kia_connect_api)、[BlueLinky](https://github.com/Hacksore/bluelinky)、[kia_uvo](https://github.com/Hyundai-Kia-Connect/kia_uvo)、[Homey Hyundai/Kia](https://github.com/gruijter/com.gruijter.hyundai_kia) 和 [egmp-bluelink-scriptable](https://github.com/andyfase/egmp-bluelink-scriptable) 的维护者。更多来源及版本见[完整致谢](https://github.com/littleCareless/BetterBlue/blob/main/ACKNOWLEDGMENTS.md)。

代码沿用 [MIT License](LICENSE)，保留原作者版权声明。第三方项目分别遵循各自许可。
