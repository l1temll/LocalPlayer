import Foundation

enum ProviderError: LocalizedError {
    case invalidURL
    case clientIDUnavailable
    case streamUnavailable(String)
    case httpStatus(Int, String)
    case parseFailed(String)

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
        }
    }
}

protocol RemoteMediaProvider: Sendable {
    var id: String { get }
    var displayName: String { get }

    func canHandle(url: URL) -> Bool
    func search(query: String) async throws -> [RemoteTrack]
    func resolvePlaylist(url: URL) async throws -> RemotePlaylist
    func resolvePlaybackAsset(trackID: String, remoteURL: URL?) async throws -> PlaybackAsset
    func relatedTracks(trackID: String) async throws -> [RemoteTrack]
}

extension RemoteMediaProvider {
    func relatedTracks(trackID: String) async throws -> [RemoteTrack] { [] }
}
