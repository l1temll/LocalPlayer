import SwiftUI
import UIKit

struct ArtistDetailView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var network: NetworkMonitor
    @EnvironmentObject private var theme: ThemeManager

    let group: ArtistGroup

    @State private var artistDetails: SoundCloudArtistDetails?
    @State private var isLoadingSC: Bool = false

    private var hasDownloadableTracks: Bool {
        group.tracks.contains { !$0.isAvailableOffline && $0.canStream }
    }

    private var subtitleStatsText: String {
        if let profile = artistDetails?.profile, profile.followersCount > 0 {
            return "\(formatListeners(profile.followersCount)) слушателей в SoundCloud • \(group.tracks.count) треков у вас"
        }
        return "\(group.tracks.count) треков у вас"
    }

    var body: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()

            List {
                // Hero Header (~290 pt)
                heroHeader
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                // Action Bar
                actionBar
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                // Local / Library Tracks
                Section {
                    ForEach(Array(group.tracks.enumerated()), id: \.element.id) { idx, track in
                        TrackRowView(track: track, trackNumber: idx + 1) {
                            player.playQueue(group.tracks, startIndex: idx)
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
                } header: {
                    Text("Ваши треки")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(theme.primaryTextColor)
                        .textCase(nil)
                }

                // Popular on SoundCloud
                if isLoadingSC && (artistDetails?.topTracks.isEmpty ?? true) {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView().tint(theme.accentColor)
                            Text("Загружаем популярное из SoundCloud...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                } else if let topTracks = artistDetails?.topTracks, !topTracks.isEmpty {
                    Section {
                        ForEach(Array(topTracks.enumerated()), id: \.element.id) { idx, remote in
                            remoteTrackRow(remote, rank: idx + 1)
                                .listRowBackground(Color.clear)
                                .listRowSeparatorTint(Color.white.opacity(0.08))
                        }
                    } header: {
                        Text("Популярное в SoundCloud")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(theme.primaryTextColor)
                            .textCase(nil)
                    }
                }

                // About Artist Card
                if let profile = artistDetails?.profile,
                   (profile.description != nil || profile.city != nil || profile.followersCount > 0) {
                    Section {
                        aboutArtistCard(profile: profile)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    } header: {
                        Text("Об артисте")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(theme.primaryTextColor)
                            .textCase(nil)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
        }
        .navigationTitle(group.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(theme.config.tabBarStyle == .floatingPill ? .hidden : .visible, for: .tabBar)
        .trackPushedDetail(container)
        .task(id: group.id) {
            await loadSoundCloudDetails()
        }
    }

    private var heroHeader: some View {
        let heroImageURL = artistDetails?.profile.bannerURL ?? artistDetails?.profile.avatarURL
        return ZStack(alignment: .bottomLeading) {
            Group {
                if let url = heroImageURL {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFill()
                        default:
                            fallbackHeroBackground
                        }
                    }
                } else {
                    fallbackHeroBackground
                }
            }
            .frame(height: 290)
            .frame(maxWidth: .infinity)
            .clipped()

            LinearGradient(
                colors: [.clear, theme.backgroundColor.opacity(0.65), theme.backgroundColor],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 170)

            VStack(alignment: .leading, spacing: 6) {
                if let avatarURL = artistDetails?.profile.avatarURL,
                   artistDetails?.profile.bannerURL != nil {
                    AsyncImage(url: avatarURL) { phase in
                        if let img = phase.image {
                            img.resizable().scaledToFill()
                        } else {
                            Color.clear
                        }
                    }
                    .frame(width: 56, height: 56)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.28), lineWidth: 1))
                }

                Text(artistDetails?.profile.username ?? group.name)
                    .font(.system(size: 30, weight: .heavy))
                    .foregroundStyle(theme.primaryTextColor)
                    .lineLimit(2)

                Text(subtitleStatsText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.secondaryTextColor)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .frame(height: 290)
    }

    private var fallbackHeroBackground: some View {
        ZStack {
            if let rep = group.representativeTrack {
                ArtworkView(track: rep, cornerRadius: 0, size: 320)
                    .blur(radius: 24)
                    .opacity(0.55)
            }
            LinearGradient(
                colors: [theme.accentColor.opacity(0.45), theme.backgroundColor],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            if hasDownloadableTracks {
                Button {
                    downloads.enqueue(group.tracks)
                    container.showToast("Поставлено в очередь загрузки")
                } label: {
                    Label("Загрузить все", systemImage: "arrow.down.circle")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(theme.elevatedColor, in: Capsule())
                        .foregroundStyle(theme.primaryTextColor)
                }
                .buttonStyle(.plain)
            }

            if let scURL = artistDetails?.profile.permalinkURL {
                Button {
                    UIApplication.shared.open(scURL)
                } label: {
                    Label("Открыть в SC", systemImage: "arrow.up.right.square")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(theme.elevatedColor, in: Capsule())
                        .foregroundStyle(theme.primaryTextColor)
                }
                .buttonStyle(.plain)
            }

            Spacer()

            Button {
                player.playQueue(group.tracks, startIndex: 0, shuffled: true)
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(theme.accentColor)
                    .frame(width: 40, height: 40)
                    .background(theme.elevatedColor, in: Circle())
            }
            .buttonStyle(.plain)

            Button {
                player.playQueue(group.tracks, startIndex: 0)
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(theme.onAccentColor)
                    .frame(width: 50, height: 50)
                    .background(theme.accentColor, in: Circle())
                    .shadow(color: theme.accentColor.opacity(0.35), radius: 10, y: 4)
            }
            .buttonStyle(.pressScale)
        }
        .padding(.vertical, 4)
    }

    private func remoteTrackRow(_ remote: RemoteTrack, rank: Int) -> some View {
        let alreadyOffline = container.tracks.contains {
            $0.sourceID == remote.sourceID && $0.remoteID == remote.remoteID && $0.isAvailableOffline
        }

        return HStack(spacing: 12) {
            Text("\(rank)")
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 20, alignment: .trailing)

            AsyncImage(url: remote.artworkURL) { phase in
                if let img = phase.image {
                    img.resizable().scaledToFill()
                } else {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(theme.accentColor.opacity(0.2))
                        .overlay(Image(systemName: "music.note").foregroundStyle(theme.accentColor))
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(remote.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.primaryTextColor)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(remote.artist)
                        .lineLimit(1)
                    if remote.duration > 0 {
                        Text("• \(formatSec(remote.duration))")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 6)

            Button {
                _ = container.saveRemoteTrack(remote, playImmediately: false, download: true)
                container.showToast("Добавлено в загрузки")
            } label: {
                Image(systemName: alreadyOffline ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                    .font(.system(size: 21))
                    .foregroundStyle(alreadyOffline ? theme.offlineGreen : theme.accentColor)
            }
            .buttonStyle(.plain)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            _ = container.saveRemoteTrack(remote, playImmediately: true, download: false)
        }
    }

    private func aboutArtistCard(profile: SoundCloudArtistProfile) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if profile.followersCount > 0 {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(formatListeners(profile.followersCount))
                            .font(.title3.bold())
                            .foregroundStyle(theme.primaryTextColor)
                        Text("Подписчиков в SoundCloud")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                let location = [profile.city, profile.countryCode].compactMap { $0 }.joined(separator: ", ")
                if !location.isEmpty {
                    Label(location, systemImage: "mappin.and.ellipse")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            if let desc = profile.description, !desc.isEmpty {
                Text(desc)
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryTextColor)
                    .lineLimit(6)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .adaptiveCard()
    }

    @MainActor
    private func loadSoundCloudDetails() async {
        if let cached = await SoundCloudArtistService.shared.cachedDetails(for: group.name) {
            artistDetails = cached
            return
        }
        guard network.isConnected else { return }

        isLoadingSC = true
        let sampleRemoteID = group.tracks.first(where: { $0.sourceID == "soundcloud" && !$0.remoteID.isEmpty })?.remoteID
        let fetched = await SoundCloudArtistService.shared.fetchArtistDetails(
            artistName: group.name,
            sampleSoundCloudTrackRemoteID: sampleRemoteID
        )
        isLoadingSC = false
        if let fetched {
            artistDetails = fetched
        }
    }

    private func formatListeners(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }

    private func formatSec(_ sec: Double) -> String {
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
