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
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var effects: AudioEffectsEngine
    @EnvironmentObject private var theme: ThemeManager

    @Namespace private var tabPillNamespace
    @StateObject private var searchSession = SearchSessionState()
    @StateObject private var navRouter = AppNavigationRouter()
    @StateObject private var pagerCoordinator = TabPagerCoordinator()
    @State private var visitedTabs: Set<AppTabID> = [.listen]
    @State private var tabSwipeOffsetX: CGFloat = 0
    @State private var isSwipingTabs: Bool = false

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
        }
        .onChange(of: container.selectedTab) { _, newTab in
            visitedTabs.insert(newTab)
            theme.triggerHaptic(.light)
            if #available(iOS 26.0, *) {
                pagerCoordinator.syncSelectedTab(to: newTab, animated: true)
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
        let deps = TabPagerDependencies(
            container: container,
            player: player,
            downloads: downloads,
            effects: effects,
            theme: theme,
            navRouter: navRouter,
            searchSession: searchSession
        )

        ZStack(alignment: .bottom) {
            theme.backgroundColor.ignoresSafeArea()

            TabView(selection: $container.selectedTab) {
                ForEach(tabs) { tab in
                    Tab(tab.rawValue, systemImage: tab.systemImage, value: tab) {
                        ZStack {
                            Color.clear
                                .background {
                                    GeometryReader { safeGeo in
                                        Color.clear
                                            .onAppear {
                                                if container.selectedTab == tab {
                                                    pagerCoordinator.updateTargetSafeArea(safeGeo.safeAreaInsets)
                                                }
                                            }
                                            .onChange(of: safeGeo.safeAreaInsets) { _, newInsets in
                                                if container.selectedTab == tab {
                                                    pagerCoordinator.updateTargetSafeArea(newInsets)
                                                }
                                            }
                                    }
                                }

                            TabPagerSlotView(
                                tab: tab,
                                isSelectedTab: container.selectedTab == tab,
                                tabs: tabs,
                                canSwipeTabs: canSwipeTabs,
                                hasCurrentTrack: hasCurrentTrack,
                                suppressSwipeUntil: container.suppressTabSwipeUntil,
                                dependencies: deps,
                                coordinator: pagerCoordinator
                            )
                            .ignoresSafeArea()
                        }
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
                isSwipingTabs = true
                let currentIdx = tabs.firstIndex(of: container.selectedTab) ?? 0
                let pushingLeft = (currentIdx == 0 && dx > 0)
                let pushingRight = (currentIdx >= tabs.count - 1 && dx < 0)
                tabSwipeOffsetX = (pushingLeft || pushingRight)
                    ? dx * 0.18
                    : max(min(dx, pageWidth), -pageWidth)
            },
            onEnded: { dx, vx in
                isSwipingTabs = false
                let currentIdx = tabs.firstIndex(of: container.selectedTab) ?? 0
                let shouldAdvance = abs(dx) > 55 || abs(vx) > 320
                let step = dx < 0 ? 1 : -1
                let targetIdx = currentIdx + step

                if shouldAdvance && tabs.indices.contains(targetIdx) {
                    let targetTab = tabs[targetIdx]
                    visitedTabs.insert(targetTab)
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                        tabSwipeOffsetX = 0
                        container.selectedTab = targetTab
                    }
                } else {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                        tabSwipeOffsetX = 0
                    }
                }
            },
            onCancelled: {
                isSwipingTabs = false
                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                    tabSwipeOffsetX = 0
                }
            }
        )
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
            case .changed:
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
            guard location.x >= 28 else { return false }

            let bottomExclusion: CGFloat = (hasCurrentTrack ? 150 : 88) + referenceView.safeAreaInsets.bottom
            guard location.y < referenceView.bounds.height - bottomExclusion else {
                return false
            }

            let velocity = pan.velocity(in: hostView)
            guard abs(velocity.x) > abs(velocity.y) * 1.85, abs(velocity.x) > 20 else {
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

// MARK: - Native UIKit UIScrollView Horizontal Tab Pager (iOS 26+ Live 60 FPS Paging)

private struct TabPagerDependencies {
    let container: AppContainer
    let player: AudioPlayerManager
    let downloads: DownloadManager
    let effects: AudioEffectsEngine
    let theme: ThemeManager
    let navRouter: AppNavigationRouter
    let searchSession: SearchSessionState
}

private struct TabPageRootWrapper: View {
    let tab: AppTabID
    let searchSession: SearchSessionState
    @ObservedObject var theme: ThemeManager
    @EnvironmentObject private var navRouter: AppNavigationRouter

    var body: some View {
        let pathBinding = Binding<NavigationPath>(
            get: { navRouter.tabPaths[tab] ?? NavigationPath() },
            set: { navRouter.tabPaths[tab] = $0 }
        )

        Group {
            switch tab {
            case .listen:
                HomeView(path: pathBinding)
            case .library:
                LibraryView(path: pathBinding)
            case .search:
                SearchView(path: pathBinding, session: searchSession)
            case .downloads:
                DownloadsView(path: pathBinding)
            case .settings:
                SettingsView(path: pathBinding)
            }
        }
        .environment(\.bottomScrollClearance, 0)
        .preferredColorScheme(theme.isLightBackground ? .light : .dark)
        .tint(theme.accentColor)
        .fontDesign(theme.config.fontDesign.swiftUIDesign)
    }
}

private final class TabPagingScrollView: UIScrollView {
    var isSwipeEnabled: Bool = true
    var hasCurrentTrack: Bool = false
    var suppressSwipeUntil: Date = .distantPast

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === panGestureRecognizer else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        guard isSwipeEnabled, Date() >= suppressSwipeUntil else {
            return false
        }

        let location = panGestureRecognizer.location(in: self)
        let screenX = location.x - bounds.origin.x
        let screenY = location.y - bounds.origin.y

        guard screenX >= 24 else { return false }

        let bottomExclusion: CGFloat = (hasCurrentTrack ? 150 : 88) + safeAreaInsets.bottom
        guard screenY < bounds.height - bottomExclusion else {
            return false
        }

        let velocity = panGestureRecognizer.velocity(in: self)
        guard abs(velocity.x) > abs(velocity.y) * 1.4, abs(velocity.x) > 15 else {
            return false
        }

        if let hitView = hitTest(location, with: nil) {
            var current: UIView? = hitView
            while let view = current {
                if view === self { break }
                if view is UISlider || view is UITextField || view is UITextView || view is UISwitch {
                    return false
                }
                let typeName = String(describing: type(of: view))
                if typeName.contains("SwipeAction") {
                    return false
                }
                if let innerScroll = view as? UIScrollView, innerScroll.isScrollEnabled {
                    let isHorizontal = innerScroll.contentSize.width > innerScroll.bounds.width + 1
                        || (innerScroll.alwaysBounceHorizontal && !innerScroll.alwaysBounceVertical)
                    if isHorizontal {
                        return false
                    }
                    if Self.hasOpenSwipeAction(in: innerScroll, depth: 0) {
                        return false
                    }
                }
                current = view.superview
            }
        }

        return true
    }

    private static func hasOpenSwipeAction(in view: UIView, depth: Int) -> Bool {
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

@MainActor
private final class TabPagerViewController: UIViewController {
    let scrollView = TabPagingScrollView()

    var tabs: [AppTabID] = [] {
        didSet {
            if tabs != oldValue {
                needsLayoutSync = true
                view.setNeedsLayout()
            }
        }
    }

    var pageControllers: [AppTabID: UIHostingController<AnyView>] = [:]
    var currentSelectedTab: AppTabID = .listen
    var targetSafeArea: UIEdgeInsets = .zero
    var isAnimatingSnap: Bool = false
    var onLayoutCompleted: (() -> Void)?

    private var lastLayoutSize: CGSize = .zero
    private var needsLayoutSync = true

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = true

        scrollView.isPagingEnabled = false
        scrollView.decelerationRate = .fast
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.bounces = true
        scrollView.alwaysBounceHorizontal = true
        scrollView.alwaysBounceVertical = false
        scrollView.isDirectionalLockEnabled = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true
        scrollView.backgroundColor = .clear
        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(scrollView)
    }

    func updateTargetSafeArea(_ insets: UIEdgeInsets) {
        targetSafeArea = insets
        syncSafeAreaIfNeeded()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        syncSafeAreaIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        syncSafeAreaIfNeeded()

        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }

        if scrollView.frame != view.bounds {
            scrollView.frame = view.bounds
        }

        let sizeChanged = abs(size.width - lastLayoutSize.width) > 0.5
            || abs(size.height - lastLayoutSize.height) > 0.5

        if sizeChanged || needsLayoutSync {
            lastLayoutSize = size
            needsLayoutSync = false
            layoutPages(in: size, snapToCurrent: true)
            onLayoutCompleted?()
        } else {
            layoutPages(in: size, snapToCurrent: false)
        }
    }

    func layoutPages(in size: CGSize, snapToCurrent: Bool) {
        let width = size.width
        let height = size.height
        let expectedContentWidth = width * CGFloat(max(tabs.count, 1))
        if abs(scrollView.contentSize.width - expectedContentWidth) > 0.5
            || abs(scrollView.contentSize.height - height) > 0.5 {
            scrollView.contentSize = CGSize(width: expectedContentWidth, height: height)
        }

        for (index, tab) in tabs.enumerated() {
            guard let hc = pageControllers[tab] else { continue }
            let expectedFrame = CGRect(x: CGFloat(index) * width, y: 0, width: width, height: height)
            if hc.view.superview !== scrollView {
                scrollView.addSubview(hc.view)
            }
            if hc.view.frame != expectedFrame {
                hc.view.frame = expectedFrame
            }
        }

        if snapToCurrent, !isAnimatingSnap, !scrollView.isDragging, let idx = tabs.firstIndex(of: currentSelectedTab) {
            let targetX = CGFloat(idx) * width
            if abs(scrollView.contentOffset.x - targetX) > 1 {
                scrollView.setContentOffset(CGPoint(x: targetX, y: 0), animated: false)
            }
        }
    }

    private func syncSafeAreaIfNeeded() {
        guard isViewLoaded, view.window != nil else { return }
        let current = view.safeAreaInsets
        let baseTop = max(0, current.top - additionalSafeAreaInsets.top)
        let baseBottom = max(0, current.bottom - additionalSafeAreaInsets.bottom)
        let desiredExtraTop = max(0, targetSafeArea.top - baseTop)
        let desiredExtraBottom = max(0, targetSafeArea.bottom - baseBottom)

        if abs(additionalSafeAreaInsets.top - desiredExtraTop) > 0.5
            || abs(additionalSafeAreaInsets.bottom - desiredExtraBottom) > 0.5 {
            additionalSafeAreaInsets = UIEdgeInsets(
                top: desiredExtraTop,
                left: 0,
                bottom: desiredExtraBottom,
                right: 0
            )
        }
    }
}

