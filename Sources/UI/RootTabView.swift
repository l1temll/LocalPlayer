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
    @Published var tabPaths: [AppTabID: NavigationPath] = [:]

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
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var effects: AudioEffectsEngine
    @EnvironmentObject private var theme: ThemeManager

    @Namespace private var tabPillNamespace
    @StateObject private var searchSession = SearchSessionState()
    @StateObject private var navRouter = AppNavigationRouter()
    @StateObject private var screenCache = TabScreenImageCache()
    @State private var visitedTabs: Set<AppTabID> = [.listen]
    @State private var tabSwipeOffsetX: CGFloat = 0
    @State private var isSwipingTabs: Bool = false
    @State private var tabSlideOffsets: [AppTabID: CGFloat] = [:]
    @State private var lastAnimatedTab: AppTabID = .listen
    @State private var viewportWidth: CGFloat = UIScreen.main.bounds.width
    @State private var outgoingImage: UIImage?
    @State private var outgoingImageOffset: CGFloat = 0
    @State private var swipePreviewTab: AppTabID?
    @State private var swipePreviewDirection: CGFloat = 0
    @State private var transitionID: Int = 0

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

    private var canSwipeTabs: Bool {
        theme.config.tabSwipeEnabled
            && activePathCount == 0
            && !container.isShowingPushedDetail
            && !container.isShowingNowPlaying
            && !container.isShowingCustomization
            && !container.isShowingImportSheet
            && container.inspectingTrack == nil
            && container.addToPlaylistTrack == nil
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
        .animation(theme.springAnimation, value: hasCurrentTrack)
        .animation(theme.springAnimation, value: container.toastMessage)
        .environmentObject(navRouter)
        .onAppear {
            visitedTabs.insert(container.selectedTab)
            lastAnimatedTab = container.selectedTab
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                forceResetSwipeOffsets()
            }
        }
        .onChange(of: canSwipeTabs) { _, allowed in
            if !allowed && (isSwipingTabs || tabSwipeOffsetX != 0) {
                forceResetSwipeOffsets()
            }
        }
        .onChange(of: container.selectedTab) { oldTab, newTab in
            visitedTabs.insert(newTab)
            theme.triggerHaptic(.light)
            if #available(iOS 26.0, *), lastAnimatedTab != newTab {
                let tabs = theme.visibleTabs
                let oldIdx = tabs.firstIndex(of: oldTab) ?? 0
                let newIdx = tabs.firstIndex(of: newTab) ?? 0
                let direction: CGFloat = newIdx > oldIdx ? 1 : -1
                let pageW = max(viewportWidth, 320)
                lastAnimatedTab = newTab
                runSlideTransition(from: oldTab, to: newTab, direction: direction, pageWidth: pageW)
            } else {
                lastAnimatedTab = newTab
            }
            if tabSwipeOffsetX != 0 || isSwipingTabs {
                isSwipingTabs = false
                tabSwipeOffsetX = 0
                swipePreviewTab = nil
            }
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
            theme.backgroundColor.ignoresSafeArea()

            GeometryReader { geo in
                let pageWidth = max(geo.size.width, 320)

                TabView(selection: animatedTabSelection(tabs: tabs, pageWidth: pageWidth)) {
                    ForEach(tabs) { tab in
                        Tab(tab.rawValue, systemImage: tab.systemImage, value: tab) {
                            tabDestinationWithSlide(for: tab, pageWidth: pageWidth)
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
                .background(tabSwipeInstaller(tabs: tabs, pageWidth: pageWidth))
                .onAppear { viewportWidth = pageWidth }
                .onChange(of: geo.size.width) { _, newWidth in
                    if newWidth > 0 { viewportWidth = newWidth }
                }
            }

            if let toast = container.toastMessage {
                toastPill(toast)
                    .padding(.bottom, hasCurrentTrack ? 124 : 74)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(100)
            }
        }
    }

    @ViewBuilder
    private func tabDestinationWithSlide(for tab: AppTabID, pageWidth: CGFloat) -> some View {
        ZStack {
            Color.clear
                .overlay {
                    if let outgoingImage, container.selectedTab == tab {
                        Image(uiImage: outgoingImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: pageWidth)
                            .ignoresSafeArea()
                            .offset(x: outgoingImageOffset)
                    }

                    if let previewTab = swipePreviewTab, container.selectedTab == tab, previewTab != tab {
                        adjacentPreviewView(for: previewTab)
                            .frame(width: pageWidth)
                            .offset(x: tabSwipeOffsetX + swipePreviewDirection * pageWidth)
                    }
                }
                .allowsHitTesting(false)

            tabDestination(for: tab)
                .background(TabHostAnchorInstaller(tab: tab, cache: screenCache))
                .offset(x: tabContentOffset(for: tab))
        }
    }

    @ViewBuilder
    private func adjacentPreviewView(for tab: AppTabID) -> some View {
        if let cached = screenCache.images[tab] {
            Image(uiImage: cached)
                .resizable()
                .scaledToFill()
                .ignoresSafeArea()
        } else {
            ZStack(alignment: .topLeading) {
                AppAmbientBackdrop(intensity: 1.0)
                HStack(spacing: 10) {
                    Image(systemName: tab.systemImage)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(theme.accentColor)
                    Text(tab.rawValue)
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(LplayPalette.primaryText)
                }
                .padding(.top, 64)
                .padding(.horizontal, 18)
            }
            .ignoresSafeArea()
        }
    }

    private func animatedTabSelection(tabs: [AppTabID], pageWidth: CGFloat) -> Binding<AppTabID> {
        Binding(
            get: { container.selectedTab },
            set: { newTab in
                switchToTab(newTab, in: tabs, pageWidth: pageWidth)
            }
        )
    }

    private func tabContentOffset(for tab: AppTabID) -> CGFloat {
        (tabSlideOffsets[tab] ?? 0) + (container.selectedTab == tab ? tabSwipeOffsetX : 0)
    }

    private func switchToTab(
        _ newTab: AppTabID,
        in tabs: [AppTabID],
        pageWidth: CGFloat,
        incomingStartOffset: CGFloat? = nil,
        outgoingStartOffset: CGFloat = 0,
        preCapturedOutgoing: UIImage? = nil
    ) {
        let oldTab = container.selectedTab
        guard newTab != oldTab else { return }

        let oldIdx = tabs.firstIndex(of: oldTab) ?? 0
        let newIdx = tabs.firstIndex(of: newTab) ?? 0
        let direction: CGFloat = newIdx > oldIdx ? 1 : -1

        visitedTabs.insert(newTab)
        lastAnimatedTab = newTab

        if #available(iOS 26.0, *) {
            runSlideTransition(
                from: oldTab,
                to: newTab,
                direction: direction,
                pageWidth: pageWidth,
                incomingStartOffset: incomingStartOffset,
                outgoingStartOffset: outgoingStartOffset,
                preCapturedOutgoing: preCapturedOutgoing
            )
            tabSwipeOffsetX = 0
            container.selectedTab = newTab
        } else {
            tabSwipeOffsetX = 0
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                container.selectedTab = newTab
            }
        }
    }

    private func runSlideTransition(
        from oldTab: AppTabID,
        to newTab: AppTabID,
        direction: CGFloat,
        pageWidth: CGFloat,
        incomingStartOffset: CGFloat? = nil,
        outgoingStartOffset: CGFloat = 0,
        preCapturedOutgoing: UIImage? = nil
    ) {
        transitionID += 1
        let activeID = transitionID
        let outImg = preCapturedOutgoing ?? screenCache.captureOutgoing(
            for: oldTab,
            canCaptureLiveHost: outgoingImage == nil && abs(tabContentOffset(for: oldTab)) < 0.5
        )
        outgoingImage = outImg
        outgoingImageOffset = outgoingStartOffset
        swipePreviewTab = nil
        tabSlideOffsets[newTab] = incomingStartOffset ?? (direction * pageWidth)

        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                outgoingImageOffset = -direction * pageWidth
                tabSlideOffsets[newTab] = 0
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) {
            if transitionID == activeID {
                outgoingImage = nil
                outgoingImageOffset = 0
                screenCache.refreshIfIdle(for: newTab)
            }
        }
    }

    private func forceResetSwipeOffsets() {
        transitionID += 1
        isSwipingTabs = false
        tabSwipeOffsetX = 0
        swipePreviewTab = nil
        outgoingImage = nil
        outgoingImageOffset = 0
        screenCache.clearDragImage()
        for tab in AppTabID.allCases {
            tabSlideOffsets[tab] = 0
        }
    }

    // MARK: - Clean Fallback for iOS 17–25

    private func legacyRoot(tabs: [AppTabID]) -> some View {
        let isFloatingBar = (theme.config.tabBarStyle == .floatingPill)

        return ZStack(alignment: .bottom) {
            AppAmbientBackdrop(intensity: 0.85)

            GeometryReader { geo in
                let pageWidth = max(geo.size.width, 1)
                let currentIdx = tabs.firstIndex(of: container.selectedTab) ?? 0
                let baseOffset = -CGFloat(currentIdx) * pageWidth

                HStack(spacing: 0) {
                    ForEach(Array(tabs.enumerated()), id: \.element.id) { idx, tab in
                        Group {
                            if visitedTabs.contains(tab) || abs(idx - currentIdx) <= 1 {
                                tabDestination(for: tab)
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: pageWidth, height: geo.size.height)
                        .clipped()
                    }
                }
                .offset(x: baseOffset + tabSwipeOffsetX)
                .animation(isSwipingTabs ? nil : .spring(response: 0.34, dampingFraction: 0.88), value: container.selectedTab)
                .animation(isSwipingTabs ? nil : .spring(response: 0.34, dampingFraction: 0.88), value: tabSwipeOffsetX)
                .background(tabSwipeInstaller(tabs: tabs, pageWidth: pageWidth))
            }
            .clipped()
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
                navRouter.tabPaths[tab] = NavigationPath()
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

    private func tabSwipeInstaller(tabs: [AppTabID], pageWidth: CGFloat) -> some View {
        TabSwipeGestureInstaller(
            isEnabled: canSwipeTabs,
            hasCurrentTrack: hasCurrentTrack,
            container: container,
            onChanged: { dx in
                let currentTab = container.selectedTab
                if !isSwipingTabs {
                    transitionID += 1
                    outgoingImage = nil
                    outgoingImageOffset = 0
                    tabSlideOffsets[currentTab] = 0
                    screenCache.prepareForDrag(tab: currentTab)
                    isSwipingTabs = true
                }

                let currentIdx = tabs.firstIndex(of: currentTab) ?? 0
                let pushingLeft = (currentIdx == 0 && dx > 0)
                let pushingRight = (currentIdx >= tabs.count - 1 && dx < 0)
                let step = dx < 0 ? 1 : -1
                let targetIdx = currentIdx + step

                if abs(dx) > 0.5, tabs.indices.contains(targetIdx) {
                    swipePreviewTab = tabs[targetIdx]
                    swipePreviewDirection = CGFloat(step)
                } else {
                    swipePreviewTab = nil
                }

                tabSwipeOffsetX = (pushingLeft || pushingRight)
                    ? dx * 0.18
                    : max(min(dx, pageWidth), -pageWidth)
            },
            onEnded: { dx, vx in
                isSwipingTabs = false
                let currentTab = container.selectedTab
                let currentIdx = tabs.firstIndex(of: currentTab) ?? 0
                let effectiveDelta = dx + vx * 0.14
                let shouldAdvance = abs(effectiveDelta) > 60
                let step = effectiveDelta < 0 ? 1 : -1
                let targetIdx = currentIdx + step
                let currentOffset = tabSwipeOffsetX

                if shouldAdvance && tabs.indices.contains(targetIdx) {
                    let targetTab = tabs[targetIdx]
                    let incomingStart = CGFloat(step) * pageWidth + currentOffset
                    let preCaptured = screenCache.consumeDragImage(fallbackFor: currentTab)
                    switchToTab(
                        targetTab,
                        in: tabs,
                        pageWidth: pageWidth,
                        incomingStartOffset: incomingStart,
                        outgoingStartOffset: currentOffset,
                        preCapturedOutgoing: preCaptured
                    )
                } else {
                    snapBackTabSwipe()
                }
            },
            onCancelled: {
                isSwipingTabs = false
                snapBackTabSwipe()
            }
        )
    }

    private func snapBackTabSwipe() {
        screenCache.clearDragImage()
        transitionID += 1
        let activeID = transitionID
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            tabSwipeOffsetX = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
            if transitionID == activeID && !isSwipingTabs {
                swipePreviewTab = nil
            }
        }
    }
}

// MARK: - Conflict-Free UIPanGestureRecognizer Tab Swipe Installer

private struct TabSwipeGestureInstaller: UIViewRepresentable {
    let isEnabled: Bool
    let hasCurrentTrack: Bool
    let container: AppContainer
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat) -> Void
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
        var onEnded: (CGFloat, CGFloat) -> Void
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
            onEnded: @escaping (CGFloat, CGFloat) -> Void,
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
                onEnded(translation.x, velocity.x)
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
            guard abs(velocity.x) > abs(velocity.y) * 1.6, abs(velocity.x) > 15 else {
                return false
            }

            let hitRoot = referenceView.window ?? hostView
            let hitPoint = pan.location(in: hitRoot)
            if let hitView = hitRoot.hitTest(hitPoint, with: nil) {
                var current: UIView? = hitView
                while let view = current {
                    if view is UISlider || view is UITextField || view is UITextView || view is UISwitch {
                        return false
                    }
                    let typeName = String(describing: type(of: view))
                    if typeName.contains("SwipeAction") {
                        return false
                    }
                    if let scrollView = view as? UIScrollView, scrollView.isScrollEnabled {
                        let isHorizontal = scrollView.contentSize.width > scrollView.bounds.width + 1
                            || (scrollView.alwaysBounceHorizontal && !scrollView.alwaysBounceVertical)
                        if isHorizontal {
                            return false
                        }
                        if hasOpenSwipeAction(in: scrollView, depth: 0) {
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
            let otherName = String(describing: type(of: otherGestureRecognizer))
            if otherName.contains("SwipeAction") { return false }
            return false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            if otherGestureRecognizer.view is UISlider { return true }
            let otherName = String(describing: type(of: otherGestureRecognizer))
            if otherName.contains("SwipeAction") { return true }
            if let scrollView = otherGestureRecognizer.view as? UIScrollView,
               scrollView.isScrollEnabled,
               (scrollView.contentSize.width > scrollView.bounds.width + 1
                || (scrollView.alwaysBounceHorizontal && !scrollView.alwaysBounceVertical)) {
                return true
            }
            return false
        }

        private func hasOpenSwipeAction(in view: UIView, depth: Int) -> Bool {
            guard depth <= 4 else { return false }
            for subview in view.subviews {
                guard !subview.isHidden, subview.alpha > 0.01, subview.bounds.width > 1 else { continue }
                let typeName = String(describing: type(of: subview))
                if typeName.contains("SwipeAction") {
                    return true
                }
                if hasOpenSwipeAction(in: subview, depth: depth + 1) {
                    return true
                }
            }
            return false
        }
    }
}

// MARK: - Concrete UIImage Cache for Side-by-Side Tab Transitions

@MainActor
private final class TabScreenImageCache: ObservableObject {
    private final class WeakViewBox {
        weak var view: UIView?
        init(_ view: UIView? = nil) { self.view = view }
    }

    private var hostViews: [AppTabID: WeakViewBox] = [:]
    var images: [AppTabID: UIImage] = [:]
    private var dragImage: UIImage?

    func registerHostView(_ view: UIView, for tab: AppTabID) {
        if hostViews[tab]?.view === view { return }
        hostViews[tab] = WeakViewBox(view)
    }

    func prepareForDrag(tab: AppTabID) {
        dragImage = captureImage(from: tab) ?? images[tab]
        if let dragImage {
            images[tab] = dragImage
        }
    }

    func consumeDragImage(fallbackFor tab: AppTabID) -> UIImage? {
        if let img = dragImage {
            dragImage = nil
            return img
        }
        return captureOutgoing(for: tab, canCaptureLiveHost: true)
    }

    func clearDragImage() {
        dragImage = nil
    }

    func captureOutgoing(for tab: AppTabID, canCaptureLiveHost: Bool) -> UIImage? {
        if canCaptureLiveHost, let fresh = captureImage(from: tab) {
            images[tab] = fresh
            return fresh
        }
        return images[tab]
    }

    func refreshIfIdle(for tab: AppTabID) {
        if let fresh = captureImage(from: tab) {
            images[tab] = fresh
        }
    }

    private func captureImage(from tab: AppTabID) -> UIImage? {
        guard let hostView = hostViews[tab]?.view,
              hostView.window != nil,
              hostView.bounds.width > 1,
              hostView.bounds.height > 1 else {
            return nil
        }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = min(UIScreen.main.scale, 2.0)
        let renderer = UIGraphicsImageRenderer(bounds: hostView.bounds, format: format)
        return renderer.image { _ in
            hostView.drawHierarchy(in: hostView.bounds, afterScreenUpdates: false)
        }
    }
}

private struct TabHostAnchorInstaller: UIViewRepresentable {
    let tab: AppTabID
    let cache: TabScreenImageCache

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.isOpaque = false
        view.onResolve = { hostView in
            cache.registerHostView(hostView, for: tab)
        }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        uiView.onResolve = { hostView in
            cache.registerHostView(hostView, for: tab)
        }
        uiView.resolveIfNeeded()
    }

    final class AnchorView: UIView {
        var onResolve: ((UIView) -> Void)?
        private weak var lastReported: UIView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            resolveIfNeeded()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            resolveIfNeeded()
        }

        func resolveIfNeeded() {
            guard window != nil else { return }
            var responder: UIResponder? = self
            while let next = responder?.next {
                if let vc = next as? UIViewController, !(vc is UITabBarController) {
                    if let hostView = vc.view, hostView !== lastReported {
                        lastReported = hostView
                        let callback = onResolve
                        DispatchQueue.main.async {
                            callback?(hostView)
                        }
                    }
                    return
                }
                responder = next
            }
        }
    }
}
