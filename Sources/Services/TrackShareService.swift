import Foundation
import AVFoundation

enum TrackShareResult: Sendable {
    case file(URL)
    case notDownloaded(fallbackURL: URL?)
}

final class TrackShareService: Sendable {
    static let shared = TrackShareService()

    private init() {}

    func prepareShareItem(for track: Track) async -> TrackShareResult {
        await Task.detached(priority: .userInitiated) { [self] in
            let shareDir = self.shareTempDirectory()
            self.cleanupExpiredFiles(in: shareDir, maxAgeSeconds: 600)

            let baseName = self.sanitizedBaseFileName(for: track)

            // 1. Direct local audio file
            if let relPath = track.relativeAudioPath {
                let sourceURL = StorageManager.shared.resolveAudioURL(relativePath: relPath)
                if FileManager.default.fileExists(atPath: sourceURL.path) {
                    let ext = sourceURL.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let finalExt = ext.isEmpty ? "m4a" : ext
                    let destURL = shareDir.appendingPathComponent("\(baseName).\(finalExt)")
                    do {
                        if FileManager.default.fileExists(atPath: destURL.path) {
                            try? FileManager.default.removeItem(at: destURL)
                        }
                        try FileManager.default.copyItem(at: sourceURL, to: destURL)
                        return .file(destURL)
                    } catch {
                        // Fall through to fallback
                    }
                }
            }

            // 2. Offline HLS package (.movpkg / .m3u8) -> try native M4A export
            if track.hlsBookmarkData != nil || track.hlsRelativePath != nil,
               let resolved = StorageManager.shared.resolveHLSAsset(
                   bookmarkData: track.hlsBookmarkData,
                   fallbackRelativePath: track.hlsRelativePath
               ) {
                let destURL = shareDir.appendingPathComponent("\(baseName).m4a")
                if FileManager.default.fileExists(atPath: destURL.path) {
                    try? FileManager.default.removeItem(at: destURL)
                }
                let asset = AVURLAsset(url: resolved.url)
                if let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) {
                    exporter.outputURL = destURL
                    exporter.outputFileType = .m4a
                    let status = await withCheckedContinuation { (continuation: CheckedContinuation<AVAssetExportSession.Status, Never>) in
                        exporter.exportAsynchronously {
                            continuation.resume(returning: exporter.status)
                        }
                    }
                    if status == .completed && FileManager.default.fileExists(atPath: destURL.path) {
                        return .file(destURL)
                    }
                }
            }

            let fallbackURL = track.remoteURL.flatMap { URL(string: $0) }
            return .notDownloaded(fallbackURL: fallbackURL)
        }.value
    }

    private func shareTempDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lplay_share", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func cleanupExpiredFiles(in directory: URL, maxAgeSeconds: TimeInterval) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let cutoff = Date().addingTimeInterval(-maxAgeSeconds)
        for item in entries {
            let vals = try? item.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
            let modified = vals?.contentModificationDate ?? vals?.creationDate ?? .distantPast
            if modified < cutoff {
                try? fm.removeItem(at: item)
            }
        }
    }

    private func sanitizedBaseFileName(for track: Track) -> String {
        let cleanArtist = sanitizeFileComponent(track.displayArtist)
        let cleanTitle = sanitizeFileComponent(track.displayTitle)
        let combined: String
        if cleanArtist.isEmpty && cleanTitle.isEmpty {
            combined = "lplay_track"
        } else if cleanArtist.isEmpty {
            combined = cleanTitle
        } else if cleanTitle.isEmpty {
            combined = cleanArtist
        } else {
            combined = "\(cleanArtist) - \(cleanTitle)"
        }
        return String(combined.prefix(120))
    }

    private func sanitizeFileComponent(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
            .union(.newlines)
            .union(.controlCharacters)
        let parts = raw.components(separatedBy: forbidden)
        let joined = parts.joined(separator: " ")
        let collapsed = joined.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return collapsed.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }
}
