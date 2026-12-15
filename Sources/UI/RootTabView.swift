import SwiftUI
import UIKit

// MARK: - Bottom Scroll Clearance EnvironmentKey

private struct BottomScrollClearanceKey: EnvironmentKey {
    static let defaultValue: CGFloat = 92
}

extension EnvironmentValues {
    var bottomScrollClearance: CGFloat {
        get { self[BottomScrollClearanceKey.self] }
        set { self[BottomScrollClearanceKey.self] = newValue }
    }
}

// MARK: - Typed Navigation Routes Per Tab

enum AppNavRoute: Hashable {
    case recentTracks
    case playlistsList
    case artistsList
    case albumsList
    case songsCollection(title: String, mode: SongsCollectionView.Mode)
    case playlistDetail(Playlist)
    case smartPlaylist(SmartPlaylistKind)
    case artistDetail(ArtistGroup)
    case albumDetail(AlbumGroup)
    case manageOffline
}

// MARK: - Centralized Artist Navigation Router

@MainActor
final class AppNavigationRouter: ObservableObject {
    @Published var pendingArtistRoute: ArtistGroup?

    func openArtist(key: String, name: String, container: AppContainer) {
        let group = container.resolveArtistGroup(key: key, displayName: name)
        openArtist(group, container: container)
    }

    func openArtist(for track: Track, container: AppContainer) {
        let choices = container.artistChoices(for: track)
        if let first = choices.first {
            openArtist(key: first.key, name: first.name, container: container)
        }
    }

    func openArtist(for remote: RemoteTrack, container: AppContainer) {
        let choices = container.artistChoices(for: remote)
        if let first = choices.first {
            openArtist(key: first.key, name: first.name, container: container)
        }
    }

    func openArtist(_ group: ArtistGroup, container: AppContainer) {
        if container.isShowingNowPlaying {
            container.isShowingNowPlaying = false
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 240_000_000)
                self?.pendingArtistRoute = group
            }
        } else {
            pendingArtistRoute = group
        }
    }

    func consumeArtistRoute() {
        pendingArtistRoute = nil
    }
}

extension View {
    func withAppNavDestinations() -> some View {
        navigationDestination(for: AppNavRoute.self) { route in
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
    }
}

// MARK: - Persistent Search Session State (kept across tab switches)

@MainActor
final class SearchSessionState: ObservableObject {
    @Published var scope: SearchView.SearchScope = .soundcloud
    @Published var query: String = ""
    @Published var remoteResults: [RemoteTrack] = []
    @Published var nextCursor: String? = nil
    @Published var isSearching: Bool = false
    @Published var isLoadingMore: Bool = false
    @Published var searchError: String?
}

// MARK: - Root Tab View

struct RootTabView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var effects: AudioEffectsEngine
    @EnvironmentObject private var theme: ThemeManager

    @Namespace private var tabPillNamespace
    @StateObject private var searchSession = SearchSessionState()
    @StateObject private var navRouter = AppNavigationRouter()
    @State private var tabPaths: [AppTabID: NavigationPath] = [:]
    @State private var visitedTabs: Set<AppTabID> = [.listen]

    private var pendingDownloadsCount: Int {
        container.pendingDownloadsCount
    }

    private var hasCurrentTrack: Bool {
        player.currentTrack != nil
    }

    private var legacyBottomScrollClearance: CGFloat {
        hasCurrentTrack ? 152 : 92
    }

    private func pathBinding(for tab: AppTabID) -> Binding<NavigationPath> {
        Binding(
            get: { tabPaths[tab] ?? NavigationPath() },
            set: { tabPaths[tab] = $0 }
        )
    }

    private var activePathCount: Int {
        (tabPaths[container.selectedTab] ?? NavigationPath()).count
    }

