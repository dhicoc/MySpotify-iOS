# MySpotify iOS

基于 [margbug01/MySpotify](https://github.com/margbug01/MySpotify) 的原生 iOS 复刻。项目采用 SwiftUI，保留上游的 Spotify Web Player 身份、Pathfinder GraphQL、spclient、歌词补全和 WebKit FairPlay 思路，并把桌面交互改造成 iPhone/iPad 的标签导航、锁屏媒体控制和后台音频。

## 已实现

- Spotify 官方网页登录、匿名访客身份捕获、Keychain 会话保存和退出登录。
- 首页推荐、音乐/播客筛选、浏览分类、搜索、资料库、喜欢的歌曲、歌单/专辑/艺人/单曲/播客详情、个人主页、最近播放和本机听歌统计。
- 收藏、创建歌单、重命名歌单、向歌单添加/移除歌曲、歌曲电台入口。
- 常驻 `WKWebView` 播放链、FairPlay/Web Player 播放、MV/视频播放器入口、本地队列、随机/循环、进度、音量、上一首/下一首。
- 锁屏和耳机媒体键、`MPNowPlayingInfoCenter`、后台音频、Spotify Connect 设备列表与转移播放。
- Spotify 歌词、LRCLIB 回退、网易云回退、滚动歌词和点击歌词跳转。
- 深浅色主题、音质/自动续播/歌词翻译/缓存设置。
- GitHub Actions 模拟器测试、模拟器 `.app`、未签名 device IPA，以及使用仓库 Secrets 的签名 IPA。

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

