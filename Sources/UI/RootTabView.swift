import SwiftUI

struct RootTabView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var theme: ThemeManager

    private var pendingDownloadsCount: Int {
        container.pendingDownloadsCount
    }

    var body: some View {
        let tabs = theme.visibleTabs
        let isFloatingBar = (theme.config.tabBarStyle == .floatingPill)

        ZStack(alignment: .top) {
            TabView(selection: $container.selectedTab) {
                ForEach(tabs) { tab in
                    tabDestination(for: tab)
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            bottomOverlayBar(tabs: tabs, isFloatingBar: isFloatingBar)
                        }
                        .tabItem {
                            Label(tab.rawValue, systemImage: tab.systemImage)
                        }
                        .badge(tab == .downloads ? pendingDownloadsCount : 0)
                        .tag(tab)
                }
            }
            .tint(theme.accentColor)

            if let toast = container.toastMessage {
                Text(toast)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .adaptiveCard(radius: 24)
                    .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(theme.springAnimation, value: player.currentTrack?.id)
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

    @ViewBuilder
    private func bottomOverlayBar(tabs: [AppTabID], isFloatingBar: Bool) -> some View {
        if player.currentTrack != nil || isFloatingBar {
            VStack(spacing: 8) {
                if player.currentTrack != nil {
                    MiniPlayerBar()
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if isFloatingBar {
                    floatingTabBar(tabs: tabs)
                }
            }
            .padding(.top, 4)
            .padding(.bottom, isFloatingBar ? 4 : (theme.config.miniPlayerStyle == .dockedFullWidth ? 0 : 6))
        }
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

    private func floatingTabBar(tabs: [AppTabID]) -> some View {
        HStack(spacing: 6) {
            ForEach(tabs) { tab in
                let active = (container.selectedTab == tab)
                Button {
                    theme.triggerHaptic(.light)
                    withAnimation(theme.springAnimation) {
                        container.selectedTab = tab
                    }
                } label: {
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: tab.systemImage)
                                .font(.system(size: 18, weight: .semibold))
                            if tab == .downloads && pendingDownloadsCount > 0 {
                                Circle()
                                    .fill(theme.accentColor)
                                    .frame(width: 7, height: 7)
                                    .offset(x: 4, y: -2)
                            }
                        }
                        Text(tab.rawValue)
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(active ? theme.accentColor : .secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(active ? theme.accentColor.opacity(0.16) : Color.clear, in: Capsule())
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
