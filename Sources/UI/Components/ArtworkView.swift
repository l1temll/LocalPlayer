import SwiftUI
import UIKit

actor ArtworkDownloadCoordinator {
    static let shared = ArtworkDownloadCoordinator()
    private var inFlight: [String: Task<String?, Never>] = [:]

    func fetchAndCache(trackID: String, url: URL) async -> String? {
        let key = "\(trackID)|\(url.absoluteString)"
        if let existing = inFlight[key] {
            return await existing.value
        }
        let task = Task.detached(priority: .utility) { () -> String? in
            defer {
                Task { await ArtworkDownloadCoordinator.shared.clear(key: key) }
            }
            guard !Task.isCancelled else { return nil }
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
            guard !Task.isCancelled else { return nil }
            if let relPath = StorageManager.shared.saveDownsampledArtwork(data: data, trackID: trackID) {
                DatabaseManager.shared.updateArtworkPath(trackID: trackID, relativeArtworkPath: relPath)
                return relPath
            }
            return nil
        }
        inFlight[key] = task
        return await task.value
    }

    private func clear(key: String) {
        inFlight.removeValue(forKey: key)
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

    private var syncCachedImage: UIImage? {
        guard let rel = track?.relativeArtworkPath else { return nil }
        return StorageManager.shared.cachedArtwork(relativePath: rel, maxPixelSize: targetPixelSize)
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
                .stroke(Color.white.opacity(showBorder ? 0.09 : 0), lineWidth: 0.5)
        )
        .task(id: "\(currentTrackID)|\(track?.relativeArtworkPath ?? "")|\(track?.artworkRemoteURL ?? "")|\(targetPixelSize)") {
            if let syncCached = syncCachedImage {
                loadedArtwork = (trackID: currentTrackID, image: syncCached)
                return
            }
            await loadImage()
        }
    }

    @MainActor
    private func loadImage() async {
        guard let track = track else {
            loadedArtwork = nil
            return
        }
        let pixelSize = targetPixelSize
        if let rel = track.relativeArtworkPath {
            if let cached = StorageManager.shared.cachedArtwork(relativePath: rel, maxPixelSize: pixelSize) {
                loadedArtwork = (trackID: track.id, image: cached)
                return
            }
            let diskImg = await Task.detached(priority: .utility) {
                StorageManager.shared.loadArtwork(relativePath: rel, maxPixelSize: pixelSize)
            }.value
            guard !Task.isCancelled else { return }
            if let diskImg {
                loadedArtwork = (trackID: track.id, image: diskImg)
                return
            }
        }
        guard let remoteStr = track.artworkRemoteURL,
              let url = URL(string: remoteStr),
              NetworkMonitor.shared.isConnected else {
            loadedArtwork = nil
            return
        }
        if let relPath = await ArtworkDownloadCoordinator.shared.fetchAndCache(trackID: track.id, url: url) {
            guard !Task.isCancelled else { return }
            let fetchedImg = await Task.detached(priority: .utility) {
                StorageManager.shared.loadArtwork(relativePath: relPath, maxPixelSize: pixelSize)
            }.value
            guard !Task.isCancelled else { return }
            if let fetchedImg {
                loadedArtwork = (trackID: track.id, image: fetchedImg)
            } else {
                loadedArtwork = nil
            }
        }
    }
}
