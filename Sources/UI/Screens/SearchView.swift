import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var theme: ThemeManager

    enum SearchScope: String, CaseIterable {
        case local = "Медиатека"
        case soundcloud = "SoundCloud"
        case youtube = "YouTube Music"
    }

    @State private var scope: SearchScope = .soundcloud
    @State private var query: String = ""
    @State private var remoteResults: [RemoteTrack] = []
    @State private var isSearching: Bool = false
    @State private var searchError: String?

    private var localMatches: [Track] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return container.tracks.filter {
            $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q)
        }
    }

    private let browseColumns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ZStack {
                theme.backgroundColor.ignoresSafeArea()

                VStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("Артисты, песни, ссылки...", text: $query)
                            .submitLabel(.search)
                            .onSubmit { performSearch() }
                        if !query.isEmpty {
                            Button {
                                query = ""
                                remoteResults = []
                                searchError = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(theme.elevatedColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 16)

                    Picker("Источник", selection: $scope) {
                        ForEach(SearchScope.allCases, id: \.self) { s in
                            Text(s.rawValue).tag(s)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .onChange(of: scope) { _, _ in
                        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && scope != .local {
                            performSearch()
                        }
                    }

                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        appleMusicBrowseGrid
                    } else if isSearching {
                        Spacer()
                        ProgressView("Ищем в \(scope.rawValue)...")
                            .tint(theme.accentColor)
                        Spacer()
                    } else if let err = searchError {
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
                    } else if scope == .local {
                        localResultsList
                    } else {
                        remoteResultsList
                    }
                }
            }
            .navigationTitle("Поиск")
            .navigationBarTitleDisplayMode(.large)
            .toolbar(theme.config.tabBarStyle == .floatingPill ? .hidden : .visible, for: .tabBar)
        }
    }

    private var appleMusicBrowseGrid: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Обзор")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)

                LazyVGrid(columns: browseColumns, spacing: 12) {
                    browseCard(
                        title: "Моя волна",
                        icon: "infinity",
                        colors: [theme.accentColor, Color(red: 0.45, green: 0.05, blue: 0.16)]
                    ) {
                        container.startWave(mode: .myWave)
                    }

                    browseCard(
                        title: "Импорт плейлиста",
                        icon: "link.badge.plus",
                        colors: [Color(red: 0.52, green: 0.22, blue: 0.96), Color(red: 0.22, green: 0.08, blue: 0.48)]
                    ) {
                        container.isShowingImportSheet = true
                    }

                    browseCard(
                        title: "Перемешать всё",
                        icon: "shuffle",
                        colors: [Color(red: 0.95, green: 0.38, blue: 0.14), Color(red: 0.48, green: 0.14, blue: 0.04)]
                    ) {
                        container.playRandomAll()
                    }

                    browseCard(
                        title: "Забытое",
                        icon: "clock.arrow.circlepath",
                        colors: [Color(red: 0.16, green: 0.48, blue: 0.94), Color(red: 0.06, green: 0.18, blue: 0.44)]
                    ) {
                        container.startWave(mode: .forgotten)
                    }

                    browseCard(
                        title: "Новое для меня",
                        icon: "sparkles",
                        colors: [Color(red: 0.14, green: 0.72, blue: 0.48), Color(red: 0.05, green: 0.32, blue: 0.20)]
                    ) {
                        container.startWave(mode: .discovery)
                    }

                    browseCard(
                        title: "Кастомизация UI",
                        icon: "paintbrush.pointed.fill",
                        colors: [Color(red: 0.85, green: 0.18, blue: 0.55), Color(red: 0.36, green: 0.06, blue: 0.24)]
                    ) {
                        container.isShowingCustomization = true
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 20)
        }
    }

    private func browseCard(title: String, icon: String, colors: [Color], action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)

                VStack(alignment: .leading) {
                    HStack {
                        Spacer()
                        Image(systemName: icon)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    Spacer()
                    Text(title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                }
                .padding(14)
            }
            .frame(height: 102)
            .clipShape(RoundedRectangle(cornerRadius: CGFloat(theme.config.cardCornerRadius), style: .continuous))
        }
        .buttonStyle(.plain)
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
    }

    private var remoteResultsList: some View {
        List {
            ForEach(remoteResults) { remote in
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
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(remote.artist)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Button {
                        _ = container.saveRemoteTrack(remote, playImmediately: false, download: true)
                        container.showToast("Добавлено в загрузки")
                    } label: {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(theme.accentColor)
                    }
                    .buttonStyle(.plain)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    _ = container.saveRemoteTrack(remote, playImmediately: true, download: false)
                }
                .listRowBackground(Color.clear)
                .listRowSeparatorTint(Color.white.opacity(0.08))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func performSearch() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }

        if q.lowercased().hasPrefix("http://") || q.lowercased().hasPrefix("https://") {
            container.pendingImportURL = q
            query = ""
            container.isShowingImportSheet = true
            return
        }
        guard scope != .local else { return }

        isSearching = true
        searchError = nil
        let provider: RemoteMediaProvider = (scope == .soundcloud)
            ? ProviderRegistry.shared.soundCloud
            : ProviderRegistry.shared.youtubeMusic

        Task {
            do {
                let items = try await provider.search(query: q)
                await MainActor.run {
                    self.remoteResults = items
                    self.isSearching = false
                }
            } catch {
                await MainActor.run {
                    self.searchError = error.localizedDescription
                    self.isSearching = false
                }
            }
        }
    }
}
