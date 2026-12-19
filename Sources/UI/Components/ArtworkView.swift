import SwiftUI
import UIKit
import CryptoKit

actor ArtworkDownloadCoordinator {
    static let shared = ArtworkDownloadCoordinator()

    @MainActor
    static var onArtworkCached: ((_ trackID: String, _ relativePath: String) -> Void)?

    private var inFlight: [String: (id: UUID, task: Task<String?, Never>)] = [:]

    func fetchAndCache(trackID: String, url: URL) async -> String? {
        let key = "\(trackID)|\(url.absoluteString)"
        if let existing = inFlight[key] {
            return await existing.task.value
        }
        let token = UUID()
        let task = Task.detached(priority: .utility) { () -> String? in
            guard !Task.isCancelled else { return nil }
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                return nil
            }
            guard !Task.isCancelled else { return nil }
            if let relPath = StorageManager.shared.saveDownsampledArtwork(data: data, trackID: trackID) {
                DatabaseManager.shared.updateArtworkPath(trackID: trackID, relativeArtworkPath: relPath)
                return relPath
            }
            return nil
        }
        inFlight[key] = (id: token, task: task)
        let result = await task.value
        if inFlight[key]?.id == token {
            inFlight.removeValue(forKey: key)
        }
        return result
    }
}

struct ArtworkView: View {
    let track: Track?
    var cornerRadius: CGFloat = 8
    var size: CGFloat = 50
    var height: CGFloat? = nil
    var showBorder: Bool = true

    @State private var loadedArtwork: (trackID: String, image: UIImage)?

    private var targetPixelSize: Int {
        max(size, height ?? size) <= 64 ? 160 : 500
    }

    private static func deterministicRelativePath(for trackID: String) -> String {
        let allowed = trackID.unicodeScalars.filter { scalar in
            (scalar.value >= 48 && scalar.value <= 57)
            || (scalar.value >= 65 && scalar.value <= 90)
            || (scalar.value >= 97 && scalar.value <= 122)
            || scalar == "_" || scalar == "-"
        }
        let cleaned = String(String.UnicodeScalarView(allowed))
        if !cleaned.isEmpty {
            return "\(cleaned).jpg"
        }
        let digest = SHA256.hash(data: Data(trackID.utf8))
        return "\(digest.prefix(16).map { String(format: "%02x", $0) }.joined()).jpg"
    }

    private var syncCachedImage: UIImage? {
        guard let track = track else { return nil }
        let pixelSize = targetPixelSize
        if let rel = track.relativeArtworkPath,
           let cached = StorageManager.shared.cachedArtwork(relativePath: rel, maxPixelSize: pixelSize) {
            return cached
        }
        let detRel = Self.deterministicRelativePath(for: track.id)
        if detRel != track.relativeArtworkPath,
           let cached = StorageManager.shared.cachedArtwork(relativePath: detRel, maxPixelSize: pixelSize) {
            return cached
        }
        return nil
    }

    var body: some View {
        let targetHeight = height ?? size
        let currentTrackID = track?.id ?? ""
        let matchedLoaded = (loadedArtwork?.trackID == currentTrackID) ? loadedArtwork?.image : nil
        let displayImage = matchedLoaded ?? syncCachedImage
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            LplayPalette.primaryPurple.opacity(0.26),
                            Color(red: 0.12, green: 0.12, blue: 0.15)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            if let image = displayImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: max(14, min(size, targetHeight) * 0.38), weight: .semibold))
                    .foregroundStyle(.white.opacity(0.65))
            }
        }
        .frame(width: size, height: targetHeight)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(showBorder ? 0.09 : 0), lineWidth: 0.5)
        )
        .task(id: "\(currentTrackID)|\(track?.relativeArtworkPath ?? "")|\(track?.artworkRemoteURL ?? "")|\(targetPixelSize)") {
            if let syncCached = syncCachedImage {
                setLoadedArtwork(trackID: currentTrackID, image: syncCached)
                return
            }
            await loadImage()
        }
    }

    @MainActor
    private func setLoadedArtwork(trackID: String, image: UIImage) {
        if loadedArtwork?.trackID != trackID || loadedArtwork?.image !== image {
            loadedArtwork = (trackID: trackID, image: image)
        }
    }

    @MainActor
    private func loadImage() async {
        guard let track = track else {
            loadedArtwork = nil
            return
        }
        let pixelSize = targetPixelSize
        let detRel = Self.deterministicRelativePath(for: track.id)

        // 1. Check recorded relativeArtworkPath (memory + disk)
        if let rel = track.relativeArtworkPath {
            if let cached = StorageManager.shared.cachedArtwork(relativePath: rel, maxPixelSize: pixelSize) {
                setLoadedArtwork(trackID: track.id, image: cached)
                return
            }
            let diskImg = await Task.detached(priority: .utility) {
                StorageManager.shared.loadArtwork(relativePath: rel, maxPixelSize: pixelSize)
            }.value
            guard !Task.isCancelled else { return }
            if let diskImg {
                setLoadedArtwork(trackID: track.id, image: diskImg)
                return
            }
        }

        // 2. Check deterministic cache path before hitting network
        if detRel != track.relativeArtworkPath {
            if let cached = StorageManager.shared.cachedArtwork(relativePath: detRel, maxPixelSize: pixelSize) {
                setLoadedArtwork(trackID: track.id, image: cached)
                ArtworkDownloadCoordinator.onArtworkCached?(track.id, detRel)
                return
            }
            let trackID = track.id
            let diskImg = await Task.detached(priority: .utility) { () -> UIImage? in
                guard let img = StorageManager.shared.loadArtwork(relativePath: detRel, maxPixelSize: pixelSize) else {
                    return nil
                }
                DatabaseManager.shared.updateArtworkPath(trackID: trackID, relativeArtworkPath: detRel)
                return img
            }.value
            guard !Task.isCancelled else { return }
            if let diskImg {
                setLoadedArtwork(trackID: track.id, image: diskImg)
                ArtworkDownloadCoordinator.onArtworkCached?(track.id, detRel)
                return
            }
        }

        // 3. Fallback to remote download
        guard let remoteStr = track.artworkRemoteURL,
              let url = URL(string: remoteStr),
              NetworkMonitor.shared.isConnected else {
            loadedArtwork = nil
            return
        }
        if let relPath = await ArtworkDownloadCoordinator.shared.fetchAndCache(trackID: track.id, url: url) {
            guard !Task.isCancelled else { return }
            ArtworkDownloadCoordinator.onArtworkCached?(track.id, relPath)
            let fetchedImg = await Task.detached(priority: .utility) {
                StorageManager.shared.loadArtwork(relativePath: relPath, maxPixelSize: pixelSize)
            }.value
            guard !Task.isCancelled else { return }
            if let fetchedImg {
                setLoadedArtwork(trackID: track.id, image: fetchedImg)
            } else {
                loadedArtwork = nil
            }
        }
    }
}
