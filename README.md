# MySpotify iOS

基于 [margbug01/MySpotify](https://github.com/margbug01/MySpotify) 的 iOS 移植。项目采用 SwiftUI、WebKit 登录会话、AVPlayer、系统 FairPlay 以及上游的目录和歌词接口。

## 下载

前往 [GitHub Releases](https://github.com/dhicoc/MySpotify-iOS/releases/latest) 下载当前版本。iPhone 和 iPad 使用 `MySpotify-iOS-unsigned.ipa`，最低系统为 iOS 17，安装前需使用自己的签名配置。macOS 上的 iOS 模拟器使用 `MySpotify-iOS-Simulator.zip`。发布页同时提供 SHA-256 校验文件和对应版本源码。

## 功能概览

- Spotify 官方网页登录、匿名访客身份捕获、Keychain 会话保存和退出登录。
- 首页推荐、每日推荐、排行榜、浏览分类、分类搜索及历史、资料库分页和前台刷新、最近播放和本机听歌统计。
- 创建、重命名和删除自己的歌单，添加、移除和排序曲目，歌曲电台、歌曲制作人员及艺人分类作品页。
- AVPlayer 驱动本地队列，支持排序、移除、随机、循环、推荐续播、进度恢复和播客倍速。锁屏和耳机控制通过 `MPRemoteCommandCenter` 接入。
- HLS 歌曲、MV 和播客使用原生媒体路径。系统 FairPlay 管理受保护内容；原生播放器提供高码率偏好、按授权降档、临时故障续播与加密分段缓存。
- 歌词滚动、跳转、匹配翻译、播客逐字稿和歌词舞台。全屏播放器支持字幕开关、按曲保存字幕偏移、音频与视频模式切换。
- 正在播放页在确认视频可用时提供「看 MV」，并提供 5／15／30／45／60 分钟睡眠定时及播完当前曲目后停止。
- 曲目的 E 标记表示内容分级。Spotify 标记为不可播放时，歌曲行显示原因。内容过滤的设置方法可从「设置 → 播放」打开。
- Spotify Web API 的设备列表、转移和遥控，以及系统 AirPlay 输出。设备访问受 Spotify 账号和授权范围限制。
- 可选的原生 Connect 接收端，以 `MySpotify iOS` 注册，接收切换和音量指令，并回报当前播放位置。接力后的队列编辑提交给 Spotify，等待新修订同步，状态冲突按上游格式应答。
- 0–12 秒的歌曲交叉淡入淡出，可在设置中启用。界面常用文案支持简体、繁体、英语、日语和意大利语切换。
- 可查找 Google Cast 局域网音箱，通过 Google Sender SDK 启动待机设备上的 Spotify 接收器，经设备授权后转移播放。本机正在播放时一并提交进度和后续队列。
- 动态问候、数量、遥控、歌单操作、Cast 进度及错误提示随语言切换。
- 首页播客单集采用横向卡片，详情和播放器也完整显示单集封面。
- ShazamKit 麦克风识曲和 Spotify 版本搜索。App 内识曲需要为实际签名的 App ID 在 Apple Developer 开启 ShazamKit 服务。识曲页也提供 iPhone 控制中心「音乐识别」的使用说明。
- 深浅色主题、HTTP/HTTPS/SOCKS5 代理、封面缓存限额和清理。

## 与桌面上游的差异

桌面托盘、桌面浮动歌词、全局热键、系统输出录音识曲没有直接的 iOS 对应实现。当前公开播放器接口不支持对受保护 HLS 音频应用均衡器。支持设备端调音的耳机、音箱或外置 DSP 可用于整个播放输出。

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
MySpotifyIOSUITests       登录和全屏播放器界面回归
.github/workflows         无签名与签名构建流水线
```

## 许可

本项目继承上游 AGPL-3.0 许可，详见 [LICENSE](LICENSE)。本项目是非官方客户端，与 Spotify 无隶属关系。

