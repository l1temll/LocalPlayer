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

// MARK: - Persistent Search Session State (kept across tab switches without keeping 5 tabs mounted)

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
    @State private var tabPaths: [AppTabID: NavigationPath] = [:]
    @State private var tabSwipeOffsetX: CGFloat = 0
    @State private var tabTransitionDirection: Int = 1

    private var pendingDownloadsCount: Int {
        container.pendingDownloadsCount
    }

    private var hasCurrentTrack: Bool {
        player.currentTrack != nil
    }

    private var bottomScrollClearance: CGFloat {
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
        let isFloatingBar = (theme.config.tabBarStyle == .floatingPill)

        ZStack(alignment: .bottom) {
            theme.backgroundColor.ignoresSafeArea()

            ZStack {
                tabDestination(for: container.selectedTab)
                    .id(container.selectedTab)
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: tabTransitionDirection >= 0 ? .trailing : .leading),
                            removal: .move(edge: tabTransitionDirection >= 0 ? .leading : .trailing)
                        )
                    )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .offset(x: tabSwipeOffsetX)
            .clipped()
            .environment(\.bottomScrollClearance, bottomScrollClearance)
            .background(
                TabSwipeGestureInstaller(
                    isEnabled: theme.config.tabSwipeEnabled && activePathCount == 0 && !container.isShowingPushedDetail,
                    hasCurrentTrack: hasCurrentTrack,
                    container: container,
                    onChanged: { dx in
                        let currentIdx = tabs.firstIndex(of: container.selectedTab) ?? 0
                        let pushingLeft = (currentIdx == 0 && dx > 0)
                        let pushingRight = (currentIdx >= tabs.count - 1 && dx < 0)
                        tabSwipeOffsetX = (pushingLeft || pushingRight) ? dx * 0.16 : max(min(dx * 0.35, 130), -130)
                    },
                    onEnded: { dx, vx in
                        let currentIdx = tabs.firstIndex(of: container.selectedTab) ?? 0
                        let shouldAdvance = abs(dx) > 65 || abs(vx) > 360
                        let step = dx < 0 ? 1 : -1
                        let targetIdx = currentIdx + step

                        if shouldAdvance && tabs.indices.contains(targetIdx) {
                            tabTransitionDirection = step
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                                tabSwipeOffsetX = 0
                                container.selectedTab = tabs[targetIdx]
                            }
                        } else {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                tabSwipeOffsetX = 0
                            }
                        }
                    },
                    onCancelled: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            tabSwipeOffsetX = 0
                        }
                    }
                )
            )

            VStack(spacing: isFloatingBar ? 8 : 0) {
                if hasCurrentTrack {
                    MiniPlayerBar()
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
            .background(alignment: .bottom) {
                if isFloatingBar {
                    LinearGradient(
                        colors: [.clear, theme.backgroundColor.opacity(0.85), theme.backgroundColor],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: hasCurrentTrack ? 156 : 96)
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
                }
            }

            if let toast = container.toastMessage {
                toastPill(toast)
                    .padding(.bottom, bottomScrollClearance + 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(100)
            }
        }
        .animation(theme.springAnimation, value: player.currentTrack?.id)
        .animation(theme.springAnimation, value: container.toastMessage)
        .onChange(of: container.selectedTab) { oldTab, newTab in
            if let oldIdx = tabs.firstIndex(of: oldTab), let newIdx = tabs.firstIndex(of: newTab) {
                tabTransitionDirection = newIdx >= oldIdx ? 1 : -1
            }
            theme.triggerHaptic(.light)
        }
        .onChange(of: theme.visibleTabs) { _, newTabs in
            if !newTabs.contains(container.selectedTab), let first = newTabs.first {
                container.selectedTab = first
            }
        }
        .sheet(isPresented: $container.isShowingNowPlaying) {
            NowPlayingView()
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

    private func selectTab(_ tab: AppTabID, in tabs: [AppTabID]) {
        if container.selectedTab == tab {
            if activePathCount > 0 {
                tabPaths[tab] = NavigationPath()
            }
            return
        }
        let currentIdx = tabs.firstIndex(of: container.selectedTab) ?? 0
        let targetIdx = tabs.firstIndex(of: tab) ?? 0
        tabTransitionDirection = targetIdx >= currentIdx ? 1 : -1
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
                .foregroundStyle(theme.primaryTextColor)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .background(theme.elevatedColor.opacity(0.65), in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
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
                                    .scaleEffect(active ? 1.08 : 1.0)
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
        .background(theme.backgroundColor.opacity(0.65))
    }

    private func floatingTabBar(tabs: [AppTabID]) -> some View {
        HStack(spacing: 4) {
            ForEach(tabs) { tab in
                let active = (container.selectedTab == tab)
                Button {
                    selectTab(tab, in: tabs)
                } label: {
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: tab.systemImage)
                                .font(.system(size: 18, weight: .semibold))
                                .scaleEffect(active ? 1.06 : 1.0)
                            if tab == .downloads && pendingDownloadsCount > 0 {
                                Circle()
                                    .fill(theme.accentColor)
                                    .frame(width: 7, height: 7)
                                    .offset(x: 4, y: -2)
                            }
                        }
                        Text(tab.rawValue)
                            .font(.system(size: 10, weight: active ? .bold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(active ? theme.accentColor : theme.secondaryTextColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background {
                        if active {
                            Capsule()
                                .fill(theme.accentColor.opacity(0.18))
                                .overlay(
                                    Capsule()
                                        .stroke(theme.accentColor.opacity(0.25), lineWidth: 0.5)
                                )
                                .matchedGeometryEffect(id: "floatingTabIndicator", in: tabPillNamespace)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .animation(theme.springAnimation, value: container.selectedTab)
        .background(.ultraThinMaterial, in: Capsule())
        .background(theme.elevatedColor.opacity(0.35), in: Capsule())
        .overlay(
            Capsule().stroke(
                LinearGradient(
                    colors: [Color.white.opacity(0.28), Color.white.opacity(0.06)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.6
            )
        )
        .shadow(color: .black.opacity(0.42), radius: 16, y: 6)
        .padding(.horizontal, 14)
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

            let bottomExclusion: CGFloat = (hasCurrentTrack ? 136 : 76) + referenceView.safeAreaInsets.bottom
            guard location.y < referenceView.bounds.height - bottomExclusion else {
                return false
            }

            let velocity = pan.velocity(in: hostView)
            guard abs(velocity.x) > abs(velocity.y) * 2.0, abs(velocity.x) > 15 else {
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
