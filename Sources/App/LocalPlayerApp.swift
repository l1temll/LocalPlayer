import SwiftUI
import UIKit

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        DownloadManager.shared.handleBackgroundSessionEvents(
            identifier: identifier,
            completionHandler: completionHandler
        )
    }
}

@main
struct LocalPlayerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var container = AppContainer()
    @ObservedObject private var theme = ThemeManager.shared

    init() {
        Task.detached(priority: .utility) {
            TrackShareService.cleanupExpiredFiles(maxAge: 600)
            let fm = FileManager.default
            let backupURL = fm.temporaryDirectory.appendingPathComponent("LocalPlayer-Backup.json")
            if fm.fileExists(atPath: backupURL.path) {
                let vals = try? backupURL.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
                let modified = vals?.contentModificationDate ?? vals?.creationDate ?? .distantPast
                if Date().timeIntervalSince(modified) > 3600 {
                    try? fm.removeItem(at: backupURL)
                }
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(container)
                .environmentObject(container.player)
                .environmentObject(container.player.progressStore)
                .environmentObject(container.downloads)
                .environmentObject(container.downloads.progressStore)
                .environmentObject(container.network)
                .environmentObject(AudioEffectsEngine.shared)
                .environmentObject(theme)
                .preferredColorScheme(theme.isLightBackground ? .light : .dark)
                .tint(theme.accentColor)
                .fontDesign(theme.config.fontDesign.swiftUIDesign)
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .background {
                        ThemeManager.shared.flushPersist()
                        AudioEffectsEngine.shared.flushConfig()
                    }
                }
        }
    }
}
