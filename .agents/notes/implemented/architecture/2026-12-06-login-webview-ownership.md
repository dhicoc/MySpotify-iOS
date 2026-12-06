# Agent Note: 登录网页与播放器分开持有

Status: implemented

## Problem

0.5.1 使用同一个 WebView 承载后台播放器和登录页。用户在 zContainer 中打开登录页后仍于网页加载阶段崩溃。用户提供的 MySpotify 1.0.0 在同一使用环境能登录，其登录视图在 `makeUIView` 中独立创建并加载 WebView。

## Decision

登录层按需创建专用 `WKWebView`，与播放器共享 `WKWebsiteDataStore`。登录页使用独立的导航代理和消息处理器，只接收当前实例中 Spotify 主页面的非匿名会话结果。播放器加载逻辑保持在 `WebPlayerBridge`，登录成功后重新加载播放器以使用共享网站数据。登录页销毁时注销处理器、解绑导航代理和停止导航。

[应用架构](2026-12-06-ios-native-port.md)继续定义会话持久化和播放职责。

## Alternatives considered

- 固定共享 WebView 的大小能减少布局变化，但仍把播放器导航与登录生命周期耦合。
- 同时换成系统弹窗能贴近对照 IPA 的界面结构，但该实验会一起改变呈现方式和 WebView 的归属。本次保留根页面内的登录层。

## Consequences

登录打开期间会有两个 WebView，关闭后登录实例释放。现有 UI 回归从资料库打开登录，等待六秒后关闭并重开。zContainer 的延迟崩溃和真实登录结果以同一设备复测为准。
