import Foundation
import Network

@MainActor
enum NetworkSettings {
    nonisolated static let key = "spotifyProxyEndpoint"
    private(set) static var session = makeSession()

    static func proxy(for value: String) -> ProxyConfiguration? {
        let entry = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let string = entry.contains("://") ? entry : "http://" + entry
        guard let url = URLComponents(string: string),
              let host = url.host, !host.isEmpty,
              let port = url.port, (1...65_535).contains(port),
              let endpointPort = NWEndpoint.Port(rawValue: UInt16(port)),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/" else { return nil }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: endpointPort)
        switch url.scheme?.lowercased() {
        case "http": return ProxyConfiguration(httpCONNECTProxy: endpoint)
        case "https": return ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: NWProtocolTLS.Options())
        case "socks5": return ProxyConfiguration(socksv5Proxy: endpoint)
        default: return nil
        }
    }

    static var proxies: [ProxyConfiguration] {
        guard let value = UserDefaults.standard.string(forKey: key), let proxy = proxy(for: value) else { return [] }
        return [proxy]
    }

    static func applyProxy(_ value: String) {
        UserDefaults.standard.set(value, forKey: key)
        let old = session
        session = makeSession()
        old.finishTasksAndInvalidate()
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.proxyConfigurations = proxies
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }
}
