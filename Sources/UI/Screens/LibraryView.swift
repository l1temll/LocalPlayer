import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    @Binding var path: NavigationPath

    @State private var showAudioImporter: Bool = false
    @State private var showFolderImporter: Bool = false
    @State private var showNewPlaylistAlert: Bool = false
    @State private var newPlaylistName: String = ""
    @State private var playPlaylistTask: Task<Void, Never>?

    private static let audioOnlyTypes: [UTType] = {
        var types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff, .mpeg4Movie]
        for ext in ["flac", "alac", "caf", "aac", "aif"] {
            if let ut = UTType(filenameExtension: ext), !types.contains(ut) {
                types.append(ut)
            }
        }
        return types
    }()

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                AppAmbientBackdrop(intensity: 1.0)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 26) {
                        HStack {
                            Text("Медиатека")
                                .font(.system(size: 34, weight: .bold))
                                .tracking(-0.5)
                                .foregroundStyle(LplayPalette.primaryText)

                            Spacer()

                            Menu {
                                Button {
                                    container.isShowingImportSheet = true
                                } label: {
                                    Label("Импорт плейлиста по ссылке", systemImage: "link.badge.plus")
                                }

                                Button {
                                    showAudioImporter = true
                                } label: {
                                    Label("Выбрать аудиофайлы", systemImage: "music.note")
                                }

                                Button {
                                    showFolderImporter = true
                                } label: {
                                    Label("Выбрать папку целиком", systemImage: "folder.badge.plus")
                                }

                                Button {
                                    newPlaylistName = ""
                                    showNewPlaylistAlert = true
                                } label: {
                                    Label("Новый плейлист", systemImage: "plus.square.on.square")
                                }

                                if container.hasStreamableNotOfflineTracks {
                                    Divider()
                                    Button {
                                        DownloadManager.shared.enqueue(container.tracks)
                                    } label: {
                                        Label("Загрузить всю медиатеку", systemImage: "arrow.down.circle")
                                    }
                                }
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(LplayPalette.primaryText)
                                    .frame(width: 36, height: 36)
                                    .lplayGlassCircle(interactive: true)
                            }
                        }

                        // Lightweight Open Category List (Clear Hierarchy, Thin Dividers, No Heavy Box)
                        VStack(spacing: 0) {
                            ForEach(Array(theme.config.enabledLibraryCategories.enumerated()), id: \.element.id) { idx, category in
                                NavigationLink(value: route(for: category)) {
                                    HStack(spacing: 14) {
                                        Image(systemName: category.systemImage)
                                            .font(.system(size: 18, weight: .medium))
                                            .foregroundStyle(category == .downloaded && !container.downloadedTracks.isEmpty ? theme.offlineGreen : theme.accentColor)
                                            .frame(width: 26)

                                        Text(category == .songs ? "Все треки" : (category == .downloaded ? "Загрузки" : category.rawValue))
                                            .font(.system(size: 17, weight: .regular))
                                            .foregroundStyle(LplayPalette.primaryText)

                                        Spacer()

                                        if category == .downloaded && !container.downloadedTracks.isEmpty {
                                            HStack(spacing: 6) {
                                                Circle()
                                                    .fill(theme.offlineGreen)
                                                    .frame(width: 5.5, height: 5.5)
                                                Text(countText(for: category))
                                                    .font(.system(size: 14, weight: .medium).monospacedDigit())
                                                    .foregroundStyle(LplayPalette.secondaryText)
                                            }
                                        } else {
                                            Text(countText(for: category))
                                                .font(.system(size: 14.5).monospacedDigit())
                                                .foregroundStyle(LplayPalette.secondaryText)
                                        }

                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(LplayPalette.secondaryText.opacity(0.60))
                                    }
                                    .padding(.vertical, 13)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if idx < theme.config.enabledLibraryCategories.count - 1 {
                                    Rectangle()
                                        .fill(LplayPalette.separator)
                                        .frame(height: 0.5)
                                        .padding(.leading, 40)
                                }
                            }
                        }

                        if !container.playlists.isEmpty || !container.favoriteTracks.isEmpty {
                            playlistsSection
                        }

                        if !container.tracks.isEmpty {
                            smartPlaylistsSection
                        }

                        if theme.config.showRecentlyAddedGrid && !container.tracks.isEmpty {
                            recentlyAddedSection
                        }

                        Color.clear
                            .frame(height: bottomScrollClearance > 0 ? 12 : (player.currentTrack != nil ? 76 : 24))
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 8)
                }
                .contentMargins(.bottom, bottomScrollClearance > 0 ? bottomScrollClearance : nil, for: .scrollContent)
            }
            .toolbar(.hidden, for: .navigationBar)
            .withAppNavDestinations()
            .onDisappear {
                playPlaylistTask?.cancel()
                playPlaylistTask = nil
            }
            .background {
                Color.clear
                    .fileImporter(
                        isPresented: $showAudioImporter,
                        allowedContentTypes: Self.audioOnlyTypes,
                        allowsMultipleSelection: true
                    ) { result in
                        switch result {
                        case .success(let urls):
                            Task { await container.importLocalFiles(urls) }
                        case .failure(let error):
                            container.showToast("Ошибка импорта: \(error.localizedDescription)")
                        }
                    }
                Color.clear
                    .fileImporter(
                        isPresented: $showFolderImporter,
                        allowedContentTypes: [.folder],
                        allowsMultipleSelection: true
                    ) { result in
                        switch result {
                        case .success(let urls):
                            Task { await container.importLocalFiles(urls) }
                        case .failure(let error):
                            container.showToast("Ошибка импорта: \(error.localizedDescription)")
                        }
                    }
            }
            .alert("Новый плейлист", isPresented: $showNewPlaylistAlert) {
                TextField("Название", text: $newPlaylistName)
                Button("Создать") {
                    let trimmed = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { container.createPlaylist(title: trimmed) }
                }
                Button("Отмена", role: .cancel) {}
            }
        }
    }

    private func countText(for category: LibraryCategoryID) -> String {
        switch category {
        case .playlists: return container.playlists.isEmpty ? "" : "\(container.playlists.count)"
        case .artists: return container.groupedArtists.isEmpty ? "" : "\(container.groupedArtists.count)"
        case .albums: return container.groupedAlbums.isEmpty ? "" : "\(container.groupedAlbums.count)"
        case .songs: return container.tracks.isEmpty ? "" : "\(container.tracks.count)"
        case .downloaded:
            if container.tracks.isEmpty { return "" }
            return "\(container.downloadedTracks.count) из \(container.tracks.count) треков"
        case .liked: return container.favoriteTracks.isEmpty ? "" : "\(container.favoriteTracks.count)"
        }
    }

    private var playlistsSection: some View {
        let preview = Array(container.playlists.prefix(4))
        return VStack(alignment: .leading, spacing: 10) {
            NavigationLink(value: AppNavRoute.playlistsList) {
                HStack(spacing: 6) {
                    Text("Плейлисты")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(LplayPalette.primaryText)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LplayPalette.secondaryText)
                    Spacer()
                }
            }
            .buttonStyle(.pressScale)

            VStack(spacing: 0) {
                pinnedFavoritesRow

                if !preview.isEmpty {
                    Rectangle()
                        .fill(LplayPalette.separator)
                        .frame(height: 0.5)
                        .padding(.leading, 66)
                }

                ForEach(Array(preview.enumerated()), id: \.element.id) { idx, playlist in
                    HStack(spacing: 12) {
                        NavigationLink(value: AppNavRoute.playlistDetail(playlist)) {
                            HStack(spacing: 12) {
                                PlaylistCollageArtworkView(playlistID: playlist.id, size: 54, cornerRadius: 10)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(playlist.title)
                                        .font(.system(size: 15.5, weight: .medium))
                                        .foregroundStyle(LplayPalette.primaryText)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text("\(playlist.trackCount) треков")
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(LplayPalette.secondaryText)
                                        if playlist.offlineCount > 0 {
                                            Circle()
                                                .fill(theme.offlineGreen)
                                                .frame(width: 5, height: 5)
                                            Text("Офлайн: \(playlist.offlineCount)")
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(LplayPalette.secondaryText)
                                        }
                                    }
                                    .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            theme.triggerHaptic(.light)
                            playPlaylistTask?.cancel()
                            let pid = playlist.id
                            playPlaylistTask = Task {
                                let fetched = await Task.detached(priority: .utility) {
                                    DatabaseManager.shared.fetchTracks(inPlaylist: pid)
                                }.value
                                guard !Task.isCancelled, !fetched.isEmpty else { return }
                                player.playQueue(fetched, startIndex: 0, playlistID: pid)
                            }
                        } label: {
                            Image(systemName: "play.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(LplayPalette.primaryText)
                                .frame(width: 34, height: 34)
                                .background(Color.white.opacity(0.08), in: Circle())
                        }
                        .buttonStyle(.pressScale)
                    }
                    .padding(.vertical, 9)

                    if idx < preview.count - 1 {
                        Rectangle()
                            .fill(LplayPalette.separator)
                            .frame(height: 0.5)
                            .padding(.leading, 66)
                    }
                }
            }
        }
    }

    private var pinnedFavoritesRow: some View {
        let favTracks = container.favoriteTracks
        let offlineFavCount = favTracks.filter(\.isAvailableOffline).count
        return HStack(spacing: 12) {
            NavigationLink(value: AppNavRoute.favorites) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [theme.accentColor.opacity(0.85), theme.accentDeepColor.opacity(0.95)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 54, height: 54)
                        Image(systemName: "star.fill")
                            .font(.system(size: 21, weight: .bold))
                            .foregroundStyle(.white)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text("Избранное")
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundStyle(LplayPalette.primaryText)
                                .lineLimit(1)
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(theme.accentColor)
                        }
                        HStack(spacing: 6) {
                            Text("\(favTracks.count) треков")
                                .font(.system(size: 12.5))
                                .foregroundStyle(LplayPalette.secondaryText)
                            if offlineFavCount > 0 {
                                Circle()
                                    .fill(theme.offlineGreen)
                                    .frame(width: 5, height: 5)
                                Text("Офлайн: \(offlineFavCount)")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(LplayPalette.secondaryText)
                            }
                        }
                        .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                theme.triggerHaptic(.light)
                guard !favTracks.isEmpty else { return }
                player.playQueue(favTracks, startIndex: 0)
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(LplayPalette.primaryText)
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.pressScale)
            .disabled(favTracks.isEmpty)
        }
        .padding(.vertical, 9)
    }

    private func route(for category: LibraryCategoryID) -> AppNavRoute {
        switch category {
        case .playlists: return .playlistsList
        case .artists: return .artistsList
        case .albums: return .albumsList
        case .songs: return .songsCollection(title: "Песни", mode: .all)
        case .downloaded: return .songsCollection(title: "Загруженная музыка", mode: .downloaded)
        case .liked: return .favorites
        }
    }

    private var smartPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Умные плейлисты")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(LplayPalette.primaryText)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(SmartPlaylistKind.allCases) { kind in
                        let count = container.smartPlaylistCount(for: kind)
                        NavigationLink(value: AppNavRoute.smartPlaylist(kind)) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Image(systemName: kind.systemImage)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(theme.accentColor)
                                        .lplayIconGlassTile(cornerRadius: 9, size: 32, glowTint: theme.accentColor)
                                    Spacer()
                                    Text("\(count)")
                                        .font(.caption.weight(.medium).monospacedDigit())
                                        .foregroundStyle(LplayPalette.secondaryText)
                                }
                                Text(kind.rawValue)
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(LplayPalette.primaryText)
                                    .lineLimit(1)
                                Text(kind.subtitle)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(LplayPalette.secondaryText)
                                    .lineLimit(1)
                            }
                            .frame(width: 168, alignment: .leading)
                            .padding(13)
                            .lplayCalmSurface(cornerRadius: 15)
                        }
                        .buttonStyle(.pressScale)
                    }
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 5).onChanged { v in
                    if abs(v.translation.width) > abs(v.translation.height) {
                        container.suppressTabSwipeBriefly()
                    }
                }
            )
        }
    }

    private var recentlyAddedSection: some View {
        let recentTracks = Array(container.tracks.prefix(12))

        return VStack(alignment: .leading, spacing: 10) {
            Text("Недавно добавленные")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(LplayPalette.primaryText)

            LazyVStack(spacing: 0) {
                ForEach(Array(recentTracks.enumerated()), id: \.element.id) { idx, track in
                    TrackRowView(track: track, useCleanMetadata: true) {
                        player.playQueue(recentTracks, startIndex: idx)
                    }
                    .padding(.vertical, 4)

                    if idx < recentTracks.count - 1 {
                        Rectangle()
                            .fill(LplayPalette.separator)
                            .frame(height: 0.5)
                            .padding(.leading, 62)
                    }
                }
            }
        }
    }
}

