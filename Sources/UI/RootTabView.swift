import SwiftUI

struct RootTabView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var theme: ThemeManager

    @Namespace private var tabPillNamespace

    private var pendingDownloadsCount: Int {
        container.pendingDownloadsCount
    }

    var body: some View {
        let tabs = theme.visibleTabs
        let isFloatingBar = (theme.config.tabBarStyle == .floatingPill)

        ZStack(alignment: .bottom) {
            ZStack {
                ForEach(tabs) { tab in
                    let isActive = (container.selectedTab == tab)
                    tabDestination(for: tab)
                        .opacity(isActive ? 1 : 0)
                        .scaleEffect(isActive ? 1 : 0.985)
                        .offset(y: isActive ? 0 : 6)
                        .allowsHitTesting(isActive)
                        .zIndex(isActive ? 1 : 0)
                        .accessibilityHidden(!isActive)
                }
            }
            .animation(theme.springAnimation, value: container.selectedTab)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: isFloatingBar ? 8 : 0) {
                    if player.currentTrack != nil {
                        MiniPlayerBar()
                            .padding(.bottom, isFloatingBar ? 0 : (theme.config.miniPlayerStyle == .dockedFullWidth ? 0 : 6))
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if isFloatingBar {
                        floatingTabBar(tabs: tabs)
                            .padding(.bottom, 4)
                    } else {
                        standardTabBar(tabs: tabs)
                    }
                }
            }

            if let toast = container.toastMessage {
                toastPill(toast)
                    .padding(.bottom, estimatedBottomHeight(isFloatingBar: isFloatingBar) + 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(100)
            }
        }
        .animation(theme.springAnimation, value: player.currentTrack?.id)
        .animation(theme.springAnimation, value: container.toastMessage)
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

    private func estimatedBottomHeight(isFloatingBar: Bool) -> CGFloat {
        let barHeight: CGFloat = isFloatingBar ? 64 : 52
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
                .foregroundStyle(.white)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .background(theme.elevatedColor.opacity(0.65), in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 0.7))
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
                .fill(Color.white.opacity(0.10))
                .frame(height: 0.5)

            HStack(spacing: 0) {
                ForEach(tabs) { tab in
                    let active = (container.selectedTab == tab)
                    Button {
                        guard container.selectedTab != tab else { return }
                        theme.triggerHaptic(.light)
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
                        .foregroundStyle(active ? theme.accentColor : Color.white.opacity(0.55))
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
                    theme.triggerHaptic(.light)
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
                    .foregroundStyle(active ? theme.accentColor : .secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background {
                        if active {
                            Capsule()
                                .fill(theme.accentColor.opacity(0.18))
                                .matchedGeometryEffect(id: "floatingTabIndicator", in: tabPillNamespace)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.7))
        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
        .padding(.horizontal, 14)
    }
}
