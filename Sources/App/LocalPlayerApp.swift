import SwiftUI
import UIKit

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    static weak var shared: AppDelegate?

    override init() {
        super.init()
        AppDelegate.shared = self
    }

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
    @StateObject private var container = AppContainer()
    @ObservedObject private var theme = ThemeManager.shared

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
        }
    }
}
