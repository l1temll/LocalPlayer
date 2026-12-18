import SwiftUI

struct SmartPlaylistDetailView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var theme: ThemeManager

    let kind: SmartPlaylistKind

    @State private var tracks: [Track] = []
    @State private var indexByID: [String: Int] = [:]
    @State private var searchQuery: String = ""
    @State private var filteredTracks: [Track] = []

    private var offlineCount: Int {
        tracks.filter(\.isAvailableOffline).count
    }

    private var totalDurationText: String {
        let totalSec = tracks.reduce(0.0) { $0 + $1.duration }
        let mins = Int(totalSec) / 60
        if mins >= 60 {
            return "\(mins / 60) ч \(mins % 60) мин"
        }
        return "\(mins) мин"
    }

    var body: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()

            List {
                VStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [theme.accentColor.opacity(0.75), theme.elevatedColor],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 190, height: 190)
                            .shadow(color: .black.opacity(0.5), radius: 20, y: 10)

                        if let first = tracks.first, (first.relativeArtworkPath != nil || first.artworkRemoteURL != nil) {
                            ArtworkView(track: first, cornerRadius: 16, size: 190)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(Color.black.opacity(0.28))
                                )
                        }

                        Image(systemName: kind.systemImage)
                            .font(.system(size: 52, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.5), radius: 8)
                    }

                    VStack(spacing: 4) {
                        Text(kind.rawValue)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(theme.primaryTextColor)
                            .multilineTextAlignment(.center)

                        Text("\(tracks.count) треков • \(totalDurationText) • Офлайн: \(offlineCount)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(theme.secondaryTextColor)
                    }

                    HStack(spacing: 12) {
                        Button {
                            player.playQueue(tracks, startIndex: 0)
                        } label: {
                            Label("Слушать", systemImage: "play.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(theme.elevatedColor)
                                .foregroundStyle(theme.accentColor)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.pressScale)
                        .disabled(tracks.isEmpty)

                        Button {
                            player.playQueue(tracks, startIndex: 0, shuffled: true)
                        } label: {
                            Label("Перемешать", systemImage: "shuffle")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(theme.elevatedColor)
                                .foregroundStyle(theme.accentColor)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.pressScale)
                        .disabled(tracks.isEmpty)
                    }

                    if tracks.contains(where: { !$0.isAvailableOffline && $0.canStream }) {
                        Button {
                            downloads.enqueue(tracks)
                            container.showToast("Поставлено в очередь загрузки")
                        } label: {
                            Label("Скачать всё офлайн (\(tracks.count - offlineCount))", systemImage: "arrow.down.circle.fill")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(theme.accentColor.opacity(0.16))
                                .foregroundStyle(theme.accentColor)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.pressScale)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                let displayTracks = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? tracks : filteredTracks
                if displayTracks.isEmpty {
                    VStack(spacing: 8) {
                        Text(tracks.isEmpty ? "Пока пусто" : "Ничего не найдено")
                            .font(.headline)
                            .foregroundStyle(theme.primaryTextColor)
                        Text(tracks.isEmpty ? kind.subtitle : "Попробуйте изменить запрос")
                            .font(.caption)
                            .foregroundStyle(theme.secondaryTextColor)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(Array(displayTracks.enumerated()), id: \.element.id) { idx, track in
                        let realIdx = indexByID[track.id] ?? idx
                        TrackRowView(track: track, trackNumber: realIdx + 1) {
                            player.playQueue(tracks, startIndex: realIdx)
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(Color.white.opacity(0.08))
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                container.deleteTrack(track)
                            } label: {
                                Label("Удалить", systemImage: "trash")
                            }

                            if track.isAvailableOffline && track.canStream {
                                Button {
                                    downloads.removeOfflineCopy(for: track)
                                } label: {
                                    Label("Удалить загрузку", systemImage: "arrow.down.circle.dotted")
                                }
                                .tint(.orange)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
        }
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchQuery, prompt: "Поиск в плейлисте")
        .trackPushedDetail(container)
        .onAppear { refreshTracksAndFilter() }
        .onChange(of: searchQuery) { _, newValue in
            applySearchFilter(query: newValue)
        }
        .onChange(of: container.tracks) { _, _ in
            refreshTracksAndFilter()
        }
        .onChange(of: container.favoriteTracks) { _, _ in
            refreshTracksAndFilter()
        }
        .onChange(of: container.cachedTopMonthIDs) { _, _ in
            if kind == .topMonth { refreshTracksAndFilter() }
        }
        .onChange(of: container.cachedPlayedTrackIDs) { _, _ in
            if kind == .neverPlayed { refreshTracksAndFilter() }
        }
    }

    private func refreshTracksAndFilter() {
        let resolved = container.tracks(for: kind)
        tracks = resolved
        var map: [String: Int] = [:]
        map.reserveCapacity(resolved.count)
        for (i, t) in resolved.enumerated() {
            map[t.id] = i
        }
        indexByID = map
        applySearchFilter(query: searchQuery)
    }

    private func applySearchFilter(query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            filteredTracks = tracks
            return
        }
        filteredTracks = tracks.filter {
            $0.title.localizedCaseInsensitiveContains(q) ||
            $0.artist.localizedCaseInsensitiveContains(q) ||
            $0.album.localizedCaseInsensitiveContains(q)
        }
    }
}
