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
    case favorites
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
    @Published var tabPaths: [AppTabID: NavigationPath] = [:]

    private var queuedArtistRoute: ArtistGroup?
    private var pendingArtistTask: Task<Void, Never>?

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
        pendingArtistTask?.cancel()
        pendingArtistTask = nil

        if container.isShowingNowPlaying {
            queuedArtistRoute = group
            container.isShowingNowPlaying = false
            pendingArtistTask = Task { @MainActor [weak self, weak container] in
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled, let self else { return }
                guard container?.isShowingNowPlaying != true else { return }
                if let queued = self.queuedArtistRoute {
                    self.queuedArtistRoute = nil
                    self.pendingArtistRoute = queued
                }
            }
        } else {
            queuedArtistRoute = nil
            pendingArtistRoute = group
        }
    }

    func onNowPlayingDismissed() {
        pendingArtistTask?.cancel()
        pendingArtistTask = nil
        if let queued = queuedArtistRoute {
            queuedArtistRoute = nil
            pendingArtistRoute = queued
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
                if mode == .liked {
                    FavoritesPlaylistView()
                } else {
                    SongsCollectionView(title: title, sourceMode: mode)
                }
            case .favorites:
                FavoritesPlaylistView()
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
    @EnvironmentObject private var theme: ThemeManager

    @Namespace private var tabPillNamespace
    @StateObject private var searchSession = SearchSessionState()
    @StateObject private var navRouter = AppNavigationRouter()
    @State private var visitedTabs: Set<AppTabID> = [.listen]
    @State private var presentedShareItem: ShareSheetItem?
    @State private var activeShareURLs: [URL] = []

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
            get: { navRouter.tabPaths[tab] ?? NavigationPath() },
            set: { navRouter.tabPaths[tab] = $0 }
        )
    }

    private var activePathCount: Int {
        (navRouter.tabPaths[container.selectedTab] ?? NavigationPath()).count
    }

    private var isAnyOtherRootSheetOpen: Bool {
        container.isShowingNowPlaying
            || container.isShowingCustomization
            || container.isShowingImportSheet
            || container.inspectingTrack != nil
            || container.addToPlaylistTrack != nil
    }

    private var canSwipeTabs: Bool {
        theme.config.tabSwipeEnabled
            && activePathCount == 0
            && !container.isShowingPushedDetail
            && !isAnyOtherRootSheetOpen
            && presentedShareItem == nil
            && container.shareSheetItem == nil
            && !container.showShareFallbackAlert
    }

    private func syncPendingShareSheetIfReady() {
        guard presentedShareItem == nil,
              !isAnyOtherRootSheetOpen,
              let pending = container.shareSheetItem else { return }
        activeShareURLs = pending.activityItems.compactMap { $0 as? URL }
        container.shareSheetItem = nil
        presentedShareItem = pending
    }

    private func cleanupActiveShareFiles() {
        let urls = activeShareURLs
        activeShareURLs = []
        guard !urls.isEmpty else { return }
        for url in urls {
            TrackShareService.removeShareDirectory(for: url)
        }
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
        .environmentObject(navRouter)
        .onAppear {
            visitedTabs.insert(container.selectedTab)
            AmbientBackdropState.isShowingNowPlaying.send(container.isShowingNowPlaying)
            let appContainer = container
            ArtworkDownloadCoordinator.onArtworkCached = { [weak appContainer] trackID, relPath in
                appContainer?.applyArtworkPath(trackID: trackID, relativePath: relPath)
            }
            syncPendingShareSheetIfReady()
        }
        .onChange(of: container.isShowingNowPlaying) { _, showing in
            AmbientBackdropState.isShowingNowPlaying.send(showing)
        }
        .onChange(of: container.shareSheetItem?.id) { _, _ in
            syncPendingShareSheetIfReady()
        }
        .onChange(of: container.selectedTab) { _, newTab in
            visitedTabs.insert(newTab)
            theme.triggerHaptic(.light)
        }
        .onChange(of: navRouter.pendingArtistRoute) { _, targetGroup in
            guard let targetGroup else { return }
            let tab = container.selectedTab
            visitedTabs.insert(tab)
            var currentPath = navRouter.tabPaths[tab] ?? NavigationPath()
            currentPath.append(AppNavRoute.artistDetail(targetGroup))
            navRouter.tabPaths[tab] = currentPath
            navRouter.consumeArtistRoute()
        }
        .onChange(of: theme.visibleTabs) { _, newTabs in
            if !newTabs.contains(container.selectedTab), let first = newTabs.first {
                container.selectedTab = first
            }
        }
        .sheet(isPresented: $container.isShowingNowPlaying, onDismiss: {
            navRouter.onNowPlayingDismissed()
            syncPendingShareSheetIfReady()
        }) {
            NowPlayingView()
                .environmentObject(navRouter)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $container.isShowingImportSheet, onDismiss: {
            syncPendingShareSheetIfReady()
        }) {
            ImportPlaylistSheet()
        }
        .sheet(isPresented: $container.isShowingCustomization, onDismiss: {
            syncPendingShareSheetIfReady()
        }) {
            CustomizationView()
        }
        .sheet(item: $container.inspectingTrack, onDismiss: {
            syncPendingShareSheetIfReady()
        }) { track in
            TrackInspectorSheet(track: track)
        }
        .sheet(item: $container.addToPlaylistTrack, onDismiss: {
            syncPendingShareSheetIfReady()
        }) { track in
            AddToPlaylistSheet(track: track)
        }
        .sheet(item: $presentedShareItem, onDismiss: {
            cleanupActiveShareFiles()
            syncPendingShareSheetIfReady()
        }) { item in
            ShareActivitySheet(activityItems: item.activityItems) {
                cleanupActiveShareFiles()
            }
        }
        .confirmationDialog(
            "Трек не скачан на устройство",
            isPresented: $container.showShareFallbackAlert,
            titleVisibility: .visible
        ) {
            if let fallbackURL = container.shareFallbackURL {
                Button("Поделиться ссылкой") {
                    container.shareSheetItem = ShareSheetItem(activityItems: [fallbackURL])
                    container.shareFallbackURL = nil
                }
            }
            Button("Отмена", role: .cancel) {
                container.shareFallbackURL = nil
            }
        } message: {
            Text("Сначала скачайте трек для отправки аудиофайлом, либо отправьте ссылку.")
        }
    }

    // MARK: - Native iOS 26+ Liquid Glass TabView & Bottom Accessory

    @available(iOS 26.0, *)
    @ViewBuilder
    private func nativeLiquidGlassRoot(tabs: [AppTabID]) -> some View {
        ZStack(alignment: .bottom) {
            theme.backgroundColor.ignoresSafeArea()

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
            .background(nativeTabSwipeInstaller(tabs: tabs))

            RootToastOverlay(
                message: container.toastMessage,
                bottomPadding: hasCurrentTrack ? 124 : 74,
                accentColor: theme.accentColor,
                springAnimation: theme.springAnimation
            )
        }
    }

    // MARK: - Clean Fallback for iOS 17–25

    private func legacyRoot(tabs: [AppTabID]) -> some View {
        let isFloatingBar = (theme.config.tabBarStyle == .floatingPill)

        return ZStack(alignment: .bottom) {
            theme.backgroundColor.ignoresSafeArea()

            LegacyTabPagerView(
                tabs: tabs,
                selectedTab: $container.selectedTab,
                visitedTabs: $visitedTabs,
                canSwipeTabs: canSwipeTabs,
                hasCurrentTrack: hasCurrentTrack,
                container: container
            ) { tab in
                tabDestination(for: tab)
            }
            .environment(\.bottomScrollClearance, legacyBottomScrollClearance)

            VStack(spacing: isFloatingBar ? 8 : 0) {
                LegacyMiniPlayerWrapper(
                    hasCurrentTrack: hasCurrentTrack,
                    isFloatingBar: isFloatingBar,
                    isDockedFullWidth: theme.config.miniPlayerStyle == .dockedFullWidth,
                    springAnimation: theme.springAnimation
                )

                if isFloatingBar {
                    floatingTabBar(tabs: tabs)
                        .padding(.bottom, 6)
                } else {
                    standardTabBar(tabs: tabs)
                }
            }

            RootToastOverlay(
                message: container.toastMessage,
                bottomPadding: legacyBottomScrollClearance + 8,
                accentColor: theme.accentColor,
                springAnimation: theme.springAnimation
            )
        }
    }

    private func selectTab(_ tab: AppTabID, in tabs: [AppTabID]) {
        if container.selectedTab == tab {
            if activePathCount > 0 {
                navRouter.tabPaths[tab] = NavigationPath()
            }
            return
        }
        visitedTabs.insert(tab)
        withAnimation(theme.springAnimation) {
            container.selectedTab = tab
        }
    }

    @ViewBuilder
    private func tabDestination(for tab: AppTabID) -> some View {
        tabView(for: tab, path: pathBinding(for: tab))
    }

    @ViewBuilder
    private func tabView(for tab: AppTabID, path: Binding<NavigationPath>) -> some View {
        switch tab {
        case .listen:
            HomeView(path: path)
        case .library:
            LibraryView(path: path)
        case .search:
            SearchView(path: path, session: searchSession)
        case .downloads:
            DownloadsView(path: path)
        case .settings:
            SettingsView(path: path)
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
                                    TabBarBadgePill(count: pendingDownloadsCount, accentColor: theme.accentColor)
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

    private func nativeTabSwipeInstaller(tabs: [AppTabID]) -> some View {
        TabSwipeGestureInstaller(
            isEnabled: canSwipeTabs,
            hasCurrentTrack: hasCurrentTrack,
            container: container,
            onChanged: { _ in },
            onEnded: { dx, dy, _ in
                guard abs(dx) > 55 && abs(dx) > abs(dy) * 1.8 else { return }
                let currentIdx = tabs.firstIndex(of: container.selectedTab) ?? 0
                let step = dx < 0 ? 1 : -1
                let targetIdx = currentIdx + step
                guard tabs.indices.contains(targetIdx) else { return }
                let targetTab = tabs[targetIdx]
                visitedTabs.insert(targetTab)
                container.selectedTab = targetTab
            },
            onCancelled: {}
        )
    }
}

// MARK: - Isolated Root Subviews (limit invalidation during swipe/toast/playback updates)

private struct RootToastOverlay: View {
    let message: String?
    let bottomPadding: CGFloat
    let accentColor: Color
    let springAnimation: Animation

    var body: some View {
        ZStack(alignment: .bottom) {
            if let message {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(accentColor)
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
                .padding(.bottom, bottomPadding)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(springAnimation, value: message)
        .zIndex(100)
        .allowsHitTesting(false)
    }
}

private struct LegacyMiniPlayerWrapper: View {
    let hasCurrentTrack: Bool
    let isFloatingBar: Bool
    let isDockedFullWidth: Bool
    let springAnimation: Animation

    var body: some View {
        Group {
            if hasCurrentTrack {
                MiniPlayerBar(isSystemAccessory: false)
                    .padding(.bottom, isFloatingBar ? 0 : (isDockedFullWidth ? 0 : 6))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(springAnimation, value: hasCurrentTrack)
    }
}

private struct TabBarBadgePill: View {
    let count: Int
    let accentColor: Color

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(accentColor, in: Capsule())
            .offset(x: 11, y: -3)
    }
}

private struct LegacyTabPagerView<Content: View>: View {
    let tabs: [AppTabID]
    @Binding var selectedTab: AppTabID
    @Binding var visitedTabs: Set<AppTabID>
    let canSwipeTabs: Bool
    let hasCurrentTrack: Bool
    let container: AppContainer
    @ViewBuilder let destination: (AppTabID) -> Content

    @State private var tabSwipeOffsetX: CGFloat = 0
    @State private var isSwipingTabs: Bool = false

    var body: some View {
        GeometryReader { geo in
            let pageWidth = max(geo.size.width, 1)
            let currentIdx = tabs.firstIndex(of: selectedTab) ?? 0
            let baseOffset = -CGFloat(currentIdx) * pageWidth

            HStack(spacing: 0) {
                ForEach(Array(tabs.enumerated()), id: \.element.id) { idx, tab in
                    Group {
                        if visitedTabs.contains(tab) || abs(idx - currentIdx) <= 1 {
                            destination(tab)
                        } else {
                            Color.clear
                        }
                    }
                    .frame(width: pageWidth, height: geo.size.height)
                    .clipped()
                }
            }
            .offset(x: baseOffset + tabSwipeOffsetX)
            .animation(isSwipingTabs ? nil : .spring(response: 0.34, dampingFraction: 0.88), value: selectedTab)
            .background(
                TabSwipeGestureInstaller(
                    isEnabled: canSwipeTabs,
                    hasCurrentTrack: hasCurrentTrack,
                    container: container,
                    onChanged: { dx in
                        isSwipingTabs = true
                        let idx = tabs.firstIndex(of: selectedTab) ?? 0
                        let pushingLeft = (idx == 0 && dx > 0)
                        let pushingRight = (idx >= tabs.count - 1 && dx < 0)
                        tabSwipeOffsetX = (pushingLeft || pushingRight)
                            ? dx * 0.18
                            : max(min(dx, pageWidth), -pageWidth)
                    },
                    onEnded: { dx, dy, vx in
                        isSwipingTabs = false
                        let idx = tabs.firstIndex(of: selectedTab) ?? 0
                        let shouldAdvance = (abs(dx) > 55 && abs(dx) > abs(dy) * 1.8) || (abs(vx) > 320 && abs(dx) > abs(dy) * 1.5)
                        let step = dx < 0 ? 1 : -1
                        let targetIdx = idx + step

                        if shouldAdvance && tabs.indices.contains(targetIdx) {
                            let targetTab = tabs[targetIdx]
                            visitedTabs.insert(targetTab)
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                                tabSwipeOffsetX = 0
                                selectedTab = targetTab
                            }
                        } else {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                                tabSwipeOffsetX = 0
                            }
                        }
                    },
                    onCancelled: {
                        isSwipingTabs = false
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            tabSwipeOffsetX = 0
                        }
                    }
                )
            )
        }
        .clipped()
    }
}

// MARK: - Conflict-Free UIPanGestureRecognizer Tab Swipe Installer

private struct TabSwipeGestureInstaller: UIViewRepresentable {
    let isEnabled: Bool
    let hasCurrentTrack: Bool
    let container: AppContainer
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat, CGFloat) -> Void
    let onCancelled: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isEnabled: isEnabled,
            hasCurrentTrack: hasCurrentTrack,
            container: container,
            onChanged: onChanged,
            onEnded: onEnded,
            onCancelled: onCancelled
        )
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.hasCurrentTrack = hasCurrentTrack
        context.coordinator.container = container
        context.coordinator.onChanged = onChanged
        context.coordinator.onEnded = onEnded
        context.coordinator.onCancelled = onCancelled
        uiView.coordinator = context.coordinator
        uiView.attachGestureIfNeeded()

        if !isEnabled {
            let state = context.coordinator.panRecognizer.state
            if state == .began || state == .changed {
                context.coordinator.panRecognizer.isEnabled = false
                context.coordinator.panRecognizer.isEnabled = true
            }
        }
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
        uiView.detachGesture()
    }

    final class AnchorView: UIView {
        weak var coordinator: Coordinator?
        private weak var attachedHostView: UIView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                attachGestureIfNeeded()
            } else {
                detachGesture()
            }
        }

        func attachGestureIfNeeded() {
            guard let coordinator else { return }
            guard let host = resolveTargetHostView() else { return }
            if attachedHostView === host, coordinator.panRecognizer.view === host {
                return
            }
            detachGesture()
            coordinator.anchorView = self
            host.addGestureRecognizer(coordinator.panRecognizer)
            attachedHostView = host
        }

        private func resolveTargetHostView() -> UIView? {
            let minWidth = max((window?.bounds.width ?? 320) * 0.9, 200)
            let minHeight = max((window?.bounds.height ?? 480) * 0.6, 200)
            var candidate = superview
            while let current = candidate {
                if current is UIWindow { break }
                if current.bounds.width >= minWidth && current.bounds.height >= minHeight {
                    return current
                }
                candidate = current.superview
            }
            return superview
        }

        func detachGesture() {
            if let host = attachedHostView, let pan = coordinator?.panRecognizer, pan.view === host {
                host.removeGestureRecognizer(pan)
            }
            attachedHostView = nil
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool
        var hasCurrentTrack: Bool
        var container: AppContainer
        var onChanged: (CGFloat) -> Void
        var onEnded: (CGFloat, CGFloat, CGFloat) -> Void
        var onCancelled: () -> Void
        weak var anchorView: UIView?

        lazy var panRecognizer: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.cancelsTouchesInView = false
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = false
            pan.delegate = self
            return pan
        }()

        init(
            isEnabled: Bool,
            hasCurrentTrack: Bool,
            container: AppContainer,
            onChanged: @escaping (CGFloat) -> Void,
            onEnded: @escaping (CGFloat, CGFloat, CGFloat) -> Void,
            onCancelled: @escaping () -> Void
        ) {
            self.isEnabled = isEnabled
            self.hasCurrentTrack = hasCurrentTrack
            self.container = container
            self.onChanged = onChanged
            self.onEnded = onEnded
            self.onCancelled = onCancelled
            super.init()
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            let translation = pan.translation(in: view)
            let velocity = pan.velocity(in: view)

            switch pan.state {
            case .began, .changed:
                onChanged(translation.x)
            case .ended:
                onEnded(translation.x, translation.y, velocity.x)
            case .cancelled, .failed:
                onCancelled()
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let hostView = pan.view else { return false }

            guard isEnabled, Date() >= container.suppressTabSwipeUntil else {
                return false
            }

            let referenceView = anchorView ?? hostView
            let location = pan.location(in: referenceView)
            guard location.x >= 25 else { return false }

            let bottomExclusion: CGFloat = (hasCurrentTrack ? 150 : 88) + referenceView.safeAreaInsets.bottom
            guard location.y < referenceView.bounds.height - bottomExclusion else {
                return false
            }

            let velocity = pan.velocity(in: hostView)
            guard abs(velocity.x) > abs(velocity.y) * 1.8, abs(velocity.x) > 15 else {
                return false
            }

            let hitRoot = referenceView.window ?? hostView
            let hitPoint = pan.location(in: hitRoot)
            if let hitView = hitRoot.hitTest(hitPoint, with: nil) {
                var current: UIView? = hitView
                while let view = current {
                    if view is UIControl || view is UITextField || view is UITextView || view is UITabBar || view is UINavigationBar {
                        return false
                    }
                    let typeName = NSStringFromClass(type(of: view))
                    if typeName.contains("SwipeAction") {
                        return false
                    }
                    if let scrollView = view as? UIScrollView, scrollView.isScrollEnabled {
                        let isHorizontal = scrollView.contentSize.width > scrollView.bounds.width + 1
                            || (scrollView.alwaysBounceHorizontal && !scrollView.alwaysBounceVertical)
                        if isHorizontal {
                            return false
                        }
                    }
                    if view === hitRoot { break }
                    current = view.superview
                }
            }

            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            if otherGestureRecognizer.view is UISlider { return false }
            let otherName = NSStringFromClass(type(of: otherGestureRecognizer))
            if otherName.contains("SwipeAction") { return false }
            return false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            if otherGestureRecognizer.view is UISlider { return true }
            let otherName = NSStringFromClass(type(of: otherGestureRecognizer))
            if otherName.contains("SwipeAction") { return true }
            if let scrollView = otherGestureRecognizer.view as? UIScrollView,
               scrollView.isScrollEnabled,
               (scrollView.contentSize.width > scrollView.bounds.width + 1
                || (scrollView.alwaysBounceHorizontal && !scrollView.alwaysBounceVertical)) {
                return true
            }
            return false
        }
    }
}
