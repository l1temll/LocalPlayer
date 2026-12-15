import SwiftUI

struct SearchView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    enum SearchScope: String, CaseIterable {
        case local = "Медиатека"
        case soundcloud = "SoundCloud"
        case youtube = "YouTube Music"
    }

    @Binding var path: NavigationPath
    @ObservedObject var session: SearchSessionState

    @State private var activeSearchToken = UUID()
    @State private var debounceTask: Task<Void, Never>?
    @State private var recentQueries: [String] = UserDefaults.standard.stringArray(forKey: "lp_recent_search_queries_v1") ?? []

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
                theme.backgroundColor.ignoresSafeArea()

                VStack(spacing: 0) {
                    VStack(spacing: 10) {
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
                        .background(theme.elevatedColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.white.opacity(0.08), lineWidth: 0.6)
                        )

                        Picker("Источник", selection: $session.scope) {
                            ForEach(SearchScope.allCases, id: \.self) { s in
                                Text(s.rawValue).tag(s)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: session.scope) { _, _ in
                            if !session.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && session.scope != .local {
                                performSearch()
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                    .background(theme.backgroundColor)

                    Divider()
                        .background(Color.white.opacity(0.08))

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
            .toolbar(theme.config.tabBarStyle == .floatingPill ? .hidden : .visible, for: .tabBar)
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
                                        .background(theme.elevatedColor, in: Capsule())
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
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 32, height: 32)
                        .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.primaryTextColor)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [tint.opacity(0.14), theme.elevatedColor],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: CGFloat(theme.config.cardCornerRadius), style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CGFloat(theme.config.cardCornerRadius), style: .continuous)
                    .stroke(Color.white.opacity(0.10), lineWidth: 0.7)
            )
        }
        .buttonStyle(.pressScale)
    }

    private var localResultsList: some View {
        List {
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
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    recordSearchQueryIfNeeded(session.query)
                    _ = container.saveRemoteTrack(remote, playImmediately: true, download: false)
                }
                .contextMenu {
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
