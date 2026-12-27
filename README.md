<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/whohhnb/ChaoxingSignFakeriOS/main/docs/assets/logo-dark.png?v=1.2.4">
    <img alt="随地大小签" src="https://raw.githubusercontent.com/whohhnb/ChaoxingSignFakeriOS/main/docs/assets/logo-light.png?v=1.2.4" width="520">
  </picture>
</p>

# ChaoxingSignFaker for iOS

[![GitHub stars](https://img.shields.io/github/stars/whohhnb/ChaoxingSignFakeriOS?style=flat-square&cacheSeconds=3600)](https://github.com/whohhnb/ChaoxingSignFakeriOS)
[![GitHub license](https://img.shields.io/github/license/whohhnb/ChaoxingSignFakeriOS?style=flat-square&cacheSeconds=3600)](https://github.com/whohhnb/ChaoxingSignFakeriOS/blob/main/LICENSE)
![Platform](https://img.shields.io/badge/platform-iOS%2017%2B-lightgrey?style=flat-square)
![Swift](https://img.shields.io/badge/Swift-5.9%2B-orange?style=flat-square)

学习通签到工具「随地大小签」的 iOS 独立实现，使用 SwiftUI 编写，上游是 [aquamarine5/ChaoxingSignFaker](https://github.com/aquamarine5/ChaoxingSignFaker)，不是官方 iOS 版本

> [!CAUTION]
> 仅供学习交流，使用风险自负；项目遵循 AGPL-3.0，不欢迎换皮、改名、二次分发或商业化

## 安装

支持 iOS 17.0+，没有 App Store 或 TestFlight 包

### 未签名 IPA

- 前往 [Releases](https://github.com/whohhnb/ChaoxingSignFakeriOS/releases)
- 下载文件名带 `unsigned.ipa` 的安装包
- 必须使用自己的证书签名，不能直接安装
- 完整步骤见 [自签安装教程](docs/SELF_SIGNING.md)
- 支持 Xcode、Sideloadly、AltStore、SideStore；TrollStore 只适用于官方支持的特定 iOS 版本

### 源码构建

- 需要 macOS + Xcode 16.4+
- 用 Xcode 打开 `ChaoxingSignFaker.xcodeproj`，真机选择自己的 Development Team
- 登录自己的学习通账号，没有内置测试账号
- 模拟器没有摄像头，扫码页可以手动输码；位置页可以直接点地图选点

## 更新

- 在设置页点击“检查更新”查看 GitHub Release 最新版本
- 下载新的未签名 IPA 后，使用同一签名证书重新签名并覆盖安装
- 不要先卸载旧版本，卸载会丢失本机数据

## 功能

### 账号与代签

- 一台设备登录多个账号，支持扫码、链接导入和手机号密码添加
- 使用代签账号的临时克隆会话

### 签到

- 位置签到，支持指定位置
- 拍照签到，支持从图库选照片，也支持点击签到
- 二维码签到：扫码后自动批量签到、过期保留进度、连续取景扫码、倍率、对焦、相机补光、相册识别和手动输入
- 手势签到、签到码签到，不破解手势码和签到码
- 滑动验证码手动拖动，获取 `validate` 后重放
- 签到后的签退

### 提醒与刷新

- 从学习通群聊获取签到，支持按课程归类、搜索和同一课程下合并同名群聊
- 群聊 IM 实时签到提醒
- 当前课表签到事件探测
- 课程与签到活动前台自动刷新

### 人脸与设备

- 人脸照片支持从资料抓取、本地上传、签到随机复用
- 重复照片触发环境异常时自动换图重试
- 校园定制版

### 无障碍与布局

- iPad 双列课程、大字号和 VoiceOver
- 手势签到支持数字输入

## 开发

```bash
xcodebuild \
  -project ChaoxingSignFaker.xcodeproj \
  -scheme ChaoxingSignFaker \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  -configuration Debug \
  build
```

提交前查看 [CONTRIBUTING.md](CONTRIBUTING.md)

## 许可证

本项目是 [ChaoxingSignFaker](https://github.com/aquamarine5/ChaoxingSignFaker) 的衍生重写，遵循 AGPL-3.0，原项目版权归 @aquamarine5 / Brainspark 所有
