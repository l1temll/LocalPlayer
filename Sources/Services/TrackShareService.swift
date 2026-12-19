import Foundation
import AVFoundation

enum TrackShareResult: Sendable {
    case file(URL)
    case notDownloaded(fallbackURL: URL?)
}

final class TrackShareService: Sendable {
    static let shared = TrackShareService()

    private static let shareRootFolderName = "lplay_share"

    private final class ExportSessionBox: @unchecked Sendable {
        let session: AVAssetExportSession
        init(_ session: AVAssetExportSession) {
            self.session = session
        }
    }

    private init() {}

    static func cleanupExpiredFiles(maxAge: TimeInterval = 600) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(shareRootFolderName, isDirectory: true)
        guard fm.fileExists(atPath: dir.path),
              let entries = try? fm.contentsOfDirectory(
                  at: dir,
                  includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey],
                  options: [.skipsHiddenFiles]
              ) else { return }

        let cutoff = Date().addingTimeInterval(-maxAge)
        for item in entries {
            let vals = try? item.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
            let modified = vals?.contentModificationDate ?? vals?.creationDate ?? .distantPast
            if modified < cutoff {
                try? fm.removeItem(at: item)
            }
        }
    }

    static func removeShareDirectory(for url: URL) {
        let fm = FileManager.default
        let rootURL = fm.temporaryDirectory.appendingPathComponent(shareRootFolderName, isDirectory: true).standardizedFileURL
        let parentURL = url.deletingLastPathComponent().standardizedFileURL
        if parentURL.path != rootURL.path && parentURL.path.hasPrefix(rootURL.path + "/") {
            try? fm.removeItem(at: parentURL)
        } else if url.standardizedFileURL.path.hasPrefix(rootURL.path + "/") {
            try? fm.removeItem(at: url)
        }
    }

    func prepareShareItem(for track: Track) async -> TrackShareResult {
        await Task.detached(priority: .userInitiated) { [self] in
            Self.cleanupExpiredFiles(maxAge: 600)
            let baseName = self.sanitizedBaseFileName(for: track)

            // 1. Direct local audio file
            if let relPath = track.relativeAudioPath {
                let sourceURL = StorageManager.shared.resolveAudioURL(relativePath: relPath)
                if FileManager.default.fileExists(atPath: sourceURL.path) {
                    let ext = sourceURL.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let finalExt = ext.isEmpty ? "m4a" : ext
                    let uuidDir = self.makeShareSubdirectory()
                    let destURL = uuidDir.appendingPathComponent("\(baseName).\(finalExt)")
                    do {
                        try Task.checkCancellation()
                        try FileManager.default.copyItem(at: sourceURL, to: destURL)
                        let now = Date()
                        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: destURL.path)
                        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: uuidDir.path)
                        if Task.isCancelled {
                            try? FileManager.default.removeItem(at: uuidDir)
                            return .notDownloaded(fallbackURL: track.remoteURL.flatMap { URL(string: $0) })
                        }
                        return .file(destURL)
                    } catch {
                        try? FileManager.default.removeItem(at: uuidDir)
                    }
                }
            }

            // 2. Offline HLS package (.movpkg / .m3u8) -> try native M4A export
            if track.hlsBookmarkData != nil || track.hlsRelativePath != nil,
               let resolved = StorageManager.shared.resolveHLSAsset(
                   bookmarkData: track.hlsBookmarkData,
                   fallbackRelativePath: track.hlsRelativePath
               ) {
                let uuidDir = self.makeShareSubdirectory()
                let destURL = uuidDir.appendingPathComponent("\(baseName).m4a")
                let asset = AVURLAsset(url: resolved.url)
                if let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) {
                    let box = ExportSessionBox(exporter)
                    let succeeded: Bool
                    if #available(iOS 18.0, *) {
                        succeeded = await withTaskCancellationHandler {
                            do {
                                try await box.session.export(to: destURL, as: .m4a)
                                return !Task.isCancelled && FileManager.default.fileExists(atPath: destURL.path)
                            } catch {
                                return false
                            }
                        } onCancel: {
                            box.session.cancelExport()
                        }
                    } else {
                        box.session.outputURL = destURL
                        box.session.outputFileType = .m4a
                        let status = await withTaskCancellationHandler {
                            await withCheckedContinuation { (continuation: CheckedContinuation<AVAssetExportSession.Status, Never>) in
                                box.session.exportAsynchronously {
                                    continuation.resume(returning: box.session.status)
                                }
                            }
                        } onCancel: {
                            box.session.cancelExport()
                        }
                        succeeded = (status == .completed) && !Task.isCancelled && FileManager.default.fileExists(atPath: destURL.path)
                    }

                    if succeeded {
                        let now = Date()
                        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: destURL.path)
                        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: uuidDir.path)
                        return .file(destURL)
                    } else {
                        try? FileManager.default.removeItem(at: uuidDir)
                    }
                } else {
                    try? FileManager.default.removeItem(at: uuidDir)
                }
            }

            let fallbackURL = track.remoteURL.flatMap { URL(string: $0) }
            return .notDownloaded(fallbackURL: fallbackURL)
        }.value
    }

    private func makeShareSubdirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(Self.shareRootFolderName, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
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
        let truncated = truncateToUTF8Bytes(String(combined.prefix(120)), maxBytes: 240)
        return truncated.isEmpty ? "lplay_track" : truncated
    }

    private func truncateToUTF8Bytes(_ text: String, maxBytes: Int) -> String {
        var total = 0
        var endIndex = text.startIndex
        for idx in text.indices {
            let chBytes = String(text[idx]).utf8.count
            if total + chBytes > maxBytes { break }
            total += chBytes
            endIndex = text.index(after: idx)
        }
        return String(text[..<endIndex]).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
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
