import Foundation
import UIKit
import ImageIO
import CryptoKit
import AVFoundation

/// Thread-safety: all stored URL properties are immutable `let` constants,
/// `NSCache` is thread-safe per Foundation documentation, and `FileManager.default`
/// is thread-safe when used without assigning a delegate.
final class StorageManager: @unchecked Sendable {
    static let shared = StorageManager()

    let appSupportDirectory: URL
    let musicDirectory: URL
    let artworkDirectory: URL
    let databaseURL: URL
    let queueStateURL: URL

    private let thumbCache = NSCache<NSString, UIImage>()
    private let imageCache = NSCache<NSString, UIImage>()
    private let fileManager = FileManager.default
    private let dirSetupLock = NSLock()
    private var didExcludeBaseDirectories = false

    private static let byteCountFormatterLock = NSLock()
    private static let byteCountFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter
    }()

    private init() {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        self.appSupportDirectory = base.appendingPathComponent("LocalPlayer", isDirectory: true)
        self.musicDirectory = appSupportDirectory.appendingPathComponent("Music", isDirectory: true)
        self.artworkDirectory = appSupportDirectory.appendingPathComponent("Artwork", isDirectory: true)
        self.databaseURL = appSupportDirectory.appendingPathComponent("library.sqlite")
        self.queueStateURL = appSupportDirectory.appendingPathComponent("queue_state.json")

        thumbCache.countLimit = 320
        thumbCache.totalCostLimit = 30 * 1024 * 1024
        imageCache.countLimit = 40
        imageCache.totalCostLimit = 40 * 1024 * 1024

        ensureDirectoriesExist()

        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.thumbCache.removeAllObjects()
            self?.imageCache.removeAllObjects()
        }
    }

    func ensureDirectoriesExist() {
        dirSetupLock.lock()
        defer { dirSetupLock.unlock() }
        var createdAny = false
        for dir in [appSupportDirectory, musicDirectory, artworkDirectory] {
            if !fileManager.fileExists(atPath: dir.path) {
                try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
                createdAny = true
            }
        }
        if !didExcludeBaseDirectories || createdAny {
            excludeFromBackup(musicDirectory)
            excludeFromBackup(artworkDirectory)
            didExcludeBaseDirectories = true
        }
    }

    func excludeFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    func applyFileProtection(_ url: URL) {
        try? fileManager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
    }

    // MARK: - Relative Path & Disk Verification

    func resolveAudioURL(relativePath: String) -> URL {
        musicDirectory.appendingPathComponent(relativePath)
    }

    func resolveArtworkURL(relativePath: String) -> URL {
        artworkDirectory.appendingPathComponent(relativePath)
    }

    func relativeHomePath(for url: URL) -> String? {
        let homePath = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
        let targetPath = url.standardizedFileURL.path
        guard targetPath.hasPrefix(homePath + "/") else { return nil }
        return String(targetPath.dropFirst(homePath.count + 1))
    }

    func resolveHomeRelativeURL(_ relativePath: String) -> URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(relativePath)
    }

    func verifyAudioExistsOnDisk(for track: Track) -> Bool {
        if let rel = track.relativeAudioPath {
            let url = resolveAudioURL(relativePath: rel)
            if fileManager.fileExists(atPath: url.path) {
                return true
            }
        }
        if let rel = track.hlsRelativePath, !rel.isEmpty {
            let candidate = resolveHomeRelativeURL(rel)
            if fileManager.fileExists(atPath: candidate.path) {
                return true
            }
        }
        if let data = track.hlsBookmarkData, resolveHLSBookmark(data) != nil {
            return true
        }
        return false
    }

    func resolveHLSAsset(
        bookmarkData: Data?,
        fallbackRelativePath: String?,
        refreshBookmark: Bool = false
    ) -> (url: URL, refreshedBookmark: Data?, relativePath: String?)? {
        if let data = bookmarkData, let resolved = resolveHLSBookmark(data) {
            let rel = fallbackRelativePath ?? relativeHomePath(for: resolved.url)
            return (resolved.url, resolved.refreshedBookmark, rel)
        }
        if let rel = fallbackRelativePath, !rel.isEmpty {
            let candidate = resolveHomeRelativeURL(rel)
            if fileManager.fileExists(atPath: candidate.path) {
                let freshBookmark = refreshBookmark ? makeHLSBookmark(for: candidate) : nil
                return (candidate, freshBookmark, rel)
            }
        }
        return nil
    }

    func resolveHLSBookmark(_ data: Data) -> (url: URL, refreshedBookmark: Data?)? {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }
        guard fileManager.fileExists(atPath: url.path) else {
            return nil
        }
        if isStale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            return (url, fresh)
        }
        return (url, nil)
    }

    func makeHLSBookmark(for location: URL) -> Data? {
        excludeFromBackup(location)
        return try? location.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// Inspects the first bytes of a downloaded file to reject HTML/JSON error pages
    /// and detect the real audio container extension.
    func validateAudioFileHeader(at url: URL, expectedExtension: String) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let header = (try? handle.read(upToCount: 64)) ?? Data()
        guard header.count >= 12 else { return nil }

        let bytes = [UInt8](header)

        if let prefixText = String(data: header.prefix(32), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() {
            if prefixText.hasPrefix("<!doctype")
                || prefixText.hasPrefix("<html")
                || prefixText.hasPrefix("<?xml")
                || prefixText.hasPrefix("{")
                || prefixText.hasPrefix("[") {
                return nil
            }
        }

        // ISO Base Media File Format (MP4 / M4A): bytes 4..7 == "ftyp"
        if bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
            let exp = expectedExtension.lowercased()
            return (exp == "mp4") ? "mp4" : "m4a"
        }

        // MP3 with ID3 tag ("ID3")
        if bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33 {
            return "mp3"
        }
        // MPEG Audio / ADTS AAC frame sync (0xFF 0xE0+)
        if bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0 {
            let layerBits = (bytes[1] >> 1) & 0x03
            if layerBits == 0 {
                return "aac"
            }
            return "mp3"
        }

        // FLAC ("fLaC")
        if bytes[0] == 0x66 && bytes[1] == 0x4C && bytes[2] == 0x61 && bytes[3] == 0x43 {
            return "flac"
        }

        // WAV ("RIFF....WAVE")
        if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46,
           bytes[8] == 0x57 && bytes[9] == 0x41 && bytes[10] == 0x56 && bytes[11] == 0x45 {
            return "wav"
        }

        // AIFF ("FORM")
        if bytes[0] == 0x46 && bytes[1] == 0x4F && bytes[2] == 0x52 && bytes[3] == 0x4D {
            return "aiff"
        }

        // CAF ("caff")
        if bytes[0] == 0x63 && bytes[1] == 0x61 && bytes[2] == 0x66 && bytes[3] == 0x66 {
            return "caf"
        }

        // Reject WebM / Matroska and Ogg / Opus containers not supported by AVPlayer
        if (bytes[0] == 0x1A && bytes[1] == 0x45 && bytes[2] == 0xDF && bytes[3] == 0xA3)
            || (bytes[0] == 0x4F && bytes[1] == 0x67 && bytes[2] == 0x67 && bytes[3] == 0x53) {
            return nil
        }

        let fallback = expectedExtension.lowercased()
        let allowedFallback: Set<String> = ["m4a", "mp3", "mp4", "aac", "flac", "wav", "aiff", "caf"]
        return allowedFallback.contains(fallback) ? fallback : nil
    }

    func saveAudioFile(from tempURL: URL, preferredExtension: String) throws -> (relativePath: String, fileSize: Int64) {
        ensureDirectoriesExist()
        let ext = preferredExtension.isEmpty ? "m4a" : preferredExtension.lowercased()
        let filename = "\(UUID().uuidString).\(ext)"
        let destURL = musicDirectory.appendingPathComponent(filename)

        if fileManager.fileExists(atPath: destURL.path) {
            try fileManager.removeItem(at: destURL)
        }
        try fileManager.moveItem(at: tempURL, to: destURL)
        applyFileProtection(destURL)
        excludeFromBackup(destURL)

        let attrs = try? fileManager.attributesOfItem(atPath: destURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return (filename, size)
    }

    func copyAudioFile(from sourceURL: URL, preferredExtension: String) throws -> (relativePath: String, fileSize: Int64) {
        ensureDirectoriesExist()
        let ext = preferredExtension.isEmpty ? "m4a" : preferredExtension.lowercased()
        let filename = "\(UUID().uuidString).\(ext)"
        let destURL = musicDirectory.appendingPathComponent(filename)

        if fileManager.fileExists(atPath: destURL.path) {
            try fileManager.removeItem(at: destURL)
        }
        try fileManager.copyItem(at: sourceURL, to: destURL)
        applyFileProtection(destURL)
        excludeFromBackup(destURL)

        let attrs = try? fileManager.attributesOfItem(atPath: destURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return (filename, size)
    }

    func deleteAudio(for track: Track) {
        if let rel = track.relativeAudioPath {
            let url = resolveAudioURL(relativePath: rel)
            try? fileManager.removeItem(at: url)
        }
        var removedHLSPath: String?
        if let rel = track.hlsRelativePath, !rel.isEmpty {
            let candidate = resolveHomeRelativeURL(rel)
            if fileManager.fileExists(atPath: candidate.path) {
                try? fileManager.removeItem(at: candidate)
                removedHLSPath = candidate.standardizedFileURL.path
            }
        }
        if let data = track.hlsBookmarkData, let resolved = resolveHLSBookmark(data) {
            if resolved.url.standardizedFileURL.path != removedHLSPath {
                try? fileManager.removeItem(at: resolved.url)
            }
        }
    }

    func deleteAudioFile(relativePath: String) {
        let url = resolveAudioURL(relativePath: relativePath)
        try? fileManager.removeItem(at: url)
    }

    func deleteAllMedia(for track: Track) {
        deleteAudio(for: track)
        if let relArt = track.relativeArtworkPath {
            evictArtworkFromMemory(relativePath: relArt)
            let artURL = resolveArtworkURL(relativePath: relArt)
            try? fileManager.removeItem(at: artURL)
        }
    }

    @discardableResult
    func cleanupOrphanedFiles(
        referencedAudioPaths: Set<String>,
        referencedArtworkPaths: Set<String>,
        referencedArtistArtworkFilenames: Set<String>? = nil
    ) -> Int {
        var removed = 0
        if let musicFiles = try? fileManager.contentsOfDirectory(at: musicDirectory, includingPropertiesForKeys: nil) {
            for file in musicFiles where !referencedAudioPaths.contains(file.lastPathComponent) {
                if (try? fileManager.removeItem(at: file)) != nil {
                    removed += 1
                }
            }
        }
        if let artFiles = try? fileManager.contentsOfDirectory(at: artworkDirectory, includingPropertiesForKeys: nil) {
            for file in artFiles {
                let name = file.lastPathComponent
                if name.hasPrefix("artist_") {
                    guard let referencedArtist = referencedArtistArtworkFilenames,
                          !referencedArtist.contains(name) else {
                        continue
                    }
                } else if referencedArtworkPaths.contains(name) {
                    continue
                }
                evictArtworkFromMemory(relativePath: name)
                if (try? fileManager.removeItem(at: file)) != nil {
                    removed += 1
                }
            }
        }
        return removed
    }

    func sha256(for fileURL: URL) -> String? {
        guard let stream = InputStream(url: fileURL) else { return nil }
        stream.open()
        defer { stream.close() }

        var hasher = SHA256()
        let bufferSize = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }

        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read < 0 { return nil }
            if read == 0 { break }
            hasher.update(data: Data(bytesNoCopy: buffer, count: read, deallocator: .none))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Downsampled Artwork Cache

    private func bitmapMemoryCost(for image: UIImage) -> Int {
        if let cg = image.cgImage {
            return max(cg.bytesPerRow * cg.height, 1)
        }
        let w = Int(image.size.width * image.scale)
        let h = Int(image.size.height * image.scale)
        return max(w * h * 4, 1)
    }

    private func cacheKey(for relativePath: String, isThumb: Bool) -> NSString {
        "\(relativePath)#\(isThumb ? "t" : "f")" as NSString
    }

    private func evictArtworkFromMemory(relativePath: String) {
        thumbCache.removeObject(forKey: cacheKey(for: relativePath, isThumb: true))
        imageCache.removeObject(forKey: cacheKey(for: relativePath, isThumb: false))
    }

    private func sanitizedArtworkStem(_ raw: String) -> String {
        let allowed = raw.unicodeScalars.filter { scalar in
            (scalar.value >= 48 && scalar.value <= 57)
            || (scalar.value >= 65 && scalar.value <= 90)
            || (scalar.value >= 97 && scalar.value <= 122)
            || scalar == "_" || scalar == "-"
        }
        let cleaned = String(String.UnicodeScalarView(allowed))
        if !cleaned.isEmpty {
            return cleaned
        }
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    func saveDownsampledArtwork(data: Data, trackID: String, maxPixelSize: Int = 500) -> String? {
        guard let image = downsample(data: data, maxPixelSize: maxPixelSize),
              let jpeg = image.jpegData(compressionQuality: 0.82) else {
            return nil
        }
        ensureDirectoriesExist()
        let filename = "\(sanitizedArtworkStem(trackID)).jpg"
        let dest = artworkDirectory.appendingPathComponent(filename)
        do {
            try jpeg.write(to: dest, options: .atomic)
            applyFileProtection(dest)
            excludeFromBackup(dest)
            let cost = bitmapMemoryCost(for: image)
            let thumbKey = cacheKey(for: filename, isThumb: true)
            let fullKey = cacheKey(for: filename, isThumb: false)
            if maxPixelSize <= 180 {
                imageCache.removeObject(forKey: fullKey)
                thumbCache.setObject(image, forKey: thumbKey, cost: cost)
            } else {
                thumbCache.removeObject(forKey: thumbKey)
                imageCache.setObject(image, forKey: fullKey, cost: cost)
            }
            return filename
        } catch {
            return nil
        }
    }

    func cachedArtwork(relativePath: String, maxPixelSize: Int = 500) -> UIImage? {
        let fullKey = cacheKey(for: relativePath, isThumb: false)
        if maxPixelSize <= 180 {
            let thumbKey = cacheKey(for: relativePath, isThumb: true)
            return thumbCache.object(forKey: thumbKey) ?? imageCache.object(forKey: fullKey)
        }
        return imageCache.object(forKey: fullKey)
    }

    func loadArtwork(relativePath: String, maxPixelSize: Int = 500) -> UIImage? {
        let isThumb = maxPixelSize <= 180
        let thumbKey = cacheKey(for: relativePath, isThumb: true)
        let fullKey = cacheKey(for: relativePath, isThumb: false)
        if isThumb {
            if let cached = thumbCache.object(forKey: thumbKey) ?? imageCache.object(forKey: fullKey) {
                return cached
            }
        } else if let cached = imageCache.object(forKey: fullKey) {
            return cached
        }

        let url = resolveArtworkURL(relativePath: relativePath)
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        guard let image = downsample(data: data, maxPixelSize: maxPixelSize) else { return nil }
        let cost = bitmapMemoryCost(for: image)
        if isThumb {
            thumbCache.setObject(image, forKey: thumbKey, cost: cost)
        } else {
            imageCache.setObject(image, forKey: fullKey, cost: cost)
        }
        return image
    }

    /// Validates that an audio asset on disk is actually decodable by AVFoundation / AVAudioFile.
    /// Returns `nil` when valid, or a short error description when corrupted/unplayable.
    static func validateAudioDecodability(at url: URL, fileExtension: String? = nil) async -> String? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return "Файл не найден на диске"
        }

        if !isDir.boolValue {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size < 4096 {
                return "Пустой или слишком маленький аудиофайл"
            }
        }

        let asset = AVURLAsset(url: url)
        do {
            let isPlayable = try await asset.load(.isPlayable)
            guard isPlayable else {
                return "Файл не воспроизводится iOS (isPlayable = false)"
            }
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard !audioTracks.isEmpty else {
                return "В файле отсутствует аудиодорожка"
            }
            let durationCM = try await asset.load(.duration)
            let seconds = durationCM.seconds
            guard seconds.isFinite && seconds > 1.0 else {
                return "Некорректная длительность аудиофайла"
            }
        } catch {
            return "Повреждённый контейнер: \(error.localizedDescription)"
        }

        let ext = (fileExtension ?? url.pathExtension).lowercased()
        let directFileExtensions: Set<String> = ["m4a", "mp3", "mp4"]
        if !isDir.boolValue && directFileExtensions.contains(ext) {
            do {
                let audioFile = try AVAudioFile(forReading: url)
                let frameCount = min(AVAudioFrameCount(4096), AVAudioFrameCount(max(audioFile.length, 0)))
                if frameCount > 0,
                   let buffer = AVAudioPCMBuffer(pcmFormat: audioFile.processingFormat, frameCapacity: frameCount) {
                    try audioFile.read(into: buffer)
                    if buffer.frameLength == 0 {
                        return "Не удалось декодировать аудиофреймы"
                    }
                }
            } catch {
                return "Ошибка декодирования аудио: \(error.localizedDescription)"
            }
        }

        return nil
    }

    func downsample(data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOpts as CFDictionary) else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    func clearArtworkCache() {
        clearArtworkCache(preserving: [])
    }

    func clearArtworkCache(preserving preservedFilenames: Set<String>) {
        thumbCache.removeAllObjects()
        imageCache.removeAllObjects()
        if let files = try? fileManager.contentsOfDirectory(at: artworkDirectory, includingPropertiesForKeys: nil) {
            for f in files where !preservedFilenames.contains(f.lastPathComponent) {
                try? fileManager.removeItem(at: f)
            }
        }
    }

    // MARK: - Disk Metrics

    func totalMusicBytes() -> Int64 {
        directorySize(musicDirectory)
    }

    func totalArtworkBytes() -> Int64 {
        directorySize(artworkDirectory)
    }

    func availableDeviceBytes() -> Int64 {
        let values = try? appSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    private func directorySize(_ dir: URL) -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else {
                continue
            }
            total += Int64(size)
        }
        return total
    }

    static func formatBytes(_ bytes: Int64) -> String {
        byteCountFormatterLock.lock()
        defer { byteCountFormatterLock.unlock() }
        return byteCountFormatter.string(fromByteCount: bytes)
    }
}
