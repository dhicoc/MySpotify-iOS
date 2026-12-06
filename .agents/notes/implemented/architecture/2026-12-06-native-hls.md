# Agent Note: iOS 原生 HLS 与 FairPlay

Status: implemented

## Problem

0.2.0 的队列依赖 Spotify 网页媒体元素回报，不能控制选择的码率、本机加密分段缓存以及授权重试。MV 和播客视频切换也受网页按钮影响。

## Decision

使用 AVPlayer 播放正式授权的音频与视频。解析上游 HLS，应用只通过本机环回 HTTP 提供当前曲目的清单和已登记的分段。系统 AVContentKeySession 生成并消费 FairPlay 请求，应用转发服务原始响应。媒体缓存仅存 CDN 加密分段和 Range 响应。

本笔记新增媒体层，补充 [首版架构](2026-12-06-ios-native-port.md) 和 [队列契约](../feature/2026-12-06-ios-feature-parity.md)。WebKit 保留登录会话，AVPlayer 接管曲目与节目播放。

## Alternatives considered

- 沿用 Spotify 网页播放器，有现成授权交互，但应用无法控制码率、缓存或进行精确的模式切换。
- 直接透传 HLS 到 AVPlayer，减少服务代码，但没有本地清单重写、Range 缓存及共享代理的入口。

## Consequences

队列按 AVPlayer 状态推进，音质策略按当前账号的授权结果选择。在当前进度重试临时网络故障，并在身份被明确拒绝时尝试从 WebKit 刷新一次。应用可配置加密分段缓存，证书与内容密钥由系统授权路径处理。iPhone 的 FairPlay 授权及 Spotify 真实清单仍需签名真机验收。

Connect 接收端由设置显式启用。它通过 Dealer 会话处理接力、暂停、切换和音量，以当前播放状态生成序列号报告。退出账号前请求注销设备。服务端冲突和队列写入见 [播放过渡和队列笔记](../feature/2026-12-06-playback-parity.md)。

## Verification

XCTest 验证上游 Base62 样例和本机环回清单的 200/404 行为。服务对实际 CDN 的 Range 转发与 iPhone FairPlay 归入真机验收。
