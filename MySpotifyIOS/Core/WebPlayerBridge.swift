import Combine
import Foundation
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

    init(session: SpotifySession) {
        self.session = session

        let controller = WKUserContentController()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.userContentController = controller
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        controller.add(self, name: "identity")
        controller.add(self, name: "playback")
        controller.addUserScript(WKUserScript(
            source: Self.captureScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        loadWebPlayer()
    }

    func loadWebPlayer(login: Bool = false) {
        let value = login
            ? "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F"
            : "https://open.spotify.com/"
        guard let url = URL(string: value) else { return }
        webView.load(URLRequest(url: url))
    }

    func play(uri: String) async {
        pendingPlaybackURI = uri
        let route = Self.webURL(for: uri)
        if currentURL?.absoluteString != route.absoluteString {
            webView.load(URLRequest(url: route))
            try? await Task.sleep(for: .seconds(2))
        }
        _ = await evaluate(Self.clickPlayScript)
    }

    func togglePlayPause() async {
        _ = await evaluate("""
        (() => {
          const media = document.querySelector('audio,video');
          if (media) { media.paused ? media.play() : media.pause(); return true; }
          const button = document.querySelector('[data-testid="control-button-playpause"], button[aria-label*="播放"], button[aria-label*="暂停"], button[aria-label*="Play"], button[aria-label*="Pause"]');
          if (button) { button.click(); return true; }
          return false;
        })()
        """)
    }

    func next() async {
        _ = await evaluate("document.querySelector('[data-testid=control-button-skip-forward], button[aria-label*=下一首], button[aria-label*=Next]')?.click()")
    }

    func previous() async {
        _ = await evaluate("document.querySelector('[data-testid=control-button-skip-back], button[aria-label*=上一首], button[aria-label*=Previous]')?.click()")
    }

    func seek(to seconds: TimeInterval) async {
        _ = await evaluate("(() => { const m=document.querySelector('audio,video'); if(m){m.currentTime=\(seconds); return true;} return false; })()")
    }

    func setVolume(_ volume: Double) async {
        _ = await evaluate("(() => { const m=document.querySelector('audio,video'); if(m){m.volume=\(max(0, min(1, volume))); return true;} return false; })()")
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
        '[data-testid="control-button-playpause"]',
        'button[aria-label*="播放"]',
        'button[aria-label*="Play"]'
      ];
      for (const selector of candidates) {
        const button = document.querySelector(selector);
        if (button) { button.click(); return true; }
      }
      const media = document.querySelector('audio,video');
      if (media) { media.play(); return true; }
      return false;
    })()
    """

    private static let captureScript = #"""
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

      setInterval(() => {
        if (state.token || state.bearer) window.webkit.messageHandlers.identity.postMessage(state);
        const media = document.querySelector('audio,video');
        if (media) window.webkit.messageHandlers.playback.postMessage({
          isPlaying: !media.paused,
          position: media.currentTime || 0,
          duration: Number.isFinite(media.duration) ? media.duration : 0,
          volume: media.volume
        });
      }, 1000);
    })();
    """#
}

extension WebPlayerBridge: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.name {
        case "identity":
            guard let payload = message.body as? [String: Any] else { return }
            session.update(from: payload)
        case "playback":
            guard let payload = message.body as? [String: Any] else { return }
            onPlaybackSnapshot?(PlaybackSnapshot(
                isPlaying: payload["isPlaying"] as? Bool ?? false,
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
        Task {
            await refreshIdentity()
            if pendingPlaybackURI != nil {
                pendingPlaybackURI = nil
                _ = await evaluate(Self.clickPlayScript)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        lastError = error.localizedDescription
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        lastError = error.localizedDescription
    }
}

