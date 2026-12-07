import SwiftUI

struct RootTabView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var effects: AudioEffectsEngine
    @EnvironmentObject private var theme: ThemeManager

    private enum TabDragAxis {
        case undecided
        case horizontal
        case vertical
    }

    @Namespace private var tabPillNamespace
    @State private var tabSwipeOffsetX: CGFloat = 0
    @State private var isDraggingTabs: Bool = false
    @State private var tabDragAxis: TabDragAxis = .undecided

    private var pendingDownloadsCount: Int {
        container.pendingDownloadsCount
    }

    var body: some View {
        let tabs = theme.visibleTabs
        let isFloatingBar = (theme.config.tabBarStyle == .floatingPill)

        ZStack(alignment: .bottom) {
            theme.backgroundColor.ignoresSafeArea()

            GeometryReader { geo in
                let pageWidth = max(geo.size.width, 1)
                let currentIdx = tabs.firstIndex(of: container.selectedTab) ?? 0
                let baseOffset = -CGFloat(currentIdx) * pageWidth

                HStack(spacing: 0) {
                    ForEach(tabs) { tab in
                        tabDestination(for: tab)
                            .frame(width: pageWidth, height: geo.size.height)
                            .clipped()
                    }
                }
                .offset(x: baseOffset + tabSwipeOffsetX)
                .animation(isDraggingTabs ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: container.selectedTab)
                .animation(isDraggingTabs ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: tabSwipeOffsetX)
                .simultaneousGesture(tabSwipeGesture(tabs: tabs, currentIdx: currentIdx, pageWidth: pageWidth))
            }
            .clipped()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: isFloatingBar ? 8 : 0) {
                    if player.currentTrack != nil {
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
                        .frame(height: player.currentTrack != nil ? 156 : 96)
                        .ignoresSafeArea(edges: .bottom)
                        .allowsHitTesting(false)
                    }
                }
            }

            if let toast = container.toastMessage {
                toastPill(toast)
                    .padding(.bottom, estimatedBottomHeight(isFloatingBar: isFloatingBar) + 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(100)
            }
        }
        .animation(theme.springAnimation, value: player.currentTrack?.id)
        .animation(theme.springAnimation, value: container.toastMessage)
        .onChange(of: container.selectedTab) { _, _ in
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

    private func tabSwipeGesture(tabs: [AppTabID], currentIdx: Int, pageWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .local)
            .onChanged { value in
                if tabDragAxis == .undecided {
                    if container.isShowingPushedDetail || Date() < container.suppressTabSwipeUntil {
                        tabDragAxis = .vertical
                        return
                    }
                    let dx = abs(value.translation.width)
                    let dy = abs(value.translation.height)
                    guard dx > 14 || dy > 14 else { return }
                    if dx > dy * 1.45 {
                        tabDragAxis = .horizontal
                        isDraggingTabs = true
                    } else {
                        tabDragAxis = .vertical
                        return
                    }
                }

                guard tabDragAxis == .horizontal else { return }
                let rawDx = value.translation.width
                let isPushingLeftEdge = (currentIdx == 0 && rawDx > 0)
                let isPushingRightEdge = (currentIdx >= tabs.count - 1 && rawDx < 0)
                if isPushingLeftEdge || isPushingRightEdge {
                    tabSwipeOffsetX = rawDx * 0.24
                } else {
                    tabSwipeOffsetX = max(min(rawDx, pageWidth * 0.92), -pageWidth * 0.92)
                }
            }
            .onEnded { value in
                let activeAxis = tabDragAxis
                tabDragAxis = .undecided
                guard activeAxis == .horizontal else {
                    if isDraggingTabs || tabSwipeOffsetX != 0 {
                        isDraggingTabs = false
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                            tabSwipeOffsetX = 0
                        }
                    }
                    return
                }

                let dx = value.translation.width
                let predicted = value.predictedEndTranslation.width
                let shouldAdvance = abs(dx) > pageWidth * 0.22 || abs(predicted) > pageWidth * 0.45

                isDraggingTabs = false
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                    if shouldAdvance {
                        let targetIdx = dx < 0 ? currentIdx + 1 : currentIdx - 1
                        if tabs.indices.contains(targetIdx) {
                            container.selectedTab = tabs[targetIdx]
                        }
                    }
                    tabSwipeOffsetX = 0
                }
            }
    }

    private func estimatedBottomHeight(isFloatingBar: Bool) -> CGFloat {
        let barHeight: CGFloat = isFloatingBar ? 68 : 54
        let miniHeight: CGFloat = player.currentTrack != nil ? 64 : 0
        return barHeight + miniHeight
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
        case .listen: HomeView()
        case .library: LibraryView()
        case .search: SearchView()
        case .downloads: DownloadsView()
        case .settings: SettingsView()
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
                        guard container.selectedTab != tab else { return }
                        withAnimation(theme.springAnimation) {
                            container.selectedTab = tab
                        }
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
                    guard container.selectedTab != tab else { return }
                    withAnimation(theme.springAnimation) {
                        container.selectedTab = tab
                    }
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
