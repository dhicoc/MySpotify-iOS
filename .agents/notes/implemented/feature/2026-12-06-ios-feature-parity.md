# Agent Note: iOS 播放队列、字幕与资料库功能补齐

Status: implemented

## Problem

首版 iOS 已打包。队列缺少编辑入口，播客与歌词翻译缺少显示数据，每日推荐、排行榜和资料库同步缺少完整入口。点击播放即写历史还会计入起播失败的曲目。

## Decision

在现有 SwiftUI、SpotifyAPIClient 和 WebPlayerBridge 内接通队列、推荐续播、字幕和资料库。队列按位置标识当前项，接收 Spotify 主框架的曲目身份、播放状态和结束事件，媒体报告起播时写入历史。资料库按服务返回的原始条数分页，前台定时刷新。字幕使用服务返回的时间轴，识曲入口使用 ShazamKit。

歌单排序依赖 Spotify 的曲目 UID，避免同曲目多次出现时移动错误的记录。封面下载通过专用 URLCache 执行缓存限额，网页播放质量由 Web Player 管理。

自定义代理由 `NetworkSettings` 提供给应用的 URLSession 和 WebKit 数据存储。新请求使用更新后的代理，已进行的 URLSession 请求完成后释放旧会话。系统音频输出通过 AirPlay 路由选择器操作。

Actions 采用 Xcode 26.3，选择与当前模拟器 SDK 版本相同的 iPhone 运行时。默认 Xcode 16.4 的 iOS 18.5 模拟器在连接 WebKit Swift 代理 API 后启动时缺少 `libswiftWebKit.dylib`。使用新版运行时保留真实代理路径及 iOS 17 部署目标。

本笔记补充 [首版架构](../architecture/2026-12-06-ios-native-port.md) 的队列、同步和查询恢复行为。

## Alternatives considered

- 将队列和字幕完全交给 Spotify 网页。网页能维持自己的播放上下文，但无法维护原生队列顺序、提供网易云翻译或写入本机听歌记录。
- 单独写一个原生播放后端。它能控制媒体缓存和播放质量，但需要单独接入媒体分发与授权，且改变首版 WebKit 会话的运行方式。

## Consequences

原生有自己的队列、进度、翻译显示和用户编辑入口。媒体状态受网页前后台行为影响，播放质量、授权和网页音视频切换仍依赖 WebKit 与 Spotify。设备遥控使用 Web API，设备注册和 Google Cast 尚未接入。ShazamKit 识曲需要对应 App ID 的授权配置。