    var body: some View {
        let tabs = theme.visibleTabs

        Group {
            if #available(iOS 26.0, *) {
                nativeLiquidGlassRoot(tabs: tabs)
            } else {
                legacyRoot(tabs: tabs)
            }
        }
        .animation(theme.springAnimation, value: player.currentTrack?.id)
        .animation(theme.springAnimation, value: container.toastMessage)
        .environmentObject(navRouter)
        .onAppear {
            visitedTabs.insert(container.selectedTab)
        }
        .onChange(of: container.selectedTab) { _, newTab in
            visitedTabs.insert(newTab)
            theme.triggerHaptic(.light)
        }
        .onChange(of: navRouter.pendingArtistRoute) { _, targetGroup in
            guard let targetGroup else { return }
            let tab = container.selectedTab
            visitedTabs.insert(tab)
            var currentPath = tabPaths[tab] ?? NavigationPath()
            currentPath.append(AppNavRoute.artistDetail(targetGroup))
            tabPaths[tab] = currentPath
            navRouter.consumeArtistRoute()
        }
        .onChange(of: theme.visibleTabs) { _, newTabs in
            if !newTabs.contains(container.selectedTab), let first = newTabs.first {
                container.selectedTab = first
            }
        }
        .sheet(isPresented: $container.isShowingNowPlaying) {
            NowPlayingView()
                .environmentObject(navRouter)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $container.isShowingImportSheet) {
            ImportPlaylistSheet()
        }
        .sheet(isPresented: $container.isShowingCustomization) {
            CustomizationView()
        }
        .sheet(item: $container.inspectingTrack) { track in
            TrackInspectorSheet(track: track)
        }
        .sheet(item: $container.addToPlaylistTrack) { track in
            AddToPlaylistSheet(track: track)
        }
    }

    // MARK: - Native iOS 26+ Liquid Glass TabView & Bottom Accessory

    @available(iOS 26.0, *)
    @ViewBuilder
    private func nativeLiquidGlassRoot(tabs: [AppTabID]) -> some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $container.selectedTab) {
                ForEach(tabs) { tab in
                    Tab(tab.rawValue, systemImage: tab.systemImage, value: tab) {
                        tabDestination(for: tab)
                    }
                    .badge(tab == .downloads ? pendingDownloadsCount : 0)
                }
            }
            .tabViewBottomAccessory {
                if hasCurrentTrack {
                    MiniPlayerBar(isSystemAccessory: true)
                }
            }
            .environment(\.bottomScrollClearance, 0)

            if let toast = container.toastMessage {
                toastPill(toast)
                    .padding(.bottom, hasCurrentTrack ? 124 : 74)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(100)
            }
        }
    }

    // MARK: - Clean Fallback for iOS 17–25

    private func legacyRoot(tabs: [AppTabID]) -> some View {
        let isFloatingBar = (theme.config.tabBarStyle == .floatingPill)

        return ZStack(alignment: .bottom) {
            AppAmbientBackdrop(intensity: 0.85)

            ZStack {
                ForEach(tabs, id: \.self) { tab in
                    if visitedTabs.contains(tab) || container.selectedTab == tab {
                        let isSelected = (container.selectedTab == tab)
                        tabDestination(for: tab)
                            .opacity(isSelected ? 1 : 0)
                            .allowsHitTesting(isSelected)
                            .accessibilityHidden(!isSelected)
                            .zIndex(isSelected ? 1 : 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.bottomScrollClearance, legacyBottomScrollClearance)

            VStack(spacing: isFloatingBar ? 8 : 0) {
                if hasCurrentTrack {
                    MiniPlayerBar(isSystemAccessory: false)
                        .padding(.bottom, isFloatingBar ? 0 : (theme.config.miniPlayerStyle == .dockedFullWidth ? 0 : 6))
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if isFloatingBar {
                    floatingTabBar(tabs: tabs)
                        .padding(.bottom, 6)
                } else {
                    standardTabBar(tabs: tabs)
                }
            }

            if let toast = container.toastMessage {
                toastPill(toast)
                    .padding(.bottom, legacyBottomScrollClearance + 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(100)
            }
        }
    }

    private func selectTab(_ tab: AppTabID, in tabs: [AppTabID]) {
        if container.selectedTab == tab {
            if activePathCount > 0 {
                tabPaths[tab] = NavigationPath()
            }
            return
        }
        visitedTabs.insert(tab)
        withAnimation(theme.springAnimation) {
            container.selectedTab = tab
        }
    }

    private func toastPill(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.accentColor)
            Text(message)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .lplayGlassCapsule()
        .shadow(color: .black.opacity(0.45), radius: 12, y: 5)
        .padding(.horizontal, 20)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func tabDestination(for tab: AppTabID) -> some View {
        switch tab {
        case .listen:
            HomeView(path: pathBinding(for: .listen))
        case .library:
            LibraryView(path: pathBinding(for: .library))
        case .search:
            SearchView(path: pathBinding(for: .search), session: searchSession)
        case .downloads:
            DownloadsView(path: pathBinding(for: .downloads))
        case .settings:
            SettingsView(path: pathBinding(for: .settings))
        }
    }

    private func standardTabBar(tabs: [AppTabID]) -> some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 0.5)

            HStack(spacing: 0) {
                ForEach(tabs) { tab in
                    let active = (container.selectedTab == tab)
                    Button {
                        selectTab(tab, in: tabs)
                    } label: {
                        VStack(spacing: 3) {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: tab.systemImage)
                                    .font(.system(size: 19, weight: active ? .semibold : .regular))
                                    .frame(height: 22)

                                if tab == .downloads && pendingDownloadsCount > 0 {
                                    Text(pendingDownloadsCount > 99 ? "99+" : "\(pendingDownloadsCount)")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(theme.accentColor, in: Capsule())
                                        .offset(x: 11, y: -3)
                                }
                            }
                            Text(tab.rawValue)
                                .font(.system(size: 10, weight: active ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(active ? theme.accentColor : theme.secondaryTextColor)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 7)
                        .padding(.bottom, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 6)
        }
        .background(.ultraThinMaterial)
        .background(Color.black.opacity(0.65))
    }

    private func floatingTabBar(tabs: [AppTabID]) -> some View {
        HStack(spacing: 2) {
            ForEach(tabs) { tab in
                let active = (container.selectedTab == tab)
                Button {
                    selectTab(tab, in: tabs)
                } label: {
                    VStack(spacing: 2.5) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: tab.systemImage)
                                .font(.system(size: 17, weight: active ? .semibold : .medium))
                                .frame(height: 20)
                            if tab == .downloads && pendingDownloadsCount > 0 {
                                Circle()
                                    .fill(theme.accentColor)
                                    .frame(width: 6.5, height: 6.5)
                                    .offset(x: 5, y: -2)
                            }
                        }
                        Text(tab.rawValue)
                            .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .foregroundStyle(active ? theme.accentColor : theme.secondaryTextColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 2)
                    .background {
                        if active {
                            Capsule()
                                .fill(Color.white.opacity(0.10))
                                .overlay(
                                    Capsule()
                                        .stroke(Color.white.opacity(0.18), lineWidth: 0.6)
                                )
                                .matchedGeometryEffect(id: "floatingTabIndicator", in: tabPillNamespace)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .animation(.spring(response: 0.34, dampingFraction: 0.76), value: container.selectedTab)
        .lplayGlassCapsule()
        .shadow(color: .black.opacity(0.42), radius: 14, y: 5)
        .padding(.horizontal, 12)
    }
}
