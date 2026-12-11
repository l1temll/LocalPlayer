import Foundation

enum ProviderError: LocalizedError {
    case invalidURL
    case clientIDUnavailable
    case streamUnavailable(String)
    case httpStatus(Int, String)
    case parseFailed(String)
    case providerDisabled(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Некорректная ссылка"
        case .clientIDUnavailable:
            return "Не удалось получить client_id SoundCloud"
        case .streamUnavailable(let msg):
            return "Поток недоступен: \(msg)"
        case .httpStatus(let code, let msg):
            return "HTTP \(code): \(msg)"
        case .parseFailed(let msg):
            return "Ошибка разбора ответа: \(msg)"
        case .providerDisabled(let msg):
            return msg
        }
    }
}

protocol RemoteMediaProvider: Sendable {
    var id: String { get }
    var displayName: String { get }

    func canHandle(url: URL) -> Bool
    func search(query: String) async throws -> [RemoteTrack]
    func searchPage(query: String, cursor: String?) async throws -> RemoteSearchPage
    func resolvePlaylist(url: URL) async throws -> RemotePlaylist
    func resolvePlaybackAsset(trackID: String, remoteURL: URL?) async throws -> PlaybackAsset
    func resolvePlaybackAsset(trackID: String, remoteURL: URL?, preferredQuality: AudioQualityTier) async throws -> PlaybackAsset
    func relatedTracks(trackID: String) async throws -> [RemoteTrack]
}

extension RemoteMediaProvider {
    func relatedTracks(trackID: String) async throws -> [RemoteTrack] { [] }
    func searchPage(query: String, cursor: String?) async throws -> RemoteSearchPage {
        let items = try await search(query: query)
        return RemoteSearchPage(tracks: items, nextCursor: nil)
    }
    func resolvePlaybackAsset(trackID: String, remoteURL: URL?, preferredQuality: AudioQualityTier) async throws -> PlaybackAsset {
        try await resolvePlaybackAsset(trackID: trackID, remoteURL: remoteURL)
    }
}
