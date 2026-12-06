# Agent Note: 全屏播放器沿用正在播放的导航

Status: implemented

## Problem

0.5.3 在 zContainer 中从「正在播放」点击放大按钮，进入全屏后滑动会出现 UIKit 异常。旧界面用 250 毫秒延时衔接两个系统弹层，音频可能进入带系统控件的 VideoPlayer 或使后台 WKWebView 换到全屏宿主。

## Decision

放大按钮在同一个正在播放弹层的 NavigationStack 内进入全屏页，完成时退回正在播放。进度和播放按钮由两页共享。音频显示封面，实际原生视频由不处理触控的 AVPlayerLayer 显示，播放器控制器继续持有 AVPlayer。后台 WKWebView 始终留在原宿主，全屏页不再提供网页切换按钮。

## Alternatives considered

- 等旧弹层的 onDismiss 再打开新弹层可以消除固定等待，但仍要重新呈现系统弹层，也不能解决音频进入系统视频控件的问题。
- 沿用 AVKit 的 VideoPlayer 能保留系统视频控件，但和自定义进度并列时增加一套触控与控件层。本次采用只渲染画面的 AVPlayerLayer。

## Consequences

音频和视频统一使用应用内的点击和拖动控件。同步歌词仍叠加在封面或视频上。模拟器回归使用暂停中的合成曲目，覆盖打开、上下滑动、拖动进度、返回和重开。zContainer 真机仍需确认同样操作。
