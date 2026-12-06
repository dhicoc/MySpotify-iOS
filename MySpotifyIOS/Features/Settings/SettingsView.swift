import SwiftUI
import WebKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @EnvironmentObject private var webPlayer: WebPlayerBridge
    @State private var isSigningOut = false
    @State private var isClearHistoryConfirmationPresented = false
    @State private var artworkCacheSize = 0
    @State private var mediaCacheSize = 0
    @State private var proxy = UserDefaults.standard.string(forKey: NetworkSettings.key) ?? ""
    @State private var proxyMessage: String?

    var body: some View {
        @Bindable var preferences = model.preferences

        Form {
            accountSection

            Section("外观") {
                Picker("界面语言", selection: $preferences.interfaceLanguage) {
                    ForEach(AppPreferences.InterfaceLanguage.allCases) { language in
                        Text(LocalizedStringKey(language.name)).tag(language)
                    }
                }
                Picker("主题", selection: $preferences.colorScheme) {
                    ForEach(AppPreferences.ColorSchemeChoice.allCases) { Text(LocalizedStringKey($0.title)).tag($0) }
                }
            }

            Section("播放") {
                Toggle("自动续播", isOn: $preferences.autoplay)
                Toggle("显示歌词翻译", isOn: $preferences.showTranslations)
                Toggle("优先使用高码率", isOn: $preferences.highQuality)
                Link("Spotify 儿童不宜内容设置", destination: URL(string: "https://support.spotify.com/us/article/explicit-content/")!)
                Picker("交叉淡入淡出", selection: $preferences.crossfadeSeconds) {
                    Text("关闭").tag(0)
                    ForEach(1...12, id: \.self) { seconds in Text(AppLanguage.format("%lld 秒", Int64(seconds))).tag(seconds) }
                }
                .onChange(of: preferences.crossfadeSeconds) { _, _ in model.playback.cancelTransition() }
            }

            Section("Spotify Connect") {
                Toggle("接收其他设备的播放", isOn: $preferences.connectReceiverEnabled)
                if preferences.connectReceiverEnabled {
                    if model.connectReceiver.ready {
                        LabeledContent("接收设备", value: model.connectReceiver.deviceName)
                    } else {
                        Text(model.connectReceiver.errorMessage ?? (model.session.isSignedIn ? "正在连接 Spotify…" : "登录后启用。"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Section("缓存") {
                Picker("加密媒体缓存上限", selection: $preferences.mediaCacheMB) {
                    Text("关闭").tag(0)
                    Text("256 MB").tag(256)
                    Text("512 MB").tag(512)
                    Text("1 GB").tag(1024)
                    Text("2 GB").tag(2048)
                }
                LabeledContent("媒体占用", value: ByteCountFormatter.string(fromByteCount: Int64(mediaCacheSize), countStyle: .file))
                Button("清理加密媒体缓存") {
                    Task {
                        await MediaSegmentCache.shared.clear()
                        mediaCacheSize = await MediaSegmentCache.shared.size()
                    }
                }
                Picker("封面缓存上限", selection: $preferences.cacheLimitMB) {
                    Text("256 MB").tag(256)
                    Text("512 MB").tag(512)
                    Text("1 GB").tag(1024)
                    Text("2 GB").tag(2048)
                }
                LabeledContent("封面占用", value: ByteCountFormatter.string(fromByteCount: Int64(artworkCacheSize), countStyle: .file))
                Button("清理封面和网页缓存") {
                    Task {
                        ArtworkCache.shared.clear()
                        artworkCacheSize = ArtworkCache.shared.size
                        await clearWebCache()
                    }
                }
            }

            Section("播放记录") {
                LabeledContent("本机记录", value: AppLanguage.format("%lld 首", Int64(model.history.entries.count)))
                Button("清除本机播放记录", role: .destructive) {
                    isClearHistoryConfirmationPresented = true
                }
            }

            Section("网络代理") {
                TextField("http://主机:端口 或 socks5://主机:端口", text: $proxy)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("应用代理") {
                    let value = proxy.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard value.isEmpty || NetworkSettings.proxy(for: value) != nil else {
                        proxyMessage = "请输入带端口的 HTTP、HTTPS 或 SOCKS5 地址。"
                        return
                    }
                    NetworkSettings.applyProxy(value)
                    webPlayer.applyProxy()
                    proxyMessage = value.isEmpty ? "已恢复系统代理设置。" : "已更新应用代理。"
                }
                if let proxyMessage { Text(proxyMessage).font(.caption).foregroundStyle(.secondary) }
            }

            Section("Spotify Web Player") {
                Button("重新加载播放器") { webPlayer.webView.reload() }
                Button("重新登录") { model.session.requireLogin() }
                if let error = webPlayer.lastError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }

            Section("关于") {
                LabeledContent("MySpotify iOS", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                LabeledContent("最低系统", value: "iOS 17")
                Link("上游 MySpotify", destination: URL(string: "https://github.com/margbug01/MySpotify")!)
                Link("开源许可 AGPL-3.0", destination: URL(string: "https://www.gnu.org/licenses/agpl-3.0.html")!)
            }
        }
        .navigationTitle("设置")
        .onAppear { artworkCacheSize = ArtworkCache.shared.size }
        .task { mediaCacheSize = await MediaSegmentCache.shared.size() }
        .confirmationDialog("清除全部本机播放记录？", isPresented: $isClearHistoryConfirmationPresented, titleVisibility: .visible) {
            Button("清除", role: .destructive) { model.history.clear() }
        }
    }

    @ViewBuilder
    private var accountSection: some View {
        Section("账号") {
            if model.session.isSignedIn {
                HStack(spacing: 12) {
                    ArtworkView(url: model.profile?.imageURL, kind: .artist).frame(width: 52, height: 52)
                    VStack(alignment: .leading) {
                        Text(model.profile?.displayName ?? "Spotify 用户").font(.headline)
                        Text(model.profile?.product?.capitalized ?? "已登录").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let username = model.profile?.username {
                    NavigationLink("查看个人主页", value: AppRoute.profile(username))
                }
                Button(isSigningOut ? "正在退出…" : "退出登录", role: .destructive) {
                    Task {
                        isSigningOut = true
                        await model.connectReceiver.stopForSignOut()
                        model.playback.resetForSignOut()
                        webPlayer.stopForSignOut()
                        await model.session.signOut(webView: webPlayer.webView)
                        webPlayer.loadWebPlayer()
                        isSigningOut = false
                    }
                }
                .disabled(isSigningOut)
            } else {
                Button("登录 Spotify") { model.session.requireLogin() }
            }
        }
    }

    private func clearWebCache() async {
        let store = webPlayer.webView.configuration.websiteDataStore
        let removable: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeOfflineWebApplicationCache
        ]
        let records = await store.dataRecords(ofTypes: removable)
        await store.removeData(ofTypes: removable, for: records)
    }
}
