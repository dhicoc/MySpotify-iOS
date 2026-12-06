import Combine
import Foundation
import Network
import WebKit

@MainActor
final class WebPlayerBridge: NSObject, ObservableObject {
    @Published private(set) var currentURL: URL?
    @Published private(set) var isLoading = false
    @Published private(set) var lastError: String?

    let webView: WKWebView
    var onPlaybackSnapshot: ((PlaybackSnapshot) -> Void)?

    private let session: SpotifySession
    private var pendingPlaybackURI: String?
    private var pendingNavigation: WKNavigation?
    private var startTask: Task<Void, Never>?

    init(session: SpotifySession) {
        self.session = session

        let controller = WKUserContentController()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.websiteDataStore.proxyConfigurations = NetworkSettings.proxies
        configuration.userContentController = controller
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        controller.add(self, name: "identity")
        controller.add(self, name: "playback")
        controller.addUserScript(WKUserScript(
            source: Self.identityScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        controller.addUserScript(WKUserScript(
            source: Self.playbackScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        loadWebPlayer()
    }

    func loadWebPlayer() {
        startTask?.cancel()
        pendingNavigation = nil
        pendingPlaybackURI = nil
        lastError = nil
        guard let url = URL(string: "https://open.spotify.com/") else { return }
        webView.load(URLRequest(url: url))
    }

    func stopForSignOut() {
        startTask?.cancel()
        renewal?.cancel()
        pendingNavigation = nil
        pendingPlaybackURI = nil
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    func applyProxy() {
        webView.configuration.websiteDataStore.proxyConfigurations = NetworkSettings.proxies
    }

    func play(uri: String) {
        startTask?.cancel()
        pendingPlaybackURI = uri
        let route = Self.webURL(for: uri)
        lastError = nil
        if webView.url?.path == route.path && !webView.isLoading {
            pendingNavigation = nil
            startPlayback(uri: uri)
        } else {
            pendingNavigation = webView.load(URLRequest(url: route))
        }
    }

    private func startPlayback(uri: String) {
        startTask = Task {
            for _ in 0..<24 {
                guard !Task.isCancelled, pendingPlaybackURI == uri else { return }
                if await evaluate(Self.clickPlayScript) as? Bool == true { return }
                try? await Task.sleep(for: .milliseconds(350))
            }
            guard !Task.isCancelled, pendingPlaybackURI == uri else { return }
            lastError = "Spotify 网页尚未提供播放按钮，请打开网页播放器查看。"
        }
    }

    func togglePlayPause() async {
        _ = await evaluate("""
        (() => {
          const media = window.__myspotifyMedia?.() ?? document.querySelector('audio,video');
          if (media) { media.paused ? media.play() : media.pause(); return true; }
          const button = document.querySelector('[data-testid="control-button-playpause"], button[aria-label*="播放"], button[aria-label*="暂停"], button[aria-label*="Play"], button[aria-label*="Pause"]');
          if (button) { button.click(); return true; }
          return false;
        })()
        """)
    }

    func pausePlayback() async {
        startTask?.cancel()
        pendingPlaybackURI = nil
        pendingNavigation = nil
        _ = await evaluate("window.__myspotifyMedia?.()?.pause()")
    }

    private var renewal: Task<Bool, Never>?

    func renewIdentity(replacing token: String) async -> Bool {
        if session.isSignedIn, session.accessToken != token { return true }
        if let renewal { return await renewal.value }
        let task = Task {
            await refreshIdentity()
            if session.isSignedIn, session.accessToken != token { return true }
            if session.isLoginPresented { return false }
            loadWebPlayer()
            for _ in 0..<18 {
                try? await Task.sleep(for: .milliseconds(400))
                if Task.isCancelled { return false }
                if session.isSignedIn, session.accessToken != token { return true }
                if session.isLoginPresented { return false }
            }
            return false
        }
        renewal = task
        let updated = await task.value
        renewal = nil
        return updated
    }

    func next() async {
        _ = await evaluate("document.querySelector('[data-testid=control-button-skip-forward], button[aria-label*=下一首], button[aria-label*=Next]')?.click()")
    }

    func previous() async {
        _ = await evaluate("document.querySelector('[data-testid=control-button-skip-back], button[aria-label*=上一首], button[aria-label*=Previous]')?.click()")
    }

    func seek(to seconds: TimeInterval) async {
        _ = await evaluate("(() => { const m=window.__myspotifyMedia?.(); if(m){m.currentTime=\(seconds); return true;} return false; })()")
    }

    func setVolume(_ volume: Double) async {
        _ = await evaluate("(() => { const m=window.__myspotifyMedia?.(); if(m){m.volume=\(max(0, min(1, volume))); return true;} return false; })()")
    }

    func setRate(_ rate: Double) async {
        _ = await evaluate("(() => { const m=window.__myspotifyMedia?.(); if(m){m.playbackRate=\(rate); return true;} return false; })()")
    }

    func switchMedia(toVideo: Bool) async -> Bool {
        let labels = toVideo
            ? "switch to video|watch video|切换到视频|切换至视频|觀看影片|切換至影片"
            : "switch to audio|listen to audio|切换到音频|切换至音频|切換至音訊"
        return await evaluate("""
        (() => {
          const wanted = /^(\(labels))$/i;
          const button = Array.from(document.querySelectorAll('button, [role=button]')).find(el => {
            return !el.disabled && [el.getAttribute('aria-label'), el.title, el.textContent].some(text => wanted.test(text?.trim() || ''));
          });
          if (!button) return false;
          button.click();
          return true;
        })()
        """) as? Bool == true
    }

    func refreshIdentity() async {
        _ = await evaluate("window.webkit.messageHandlers.identity.postMessage(window.__myspotify || {})")
    }

    private func evaluate(_ source: String) async -> Any? {
        await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(source) { result, _ in
                continuation.resume(returning: result)
            }
        }
    }

    private static func webURL(for uri: String) -> URL {
        let parts = uri.split(separator: ":")
        guard parts.count >= 3 else { return URL(string: "https://open.spotify.com/")! }
        let type: String
        switch parts[1] {
        case "episode": type = "episode"
        case "show": type = "show"
        case "album": type = "album"
        case "playlist": type = "playlist"
        case "artist": type = "artist"
        default: type = "track"
        }
        return URL(string: "https://open.spotify.com/\(type)/\(parts.last!)")!
    }

    private static let clickPlayScript = """
    (() => {
      const candidates = [
        '[data-testid="play-button"]',
        'button[data-testid="play-button"]'
      ];
      for (const selector of candidates) {
        const button = document.querySelector(selector);
        if (button && !button.disabled) {
          const label = button.getAttribute('aria-label') || '';
          if (!/pause|暂停|暫停/i.test(label)) button.click();
          return true;
        }
      }
      const media = window.__myspotifyMedia?.();
      if (media && media.readyState > 0) { if (media.paused) media.play().catch(() => {}); return true; }
      return false;
    })()
    """

    static let identityScript = #"""
    (() => {
      if (location.hostname !== 'open.spotify.com') return;
      const state = window.__myspotify = window.__myspotify || {};
      const wanted = /\/api\/token|clienttoken/;
      const header = (headers, name) => {
        if (!headers) return null;
        if (headers instanceof Headers) return headers.get(name);
        if (Array.isArray(headers)) {
          const pair = headers.find(p => String(p[0]).toLowerCase() === name);
          return pair ? pair[1] : null;
        }
        for (const key in headers) if (key.toLowerCase() === name) return headers[key];
        return null;
      };
      const noteHeader = (name, value) => {
        if (!value) return;
        if (name === 'client-token') state.clientToken = value;
        if (name === 'authorization' && /^Bearer /i.test(value)) state.bearer = value.slice(7);
      };
      const keep = (url, text) => {
        try {
          const json = JSON.parse(text);
          if (/\/api\/token/.test(url) && json.accessToken) state.token = json;
          if (/clienttoken/.test(url) && json.granted_token) state.clientToken = json.granted_token.token;
          window.webkit.messageHandlers.identity.postMessage(state);
        } catch (_) {}
      };

      const originalFetch = window.fetch;
      window.fetch = function(input, init) {
        try {
          for (const headers of [init && init.headers, input instanceof Request ? input.headers : null]) {
            noteHeader('client-token', header(headers, 'client-token'));
            noteHeader('authorization', header(headers, 'authorization'));
          }
        } catch (_) {}
        const url = typeof input === 'string' ? input : (input && input.url) || String(input);
        const promise = originalFetch.apply(this, arguments);
        if (wanted.test(url)) promise.then(response => response.clone().text()).then(text => keep(url, text)).catch(() => {});
        return promise;
      };

      const originalOpen = XMLHttpRequest.prototype.open;
      const originalSetHeader = XMLHttpRequest.prototype.setRequestHeader;
      XMLHttpRequest.prototype.open = function(method, url) {
        const value = String(url);
        if (wanted.test(value)) this.addEventListener('load', () => keep(value, this.responseText));
        return originalOpen.apply(this, arguments);
      };
      XMLHttpRequest.prototype.setRequestHeader = function(name, value) {
        noteHeader(String(name).toLowerCase(), value);
        return originalSetHeader.apply(this, arguments);
      };
    })();
    """#

    private static let playbackScript = #"""
    (() => {
      if (location.hostname !== 'open.spotify.com') return;
      let lastMedia;
      window.__myspotifyMedia = () => lastMedia || document.querySelector('audio,video');
      const publish = media => {
        const link = document.querySelector('[data-testid="now-playing-widget"] [data-testid="context-item-link"]');
        const path = link?.href ? new URL(link.href).pathname : location.pathname;
        const track = path.match(/\/(track|episode)\/([a-zA-Z0-9]+)(?:\/|$)/);
        if (media && track) window.webkit.messageHandlers.playback.postMessage({
          uri: 'spotify:' + track[1] + ':' + track[2],
          isPlaying: !media.paused && !media.ended,
          ended: media.ended,
          position: media.currentTime || 0,
          duration: Number.isFinite(media.duration) ? media.duration : 0,
          volume: media.volume
        });
      };
      const instrumented = new WeakSet();
      const observe = media => {
        if (!media || instrumented.has(media)) return;
        instrumented.add(media);
        for (const event of ['playing', 'pause', 'ended', 'seeked', 'ratechange']) {
          media.addEventListener(event, () => {
            if (event === 'playing') lastMedia = media;
            if (media === window.__myspotifyMedia()) publish(media);
          });
        }
      };
      const originalPlay = HTMLMediaElement.prototype.play;
      HTMLMediaElement.prototype.play = function(...args) {
        observe(this);
        return originalPlay.apply(this, args);
      };
      setInterval(() => {
        const media = window.__myspotifyMedia();
        observe(media);
        publish(media);
      }, 1000);
    })();
    """#
}

extension WebPlayerBridge: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        guard message.webView === webView, message.frameInfo.isMainFrame,
              origin.protocol == "https", origin.host == "open.spotify.com" else { return }
        switch message.name {
        case "identity":
            guard !session.isLoginPresented, let payload = message.body as? [String: Any] else { return }
            if session.isSignedIn, (payload["token"] as? [String: Any])?["isAnonymous"] as? Bool != false {
                return
            }
            session.update(from: payload)
        case "playback":
            guard let payload = message.body as? [String: Any] else { return }
            onPlaybackSnapshot?(PlaybackSnapshot(
                uri: payload["uri"] as? String,
                isPlaying: payload["isPlaying"] as? Bool ?? false,
                ended: payload["ended"] as? Bool ?? false,
                position: payload["position"] as? Double ?? 0,
                duration: payload["duration"] as? Double ?? 0,
                volume: payload["volume"] as? Double ?? 1
            ))
        default:
            break
        }
    }
}

extension WebPlayerBridge: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        lastError = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        currentURL = webView.url
        if let uri = pendingPlaybackURI, navigation === pendingNavigation {
            pendingNavigation = nil
            if webView.url?.path == Self.webURL(for: uri).path { startPlayback(uri: uri) }
        }
        Task { await refreshIdentity() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as? URLError)?.code == .cancelled { return }
        isLoading = false
        lastError = error.localizedDescription
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as? URLError)?.code == .cancelled { return }
        isLoading = false
        lastError = error.localizedDescription
    }
}

