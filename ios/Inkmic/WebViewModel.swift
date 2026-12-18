import SwiftUI
import UIKit
import WebKit

/// Observable state bridging the WKWebView and SwiftUI chrome.
/// The web app is packaged as-is; this model only drives shell behaviour
/// (offline screen, settings, share sheet, theme background).
@MainActor
final class WebViewModel: NSObject, ObservableObject {
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var currentURL: URL?
    /// Full-screen offline/error state. Only shown when there is no page
    /// content to fall back on (initial load failure).
    @Published var showOffline = false
    @Published var offlineMessage = "Couldn’t load Inkmic."
    /// Transient, non-blocking message (e.g. a sub-page failed to load).
    @Published var bannerMessage: String?
    /// Background colour reported by the web page (theme-color / body).
    /// Seeded from the last reported theme so cold start does not flash
    /// the wrong colour before JS reports (web meta is #ffffff / #000000).
    @Published var pageBackground: Color = WebViewModel.persistedBackground
    /// Last known theme (persisted), updated by the page; drives the
    /// status-bar style. nil only on the very first launch.
    @Published var pageIsDark: Bool? = UserDefaults.standard.object(
        forKey: "inkmic.lastThemeDark") as? Bool
    /// Web appearance choice: "auto" (System), "light" or "dark".
    /// Persisted so cold start does not lock the scheme wrongly.
    @Published var pageThemeMode: String =
        UserDefaults.standard.string(forKey: "inkmic.themeMode") ?? "auto"
    @Published var showSettings = AppConfig.shouldShowSettingsOnLaunch

    /// nil in System mode: the app must follow the phone. Locking
    /// preferredColorScheme to the last reported (light) theme made
    /// WKWebView report prefers-color-scheme: light forever, so a
    /// dark-mode phone with System selected showed light (build 6 fix).
    var preferredScheme: ColorScheme? {
        switch pageThemeMode {
        case "dark": return .dark
        case "light": return .light
        default: return nil
        }
    }

    weak var webView: WKWebView?

    override init() {
        super.init()
        // Keep the iOS Settings "Version" row current: its Settings.bundle
        // DefaultValue is static and would go stale on a version bump.
        // (No registerDefaults for the server URL: AppConfig already falls
        // back to Info.plist, and a registered default would shadow it.)
        UserDefaults.standard.set(AppConfig.appVersion, forKey: "inkmic.versionDisplay")
    }
    /// True once any page has finished loading, so later failures degrade
    /// to a banner instead of replacing readable content with an error.
    var hasLoadedPage = false

    var isReaderRoute: Bool {
        guard let path = currentURL?.path.lowercased() else { return false }
        return path.contains("/read/") || path.contains("/reader/")
    }

    func loadStartURL() {
        load(AppConfig.startURL)
    }

    func load(_ url: URL) {
        showOffline = false
        webView?.load(URLRequest(url: url))
    }

    func reload() {
        showOffline = false
        if webView?.url == nil {
            loadStartURL()
        } else {
            webView?.reload()
        }
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func goHome() { load(AppConfig.serverURL) }

    private static var persistedBackground: Color {
        guard let dark = UserDefaults.standard.object(forKey: "inkmic.lastThemeDark") as? Bool else {
            // Matches the web app's static theme-color meta (#ffffff).
            return .white
        }
        return dark ? .black : .white
    }

    func applyTheme(background: UIColor, isDark: Bool, mode: String = "auto") {
        if ["auto", "light", "dark"].contains(mode), mode != pageThemeMode {
            pageThemeMode = mode
            UserDefaults.standard.set(mode, forKey: "inkmic.themeMode")
        }
        pageBackground = Color(uiColor: background)
        pageIsDark = isDark
        // Persist for cold-start background/status bar (theme-color is
        // rewritten by the web app between #000000 and #ffffff).
        UserDefaults.standard.set(isDark, forKey: "inkmic.lastThemeDark")
    }

    func showBanner(_ message: String) {
        bannerMessage = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if self?.bannerMessage == message {
                self?.bannerMessage = nil
            }
        }
    }

    // MARK: - Sharing (downloaded files, current page)

    func share(items: [Any]) {
        guard let presenter = Self.topViewController() else { return }
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // Required on iPad to avoid a crash without an anchor.
        if let popover = controller.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX,
                                        y: presenter.view.bounds.midY,
                                        width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        presenter.present(controller, animated: true)
    }

    func shareCurrentPage() {
        guard let url = currentURL else { return }
        share(items: [url])
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
                ?? scenes.flatMap(\.windows).first else {
            return nil
        }
        var top = window.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