@MainActor
private final class TabPagerCoordinator: NSObject, ObservableObject, UIScrollViewDelegate {
    let pagerVC = TabPagerViewController()

    private var dependencies: TabPagerDependencies?
    private var isProgrammaticScroll = false
    private var lastSyncedScrollTargetTab: AppTabID?
    private var didScheduleWarmup = false
    private var snapAnimator: UIViewPropertyAnimator?
    private weak var persistentContainerSuper: UIView?

    override init() {
        super.init()
        pagerVC.scrollView.delegate = self
    }

    func updateTargetSafeArea(_ edgeInsets: EdgeInsets) {
        let uiInsets = UIEdgeInsets(
            top: edgeInsets.top,
            left: edgeInsets.leading,
            bottom: edgeInsets.bottom,
            right: edgeInsets.trailing
        )
        pagerVC.updateTargetSafeArea(uiInsets)
    }

    func attach(
        tab: AppTabID,
        to slotView: UIView,
        hostVC: UIViewController,
        tabs: [AppTabID],
        canSwipeTabs: Bool,
        hasCurrentTrack: Bool,
        suppressSwipeUntil: Date,
        dependencies: TabPagerDependencies
    ) {
        self.dependencies = dependencies
        pagerVC.tabs = tabs
        pagerVC.currentSelectedTab = dependencies.container.selectedTab
        pagerVC.scrollView.isSwipeEnabled = canSwipeTabs
        pagerVC.scrollView.hasCurrentTrack = hasCurrentTrack
        pagerVC.scrollView.suppressSwipeUntil = suppressSwipeUntil

        if let currentIdx = tabs.firstIndex(of: tab) {
            ensureMounted(indices: [currentIdx - 1, currentIdx, currentIdx + 1], in: tabs, dependencies: dependencies)
        }

        if let tbc = hostVC.tabBarController,
           let transitionContainer = hostVC.view.superview,
           let containerSuper = transitionContainer.superview,
           let persistentParent = (tbc.parent ?? tbc.view.window?.rootViewController),
           persistentParent !== tbc {
            persistentContainerSuper = containerSuper

            if pagerVC.parent !== persistentParent {
                if pagerVC.parent != nil {
                    pagerVC.willMove(toParent: nil)
                    pagerVC.view.removeFromSuperview()
                    pagerVC.removeFromParent()
                }
                persistentParent.addChild(pagerVC)
                if pagerVC.view.frame != containerSuper.bounds {
                    pagerVC.view.frame = containerSuper.bounds
                }
                pagerVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                containerSuper.insertSubview(pagerVC.view, aboveSubview: transitionContainer)
                pagerVC.didMove(toParent: persistentParent)
            } else if pagerVC.view.superview !== containerSuper {
                if pagerVC.view.frame != containerSuper.bounds {
                    pagerVC.view.frame = containerSuper.bounds
                }
                pagerVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                containerSuper.insertSubview(pagerVC.view, aboveSubview: transitionContainer)
            } else {
                ensurePagerAboveTransition(transitionContainer, in: containerSuper, tabBar: tbc.tabBar)
            }

            let size = containerSuper.bounds.size
            if size.width > 0 && size.height > 0 {
                pagerVC.layoutPages(in: size, snapToCurrent: false)
            }
        } else {
            if pagerVC.parent !== hostVC {
                if pagerVC.parent != nil {
                    pagerVC.willMove(toParent: nil)
                    pagerVC.view.removeFromSuperview()
                    pagerVC.removeFromParent()
                }
                hostVC.addChild(pagerVC)
                if pagerVC.view.frame != slotView.bounds {
                    pagerVC.view.frame = slotView.bounds
                }
                pagerVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                slotView.addSubview(pagerVC.view)
                pagerVC.didMove(toParent: hostVC)
            } else if pagerVC.view.superview !== slotView {
                if pagerVC.view.frame != slotView.bounds {
                    pagerVC.view.frame = slotView.bounds
                }
                pagerVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                slotView.addSubview(pagerVC.view)
            }

            let size = slotView.bounds.size
            if size.width > 0 && size.height > 0 {
                pagerVC.layoutPages(in: size, snapToCurrent: false)
            }
        }

        if !didScheduleWarmup {
            didScheduleWarmup = true
            scheduleNextWarmupStep()
        }
    }

