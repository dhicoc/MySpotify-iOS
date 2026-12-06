import Foundation
import UIKit

@MainActor
final class ArtworkCache {
    static let shared = ArtworkCache()

    private let cache = URLCache(memoryCapacity: 24 * 1_024 * 1_024, diskCapacity: 0, diskPath: "myspotify-artwork")
    private let session: URLSession

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
        setLimit(UserDefaults.standard.object(forKey: "cacheLimitMB") as? Int ?? 512)
    }

    func setLimit(_ megabytes: Int) {
        cache.diskCapacity = megabytes * 1_024 * 1_024
    }

    var size: Int { cache.currentDiskUsage }

    func clear() {
        cache.removeAllCachedResponses()
    }

    func image(for url: URL) async throws -> UIImage {
        let request = URLRequest(url: url)
        if let cached = cache.cachedResponse(for: request), let image = UIImage(data: cached.data) {
            return image
        }
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let image = UIImage(data: data) else { throw URLError(.cannotDecodeContentData) }
        cache.storeCachedResponse(CachedURLResponse(response: response, data: data), for: request)
        return image
    }
}
