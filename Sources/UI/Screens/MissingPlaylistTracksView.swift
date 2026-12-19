import SwiftUI

struct MissingPlaylistTracksView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var theme: ThemeManager

    let playlist: Playlist
    var onChanged: (() -> Void)? = nil

    @State private var missingItems: [PlaylistMissingTrack] = []
    @State private var failedPlaylistTracks: [Track] = []
    @State private var activeSearchMode: ManualPlaylistTrackSearchSheet.Mode?
    @State private var loadTask: Task<Void, Never>?
    @State private var loadToken = UUID()

    private var livePlaylist: Playlist {
        container.playlists.first(where: { $0.id == playlist.id }) ?? playlist
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AmbientTopGlowBackground(topGlowOpacity: 0.18)

                if missingItems.isEmpty && failedPlaylistTracks.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 42))
                            .foregroundStyle(theme.offlineGreen)
                        Text("Все треки на месте")
                            .font(.headline)
                            .foregroundStyle(theme.primaryTextColor)
                        Text("В этом плейлисте больше нет незагруженных или ненайденных треков.")
                            .font(.subheadline)
                            .foregroundStyle(theme.secondaryTextColor)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                } else {
                    List {
                        if !missingItems.isEmpty {
                            Section("Не найдены при импорте (\(missingItems.count))") {
                                ForEach(missingItems) { item in
                                    missingRow(item)
                                        .listRowBackground(Color.clear)
                                        .listRowSeparatorTint(Color.white.opacity(0.08))
                                }
                            }
                        }

                        if !failedPlaylistTracks.isEmpty {
                            Section("Ошибки скачивания (\(failedPlaylistTracks.count))") {
                                ForEach(failedPlaylistTracks) { track in
                                    failedTrackRow(track)
                                        .listRowBackground(Color.clear)
                                        .listRowSeparatorTint(Color.white.opacity(0.08))
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle("Незагрузившиеся треки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Готово") { dismiss() }
                }
            }
            .sheet(item: $activeSearchMode) { mode in
                ManualPlaylistTrackSearchSheet(mode: mode) {
                    loadData()
                    onChanged?()
                }
                .environmentObject(container)
                .environmentObject(theme)
            }
            .onAppear {
                loadData()
            }
            .onDisappear {
                loadTask?.cancel()
            }
            .onChange(of: container.tracks) { _, _ in
                loadData()
            }
            .onChange(of: container.playlists) { _, _ in
                loadData()
            }
        }
    }

    private func missingRow(_ item: PlaylistMissingTrack) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.originalTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.primaryTextColor)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(item.originalArtist.isEmpty ? "Исполнитель не указан" : item.originalArtist)
                        .lineLimit(1)
                    if item.durationMs > 0 {
                        Text("•")
                        Text(item.formattedDuration)
                            .monospacedDigit()
                    }
                }
                .font(.caption)
                .foregroundStyle(theme.secondaryTextColor)

                if !item.reason.isEmpty {
                    Text(item.reason)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Button {
                activeSearchMode = .addMissing(playlist: livePlaylist, missing: item)
            } label: {
                Text("Найти")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(theme.onAccentColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(theme.accentColor, in: Capsule())
            }
            .buttonStyle(.pressScale)

            Menu {
                Button {
                    activeSearchMode = .addMissing(playlist: livePlaylist, missing: item)
                } label: {
                    Label("Найти вручную", systemImage: "magnifyingglass")
                }

                Button(role: .destructive) {
                    container.removeMissingTrack(item)
                    withAnimation(theme.springAnimation) {
                        missingItems.removeAll { $0.id == item.id }
                    }
                    onChanged?()
                } label: {
                    Label("Убрать из списка", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 32)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            activeSearchMode = .addMissing(playlist: livePlaylist, missing: item)
        }
        .contextMenu {
            Button {
                activeSearchMode = .addMissing(playlist: livePlaylist, missing: item)
            } label: {
                Label("Найти вручную", systemImage: "magnifyingglass")
            }

            Button(role: .destructive) {
                container.removeMissingTrack(item)
                withAnimation(theme.springAnimation) {
                    missingItems.removeAll { $0.id == item.id }
                }
                onChanged?()
            } label: {
                Label("Убрать из списка", systemImage: "trash")
            }
        }
    }

    private func failedTrackRow(_ track: Track) -> some View {
        HStack(spacing: 12) {
            ArtworkView(track: track, cornerRadius: 8, size: 44)

            VStack(alignment: .leading, spacing: 3) {
                Text(track.displayTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.primaryTextColor)
                    .lineLimit(1)

                Text(track.displayArtist)
                    .font(.caption)
                    .foregroundStyle(theme.secondaryTextColor)
                    .lineLimit(1)

                Text(track.downloadError ?? "Ошибка скачивания")
                    .font(.caption2)
                    .foregroundStyle(theme.dangerColor)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                downloads.enqueue([track])
                container.showToast("Повторная загрузка запущена")
            } label: {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(theme.accentColor)
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    activeSearchMode = .replaceTrack(playlists: [livePlaylist], oldTrack: track)
                } label: {
                    Label("Найти вручную и заменить", systemImage: "magnifyingglass")
                }

                Button {
                    downloads.enqueue([track])
                } label: {
                    Label("Повторить загрузку", systemImage: "arrow.clockwise")
                }

                Button(role: .destructive) {
                    container.removeTrack(track, fromPlaylist: livePlaylist)
                    withAnimation(theme.springAnimation) {
                        failedPlaylistTracks.removeAll { $0.id == track.id }
                    }
                    onChanged?()
                } label: {
                    Label("Убрать из списка", systemImage: "minus.circle")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 32)
            }
        }
    }

    private func loadData() {
        loadTask?.cancel()
        let token = UUID()
        loadToken = token
        let pid = livePlaylist.id
        loadTask = Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return }
            let missing = DatabaseManager.shared.fetchMissingTracks(inPlaylist: pid)
            guard !Task.isCancelled else { return }
            let plTracks = DatabaseManager.shared.fetchTracks(inPlaylist: pid)
            let failed = plTracks.filter { $0.downloadState == .failed }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled, loadToken == token else { return }
                missingItems = missing
                failedPlaylistTracks = failed
            }
        }
    }
}
