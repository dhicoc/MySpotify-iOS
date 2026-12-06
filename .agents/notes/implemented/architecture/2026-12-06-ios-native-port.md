# Agent Note: MySpotify 原生 iOS 迁移架构

Status: implemented

## Problem

上游 MySpotify 是 Go 桌面应用，界面、托盘、全局快捷键和窗口生命周期无法直接进入 iOS。它的核心播放链又依赖 Spotify Web Player 身份、内部 Pathfinder/spclient 接口以及 WebKit FairPlay；单纯改写界面会丢失登录、完整播放、MV、歌词、Connect 和资料库写操作。

## Decision

项目采用 iOS 17+、SwiftUI 和单一原生应用目标。界面、路由、搜索、资料库、详情页、歌词、队列、设置和系统媒体控制由 Swift 实现；一个贯穿应用生命周期的 `WKWebView` 负责 Spotify 官方登录页、身份捕获和 FairPlay 媒体播放。

`SpotifyAPIClient` 复用上游持久化 GraphQL operation hash 与 spclient 路径，所有请求从 `SpotifySession` 读取 access token 和 client token。查询结果经过 `SpotifyJSONMapper` 进入稳定的 `MediaItem`、`ContentSection` 和 `SpotifyProfile`，SwiftUI 视图不接触 Spotify 原始 JSON。

`PlaybackController` 持有本地队列和播放状态，并与 `MPNowPlayingInfoCenter` 和 `MPRemoteCommandCenter` 同步。0.3.0 起，歌曲、MV 和播客的媒体路径由 [原生 HLS 架构](2026-12-06-native-hls.md) 接管，WebKit 负责登录与续期。

工程描述使用 `project.yml`，GitHub Actions 在 macOS runner 上安装 XcodeGen、生成 `.xcodeproj`、运行测试并构建。普通构建输出模拟器 `.app` 和未签名 `.ipa`；配置 Apple 证书与 provisioning profile 后，发布工作流输出签名 IPA。

XcodeGen 将资源目录列入应用目标的 Resources 构建阶段，Swift 使用 5 语言模式。构建工作流从 iOS 运行时选取 iPhone 模拟器。

## Runtime boundaries

- `SpotifySession` must 只保存身份、过期时间和登录状态，敏感值进入 Keychain。
- `SpotifyAPIClient` must 是唯一直接访问 Pathfinder、spclient、Spotify Web API 和封面 CDN 的组件。
- `LyricsService` must 是唯一直接访问 LRCLIB 和网易云歌词回退的组件。
- `WebPlayerBridge` must 在登录和播放期间保持同一个 `WKWebsiteDataStore.default()`，退出登录时清理 Spotify 网站数据和 Keychain。
- 登录用根页面内的全屏层。开启和关闭只改变同一 SwiftUI 宿主中 WebView 的布局与交互状态，保留页面导航历史和 Cookie。0.5.0 在 LiveContainer 系宿主打开系统登录弹窗时发生 UIKit 空对象异常，旧逻辑同时从根页面移走 WebView。改动避开这一呈现路径，具体崩溃点需 zContainer 真机复测。
- SwiftUI 视图 never 直接执行 JavaScript 或拼接 Spotify 内部请求。
- operation hash 的初始值来自上游快照。服务明确拒绝旧 hash 时，客户端从 Spotify 网页脚本读取可用的新 hash，更新后重试一次。

## Alternatives considered

### 继续使用 Go 并通过 gomobile 导出框架

这条路线能复用大量解析和队列逻辑，但上游包混合了桌面 UI、平台 WebView、播放器和系统集成，拆出可供 gomobile 使用的稳定边界工作量更大；iOS 的 WebKit、后台音频和媒体控制最终仍要写 Swift 桥。

### 把整个桌面界面改成一个网页并用 WKWebView 包装

这条路线最容易快速显示 Spotify，但会放弃原生导航、Dynamic Type、系统搜索、锁屏媒体控制和 iPhone/iPad 布局，也不符合 iOS 平台复刻的交付目标。

### 只使用 Spotify 公开 Web API 和 iOS SDK

公开 API 适合目录和账号授权，官方 iOS App Remote 依赖设备上安装 Spotify App，无法复刻上游的访客浏览、歌词补全和应用内 FairPlay 播放链。

## Consequences

收益是界面、导航、后台音频、锁屏控制和 iPhone/iPad 布局都进入原生 iOS 生命周期，同时继续借助 WebKit 完成 Spotify 网页身份和 DRM 播放。代价是 Web Player DOM、内部 operation hash 和 spclient 路径变化时需要跟随上游更新；`WebPlayerBridge` 的自动播放与 FairPlay 行为还要在实际签名真机上验收。

Xcode 工程由 XcodeGen生成，不提交机器相关的 `.xcodeproj`。Windows 工作区可以维护全部源码和流水线，但本机没有 Xcode/Swift SDK，编译结果以 GitHub Actions 的 macOS job 为准。

## Verification

- `project.yml`、两条 workflow 通过 PyYAML 解析。
- `Info.plist` 与 entitlements 通过 XML 解析，四个 Asset Catalog `Contents.json` 通过 JSON 解析。
- 21 个 Swift 文件共约 3,350 行，词法扫描确认花括号、圆括号和方括号成对。
- App Icon 为 1024×1024、24-bit RGB，无 Alpha 通道。
- `MySpotifyIOSTests` 覆盖时间格式、LRC 解析、Spotify JSON 实体去重和 URI 类型识别。
- `verify-notes.ps1` 通过技术笔记树、格式和链接校验。
