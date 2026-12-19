import ImageIO
import SwiftUI
import UIKit

struct SearchView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var navRouter: AppNavigationRouter

    enum SearchScope: String, CaseIterable {
        case local = "Медиатека"
        case soundcloud = "SoundCloud"
        case youtube = "YouTube Music"
    }

    @Binding var path: NavigationPath
    @ObservedObject var session: SearchSessionState

    @Namespace private var scopePillNamespace
    @State private var activeSearchToken = UUID()
    @State private var debounceTask: Task<Void, Never>?
    @State private var searchTask: Task<Void, Never>?
    @State private var localFilterTask: Task<Void, Never>?
    @State private var matchingArtists: [ArtistGroup] = []
    @State private var localMatches: [Track] = []
    @State private var paginationFailed: Bool = false
    @State private var suppressNextLiveSearchQuery: String?
    @State private var recentQueries: [String] = UserDefaults.standard.stringArray(forKey: "lp_recent_search_queries_v1") ?? []

    private let browseColumns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                AppAmbientBackdrop(intensity: 1.0)

                VStack(spacing: 0) {
                    VStack(spacing: 12) {
                        HStack(spacing: 9) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(LplayPalette.secondaryText)
                            TextField("Артисты, песни, ссылки...", text: $session.query)
                                .foregroundStyle(LplayPalette.primaryText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.search)
                                .onSubmit {
                                    debounceTask?.cancel()
                                    performSearch(recordHistory: true)
                                }
                                .onChange(of: session.query) { _, newValue in
                                    if suppressNextLiveSearchQuery == newValue {
                                        suppressNextLiveSearchQuery = nil
                                        return
                                    }
                                    if session.scope == .local {
                                        scheduleLocalFilterRefresh()
                                    } else {
                                        scheduleLiveSearch(for: newValue)
                                    }
                                }
                            if !session.query.isEmpty {
                                Button {
                                    debounceTask?.cancel()
                                    searchTask?.cancel()
                                    localFilterTask?.cancel()
                                    activeSearchToken = UUID()
                                    suppressNextLiveSearchQuery = nil
                                    paginationFailed = false
                                    session.query = ""
                                    session.remoteResults = []
                                    session.nextCursor = nil
                                    session.searchError = nil
                                    session.isSearching = false
                                    session.isLoadingMore = false
                                    matchingArtists = []
                                    localMatches = []
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(LplayPalette.secondaryText)
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                        )

                        // Clean Segmented Source Switcher with Clear Active State
                        HStack(spacing: 4) {
                            ForEach(SearchScope.allCases, id: \.self) { scopeItem in
                                let active = (session.scope == scopeItem)
                                Button {
                                    let previousScope = session.scope
                                    theme.triggerHaptic(.light)
                                    guard previousScope != scopeItem else { return }

                                    debounceTask?.cancel()
                                    searchTask?.cancel()
                                    localFilterTask?.cancel()
                                    activeSearchToken = UUID()
                                    paginationFailed = false
                                    session.isSearching = false
                                    session.isLoadingMore = false
                                    session.searchError = nil

                                    if scopeItem != .local && previousScope != scopeItem {
                                        session.remoteResults = []
                                        session.nextCursor = nil
                                    }

                                    withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                                        session.scope = scopeItem
                                    }

                                    let trimmed = session.query.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if scopeItem == .local {
                                        matchingArtists = []
                                        localMatches = []
                                        scheduleLocalFilterRefresh(immediate: true)
                                    } else {
                                        matchingArtists = []
                                        localMatches = []
                                        if trimmed.count >= 2 && !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
                                            performSearch()
                                        }
                                    }
                                } label: {
                                    Text(scopeItem.rawValue)
                                        .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? LplayPalette.primaryText : LplayPalette.secondaryText)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                        .background {
                                            if active {
                                                Capsule()
                                                    .fill(theme.accentColor.opacity(0.30))
                                                    .overlay(
                                                        Capsule()
                                                            .strokeBorder(theme.accentColor.opacity(0.65), lineWidth: 0.75)
                                                    )
                                                    .matchedGeometryEffect(id: "searchScopePill", in: scopePillNamespace)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(4)
                        .background(Color.white.opacity(0.05), in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                        )
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 10)

                    let trimmedQuery = session.query.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedQuery.isEmpty {
                        appleMusicBrowseGrid
                    } else if session.scope == .local {
                        localResultsList
                    } else if session.isSearching {
                        Spacer()
                        ProgressView("Ищем в \(session.scope.rawValue)...")
                            .tint(theme.accentColor)
                        Spacer()
                    } else if let err = session.searchError {
                        Spacer()
                        VStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.title2)
                                .foregroundStyle(theme.dangerColor)
                            Text(err)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("Повторить") { performSearch() }
                                .buttonStyle(.borderedProminent)
                        }
                        .padding()
                        Spacer()
                    } else {
                        remoteResultsList
                    }
                }
            }
            .navigationTitle("Поиск")
            .navigationBarTitleDisplayMode(.inline)
            .withAppNavDestinations()
            .onAppear {
                scheduleLocalFilterRefresh(immediate: true)
            }
            .onChange(of: container.tracks) { _, _ in
                scheduleLocalFilterRefresh(immediate: true)
            }
            .onChange(of: container.groupedArtists) { _, _ in
                scheduleLocalFilterRefresh(immediate: true)
            }
        }
    }

    private var appleMusicBrowseGrid: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                if !recentQueries.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Недавние запросы")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(LplayPalette.secondaryText)
                            Spacer()
                            Button("Очистить") {
                                recentQueries = []
                                UserDefaults.standard.removeObject(forKey: "lp_recent_search_queries_v1")
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.accentColor)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(recentQueries, id: \.self) { hist in
                                    Button {
                                        suppressNextLiveSearchQuery = hist
                                        session.query = hist
                                        if session.scope == .local {
                                            scheduleLocalFilterRefresh(immediate: true)
                                        } else {
                                            performSearch(recordHistory: false)
                                        }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: "clock.arrow.circlepath")
                                                .font(.system(size: 11))
                                                .foregroundStyle(LplayPalette.secondaryText)
                                            Text(hist)
                                                .font(.system(size: 13, weight: .medium))
                                                .lineLimit(1)
                                        }
                                        .foregroundStyle(LplayPalette.primaryText)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6.5)
                                        .background(Color.white.opacity(0.055), in: Capsule())
                                        .overlay(
                                            Capsule()
                                                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.5)
                                        )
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

                Text("Быстрый доступ")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(LplayPalette.primaryText)

                LazyVGrid(columns: browseColumns, spacing: 10) {
                    browseCard(
                        title: "Моя волна",
                        subtitle: "Под ваш вкус",
                        icon: "infinity",
                        tint: theme.accentColor
                    ) {
                        container.startWave(mode: .myWave)
                    }

                    browseCard(
                        title: "Импорт плейлиста",
                        subtitle: "Spotify, SC, YT",
                        icon: "link.badge.plus",
                        tint: Color(red: 0.25, green: 0.78, blue: 0.45)
                    ) {
                        container.isShowingImportSheet = true
                    }

                    browseCard(
                        title: "Перемешать всё",
                        subtitle: "\(container.tracks.count) треков",
                        icon: "shuffle",
                        tint: Color(red: 0.95, green: 0.48, blue: 0.18)
                    ) {
                        container.playRandomAll()
                    }

                    browseCard(
                        title: "Забытое",
                        subtitle: "Давно не играло",
                        icon: "clock.arrow.circlepath",
                        tint: Color(red: 0.28, green: 0.56, blue: 0.96)
                    ) {
                        container.startWave(mode: .forgotten)
                    }

                    browseCard(
                        title: "Новое для меня",
                        subtitle: "Редкие треки",
                        icon: "sparkles",
                        tint: Color(red: 0.65, green: 0.36, blue: 0.96)
                    ) {
                        container.startWave(mode: .discovery)
                    }

                    browseCard(
                        title: "Оформление",
                        subtitle: "Темы и макет",
                        icon: "paintbrush.pointed.fill",
                        tint: Color(red: 0.94, green: 0.28, blue: 0.58)
                    ) {
                        container.isShowingCustomization = true
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 12)

            Color.clear
                .frame(height: bottomScrollClearance > 0 ? 12 : (player.currentTrack != nil ? 76 : 24))
        }
        .contentMargins(.bottom, bottomScrollClearance > 0 ? bottomScrollClearance : nil, for: .scrollContent)
    }

    private func browseCard(title: String, subtitle: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(LplayPalette.primaryText)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(LplayPalette.secondaryText)
                        .lineLimit(1)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 90, alignment: .leading)
            .lplayCalmSurface(cornerRadius: 15)
        }
        .buttonStyle(.pressScale)
    }

    @ViewBuilder
    private var matchingArtistsRow: some View {
        if !matchingArtists.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Исполнители")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(matchingArtists) { artist in
                            Button {
                                theme.triggerHaptic(.light)
                                navRouter.openArtist(artist, container: container)
                            } label: {
                                VStack(spacing: 6) {
                                    ArtistAvatarView(group: artist, size: 58, showVerifiedBadge: true)
                                    Text(artist.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(theme.primaryTextColor)
                                        .lineLimit(1)
                                }
                                .frame(width: 72)
                            }
                            .buttonStyle(.pressScale)
                        }
                    }
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private var localResultsList: some View {
        let trimmed = session.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return List {
            matchingArtistsRow
            if matchingArtists.isEmpty && localMatches.isEmpty {
                searchEmptyState(
                    title: trimmed.count < 2 ? "Введите минимум 2 символа" : "Ничего не найдено",
                    subtitle: trimmed.count < 2 ? "Поиск идёт по названию, исполнителю и альбому" : "Попробуйте изменить запрос"
                )
            } else {
                ForEach(Array(localMatches.enumerated()), id: \.element.id) { idx, track in
                    TrackRowView(track: track) {
                        player.playQueue(localMatches, startIndex: idx)
                    }
                    .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, bottomScrollClearance > 0 ? bottomScrollClearance : 76, for: .scrollContent)
    }

    private var remoteResultsList: some View {
        let trimmed = session.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return List {
            if session.remoteResults.isEmpty {
                searchEmptyState(
                    title: trimmed.count < 2 ? "Введите минимум 2 символа" : "Ничего не найдено",
                    subtitle: trimmed.count < 2 ? "Введите запрос или вставьте ссылку на трек / плейлист" : "Попробуйте другой запрос или источник"
                )
            } else {
                Text("Найдено треков: \(session.remoteResults.count)\(session.nextCursor != nil ? "+" : "")")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            ForEach(session.remoteResults) { remote in
                let alreadyOffline = container.offlineSourcePairs.contains("\(remote.sourceID)::\(remote.remoteID)")
                HStack(spacing: 12) {
                    CachedRemoteThumbView(url: remote.artworkURL, accentColor: theme.accentColor)
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(remote.title)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(theme.primaryTextColor)
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            Text(remote.artist)
                                .lineLimit(1)
                            if remote.duration > 0 {
                                Text("•")
                                Text(formatDuration(remote.duration))
                            }
                        }
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    Button {
                        let saved = container.saveRemoteTrack(remote, playImmediately: false, download: false)
                        container.addToPlaylistTrack = saved
                    } label: {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 21))
                            .foregroundStyle(theme.secondaryTextColor)
                    }
                    .buttonStyle(.plain)

                    Button {
                        guard !alreadyOffline else { return }
                        _ = container.saveRemoteTrack(remote, playImmediately: false, download: true)
                        container.showToast("Добавлено в загрузки")
                    } label: {
                        Image(systemName: alreadyOffline ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(alreadyOffline ? theme.offlineGreen : theme.accentColor)
                    }
                    .buttonStyle(.plain)
                    .disabled(alreadyOffline)
                    .accessibilityLabel(alreadyOffline ? "Уже офлайн" : "Скачать офлайн")

                    Menu {
                        remoteContextMenuItems(for: remote, alreadyOffline: alreadyOffline)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 32)
                            .contentShape(Rectangle())
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    recordSearchQueryIfNeeded(session.query)
                    _ = container.saveRemoteTrack(remote, playImmediately: true, download: false)
                }
                .contextMenu {
                    remoteContextMenuItems(for: remote, alreadyOffline: alreadyOffline)
                }
                .onAppear {
                    if remote.id == session.remoteResults.last?.id,
                       session.nextCursor != nil,
                       !paginationFailed {
                        loadMoreResults()
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparatorTint(Color.white.opacity(0.08))
            }

            if session.nextCursor != nil {
                HStack {
                    Spacer()
                    if session.isLoadingMore {
                        ProgressView("Загружаем ещё...")
                            .tint(theme.accentColor)
                    } else if paginationFailed {
                        Button("Не удалось загрузить ещё • Повторить") {
                            paginationFailed = false
                            loadMoreResults()
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.dangerColor)
                    } else {
                        Button("Загрузить ещё") {
                            loadMoreResults()
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.accentColor)
                    }
                    Spacer()
                }
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, bottomScrollClearance > 0 ? bottomScrollClearance : 76, for: .scrollContent)
    }

    private func searchEmptyState(title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.title2)
                .foregroundStyle(theme.secondaryTextColor)
            Text(title)
                .font(.headline)
                .foregroundStyle(theme.primaryTextColor)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(theme.secondaryTextColor)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    @ViewBuilder
    private func remoteContextMenuItems(for remote: RemoteTrack, alreadyOffline: Bool) -> some View {
        let artistChoices = container.artistChoices(for: remote)
        if artistChoices.count > 1 {
            Menu {
                ForEach(artistChoices) { choice in
                    Button {
                        navRouter.openArtist(key: choice.key, name: choice.name, container: container)
                    } label: {
                        Label(choice.name, systemImage: "person.circle")
                    }
                }
            } label: {
                Label("Перейти к артисту", systemImage: "person.circle")
            }
        } else if let primary = artistChoices.first {
            Button {
                navRouter.openArtist(key: primary.key, name: primary.name, container: container)
            } label: {
                Label("Перейти к артисту", systemImage: "person.circle")
            }
        }

        Button {
            let saved = container.saveRemoteTrack(remote, playImmediately: false, download: false)
            container.addToPlaylistTrack = saved
        } label: {
            Label("Добавить в плейлист", systemImage: "text.badge.plus")
        }
        Button {
            let saved = container.saveRemoteTrack(remote, playImmediately: false, download: false)
            player.enqueueNext(saved)
            container.showToast("Играет следующим")
        } label: {
            Label("Играть следующим", systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        Button {
            _ = container.saveRemoteTrack(remote, playImmediately: false, download: true)
            container.showToast("Добавлено в загрузки")
        } label: {
            Label(alreadyOffline ? "Уже офлайн" : "Скачать офлайн", systemImage: alreadyOffline ? "checkmark.circle" : "arrow.down.circle")
        }
        .disabled(alreadyOffline)
    }

    private func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func scheduleLocalFilterRefresh(immediate: Bool = false) {
        localFilterTask?.cancel()
        guard session.scope == .local else {
            matchingArtists = []
            localMatches = []
            return
        }
        let q = session.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            matchingArtists = []
            localMatches = []
            return
        }
        let tracksSnapshot = container.tracks
        let artistsSnapshot = container.groupedArtists
        localFilterTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            guard !Task.isCancelled else { return }
            let computed = await Task.detached(priority: .userInitiated) { () -> ([ArtistGroup], [Track]) in
                let artists: [ArtistGroup] = q.count >= 2
                    ? Array(artistsSnapshot.filter { $0.name.localizedCaseInsensitiveContains(q) }.prefix(8))
                    : []
                let tracks = tracksSnapshot.filter {
                    $0.title.localizedCaseInsensitiveContains(q) ||
                    $0.artist.localizedCaseInsensitiveContains(q) ||
                    $0.album.localizedCaseInsensitiveContains(q)
                }
                return (artists, tracks)
            }.value
            guard !Task.isCancelled else { return }
            matchingArtists = computed.0
            localMatches = computed.1
        }
    }

    private func scheduleLiveSearch(for text: String) {
        debounceTask?.cancel()
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            searchTask?.cancel()
            activeSearchToken = UUID()
            paginationFailed = false
            session.remoteResults = []
            session.nextCursor = nil
            session.searchError = nil
            session.isSearching = false
            session.isLoadingMore = false
            return
        }
        guard session.scope != .local else { return }
        if q.lowercased().hasPrefix("http://") || q.lowercased().hasPrefix("https://") {
            return
        }
        guard q.count >= 2 else { return }

        debounceTask = Task {
            try? await Task.sleep(nanoseconds: 420_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                performSearch(recordHistory: false)
            }
        }
    }

    private func recordSearchQueryIfNeeded(_ raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2, !q.lowercased().hasPrefix("http") else { return }
        var updated = recentQueries.filter { $0.caseInsensitiveCompare(q) != .orderedSame }
        updated.insert(q, at: 0)
        if updated.count > 6 { updated = Array(updated.prefix(6)) }
        recentQueries = updated
        UserDefaults.standard.set(updated, forKey: "lp_recent_search_queries_v1")
    }

    private func performSearch(recordHistory: Bool = false) {
        debounceTask?.cancel()
        let q = session.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }

        if q.lowercased().hasPrefix("http://") || q.lowercased().hasPrefix("https://") {
            container.pendingImportURL = q
            session.query = ""
            container.isShowingImportSheet = true
            return
        }
        if recordHistory {
            recordSearchQueryIfNeeded(q)
        }
        guard session.scope != .local else { return }

        searchTask?.cancel()
        let token = UUID()
        activeSearchToken = token
        paginationFailed = false
        session.isSearching = true
        session.isLoadingMore = false
        session.nextCursor = nil
        session.searchError = nil
        let provider: RemoteMediaProvider = (session.scope == .soundcloud)
            ? ProviderRegistry.shared.soundCloud
            : ProviderRegistry.shared.youtubeMusic

        searchTask = Task {
            do {
                let page = try await provider.searchPage(query: q, cursor: nil)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard self.activeSearchToken == token else { return }
                    self.session.remoteResults = page.tracks
                    self.session.nextCursor = page.nextCursor
                    self.session.isSearching = false
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    guard self.activeSearchToken == token else { return }
                    self.session.searchError = error.localizedDescription
                    self.session.isSearching = false
                }
            }
        }
    }

    private func loadMoreResults() {
        guard let cursor = session.nextCursor, !session.isLoadingMore, !session.isSearching, session.scope != .local else { return }
        let q = session.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }

        let token = activeSearchToken
        paginationFailed = false
        session.isLoadingMore = true
        let provider: RemoteMediaProvider = (session.scope == .soundcloud)
            ? ProviderRegistry.shared.soundCloud
            : ProviderRegistry.shared.youtubeMusic

        searchTask?.cancel()
        searchTask = Task {
            do {
                let page = try await provider.searchPage(query: q, cursor: cursor)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard self.activeSearchToken == token else { return }
                    var seen = Set(self.session.remoteResults.map(\.id))
                    for item in page.tracks where seen.insert(item.id).inserted {
                        self.session.remoteResults.append(item)
                    }
                    self.session.nextCursor = page.nextCursor
                    self.session.isLoadingMore = false
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    guard self.activeSearchToken == token else { return }
                    self.paginationFailed = true
                    self.session.isLoadingMore = false
                }
            }
        }
    }
}

private struct CachedRemoteThumbView: View {
    @MainActor
    private static let cache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 250
        return c
    }()

    let url: URL?
    let accentColor: Color

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(accentColor.opacity(0.2))
                    .overlay(Image(systemName: "music.note").foregroundStyle(accentColor))
            }
        }
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            if let cached = Self.cache.object(forKey: url as NSURL) {
                image = cached
                return
            }
            image = nil
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard !Task.isCancelled else { return }
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    return
                }
                let decoded = await Task.detached(priority: .utility) { () -> UIImage? in
                    Self.downsampleImage(data: data, maxPixelSize: 160)
                }.value
                guard !Task.isCancelled, let decoded else { return }
                Self.cache.setObject(decoded, forKey: url as NSURL)
                image = decoded
            } catch {
                return
            }
        }
    }

    nonisolated private static func downsampleImage(data: Data, maxPixelSize: CGFloat) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let downsampleOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
