import Foundation
import AVFoundation

struct LocalImportSummary: Sendable {
    var importedCount: Int = 0
    var restoredCount: Int = 0
    var duplicateCount: Int = 0
    var failedCount: Int = 0
    var lastErrorMessage: String? = nil
    var failedReasons: [String] = []
}

enum LocalImportError: LocalizedError, Sendable {
    case unreadableFile
    case insufficientDiskSpace
    case unplayableAudio

    var errorDescription: String? {
        switch self {
        case .unreadableFile: return "Не удалось прочитать файл"
        case .insufficientDiskSpace: return "Недостаточно свободного места на iPhone"
        case .unplayableAudio: return "Файл повреждён или формат не поддерживается iOS"
        }
    }
}

final class LocalImportService: Sendable {
    static let shared = LocalImportService()

    private let supportedExtensions: Set<String> = [
        "m4a", "mp3", "flac", "wav", "aac", "alac", "aiff", "aif", "caf", "mp4"
    ]

    private init() {}

    func importURLs(_ urls: [URL], intoPlaylistID playlistID: String? = nil) async -> LocalImportSummary {
        var summary = LocalImportSummary()
        var importedTrackIDs: [String] = []

        outer: for rawURL in urls {
            do {
                try Task.checkCancellation()
            } catch {
                break outer
            }

            let accessed = rawURL.startAccessingSecurityScopedResource()
            defer {
                if accessed { rawURL.stopAccessingSecurityScopedResource() }
            }

            let filesToImport = collectAudioFiles(at: rawURL)
            for fileURL in filesToImport {
                do {
                    try Task.checkCancellation()
                    let outcome = try await importSingleFile(fileURL)
                    importedTrackIDs.append(outcome.track.id)
                    switch outcome.kind {
                    case .imported:
                        summary.importedCount += 1
                    case .restored:
                        summary.restoredCount += 1
                    case .duplicate:
                        summary.duplicateCount += 1
                    }
                } catch is CancellationError {
                    break outer
                } catch {
                    summary.failedCount += 1
                    let msg = error.localizedDescription
                    summary.lastErrorMessage = msg
                    if summary.failedReasons.count < 5 {
                        summary.failedReasons.append("\(fileURL.lastPathComponent): \(msg)")
                    }
                }
            }
        }

        if let pid = playlistID, !importedTrackIDs.isEmpty {
            DatabaseManager.shared.addTracksToPlaylist(playlistID: pid, trackIDs: importedTrackIDs)
        }
        return summary
    }

