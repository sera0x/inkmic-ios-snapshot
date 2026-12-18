import SwiftUI
import UIKit

/// Receives background-download relaunch events: iOS wakes the app when
/// background URLSession transfers finish while it was closed, and the
/// completion handler must be called once events are delivered.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == DownloadManager.sessionIdentifier else {
            completionHandler()
            return
        }
        DownloadManager.shared.backgroundCompletionHandler = completionHandler
    }
}

@main
struct InkmicApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = WebViewModel()

    init() {
        // Touch the manager at launch so the background session
        // reconnects to transfers iOS kept running while we were dead.
        _ = DownloadManager.shared
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
        }
    }
}
