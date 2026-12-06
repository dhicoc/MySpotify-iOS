import SwiftUI
import WebKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @EnvironmentObject private var webPlayer: WebPlayerBridge
    @State private var isSigningOut = false
    @State private var isClearHistoryConfirmationPresented = false

    var body: some View {
        @Bindable var preferences = model.preferences

        Form {
            accountSection

            Section("外观") {
                Picker("主题", selection: $preferences.colorScheme) {
                    ForEach(AppPreferences.ColorSchemeChoice.allCases) { Text($0.title).tag($0) }
                }
                LabeledContent("语言", value: "跟随系统")
            }

            Section("播放") {
                Toggle("高音质（Premium 256k）", isOn: $preferences.highQuality)
                Toggle("自动续播", isOn: $preferences.autoplay)
                Toggle("显示歌词翻译", isOn: $preferences.showTranslations)
                LabeledContent("后台播放", value: "已启用")
                LabeledContent("锁屏和耳机控制", value: "已启用")
            }

            Section("缓存") {
                Picker("缓存上限", selection: $preferences.cacheLimitMB) {
                    Text("256 MB").tag(256)
                    Text("512 MB").tag(512)
                    Text("1 GB").tag(1024)
                    Text("2 GB").tag(2048)
                }
                Button("清理图片和网页缓存") {
                    Task { await clearWebCache() }
                }
            }

            Section("播放记录") {
                LabeledContent("本机记录", value: "\(model.history.entries.count) 首")
                Button("清除本机播放记录", role: .destructive) {
                    isClearHistoryConfirmationPresented = true
                }
            }

            Section("Spotify Web Player") {
                Button("重新加载播放器") { webPlayer.webView.reload() }
                Button("重新登录") { model.session.requireLogin() }
                if let error = webPlayer.lastError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }

            Section("关于") {
                LabeledContent("MySpotify iOS", value: "0.1.0")
                LabeledContent("最低系统", value: "iOS 17")
                Link("上游 MySpotify", destination: URL(string: "https://github.com/margbug01/MySpotify")!)
                Link("开源许可 AGPL-3.0", destination: URL(string: "https://www.gnu.org/licenses/agpl-3.0.html")!)
            }
        }
        .navigationTitle("设置")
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
                        await model.session.signOut(webView: webPlayer.webView)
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
