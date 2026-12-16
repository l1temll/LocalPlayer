import SwiftUI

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
    @State private var recentQueries: [String] = UserDefaults.standard.stringArray(forKey: "lp_recent_search_queries_v1") ?? []

    private var matchingArtists: [ArtistGroup] {
        let q = session.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard q.count >= 2 else { return [] }
        return Array(container.groupedArtists.filter { $0.name.lowercased().contains(q) }.prefix(8))
    }

    private var localMatches: [Track] {
        let q = session.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return container.tracks.filter {
            $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q)
        }
    }

    private let browseColumns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                AppAmbientBackdrop(intensity: 1.0)

                VStack(spacing: 0) {
                    VStack(spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(.secondary)
                            TextField("Артисты, песни, ссылки...", text: $session.query)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.search)
                                .onSubmit {
                                    debounceTask?.cancel()
                                    performSearch(recordHistory: true)
                                }
                                .onChange(of: session.query) { _, newValue in
                                    scheduleLiveSearch(for: newValue)
                                }
                            if !session.query.isEmpty {
                                Button {
                                    debounceTask?.cancel()
                                    session.query = ""
                                    session.remoteResults = []
                                    session.nextCursor = nil
                                    session.searchError = nil
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .lplayGlassSurface(cornerRadius: 15)

                        // Sliding Luminous Liquid Glass Segmented Control
                        HStack(spacing: 4) {
                            ForEach(SearchScope.allCases, id: \.self) { scopeItem in
                                let active = (session.scope == scopeItem)
                                Button {
                                    theme.triggerHaptic(.light)
                                    withAnimation(.spring(response: 0.34, dampingFraction: 0.76)) {
                                        session.scope = scopeItem
                                    }
                                    if !session.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && scopeItem != .local {
                                        performSearch()
                                    }
                                } label: {
                                    Text(scopeItem.rawValue)
                                        .font(.system(size: 12.5, weight: active ? .bold : .medium))
                                        .foregroundStyle(active ? Color.white : theme.secondaryTextColor)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                        .background {
                                            if active {
                                                Capsule()
                                                    .fill(
                                                        LinearGradient(
                                                            colors: [
                                                                LplayPalette.ambientVioletBright.opacity(0.55),
                                                                LplayPalette.ambientVioletCore.opacity(0.42)
                                                            ],
                                                            startPoint: .topLeading,
                                                            endPoint: .bottomTrailing
                                                        )
                                                    )
                                                    .overlay(
                                                        Capsule().strokeBorder(
                                                            LinearGradient(
                                                                colors: [
                                                                    Color(red: 0.94, green: 0.90, blue: 1.0).opacity(0.45),
                                                                    Color.white.opacity(0.10)
                                                                ],
                                                                startPoint: .topLeading,
                                                                endPoint: .bottomTrailing
                                                            ),
                                                            lineWidth: 0.9
                                                        )
                                                    )
                                                    .shadow(color: LplayPalette.ambientVioletBright.opacity(0.48), radius: 10, y: 2)
                                                    .matchedGeometryEffect(id: "searchScopePill", in: scopePillNamespace)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(4)
                        .lplayGlassCapsule()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 10)

                    if session.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        appleMusicBrowseGrid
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
                    } else if session.scope == .local {
                        localResultsList
                    } else {
                        remoteResultsList
                    }
                }
            }
            .navigationTitle("Поиск")
            .navigationBarTitleDisplayMode(.inline)
            .withAppNavDestinations()
        }
    }

    private var appleMusicBrowseGrid: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                if !recentQueries.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Недавние запросы")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.secondary)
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
                                        session.query = hist
                                        performSearch(recordHistory: false)
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: "clock.arrow.circlepath")
                                                .font(.system(size: 11))
                                            Text(hist)
                                                .font(.system(size: 13, weight: .medium))
                                                .lineLimit(1)
                                        }
                                        .foregroundStyle(theme.primaryTextColor)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .liquidGlassCapsule()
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
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(theme.primaryTextColor)

                LazyVGrid(columns: browseColumns, spacing: 12) {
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
            .padding(.top, 14)
            .padding(.bottom, 12)
        }
        .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
    }

    private func browseCard(title: String, subtitle: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint)
                        .lplayIconGlassTile(cornerRadius: 10, size: 32, glowTint: tint)
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(theme.primaryTextColor)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
            .background(alignment: .topLeading) {
                RadialGradient(
                    stops: [
                        .init(color: tint.opacity(0.28), location: 0.0),
                        .init(color: tint.opacity(0.08), location: 0.48),
                        .init(color: .clear, location: 1.0)
                    ],
                    center: UnitPoint(x: 0.16, y: 0.24),
                    startRadius: 2,
                    endRadius: 68
                )
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .allowsHitTesting(false)
            }
            .lplayGlassSurface(cornerRadius: 18)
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
        List {
            matchingArtistsRow
            ForEach(Array(localMatches.enumerated()), id: \.element.id) { idx, track in
                TrackRowView(track: track) {
                    player.playQueue(localMatches, startIndex: idx)
                }
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
    }

    private var remoteResultsList: some View {
        List {
            matchingArtistsRow

            if !session.remoteResults.isEmpty {
                Text("Найдено треков: \(session.remoteResults.count)\(session.nextCursor != nil ? "+" : "")")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            ForEach(session.remoteResults) { remote in
                HStack(spacing: 12) {
                    AsyncImage(url: remote.artworkURL) { phase in
                        if let img = phase.image {
                            img.resizable().scaledToFill()
                        } else {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(theme.accentColor.opacity(0.2))
                                .overlay(Image(systemName: "music.note").foregroundStyle(theme.accentColor))
                        }
                    }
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

                    let alreadyOffline = container.tracks.contains {
                        $0.sourceID == remote.sourceID && $0.remoteID == remote.remoteID && $0.isAvailableOffline
                    }
                    Button {
                        _ = container.saveRemoteTrack(remote, playImmediately: false, download: true)
                        container.showToast("Добавлено в загрузки")
                    } label: {
                        Image(systemName: alreadyOffline ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(alreadyOffline ? theme.offlineGreen : theme.accentColor)
                    }
                    .buttonStyle(.plain)

                    Menu {
                        remoteContextMenuItems(for: remote)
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
                    remoteContextMenuItems(for: remote)
                }
                .onAppear {
                    if remote.id == session.remoteResults.last?.id, session.nextCursor != nil {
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
        .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
    }

    @ViewBuilder
    private func remoteContextMenuItems(for remote: RemoteTrack) -> some View {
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
            Label("Скачать офлайн", systemImage: "arrow.down.circle")
        }
    }

    private func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func scheduleLiveSearch(for text: String) {
        debounceTask?.cancel()
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            activeSearchToken = UUID()
            session.remoteResults = []
            session.nextCursor = nil
            session.searchError = nil
            session.isSearching = false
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

        let token = UUID()
        activeSearchToken = token
        session.isSearching = true
        session.isLoadingMore = false
        session.nextCursor = nil
        session.searchError = nil
        let provider: RemoteMediaProvider = (session.scope == .soundcloud)
            ? ProviderRegistry.shared.soundCloud
            : ProviderRegistry.shared.youtubeMusic

        Task {
            do {
                let page = try await provider.searchPage(query: q, cursor: nil)
                await MainActor.run {
                    guard self.activeSearchToken == token else { return }
                    self.session.remoteResults = page.tracks
                    self.session.nextCursor = page.nextCursor
                    self.session.isSearching = false
                }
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
        session.isLoadingMore = true
        let provider: RemoteMediaProvider = (session.scope == .soundcloud)
            ? ProviderRegistry.shared.soundCloud
            : ProviderRegistry.shared.youtubeMusic

        Task {
            do {
                let page = try await provider.searchPage(query: q, cursor: cursor)
                await MainActor.run {
                    guard self.activeSearchToken == token else { return }
                    var seen = Set(self.session.remoteResults.map(\.id))
                    for item in page.tracks where seen.insert(item.id).inserted {
                        self.session.remoteResults.append(item)
                    }
                    self.session.nextCursor = page.nextCursor
                    self.session.isLoadingMore = false
                }
            } catch {
                await MainActor.run {
                    guard self.activeSearchToken == token else { return }
                    self.session.isLoadingMore = false
                }
            }
        }
    }
}
