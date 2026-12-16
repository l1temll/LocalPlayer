import SwiftUI

struct DownloadsView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var theme: ThemeManager

    @Binding var path: NavigationPath

    @State private var usedBytes: Int64 = 0
    @State private var removableBytes: Int64 = 0
    @State private var freeBytes: Int64 = 0
    @State private var showDeleteAllConfirm: Bool = false

    @State private var activeTracks: [Track] = []
    @State private var queuedTracks: [Track] = []
    @State private var failedTracks: [Track] = []
    @State private var downloadedTracks: [Track] = []
    @State private var legacyHLSCount: Int = 0
    @State private var hasRemovableOffline: Bool = false

    private func rebuildTrackBuckets(from allTracks: [Track]) {
        var active: [Track] = []
        var queued: [Track] = []
        var failed: [Track] = []
        var downloaded: [Track] = []
        var legacyCount = 0
        var hasRemovable = false

        for t in allTracks {
            switch t.downloadState {
            case .downloading: active.append(t)
            case .queued: queued.append(t)
            case .failed: failed.append(t)
            case .downloaded, .notDownloaded: break
            }
            if t.isAvailableOffline {
                downloaded.append(t)
                if t.sourceID != "local" {
                    hasRemovable = true
                }
            }
            if (t.hlsBookmarkData != nil || t.hlsRelativePath != nil) && t.relativeAudioPath == nil {
                legacyCount += 1
            }
        }

        activeTracks = active
        queuedTracks = queued
        failedTracks = failed
        downloadedTracks = downloaded
        legacyHLSCount = legacyCount
        hasRemovableOffline = hasRemovable
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                AppAmbientBackdrop(intensity: 1.0)

                List {
                    summaryCard
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    if let status = downloads.lastStatusMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.orange)
                            Text(status)
                                .font(.footnote)
                                .foregroundStyle(theme.primaryTextColor)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }

                    if !queuedTracks.isEmpty && !downloads.isPaused {
                        Text("Совет: уже запущенные загрузки продолжаются в фоне. Для непрерывной загрузки плейлистов 400+ треков лучше держать воспроизведение активным или экран открытым — iOS ограничивает число тихих фоновых пробуждений.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }

                    if !activeTracks.isEmpty {
                        Section("Скачиваются сейчас (\(activeTracks.count))") {
                            ForEach(activeTracks) { track in
                                ActiveDownloadProgressRow(track: track, accentColor: theme.accentColor)
                                    .listRowBackground(Color.clear)
                            }
                        }
                    }

                    if !queuedTracks.isEmpty {
                        Section("В очереди (\(queuedTracks.count))") {
                            ForEach(queuedTracks.prefix(60)) { track in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.title)
                                            .font(.system(size: 14, weight: .medium))
                                            .lineLimit(1)
                                        Text(track.artist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(track.sourceBadge)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    Button {
                                        downloads.removeFromQueue(trackID: track.id)
                                    } label: {
                                        Image(systemName: "xmark.circle")
                                            .font(.system(size: 17))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .listRowBackground(Color.clear)
                            }
                            if queuedTracks.count > 60 {
                                Text("И ещё \(queuedTracks.count - 60) треков в очереди...")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .listRowBackground(Color.clear)
                            }
                        }
                    }

                    if !failedTracks.isEmpty {
                        Section("Ошибки (\(failedTracks.count))") {
                            ForEach(failedTracks) { track in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(track.title)
                                            .font(.system(size: 14, weight: .medium))
                                            .lineLimit(1)
                                        Text(track.downloadError ?? "Неизвестная ошибка")
                                            .font(.caption2)
                                            .foregroundStyle(theme.dangerColor)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                    Button {
                                        downloads.enqueue([track])
                                    } label: {
                                        Image(systemName: "arrow.clockwise.circle.fill")
                                            .font(.system(size: 20))
                                            .foregroundStyle(theme.accentColor)
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        downloads.removeFromQueue(trackID: track.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 16))
                                            .foregroundStyle(theme.dangerColor)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .listRowBackground(Color.clear)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
            }
            .navigationTitle("Загрузки")
            .navigationBarTitleDisplayMode(.inline)
            .withAppNavDestinations()
            .confirmationDialog(
                "Удалить всю загруженную музыку?",
                isPresented: $showDeleteAllConfirm,
                titleVisibility: .visible
            ) {
                Button("Удалить (\(StorageManager.formatBytes(removableBytes)))", role: .destructive) {
                    Task {
                        let res = await downloads.removeAllOfflineCopies()
                        container.showToast("Удалено загрузок: \(res.count) (освобождено \(StorageManager.formatBytes(res.freedBytes)))")
                        await refreshDiskMetrics()
                    }
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Освободится \(StorageManager.formatBytes(removableBytes)). Треки останутся в плейлистах и избранном; локально импортированные файлы не будут удалены.")
            }
            .onAppear {
                rebuildTrackBuckets(from: container.tracks)
            }
            .onChange(of: container.tracks) { _, newTracks in
                rebuildTrackBuckets(from: newTracks)
            }
            .task(id: container.offlineTracksCount) {
                await refreshDiskMetrics()
            }
        }
    }

    @MainActor
    private func refreshDiskMetrics() async {
        let metrics = await Task.detached(priority: .utility) { () -> (Int64, Int64, Int64) in
            let dirTotal = StorageManager.shared.totalMusicBytes()
            let hlsTotal = DatabaseManager.shared.totalHLSBytes()
            let free = StorageManager.shared.availableDeviceBytes()
            let streamBytes = DatabaseManager.shared.fetchAllTracks()
                .filter { $0.isAvailableOffline && $0.sourceID != "local" }
                .reduce(Int64(0)) { $0 + DownloadManager.diskBytesForTrack($1) }
            return (dirTotal + hlsTotal, free, streamBytes)
        }.value
        usedBytes = metrics.0
        freeBytes = metrics.1
        removableBytes = metrics.2
    }

    private var summaryCard: some View {
        let total = max(container.tracks.count, 1)
        let ratio = min(max(Double(downloadedTracks.count) / Double(total), 0), 1)
        let cardShape = RoundedRectangle(cornerRadius: 20, style: .continuous)

        return VStack(alignment: .leading, spacing: 15) {
            Button {
                path.append(AppNavRoute.manageOffline)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(downloadedTracks.count) из \(container.tracks.count) треков офлайн")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                        Text("Занято: \(StorageManager.formatBytes(usedBytes)) • Свободно: \(StorageManager.formatBytes(freeBytes))")
                            .font(.caption)
                            .foregroundStyle(Color.white.opacity(0.60))
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.55))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Thin glowing green-to-violet offline progress bar
            GeometryReader { geo in
                let fillWidth = max(6, geo.size.width * ratio)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 5.5)

                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.19, green: 0.86, blue: 0.48),
                                    Color(red: 0.56, green: 0.36, blue: 0.98)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: ratio > 0 ? fillWidth : 0, height: 5.5)
                        .shadow(color: Color(red: 0.25, green: 0.84, blue: 0.56).opacity(0.58), radius: 6)
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 10)

            Toggle("Качать при выключенном экране", isOn: $downloads.backgroundDownloadKeepAlive)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .tint(LplayPalette.accentGlowPurple)
                .lplayToggleGlow(isOn: downloads.backgroundDownloadKeepAlive)

            HStack(spacing: 10) {
                Button {
                    if downloads.isPaused {
                        downloads.resumeAll()
                    } else {
                        downloads.pauseAll()
                    }
                } label: {
                    Label(downloads.isPaused ? "Продолжить" : "Пауза", systemImage: downloads.isPaused ? "play.fill" : "pause.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background {
                            ZStack {
                                Capsule().fill(.ultraThinMaterial)
                                Capsule().fill(
                                    LinearGradient(
                                        colors: [
                                            LplayPalette.ambientVioletBright.opacity(0.46),
                                            LplayPalette.ambientVioletCore.opacity(0.38),
                                            Color(red: 0.16, green: 0.10, blue: 0.32).opacity(0.45)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                            }
                        }
                        .overlay(
                            Capsule().strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.93, green: 0.89, blue: 1.0).opacity(0.42),
                                        Color.white.opacity(0.14),
                                        Color.white.opacity(0.05)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.9
                            )
                        )
                        .shadow(color: LplayPalette.ambientVioletBright.opacity(0.42), radius: 14, y: 4)
                }
                .buttonStyle(.pressScale)

                if !failedTracks.isEmpty {
                    Button {
                        downloads.retryFailed()
                    } label: {
                        Label("Повторить (\(failedTracks.count))", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .lplayGlassCapsule()
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.pressScale)
                }

                if !queuedTracks.isEmpty || !activeTracks.isEmpty {
                    Button {
                        downloads.cancelAndClearQueue()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .background(theme.dangerColor.opacity(0.22), in: Capsule())
                            .overlay(Capsule().strokeBorder(theme.dangerColor.opacity(0.42), lineWidth: 0.85))
                            .foregroundStyle(theme.dangerColor)
                    }
                    .buttonStyle(.pressScale)
                }
            }

            if legacyHLSCount > 0 {
                Button {
                    let count = downloads.requeueLegacyHLSTracks()
                    container.showToast("Поставлено в перекачку в M4A: \(count)")
                } label: {
                    Label("Перекачать устаревшие HLS в M4A (\(legacyHLSCount))", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(LplayPalette.ambientVioletBright.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(LplayPalette.ambientVioletBright.opacity(0.35), lineWidth: 0.8)
                        )
                        .foregroundStyle(.white)
                }
                .buttonStyle(.pressScale)
            }
            if hasRemovableOffline {
                let crimsonShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                Button(role: .destructive) {
                    showDeleteAllConfirm = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Удалить всю загруженную музыку (\(StorageManager.formatBytes(removableBytes)))")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(Color(red: 1.0, green: 0.38, blue: 0.44))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .padding(.horizontal, 12)
                    .background {
                        ZStack {
                            crimsonShape.fill(.ultraThinMaterial)
                            crimsonShape.fill(Color(red: 0.42, green: 0.06, blue: 0.12).opacity(0.38))
                        }
                    }
                    .overlay(
                        crimsonShape.strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color(red: 1.0, green: 0.32, blue: 0.38).opacity(0.50),
                                    Color(red: 0.85, green: 0.15, blue: 0.22).opacity(0.16)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.9
                        )
                    )
                    .shadow(color: Color(red: 0.85, green: 0.12, blue: 0.20).opacity(0.22), radius: 10, y: 2)
                }
                .buttonStyle(.pressScale)
            }
        }
        .padding(16)
        .background(alignment: .topTrailing) {
            RadialGradient(
                stops: [
                    .init(color: LplayPalette.ambientVioletBright.opacity(0.28), location: 0.0),
                    .init(color: LplayPalette.ambientVioletCore.opacity(0.12), location: 0.45),
                    .init(color: .clear, location: 1.0)
                ],
                center: UnitPoint(x: 0.88, y: 0.08),
                startRadius: 4,
                endRadius: 210
            )
            .clipShape(cardShape)
            .allowsHitTesting(false)
        }
        .lplayGlassSurface(cornerRadius: 20)
    }
}

private struct ActiveDownloadProgressRow: View {
    @EnvironmentObject private var downloadProgress: DownloadProgressStore

    let track: Track
    let accentColor: Color

    var body: some View {
        let p = downloadProgress.activeProgress[track.id] ?? 0
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(track.title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text("\(Int(p * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(accentColor)
            }
            ProgressView(value: p)
                .tint(accentColor)
            Text("\(track.artist) • \(track.sourceBadge)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}