    func isPermanentlyAttached(inWindow window: UIWindow?) -> Bool {
        guard let window,
              let containerSuper = persistentContainerSuper,
              containerSuper.window === window,
              pagerVC.view.superview === containerSuper,
              pagerVC.parent != nil else {
            return false
        }
        return true
    }

    func ensureZOrderIfNeeded(for slotView: UIView, hostVC: UIViewController) {
        guard let tbc = hostVC.tabBarController,
              let transitionContainer = hostVC.view.superview,
              let containerSuper = transitionContainer.superview,
              pagerVC.view.superview === containerSuper else {
            return
        }
        ensurePagerAboveTransition(transitionContainer, in: containerSuper, tabBar: tbc.tabBar)
    }

    private func ensurePagerAboveTransition(
        _ transitionContainer: UIView,
        in containerSuper: UIView,
        tabBar: UITabBar
    ) {
        var barBranch: UIView? = tabBar
        while let parent = barBranch?.superview, parent !== containerSuper {
            barBranch = parent
        }
        let subviews = containerSuper.subviews
        guard let pagerIdx = subviews.firstIndex(of: pagerVC.view),
              let transIdx = subviews.firstIndex(of: transitionContainer) else {
            containerSuper.insertSubview(pagerVC.view, aboveSubview: transitionContainer)
            return
        }
        let barIdx = barBranch.flatMap { subviews.firstIndex(of: $0) }
        if pagerIdx < transIdx || (barIdx != nil && pagerIdx > barIdx!) {
            containerSuper.insertSubview(pagerVC.view, aboveSubview: transitionContainer)
        }
    }