    private func collectAudioFiles(at url: URL) -> [URL] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }

        if !isDir.boolValue {
            let ext = url.pathExtension.lowercased()
            return supportedExtensions.contains(ext) ? [url] : []
        }

        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var found: [URL] = []
        for case let fileURL as URL in enumerator {
            if Task.isCancelled { break }
            let isRegular = (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            guard isRegular else { continue }
            let ext = fileURL.pathExtension.lowercased()
            if supportedExtensions.contains(ext) {
                found.append(fileURL)
            }
        }
        return found.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private enum ImportOutcomeKind {
        case imported
        case restored
        case duplicate
    }

    private func resolvedAvailableBytes() -> Int64? {
        let primary = StorageManager.shared.availableDeviceBytes()
        if primary > 0 { return primary }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        if let vals = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            if let important = vals.volumeAvailableCapacityForImportantUsage, important > 0 {
                return important
            }
            if let available = vals.volumeAvailableCapacity, available >= 0 {
                return Int64(available)
            }
        }
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()),
           let free = attrs[.systemFreeSize] as? NSNumber {
            return free.int64Value
        }
        return nil
    }

    private func ensureEnoughDiskSpace(for fileURL: URL) throws {
        let fileSize = Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let reserveBytes: Int64 = 200 * 1024 * 1024
        if let freeBytes = resolvedAvailableBytes(), freeBytes < (fileSize + reserveBytes) {
            throw LocalImportError.insufficientDiskSpace
        }
    }

    private func validatePlayableAudio(at url: URL) async throws -> AVURLAsset {
        let asset = AVURLAsset(url: url)
        let isReadable = (try? await asset.load(.isReadable)) ?? false
        guard isReadable else {
            throw LocalImportError.unplayableAudio
        }
        let isPlayable = (try? await asset.load(.isPlayable)) ?? false
        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        guard isPlayable && !audioTracks.isEmpty else {
            throw LocalImportError.unplayableAudio
        }
        return asset
    }

    private func importSingleFile(_ fileURL: URL) async throws -> (track: Track, kind: ImportOutcomeKind) {
        try Task.checkCancellation()
        guard let hash = StorageManager.shared.sha256(for: fileURL) else {
            throw LocalImportError.unreadableFile
        }

        let ext = fileURL.pathExtension.lowercased()

        if let existing = DatabaseManager.shared.fetchTrack(byContentHash: hash) {
            if StorageManager.shared.verifyAudioExistsOnDisk(for: existing) {
                return (existing, .duplicate)
            }

            try Task.checkCancellation()
            try ensureEnoughDiskSpace(for: fileURL)
            // Validate source readability BEFORE copying large files
            _ = try await validatePlayableAudio(at: fileURL)
            try Task.checkCancellation()

            let saved = try StorageManager.shared.copyAudioFile(from: fileURL, preferredExtension: ext)
            let localURL = StorageManager.shared.resolveAudioURL(relativePath: saved.relativePath)

            let asset: AVURLAsset
            do {
                asset = try await validatePlayableAudio(at: localURL)
            } catch {
                StorageManager.shared.deleteAudioFile(relativePath: saved.relativePath)
                throw error
            }

            if existing.relativeArtworkPath == nil, let metadata = try? await asset.load(.commonMetadata) {
                for item in metadata where item.commonKey == .commonKeyArtwork {
                    try Task.checkCancellation()
                    if let data = try? await item.load(.dataValue), !data.isEmpty,
                       let relArt = StorageManager.shared.saveDownsampledArtwork(data: data, trackID: existing.id) {
                        DatabaseManager.shared.updateArtworkPath(trackID: existing.id, relativeArtworkPath: relArt)
                        break
                    }
                }
            }

            DatabaseManager.shared.updateDownloadState(
                trackID: existing.id,
                state: .downloaded,
                clearMediaPaths: true
            )
            DatabaseManager.shared.updateDownloadState(
                trackID: existing.id,
                state: .downloaded,
                relativeAudioPath: saved.relativePath,
                format: ext.uppercased(),
                fileSize: saved.fileSize,
                error: nil
            )
            let restoredTrack = DatabaseManager.shared.fetchTrack(id: existing.id) ?? existing
            return (restoredTrack, .restored)
        }

        try Task.checkCancellation()
        try ensureEnoughDiskSpace(for: fileURL)
        // Validate source readability BEFORE copying large files
        _ = try await validatePlayableAudio(at: fileURL)
        try Task.checkCancellation()

        let saved = try StorageManager.shared.copyAudioFile(from: fileURL, preferredExtension: ext)
        let localURL = StorageManager.shared.resolveAudioURL(relativePath: saved.relativePath)

        let asset: AVURLAsset
        do {
            asset = try await validatePlayableAudio(at: localURL)
        } catch {
            StorageManager.shared.deleteAudioFile(relativePath: saved.relativePath)
            throw error
        }

        let cmDuration = (try? await asset.load(.duration)) ?? .zero
        let durationSec = cmDuration.seconds.isFinite && cmDuration.seconds > 0 ? cmDuration.seconds : 0

        var title = fileURL.deletingPathExtension().lastPathComponent
        var artist = "Локальный файл"
        var album = ""
        var genre = ""
        var artworkData: Data?

        if let metadata = try? await asset.load(.commonMetadata) {
            for item in metadata {
                try Task.checkCancellation()
                guard let key = item.commonKey else { continue }
                switch key {
                case .commonKeyTitle:
                    if let val = try? await item.load(.stringValue), !val.isEmpty { title = val }
                case .commonKeyArtist:
                    if let val = try? await item.load(.stringValue), !val.isEmpty { artist = val }
                case .commonKeyAlbumName:
                    if let val = try? await item.load(.stringValue), !val.isEmpty { album = val }
                case .commonKeyType:
                    if let val = try? await item.load(.stringValue), !val.isEmpty { genre = val }
                case .commonKeyArtwork:
                    if let data = try? await item.load(.dataValue), !data.isEmpty { artworkData = data }
                default:
                    break
                }
            }
        }

        if artist == "Локальный файл" && title.contains(" - ") {
            let parts = title.components(separatedBy: " - ")
            if parts.count >= 2 {
                artist = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                title = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        let trackID = UUID().uuidString
        var relArtwork: String?
        if let art = artworkData {
            relArtwork = StorageManager.shared.saveDownsampledArtwork(data: art, trackID: trackID)
        }

        let track = Track(
            id: trackID,
            title: title,
            artist: artist,
            album: album,
            duration: durationSec,
            genre: genre,
            tags: "",
            sourceID: "local",
            remoteID: hash,
            remoteURL: nil,
            artworkRemoteURL: nil,
            relativeArtworkPath: relArtwork,
            relativeAudioPath: saved.relativePath,
            hlsBookmarkData: nil,
            hlsRelativePath: nil,
            contentHash: hash,
            format: ext.uppercased(),
            fileSize: saved.fileSize,
            downloadState: .downloaded,
            downloadError: nil,
            dateAdded: Date().timeIntervalSince1970
        )

        let stored = DatabaseManager.shared.upsertTrack(track)
        return (stored, .imported)
    }
}