// MARK: - Songs Collection View (Songs / Downloaded / Liked)

struct SongsCollectionView: View {
    enum Mode: Hashable { case all, downloaded, liked }

    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    let title: String
    let sourceMode: Mode

    @State private var query: String = ""
    @State private var filteredTracks: [Track] = []

    private var baseTracks: [Track] {
        switch sourceMode {
        case .all: return container.tracks
        case .downloaded: return container.downloadedTracks
        case .liked: return container.favoriteTracks
        }
    }

    private func updateFilteredTracks(query: String) {
        let base = baseTracks
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            filteredTracks = base
            return
        }
        filteredTracks = base.filter {
            $0.title.localizedCaseInsensitiveContains(q) ||
            $0.artist.localizedCaseInsensitiveContains(q) ||
            $0.displayTitle.localizedCaseInsensitiveContains(q) ||
            $0.displayArtist.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        ZStack {
            AppAmbientBackdrop(intensity: 0.7)

            List {
                HStack(spacing: 12) {
                    Button {
                        player.playQueue(filteredTracks, startIndex: 0)
                    } label: {
                        Label("Слушать", systemImage: "play.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(theme.elevatedColor)
                            .foregroundStyle(theme.accentColor)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(filteredTracks.isEmpty)

                    Button {
                        player.playQueue(filteredTracks, startIndex: 0, shuffled: true)
                    } label: {
                        Label("Перемешать", systemImage: "shuffle")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(theme.elevatedColor)
                            .foregroundStyle(theme.accentColor)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(filteredTracks.isEmpty)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                ForEach(Array(filteredTracks.enumerated()), id: \.element.id) { idx, track in
                    TrackRowView(track: track) {
                        player.playQueue(filteredTracks, startIndex: idx)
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
                                DownloadManager.shared.removeOfflineCopy(for: track)
                            } label: {
                                Label("Удалить загрузку", systemImage: "arrow.down.circle.dotted")
                            }
                            .tint(.orange)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
        }
        .navigationTitle(title)
        .hideLegacyFloatingTabBarIfNeeded(theme: theme)
        .searchable(text: $query, prompt: "Найти в разделе")
        .trackPushedDetail(container)
        .onAppear { updateFilteredTracks(query: query) }
        .onChange(of: query) { _, newValue in
            updateFilteredTracks(query: newValue)
        }
        .onChange(of: container.tracks) { _, _ in
            if sourceMode == .all { updateFilteredTracks(query: query) }
        }
        .onChange(of: container.downloadedTracks) { _, _ in
            if sourceMode == .downloaded { updateFilteredTracks(query: query) }
        }
        .onChange(of: container.favoriteTracks) { _, _ in
            if sourceMode == .liked { updateFilteredTracks(query: query) }
        }
    }
}

// MARK: - Pinned Favorites Playlist View

struct FavoritesPlaylistView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    @State private var query: String = ""
    @State private var filteredTracks: [Track] = []
    @State private var indexByID: [String: Int] = [:]

    private var tracks: [Track] {
        container.favoriteTracks
    }

    private var offlineCount: Int {
        tracks.filter(\.isAvailableOffline).count
    }

    private var downloadableCount: Int {
        tracks.filter { !$0.isAvailableOffline && $0.canStream }.count
    }

    private var totalDurationText: String {
        let totalSec = tracks.reduce(0.0) { $0 + $1.duration }
        let mins = Int(totalSec) / 60
        if mins >= 60 {
            return "\(mins / 60) ч \(mins % 60) мин"
        }
        return "\(mins) мин"
    }

    private func updateFilter() {
        var map: [String: Int] = [:]
        map.reserveCapacity(tracks.count)
        for (i, t) in tracks.enumerated() {
            map[t.id] = i
        }
        indexByID = map

        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            filteredTracks = tracks
            return
        }
        filteredTracks = tracks.filter {
            $0.title.localizedCaseInsensitiveContains(q) ||
            $0.artist.localizedCaseInsensitiveContains(q) ||
            $0.displayTitle.localizedCaseInsensitiveContains(q) ||
            $0.displayArtist.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        ZStack {
            AppAmbientBackdrop(intensity: 0.7)

            List {
                VStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [theme.accentColor.opacity(0.85), theme.accentDeepColor],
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
                                        .fill(Color.black.opacity(0.32))
                                )
                        }

                        Image(systemName: "star.fill")
                            .font(.system(size: 54, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.55), radius: 10)
                    }

                    VStack(spacing: 4) {
                        Text("Избранное")
                            .font(.system(size: 23, weight: .bold))
                            .foregroundStyle(theme.primaryTextColor)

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

                    if downloadableCount > 0 {
                        Button {
                            DownloadManager.shared.enqueue(tracks)
                            container.showToast("Поставлено в очередь загрузки")
                        } label: {
                            Label("Скачать всё офлайн (\(downloadableCount))", systemImage: "arrow.down.circle.fill")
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

                if filteredTracks.isEmpty {
                    VStack(spacing: 8) {
                        Text(tracks.isEmpty ? "В Избранном пока пусто" : "Ничего не найдено")
                            .font(.headline)
                            .foregroundStyle(theme.primaryTextColor)
                        Text(tracks.isEmpty ? "Нажмите ★ в плеере или меню трека, чтобы добавить сюда" : "Попробуйте изменить поисковый запрос")
                            .font(.caption)
                            .foregroundStyle(theme.secondaryTextColor)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(Array(filteredTracks.enumerated()), id: \.element.id) { idx, track in
                        let realIdx = indexByID[track.id] ?? idx
                        TrackRowView(track: track, trackNumber: realIdx + 1) {
                            player.playQueue(tracks, startIndex: realIdx)
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(Color.white.opacity(0.08))
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                container.toggleFavorite(track)
                            } label: {
                                Label("Убрать", systemImage: "star.slash")
                            }

                            if track.isAvailableOffline && track.canStream {
                                Button {
                                    DownloadManager.shared.removeOfflineCopy(for: track)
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
        .navigationTitle("Избранное")
        .navigationBarTitleDisplayMode(.inline)
        .hideLegacyFloatingTabBarIfNeeded(theme: theme)
        .searchable(text: $query, prompt: "Поиск в Избранном")
        .trackPushedDetail(container)
        .onAppear { updateFilter() }
        .onChange(of: query) { _, _ in updateFilter() }
        .onChange(of: container.favoriteTracks) { _, _ in updateFilter() }
    }
}

// MARK: - Playlists List View

struct PlaylistsListView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        ZStack {
            AppAmbientBackdrop(intensity: 0.7)

            List {
                ForEach(container.playlists) { playlist in
                    NavigationLink(value: AppNavRoute.playlistDetail(playlist)) {
                        HStack(spacing: 14) {
                            PlaylistCollageArtworkView(playlistID: playlist.id, size: 56, cornerRadius: 10)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(playlist.title)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(theme.primaryTextColor)
                                Text("\(playlist.trackCount) треков • Офлайн: \(playlist.offlineCount)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowBackground(Color.clear)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            container.deletePlaylist(playlist)
                        } label: {
                            Label("Удалить", systemImage: "trash")
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
        }
        .navigationTitle("Плейлисты")
        .hideLegacyFloatingTabBarIfNeeded(theme: theme)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    container.isShowingImportSheet = true
                } label: {
                    Image(systemName: "plus")
                        .foregroundStyle(theme.accentColor)
                }
            }
        }
        .trackPushedDetail(container)
    }
}

// MARK: - Artists List & Detail

struct ArtistsListView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        ZStack {
            AppAmbientBackdrop(intensity: 0.7)

            List {
                ForEach(container.groupedArtists) { artistGroup in
                    NavigationLink(value: AppNavRoute.artistDetail(artistGroup)) {
                        HStack(spacing: 14) {
                            ArtistAvatarView(group: artistGroup, size: 48, showVerifiedBadge: true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(artistGroup.name)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(theme.primaryTextColor)
                                    .lineLimit(1)
                                Text("\(artistGroup.tracks.count) треков")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
        }
        .navigationTitle("Артисты")
        .hideLegacyFloatingTabBarIfNeeded(theme: theme)
        .trackPushedDetail(container)
    }
}

struct ArtistDetailView: View {
    private struct RemoteArtistTrackItem: Identifiable, Sendable {
        let id: String
        let remoteTrack: RemoteTrack
        let previewTrack: Track
        let cleanTitle: String
        let cleanArtist: String
        let versionTag: String?
    }

    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var network: NetworkMonitor
    @EnvironmentObject private var theme: ThemeManager

    let group: ArtistGroup

    @State private var isFollowed: Bool = false
    @State private var headerColors: [Color] = []
    @State private var moreTracks: [RemoteArtistTrackItem] = []
    @State private var isLoadingMore = false
    @State private var avatarRefreshTick: Int = 0

    private var liveGroup: ArtistGroup {
        container.groupedArtists.first(where: { $0.artistKey == group.artistKey }) ?? group
    }

    private var deduplicatedQueue: [Track] {
        ArtistResolver.deduplicateTracksForQueue(liveGroup.tracks)
    }

    var body: some View {
        let currentGroup = liveGroup
        ZStack {
            AmbientTopGlowBackground(topGlowOpacity: 0.16)

            List {
                headerCard(for: currentGroup)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 12, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                if !currentGroup.tracks.isEmpty {
                    Section {
                        ForEach(currentGroup.tracks) { track in
                            TrackRowView(track: track, useCleanMetadata: true) {
                                playLibraryTrack(track)
                            }
                            .listRowBackground(Color.clear)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    container.deleteTrack(track)
                                } label: {
                                    Label("Удалить", systemImage: "trash")
                                }

                                if track.isAvailableOffline && track.canStream {
                                    Button {
                                        DownloadManager.shared.removeOfflineCopy(for: track)
                                    } label: {
                                        Label("Удалить загрузку", systemImage: "arrow.down.circle.dotted")
                                    }
                                    .tint(.orange)
                                }
                            }
                        }
                    } header: {
                        Text("В вашей медиатеке")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(theme.primaryTextColor)
                            .textCase(nil)
                    }
                }

                if isLoadingMore || !moreTracks.isEmpty {
                    Section {
                        if isLoadingMore && moreTracks.isEmpty {
                            HStack(spacing: 10) {
                                ProgressView()
                                    .tint(.white)
                                Text("Ищем другие треки артиста...")
                                    .font(.caption)
                                    .foregroundStyle(theme.secondaryTextColor)
                            }
                            .padding(.vertical, 8)
                            .listRowBackground(Color.clear)
                        } else {
                            ForEach(moreTracks) { item in
                                HStack(spacing: 12) {
                                    Button {
                                        let saved = container.saveRemoteTrack(item.remoteTrack, playImmediately: true)
                                        withAnimation(theme.springAnimation) {
                                            moreTracks.removeAll { $0.id == item.id }
                                        }
                                        container.showToast("Воспроизведение: \(saved.displayTitle)")
                                    } label: {
                                        HStack(spacing: 12) {
                                            ArtworkView(
                                                track: item.previewTrack,
                                                cornerRadius: CGFloat(theme.config.trackArtworkRadius),
                                                size: theme.config.rowDensity.artworkSize
                                            )

                                            VStack(alignment: .leading, spacing: 3) {
                                                HStack(spacing: 5) {
                                                    Text(item.cleanTitle)
                                                        .font(.system(size: 15, weight: .regular))
                                                        .foregroundStyle(theme.primaryTextColor)
                                                        .lineLimit(1)

                                                    if let vTag = item.versionTag, !vTag.isEmpty {
                                                        Text(vTag)
                                                            .font(.system(size: 9, weight: .bold))
                                                            .foregroundStyle(.secondary)
                                                            .padding(.horizontal, 5)
                                                            .padding(.vertical, 1.5)
                                                            .background(Color.white.opacity(0.08), in: Capsule())
                                                    }
                                                }

                                                HStack(spacing: 5) {
                                                    Text(item.cleanArtist)
                                                        .font(.system(size: 13))
                                                        .foregroundStyle(theme.secondaryTextColor)
                                                        .lineLimit(1)
                                                    Text("•")
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary.opacity(0.55))
                                                    Text("SC")
                                                        .font(.system(size: 10, weight: .semibold))
                                                        .foregroundStyle(.secondary)
                                                }
                                            }

                                            Spacer(minLength: 6)

                                            Text(item.previewTrack.formattedDuration)
                                                .font(.system(size: 12, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(.vertical, theme.config.rowDensity.verticalPadding)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        _ = container.saveRemoteTrack(item.remoteTrack, playImmediately: false)
                                        withAnimation(theme.springAnimation) {
                                            moreTracks.removeAll { $0.id == item.id }
                                        }
                                        container.showToast("Добавлено в медиатеку")
                                    } label: {
                                        Image(systemName: "plus.circle.fill")
                                            .font(.system(size: 20))
                                            .foregroundStyle(theme.accentColor)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .listRowBackground(Color.clear)
                            }
                        }
                    } header: {
                        Text("Ещё треки артиста")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(theme.primaryTextColor)
                            .textCase(nil)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
        }
        .navigationTitle(currentGroup.name)
        .navigationBarTitleDisplayMode(.inline)
        .hideLegacyFloatingTabBarIfNeeded(theme: theme)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    theme.triggerHaptic(.light)
                    let next = !isFollowed
                    isFollowed = next
                    container.setArtistFollowed(currentGroup.name, followed: next)
                    container.showToast(next ? "Подписка на \(currentGroup.name)" : "Отписка от \(currentGroup.name)")
                } label: {
                    Image(systemName: isFollowed ? "person.fill.checkmark" : "person.badge.plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isFollowed ? theme.accentColor : theme.primaryTextColor)
                }
            }
        }
        .task(id: group.artistKey) {
            await loadHeaderAndMoreTracks()
        }
        .trackPushedDetail(container)
    }

    private func headerCard(for currentGroup: ArtistGroup) -> some View {
        let primaryGlow = (headerColors.first ?? theme.accentColor).opacity(0.30)
        let secondaryGlow = (headerColors.count > 1 ? headerColors[1] : theme.accentColor).opacity(0.16)
        let queue = ArtistResolver.deduplicateTracksForQueue(currentGroup.tracks)

        return VStack(spacing: 14) {
            ArtistAvatarView(group: currentGroup, size: 124, showVerifiedBadge: true)
                .id("\(currentGroup.artistKey)-\(avatarRefreshTick)")
                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)

            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Text(currentGroup.name)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(theme.primaryTextColor)
                        .lineLimit(1)

                    if currentGroup.isVerified {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(theme.accentColor)
                    }
                }

                Text(currentGroup.tracks.isEmpty ? "Профиль артиста • SoundCloud" : "Треков в медиатеке: \(currentGroup.tracks.count)")
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryTextColor)
            }

            HStack(spacing: 12) {
                Button {
                    if !queue.isEmpty {
                        player.playQueue(queue, startIndex: 0)
                    } else if let firstItem = moreTracks.first {
                        let first = container.saveRemoteTrack(firstItem.remoteTrack, playImmediately: true)
                        withAnimation(theme.springAnimation) {
                            moreTracks.removeAll { $0.id == firstItem.id }
                        }
                        container.showToast("Воспроизведение: \(first.displayTitle)")
                    }
                } label: {
                    Label("Слушать", systemImage: "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(theme.accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(theme.onAccentColor)
                }
                .buttonStyle(.pressScale)
                .disabled(queue.isEmpty && moreTracks.isEmpty)

                Button {
                    if !queue.isEmpty {
                        player.playQueue(queue, startIndex: 0, shuffled: true)
                    } else if let randomItem = moreTracks.randomElement() {
                        let saved = container.saveRemoteTrack(randomItem.remoteTrack, playImmediately: true)
                        withAnimation(theme.springAnimation) {
                            moreTracks.removeAll { $0.id == randomItem.id }
                        }
                        container.showToast("Воспроизведение: \(saved.displayTitle)")
                    }
                } label: {
                    Label("Перемешать", systemImage: "shuffle")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .lplayCalmSurface(cornerRadius: 12)
                        .foregroundStyle(theme.primaryTextColor)
                }
                .buttonStyle(.pressScale)
                .disabled(queue.isEmpty && moreTracks.isEmpty)
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, 16)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .background(
            ZStack {
                LinearGradient(
                    colors: [primaryGlow, secondaryGlow, Color.clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        )
    }

    private func playLibraryTrack(_ track: Track) {
        let queue = deduplicatedQueue
        if let exactIdx = queue.firstIndex(where: { $0.id == track.id }) {
            player.playQueue(queue, startIndex: exactIdx)
            return
        }
        let targetDedup = track.dedupKey
        if let dedupIdx = queue.firstIndex(where: { $0.dedupKey == targetDedup }) {
            var replaced = queue
            replaced[dedupIdx] = track
            player.playQueue(replaced, startIndex: dedupIdx)
            return
        }
        player.playQueue([track] + queue, startIndex: 0)
    }

    private func loadHeaderAndMoreTracks() async {
        let targetGroup = liveGroup
        let fallbackAccent = theme.accentColor
        let isConnected = network.isConnected

        let followed = await Task.detached(priority: .utility) {
            DatabaseManager.shared.isArtistFollowed(targetGroup.name)
        }.value

        let avatarImage = await ArtistAvatarResolver.shared.resolveAvatar(for: targetGroup)
        let extractedColors: [Color]
        if let img = avatarImage {
            extractedColors = await Task.detached(priority: .utility) {
                ArtworkColorExtractor.extractColors(from: img, fallbackAccent: fallbackAccent)
            }.value
        } else {
            extractedColors = []
        }

        await MainActor.run {
            isFollowed = followed
            if !extractedColors.isEmpty {
                withAnimation(.easeInOut(duration: 0.35)) {
                    headerColors = extractedColors
                }
            }
        }

        guard isConnected else { return }
        await MainActor.run { isLoadingMore = true }

        let existingPairs = Set(targetGroup.tracks.map { "\($0.sourceID):\($0.remoteID)" })
        let existingDedupKeys = Set(targetGroup.tracks.map(\.dedupKey))

        let fetchedItems: [RemoteArtistTrackItem] = await Task.detached(priority: .utility) {
            let candidates = (try? await ProviderRegistry.shared.soundCloud.searchCandidates(query: targetGroup.name, limit: 25)) ?? []
            ArtistAvatarResolver.shared.registerOfficialProfiles(from: candidates.map(\.track))

            var seenDedup = existingDedupKeys
            var result: [RemoteArtistTrackItem] = []

            for cand in candidates {
                guard !cand.isSnippedOrPreview,
                      cand.hasCompatibleNonOpusFormat,
                      cand.policy != "BLOCK" else {
                    continue
                }
                let rt = cand.track
                let pair = "\(rt.sourceID):\(rt.remoteID)"
                guard !existingPairs.contains(pair) else { continue }

                let resolved = ArtistResolver.resolve(remoteTrack: rt)
                let matchesArtist = (resolved.artistKey == targetGroup.artistKey)
                    || resolved.featuredArtistKeys.contains(targetGroup.artistKey)
                guard matchesArtist else { continue }
                guard seenDedup.insert(resolved.dedupKey).inserted else { continue }

                result.append(
                    RemoteArtistTrackItem(
                        id: pair,
                        remoteTrack: rt,
                        previewTrack: rt.toTrack(),
                        cleanTitle: resolved.cleanTitle,
                        cleanArtist: resolved.canonicalArtist,
                        versionTag: resolved.versionTag
                    )
                )
                if result.count >= 20 { break }
            }
            return result
        }.value

        guard !Task.isCancelled else {
            await MainActor.run { isLoadingMore = false }
            return
        }
        if avatarImage == nil && !fetchedItems.isEmpty {
            let refreshedAvatar = await ArtistAvatarResolver.shared.resolveAvatar(for: targetGroup)
            let refreshedColors: [Color]
            if let img = refreshedAvatar {
                refreshedColors = await Task.detached(priority: .utility) {
                    ArtworkColorExtractor.extractColors(from: img, fallbackAccent: fallbackAccent)
                }.value
            } else {
                refreshedColors = []
            }
            await MainActor.run {
                avatarRefreshTick += 1
                if !refreshedColors.isEmpty {
                    withAnimation(.easeInOut(duration: 0.35)) {
                        headerColors = refreshedColors
                    }
                }
            }
        }
        await MainActor.run {
            moreTracks = fetchedItems
            isLoadingMore = false
        }
    }
}

// MARK: - Albums List & Detail

struct AlbumsListView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var theme: ThemeManager

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        ZStack {
            AppAmbientBackdrop(intensity: 0.7)

            if container.groupedAlbums.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "square.stack")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Альбомы не найдены")
                        .font(.headline)
                    Text("Альбомы определяются автоматически из тегов импортированных треков")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
            } else {
                GeometryReader { geo in
                    let cardSize = max(100, floor((geo.size.width - 32 - 14) / 2))
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(container.groupedAlbums) { album in
                                NavigationLink(value: AppNavRoute.albumDetail(album)) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ArtworkView(track: album.representativeTrack, cornerRadius: 10, size: cardSize)
                                            .aspectRatio(1, contentMode: .fit)

                                        Text(album.title)
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundStyle(theme.primaryTextColor)
                                            .lineLimit(1)
                                        Text(album.artist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(16)
                    }
                    .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
                }
            }
        }
        .navigationTitle("Альбомы")
        .hideLegacyFloatingTabBarIfNeeded(theme: theme)
        .trackPushedDetail(container)
    }
}

struct AlbumDetailView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    let album: AlbumGroup

    private var liveAlbum: AlbumGroup {
        container.groupedAlbums.first(where: { $0.id == album.id }) ?? album
    }

    var body: some View {
        let currentAlbum = liveAlbum
        ZStack {
            AppAmbientBackdrop(intensity: 0.7)

            List {
                VStack(spacing: 14) {
                    ArtworkView(track: currentAlbum.representativeTrack, cornerRadius: 14, size: 190)
                        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)

                    Text(currentAlbum.title)
                        .font(.title3.bold())
                        .multilineTextAlignment(.center)
                    Text(currentAlbum.artist)
                        .font(.subheadline)
                        .foregroundStyle(theme.accentColor)

                    HStack(spacing: 12) {
                        Button {
                            player.playQueue(currentAlbum.tracks, startIndex: 0)
                        } label: {
                            Label("Слушать", systemImage: "play.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(theme.elevatedColor)
                                .foregroundStyle(theme.accentColor)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .disabled(currentAlbum.tracks.isEmpty)

                        Button {
                            player.playQueue(currentAlbum.tracks, startIndex: 0, shuffled: true)
                        } label: {
                            Label("Перемешать", systemImage: "shuffle")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(theme.elevatedColor)
                                .foregroundStyle(theme.accentColor)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .disabled(currentAlbum.tracks.isEmpty)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                ForEach(Array(currentAlbum.tracks.enumerated()), id: \.element.id) { idx, track in
                    TrackRowView(track: track, trackNumber: idx + 1) {
                        player.playQueue(currentAlbum.tracks, startIndex: idx)
                    }
                    .listRowBackground(Color.clear)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            container.deleteTrack(track)
                        } label: {
                            Label("Удалить", systemImage: "trash")
                        }

                        if track.isAvailableOffline && track.canStream {
                            Button {
                                DownloadManager.shared.removeOfflineCopy(for: track)
                            } label: {
                                Label("Удалить загрузку", systemImage: "arrow.down.circle.dotted")
                            }
                            .tint(.orange)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
        }
        .navigationTitle(currentAlbum.title)
        .navigationBarTitleDisplayMode(.inline)
        .hideLegacyFloatingTabBarIfNeeded(theme: theme)
        .trackPushedDetail(container)
    }
}

private struct LegacyFloatingTabBarVisibilityModifier: ViewModifier {
    let tabBarStyle: TabBarStyle

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else if tabBarStyle == .floatingPill {
            content.toolbar(.hidden, for: .tabBar)
        } else {
            content.toolbar(.visible, for: .tabBar)
        }
    }
}

private extension View {
    func hideLegacyFloatingTabBarIfNeeded(theme: ThemeManager) -> some View {
        modifier(LegacyFloatingTabBarVisibilityModifier(tabBarStyle: theme.config.tabBarStyle))
    }
}
