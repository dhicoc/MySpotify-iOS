# MySpotify iOS

基于 [margbug01/MySpotify](https://github.com/margbug01/MySpotify) 的原生 iOS 复刻。项目采用 SwiftUI，保留上游的 Spotify Web Player 身份、Pathfinder GraphQL、spclient、歌词补全和 WebKit FairPlay 思路，并把桌面交互改造成 iPhone/iPad 的标签导航、锁屏媒体控制和后台音频。

## 0.2.0 移植范围

- Spotify 官方网页登录、匿名访客身份捕获、Keychain 会话保存和退出登录。
- 首页推荐、每日推荐、排行榜、浏览分类、分类搜索及历史、资料库分页和前台刷新、最近播放和本机听歌统计。
- 创建、重命名和删除自己的歌单，添加、移除和排序曲目，歌曲电台、歌曲制作人员及艺人分类作品页。
- 网页媒体状态驱动本地队列，支持排序、移除、随机、循环、推荐续播、进度恢复和播客倍速。锁屏和耳机控制通过 `MPRemoteCommandCenter` 接入。
- 歌词滚动、跳转、匹配翻译、播客逐字稿和歌词舞台。网页播放器支持字幕开关、按曲保存字幕偏移，并在网页提供切换选项时触发音频或视频切换。
- Spotify Web API 的设备列表、转移和遥控，以及系统 AirPlay 输出。设备访问受 Spotify 账号和授权范围限制。
- ShazamKit 麦克风识曲和 Spotify 版本搜索。签名前需在 Apple Developer 的 App ID 开启 ShazamKit 服务并更新描述文件。
- 深浅色主题、HTTP/HTTPS/SOCKS5 代理、封面缓存限额和清理。

## 与桌面上游的差异

iOS 通过常驻 `WKWebView` 播放。独立的 FairPlay 音视频管线、音质强制切换、加密媒体分段缓存、许可证过期续播、Connect 原生接收端和 Google Cast 尚未移植。桌面托盘、桌面浮动歌词、全局热键、系统输出录音识曲、均衡器、交叉淡入淡出和多语言界面仍有缺口。AirPlay 是 iOS 音频输出入口，Google Cast 仍是独立缺项。

GitHub Actions 构建验证覆盖编译和模型单测，登录、真实曲目播放、后台音频、设备接力与识曲需要签名真机验收。

## 本地生成工程

项目使用 XcodeGen，源码仓库不依赖手工维护的 `.xcodeproj`：

```bash
brew install xcodegen
xcodegen generate --spec project.yml
open MySpotifyIOS.xcodeproj
```

最低系统为 iOS 17。首次运行后，进入“设置 → 登录 Spotify”，在 Spotify 官方页面完成登录。

## GitHub Actions

`.github/workflows/build-ios.yml` 在 push、pull request 和手动运行时执行：

1. 生成 Xcode 工程。
2. 在 iOS Simulator 运行单元测试。
3. 生成 `MySpotify-iOS-Simulator.zip`。
4. 生成 `MySpotify-iOS-unsigned.ipa` 和 SHA-256。

未签名 IPA 用于验证 device 架构和包内容，不能直接安装到未越狱设备。

`.github/workflows/release-ios.yml` 手动生成签名 IPA，需要在 GitHub 仓库配置以下 Actions Secrets：

| Secret | 内容 |
| --- | --- |
| `IOS_BUNDLE_ID` | provisioning profile 对应的 Bundle ID |
| `APPLE_TEAM_ID` | Apple Developer Team ID |
| `BUILD_CERTIFICATE_BASE64` | 导出的 `.p12` 文件 Base64 |
| `P12_PASSWORD` | `.p12` 密码 |
| `PROVISIONING_PROFILE_BASE64` | `.mobileprovision` 文件 Base64 |
| `KEYCHAIN_PASSWORD` | Actions 临时 Keychain 密码 |

Windows PowerShell 生成 Base64：

```powershell
[Convert]::ToBase64String([IO.File]::ReadAllBytes('certificate.p12')) | Set-Clipboard
[Convert]::ToBase64String([IO.File]::ReadAllBytes('profile.mobileprovision')) | Set-Clipboard
```

在 Actions 页面运行 `Package Signed IPA`，选择 `debugging`、`release-testing` 或 `app-store-connect` 导出方式。构建结束后从 Artifacts 下载 IPA 和 `SHA256SUMS.txt`。

## 目录

```text
MySpotifyIOS/App          应用入口、导航、Web Player 容器
MySpotifyIOS/Core         身份、API、JSON 映射、播放、歌词、设置与历史
MySpotifyIOS/Features     首页、搜索、资料库、详情、播放器、设置
MySpotifyIOS/Shared       通用卡片、封面、歌曲行和加载状态
MySpotifyIOSTests         解析和领域逻辑测试
.github/workflows         无签名与签名构建流水线
upstream-main             本次迁移使用的上游源码快照
```

## 许可

本项目继承上游 AGPL-3.0 许可，详见 `LICENSE`。Spotify 内部接口的 operation hash 来自本项目内保存的上游源码快照。

