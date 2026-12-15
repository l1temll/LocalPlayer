import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var theme: ThemeManager

    @Binding var path: NavigationPath

    @State private var showAudioImporter: Bool = false
    @State private var showFolderImporter: Bool = false
    @State private var showNewPlaylistAlert: Bool = false
    @State private var newPlaylistName: String = ""

    private var audioOnlyTypes: [UTType] {
        var types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff, .mpeg4Movie]
        for ext in ["flac", "alac", "caf", "aac", "aif"] {
            if let ut = UTType(filenameExtension: ext), !types.contains(ut) {
                types.append(ut)
            }
        }
        return types
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                theme.backgroundColor.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 24) {
                        VStack(spacing: 0) {
                            ForEach(Array(theme.config.enabledLibraryCategories.enumerated()), id: \.element.id) { idx, category in
                                NavigationLink(value: route(for: category)) {
                                    HStack(spacing: 14) {
                                        Image(systemName: category.systemImage)
                                            .font(.system(size: 19, weight: .regular))
                                            .foregroundStyle(theme.accentColor)
                                            .frame(width: 26)

                                        Text(category.rawValue)
                                            .font(.system(size: 19, weight: .regular))
                                            .foregroundStyle(theme.primaryTextColor)

                                        Spacer()

                                        Text(countText(for: category))
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)

                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(.secondary.opacity(0.6))
                                    }
                                    .padding(.vertical, 13)
                                    .padding(.horizontal, 4)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if idx < theme.config.enabledLibraryCategories.count - 1 {
                                    Divider()
                                        .background(Color.white.opacity(0.10))
                                        .padding(.leading, 44)
                                }
                            }
                        }

                        if !container.tracks.isEmpty {
                            smartPlaylistsSection
                        }

                        if theme.config.showRecentlyAddedGrid && (!container.playlists.isEmpty || !container.tracks.isEmpty) {
                            recentlyAddedGrid
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                }
                .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
            }
            .navigationTitle("Медиатека")
            .navigationBarTitleDisplayMode(.large)
            .toolbar(theme.config.tabBarStyle == .floatingPill ? .hidden : .visible, for: .tabBar)
            .navigationDestination(for: AppNavRoute.self) { route in
                switch route {
                case .recentTracks:
                    RecentTracksListView()
                case .playlistsList:
                    PlaylistsListView()
                case .artistsList:
                    ArtistsListView()
                case .albumsList:
                    AlbumsListView()
                case .songsCollection(let title, let mode):
                    SongsCollectionView(title: title, sourceMode: mode)
                case .playlistDetail(let playlist):
                    PlaylistDetailView(playlist: playlist)
                case .smartPlaylist(let kind):
                    SmartPlaylistDetailView(kind: kind)
                case .artistDetail(let group):
                    ArtistDetailView(group: group)
                case .albumDetail(let album):
                    AlbumDetailView(album: album)
                case .manageOffline:
                    ManageOfflineView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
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

                        if container.tracks.contains(where: { !$0.isAvailableOffline && $0.canStream }) {
                            Divider()
                            Button {
                                downloads.enqueue(container.tracks)
                            } label: {
                                Label("Загрузить всю медиатеку", systemImage: "arrow.down.circle")
                            }
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(theme.accentColor)
                    }
                }
            }
            .background {
                Color.clear
                    .fileImporter(
                        isPresented: $showAudioImporter,
                        allowedContentTypes: audioOnlyTypes,
                        allowsMultipleSelection: true
                    ) { result in
                        if case .success(let urls) = result {
                            Task { await container.importLocalFiles(urls) }
                        }
                    }
                Color.clear
                    .fileImporter(
                        isPresented: $showFolderImporter,
                        allowedContentTypes: [.folder],
                        allowsMultipleSelection: true
                    ) { result in
                        if case .success(let urls) = result {
                            Task { await container.importLocalFiles(urls) }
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
        case .downloaded: return container.downloadedTracks.isEmpty ? "" : "\(container.downloadedTracks.count)"
        case .liked: return container.likedTracks.isEmpty ? "" : "\(container.likedTracks.count)"
        }
    }

    private func route(for category: LibraryCategoryID) -> AppNavRoute {
        switch category {
        case .playlists: return .playlistsList
        case .artists: return .artistsList
        case .albums: return .albumsList
        case .songs: return .songsCollection(title: "Песни", mode: .all)
        case .downloaded: return .songsCollection(title: "Загруженная музыка", mode: .downloaded)
        case .liked: return .songsCollection(title: "Избранное", mode: .liked)
        }
    }

    private var smartPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Умные плейлисты")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(theme.primaryTextColor)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(SmartPlaylistKind.allCases) { kind in
                        let count = container.tracks(for: kind).count
                        NavigationLink(value: AppNavRoute.smartPlaylist(kind)) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Image(systemName: kind.systemImage)
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(theme.accentColor)
                                        .frame(width: 30, height: 30)
                                        .background(theme.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    Spacer()
                                    Text("\(count)")
                                        .font(.caption.weight(.bold).monospacedDigit())
                                        .foregroundStyle(theme.secondaryTextColor)
                                }
                                Text(kind.rawValue)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(theme.primaryTextColor)
                                    .lineLimit(1)
                                Text(kind.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(theme.secondaryTextColor)
                                    .lineLimit(1)
                            }
                            .frame(width: 170, alignment: .leading)
                            .padding(12)
                            .adaptiveCard(radius: 14)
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

    private var recentlyAddedGrid: some View {
        let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
        let recentTracks = Array(container.tracks.prefix(12))

        return VStack(alignment: .leading, spacing: 14) {
            Text("Недавно добавленные")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(theme.primaryTextColor)

            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(container.playlists.prefix(4)) { playlist in
                    NavigationLink(value: AppNavRoute.playlistDetail(playlist)) {
                        VStack(alignment: .leading, spacing: 6) {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [theme.accentColor.opacity(0.45), theme.elevatedColor],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .aspectRatio(1, contentMode: .fit)
                                .overlay(
                                    VStack(spacing: 6) {
                                        Image(systemName: "music.note.list")
                                            .font(.system(size: 32, weight: .semibold))
                                            .foregroundStyle(.white)
                                        Text("\(playlist.trackCount) треков")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.white.opacity(0.8))
                                    }
                                )

                            Text(playlist.title)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(theme.primaryTextColor)
                                .lineLimit(1)

                            Text("Плейлист • Офлайн: \(playlist.offlineCount)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }

                ForEach(Array(recentTracks.enumerated()), id: \.element.id) { idx, track in
                    Button {
                        player.playQueue(recentTracks, startIndex: idx)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Color.clear
                                .aspectRatio(1, contentMode: .fit)
                                .overlay(
                                    GeometryReader { geo in
                                        ArtworkView(
                                            track: track,
                                            cornerRadius: 10,
                                            size: geo.size.width
                                        )
                                    }
                                )

                            Text(track.title)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(theme.primaryTextColor)
                                .lineLimit(1)

                            Text(track.artist)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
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
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var theme: ThemeManager

    let title: String
    let sourceMode: Mode

    @State private var query: String = ""
    @State private var filteredTracks: [Track] = []

    private var baseTracks: [Track] {
        switch sourceMode {
        case .all: return container.tracks
        case .downloaded: return container.downloadedTracks
        case .liked: return container.likedTracks
        }
    }

    private func updateFilteredTracks(query: String) {
        let base = baseTracks
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else {
            filteredTracks = base
            return
        }
        filteredTracks = base.filter { $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q) }
    }

    var body: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()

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
                                downloads.removeOfflineCopy(for: track)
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
        .toolbar(theme.config.tabBarStyle == .floatingPill ? .hidden : .visible, for: .tabBar)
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
        .onChange(of: container.likedTracks) { _, _ in
            if sourceMode == .liked { updateFilteredTracks(query: query) }
        }
    }
}

// MARK: - Playlists List View

struct PlaylistsListView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var theme: ThemeManager

    var body: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()

            List {
                ForEach(container.playlists) { playlist in
                    NavigationLink(value: AppNavRoute.playlistDetail(playlist)) {
                        HStack(spacing: 14) {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.accentColor.opacity(0.2))
                                .frame(width: 56, height: 56)
                                .overlay(Image(systemName: "music.note.list").font(.title3).foregroundStyle(theme.accentColor))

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
        .toolbar(theme.config.tabBarStyle == .floatingPill ? .hidden : .visible, for: .tabBar)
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
            theme.backgroundColor.ignoresSafeArea()

            List {
                ForEach(container.groupedArtists) { artistGroup in
                    NavigationLink(value: AppNavRoute.artistDetail(artistGroup)) {
                        HStack(spacing: 14) {
                            ArtworkView(track: artistGroup.representativeTrack, cornerRadius: 24, size: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(artistGroup.name)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(theme.primaryTextColor)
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
        .toolbar(theme.config.tabBarStyle == .floatingPill ? .hidden : .visible, for: .tabBar)
        .trackPushedDetail(container)
    }
}

struct ArtistDetailView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var theme: ThemeManager
    let group: ArtistGroup
    @State private var isFollowed: Bool = false

    var body: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()

            List {
                HStack(spacing: 12) {
                    Button {
                        player.playQueue(group.tracks, startIndex: 0)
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

                    Button {
                        player.playQueue(group.tracks, startIndex: 0, shuffled: true)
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
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                ForEach(Array(group.tracks.enumerated()), id: \.element.id) { idx, track in
                    TrackRowView(track: track) {
                        player.playQueue(group.tracks, startIndex: idx)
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
                                downloads.removeOfflineCopy(for: track)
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
        .navigationTitle(group.name)
        .toolbar(theme.config.tabBarStyle == .floatingPill ? .hidden : .visible, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    theme.triggerHaptic(.light)
                    let next = !isFollowed
                    isFollowed = next
                    let artistName = group.name
                    Task.detached(priority: .utility) {
                        DatabaseManager.shared.setArtistFollowed(artistName, followed: next)
                    }
                    container.showToast(next ? "Подписка на \(group.name)" : "Отписка от \(group.name)")
                } label: {
                    Image(systemName: isFollowed ? "person.fill.checkmark" : "person.badge.plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isFollowed ? theme.accentColor : theme.primaryTextColor)
                }
            }
        }
        .task(id: group.name) {
            let name = group.name
            let followed = await Task.detached(priority: .utility) {
                DatabaseManager.shared.isArtistFollowed(name)
            }.value
            await MainActor.run {
                isFollowed = followed
            }
        }
        .trackPushedDetail(container)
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
            theme.backgroundColor.ignoresSafeArea()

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
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(container.groupedAlbums) { album in
                            NavigationLink(value: AppNavRoute.albumDetail(album)) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Color.clear
                                        .aspectRatio(1, contentMode: .fit)
                                        .overlay(
                                            GeometryReader { geo in
                                                ArtworkView(track: album.representativeTrack, cornerRadius: 10, size: geo.size.width)
                                            }
                                        )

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
        .navigationTitle("Альбомы")
        .toolbar(theme.config.tabBarStyle == .floatingPill ? .hidden : .visible, for: .tabBar)
        .trackPushedDetail(container)
    }
}

struct AlbumDetailView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var theme: ThemeManager
    let album: AlbumGroup

    var body: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()

            List {
                VStack(spacing: 14) {
                    ArtworkView(track: album.representativeTrack, cornerRadius: 14, size: 190)
                        .shadow(color: .black.opacity(0.5), radius: 20, y: 10)

                    Text(album.title)
                        .font(.title3.bold())
                        .multilineTextAlignment(.center)
                    Text(album.artist)
                        .font(.subheadline)
                        .foregroundStyle(theme.accentColor)

                    HStack(spacing: 12) {
                        Button {
                            player.playQueue(album.tracks, startIndex: 0)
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

                        Button {
                            player.playQueue(album.tracks, startIndex: 0, shuffled: true)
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
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                ForEach(Array(album.tracks.enumerated()), id: \.element.id) { idx, track in
                    TrackRowView(track: track, trackNumber: idx + 1) {
                        player.playQueue(album.tracks, startIndex: idx)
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
                                downloads.removeOfflineCopy(for: track)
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
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(theme.config.tabBarStyle == .floatingPill ? .hidden : .visible, for: .tabBar)
        .trackPushedDetail(container)
    }
}