    private func scheduleNextWarmupStep() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, let deps = self.dependencies else { return }
            let sv = self.pagerVC.scrollView
            if sv.isDragging || sv.isDecelerating || self.snapAnimator != nil {
                self.scheduleNextWarmupStep()
                return
            }
            if let missingIdx = self.pagerVC.tabs.firstIndex(where: { self.pagerVC.pageControllers[$0] == nil }) {
                self.ensureMounted(indices: [missingIdx], in: self.pagerVC.tabs, dependencies: deps)
                let currentSize = self.pagerVC.view.bounds.size
                if currentSize.width > 0 && currentSize.height > 0 {
                    self.pagerVC.layoutPages(in: currentSize, snapToCurrent: false)
                }
                self.scheduleNextWarmupStep()
            }
        }
    }

    func updateInteractionFlags(
        tabs: [AppTabID],
        canSwipeTabs: Bool,
        hasCurrentTrack: Bool,
        suppressSwipeUntil: Date
    ) {
        pagerVC.tabs = tabs
        pagerVC.scrollView.isSwipeEnabled = canSwipeTabs
        pagerVC.scrollView.hasCurrentTrack = hasCurrentTrack
        pagerVC.scrollView.suppressSwipeUntil = suppressSwipeUntil
    }

    func syncSelectedTab(to newTab: AppTabID, animated: Bool) {
        pagerVC.currentSelectedTab = newTab
        if lastSyncedScrollTargetTab == newTab {
            lastSyncedScrollTargetTab = nil
            return
        }
        lastSyncedScrollTargetTab = nil
        guard let targetIdx = pagerVC.tabs.firstIndex(of: newTab) else { return }

        let scrollView = pagerVC.scrollView
        guard !scrollView.isDragging else { return }

        let width = scrollView.bounds.width
        guard width > 0 else { return }

        let targetX = CGFloat(targetIdx) * width
        guard abs(scrollView.contentOffset.x - targetX) > 1 else { return }

        isProgrammaticScroll = animated
        animateScroll(toPageIndex: targetIdx, duration: animated ? 0.24 : 0.0, commitOnFinish: false)
    }

    private func animateScroll(toPageIndex targetIdx: Int, duration: TimeInterval, commitOnFinish: Bool) {
        snapAnimator?.stopAnimation(true)
        snapAnimator = nil

        let scrollView = pagerVC.scrollView
        let width = scrollView.bounds.width
        guard width > 0, pagerVC.tabs.indices.contains(targetIdx) else {
            pagerVC.isAnimatingSnap = false
            isProgrammaticScroll = false
            return
        }

        if let deps = dependencies {
            let currentIdx = max(0, min(pagerVC.tabs.count - 1, Int(round(scrollView.contentOffset.x / width))))
            let low = min(currentIdx, targetIdx)
            let high = max(currentIdx, targetIdx)
            ensureMounted(indices: Array(low...high) + [targetIdx - 1, targetIdx + 1], in: pagerVC.tabs, dependencies: deps)
            let size = pagerVC.view.bounds.size
            if size.width > 0 && size.height > 0 {
                pagerVC.layoutPages(in: size, snapToCurrent: false)
            }
        }

        let targetX = CGFloat(targetIdx) * width
        if duration <= 0.01 || abs(scrollView.contentOffset.x - targetX) <= 0.5 {
            scrollView.setContentOffset(CGPoint(x: targetX, y: 0), animated: false)
            pagerVC.isAnimatingSnap = false
            isProgrammaticScroll = false
            if commitOnFinish {
                commitSettledPage(at: targetIdx)
            }
            return
        }

        pagerVC.isAnimatingSnap = true
        let timing = UICubicTimingParameters(
            controlPoint1: CGPoint(x: 0.20, y: 0.96),
            controlPoint2: CGPoint(x: 0.34, y: 1.0)
        )
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
        animator.isInterruptible = true
        animator.isUserInteractionEnabled = true
        animator.addAnimations {
            scrollView.contentOffset = CGPoint(x: targetX, y: 0)
        }
        animator.addCompletion { [weak self] position in
            guard let self else { return }
            self.snapAnimator = nil
            self.pagerVC.isAnimatingSnap = false
            self.isProgrammaticScroll = false
            if position == .end {
                scrollView.contentOffset = CGPoint(x: targetX, y: 0)
                if commitOnFinish {
                    self.commitSettledPage(at: targetIdx)
                }
            }
        }
        snapAnimator = animator
        animator.startAnimation()
    }

    private func ensureMounted(indices: [Int], in tabs: [AppTabID], dependencies: TabPagerDependencies) {
        for index in indices where tabs.indices.contains(index) {
            let tab = tabs[index]
            if pagerVC.pageControllers[tab] != nil { continue }

            let wrapper = TabPageRootWrapper(
                tab: tab,
                searchSession: dependencies.searchSession,
                theme: dependencies.theme
            )
            let root = AnyView(
                wrapper
                    .environmentObject(dependencies.container)
                    .environmentObject(dependencies.player)
                    .environmentObject(dependencies.player.progressStore)
                    .environmentObject(dependencies.downloads)
                    .environmentObject(dependencies.downloads.progressStore)
                    .environmentObject(dependencies.container.network)
                    .environmentObject(dependencies.effects)
                    .environmentObject(dependencies.theme)
                    .environmentObject(dependencies.navRouter)
            )
            let hc = UIHostingController(rootView: root)
            hc.view.backgroundColor = .clear
            pagerVC.addChild(hc)
            pagerVC.scrollView.addSubview(hc.view)
            hc.didMove(toParent: pagerVC)
            pagerVC.pageControllers[tab] = hc
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        snapAnimator?.stopAnimation(true)
        snapAnimator = nil
        pagerVC.isAnimatingSnap = false
        isProgrammaticScroll = false

        guard let deps = dependencies else { return }
        let width = max(scrollView.bounds.width, 1)
        let idx = max(0, min(pagerVC.tabs.count - 1, Int(round(scrollView.contentOffset.x / width))))
        ensureMounted(indices: [idx - 1, idx, idx + 1], in: pagerVC.tabs, dependencies: deps)
        let size = pagerVC.view.bounds.size
        if size.width > 0 && size.height > 0 {
            pagerVC.layoutPages(in: size, snapToCurrent: false)
        }
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        guard !pagerVC.tabs.isEmpty else { return }
        let width = max(scrollView.bounds.width, 1)
        let rawPage = scrollView.contentOffset.x / width
        let vx = velocity.x

        let targetIdx: Int
        if vx > 0.22 {
            targetIdx = min(pagerVC.tabs.count - 1, Int(floor(rawPage)) + 1)
        } else if vx < -0.22 {
            targetIdx = max(0, Int(ceil(rawPage)) - 1)
        } else {
            targetIdx = max(0, min(pagerVC.tabs.count - 1, Int(round(rawPage))))
        }

        // Cancel UIKit's default inertia and snap smoothly after touchesEnded finishes
        targetContentOffset.pointee = scrollView.contentOffset
        isProgrammaticScroll = false

        // Update selectedTab immediately on finger release so the TabBar pill tracks the swipe without lagging behind
        commitSettledPage(at: targetIdx)

        DispatchQueue.main.async { [weak self] in
            self?.animateScroll(toPageIndex: targetIdx, duration: 0.20, commitOnFinish: false)
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate && snapAnimator == nil && !isProgrammaticScroll {
            commitSettledPage(scrollView)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if snapAnimator == nil && !isProgrammaticScroll {
            commitSettledPage(scrollView)
        }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isProgrammaticScroll = false
    }

    private func commitSettledPage(_ scrollView: UIScrollView) {
        let width = scrollView.bounds.width
        guard width > 0, !pagerVC.tabs.isEmpty else { return }
        let pageIdx = max(0, min(pagerVC.tabs.count - 1, Int(round(scrollView.contentOffset.x / width))))
        commitSettledPage(at: pageIdx)
    }

    private func commitSettledPage(at pageIdx: Int) {
        guard pagerVC.tabs.indices.contains(pageIdx), let deps = dependencies else { return }
        let targetTab = pagerVC.tabs[pageIdx]
        ensureMounted(indices: [pageIdx - 1, pageIdx, pageIdx + 1], in: pagerVC.tabs, dependencies: deps)
        pagerVC.currentSelectedTab = targetTab

        if deps.container.selectedTab != targetTab {
            lastSyncedScrollTargetTab = targetTab
            deps.container.selectedTab = targetTab
        }
    }
}

private struct TabPagerSlotView: UIViewRepresentable {
    let tab: AppTabID
    let isSelectedTab: Bool
    let tabs: [AppTabID]
    let canSwipeTabs: Bool
    let hasCurrentTrack: Bool
    let suppressSwipeUntil: Date
    let dependencies: TabPagerDependencies
    let coordinator: TabPagerCoordinator

    func makeUIView(context: Context) -> SlotUIView {
        let view = SlotUIView()
        view.backgroundColor = .clear
        view.isOpaque = false
        syncState(view)
        return view
    }

    func updateUIView(_ uiView: SlotUIView, context: Context) {
        syncState(uiView)
        if isSelectedTab {
            if coordinator.isPermanentlyAttached(inWindow: uiView.window) {
                coordinator.updateInteractionFlags(
                    tabs: tabs,
                    canSwipeTabs: canSwipeTabs,
                    hasCurrentTrack: hasCurrentTrack,
                    suppressSwipeUntil: suppressSwipeUntil
                )
                if let hostVC = uiView.resolveHostVC() {
                    coordinator.ensureZOrderIfNeeded(for: uiView, hostVC: hostVC)
                }
            } else {
                uiView.attachIfReady(force: false)
            }
        }
    }

    private func syncState(_ view: SlotUIView) {
        view.onAttachNeeded = { [weak view] hostVC in
            guard let view, isSelectedTab else { return }
            coordinator.attach(
                tab: tab,
                to: view,
                hostVC: hostVC,
                tabs: tabs,
                canSwipeTabs: canSwipeTabs,
                hasCurrentTrack: hasCurrentTrack,
                suppressSwipeUntil: suppressSwipeUntil,
                dependencies: dependencies
            )
            coordinator.updateInteractionFlags(
                tabs: tabs,
                canSwipeTabs: canSwipeTabs,
                hasCurrentTrack: hasCurrentTrack,
                suppressSwipeUntil: suppressSwipeUntil
            )
        }
        view.isPagerAttachedHere = { [weak coordinator, weak view] in
            guard let coordinator, let view else { return false }
            return coordinator.isPermanentlyAttached(inWindow: view.window)
        }
    }

    final class SlotUIView: UIView {
        var onAttachNeeded: ((UIViewController) -> Void)?
        var isPagerAttachedHere: (() -> Bool)?
        private var lastAttachedSize: CGSize = .zero

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attachIfReady(force: true)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            attachIfReady(force: false)
        }

        func resolveHostVC() -> UIViewController? {
            var responder: UIResponder? = self
            while let next = responder?.next {
                if let vc = next as? UIViewController, !(vc is UITabBarController) {
                    return vc
                }
                responder = next
            }
            return nil
        }

        func attachIfReady(force: Bool) {
            guard window != nil else { return }
            let attachedHere = isPagerAttachedHere?() ?? false
            if !force && attachedHere && bounds.size == lastAttachedSize {
                return
            }
            if let vc = resolveHostVC() {
                lastAttachedSize = bounds.size
                onAttachNeeded?(vc)
            }
        }
    }
}
