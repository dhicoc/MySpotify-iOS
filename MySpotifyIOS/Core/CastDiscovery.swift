import Foundation
import Network
import Observation

@MainActor
@Observable
final class CastDiscovery {
    struct Speaker: Identifiable, Equatable {
        let id: String
        let name: String
    }
    static func normalizedID(_ id: String) -> String {
        id.lowercased().replacingOccurrences(of: "-", with: "")
    }
    private(set) var speakers: [Speaker] = []
    private(set) var errorMessage: String?
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        errorMessage = nil
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_googlecast._tcp", domain: "local."), using: .tcp)
        self.browser = browser
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            Task { @MainActor in
                guard let self, let browser, self.browser === browser else { return }
                switch state {
                case .failed(let error), .waiting(let error): self.errorMessage = error.localizedDescription
                case .ready: self.errorMessage = nil
                default: break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            Task { @MainActor in
                guard let self, let browser, self.browser === browser else { return }
                var speakers: [String: Speaker] = [:]
                for result in results {
                    guard case let .service(instance, _, _, _) = result.endpoint else { continue }
                    var name = instance
                    var id = instance
                    if case let .bonjour(record) = result.metadata {
                        name = record.dictionary["fn"] ?? instance
                        id = record.dictionary["id"] ?? instance
                    }
                    speakers[id] = Speaker(id: id, name: name)
                }
                self.speakers = speakers.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
        }
        browser.start(queue: .main)
    }

    func stop() {
        browser?.cancel()
        browser = nil
        speakers = []
    }

    static func target(for speaker: Speaker, devices: [SpotifyDevice]) -> SpotifyDevice? {
        let eligible = devices.filter { !$0.isRestricted && $0.id != nil }
        if let exact = eligible.first(where: { $0.id.map(normalizedID) == normalizedID(speaker.id) }) {
            return exact
        }
        let named = eligible.filter {
            ["speaker", "tv", "castvideo", "castaudio", "chromecast"].contains($0.type.lowercased())
                && $0.name.caseInsensitiveCompare(speaker.name) == .orderedSame
        }
        return named.count == 1 ? named[0] : nil
    }
}
