import Foundation

/// Central configuration for the Inkmic shell.
///
/// Server URL resolution order:
///   1. User override (Settings bundle / in-app settings, key `inkmic.serverURL`)
///   2. `InkmicServerURL` in Info.plist
///   3. The live default below
enum AppConfig {
    static let defaultServerURLString = "https://inkstack-162-35-186-116.sslip.io/"
    static let serverURLDefaultsKey = "inkmic.serverURL"

    static var serverURL: URL {
        if let override = UserDefaults.standard.string(forKey: serverURLDefaultsKey),
           let url = validatedURL(from: override) {
            return url
        }
        if let plistValue = Bundle.main.object(forInfoDictionaryKey: "InkmicServerURL") as? String,
           let url = validatedURL(from: plistValue) {
            return url
        }
        // Force-unwrap is safe: the literal above is a valid URL.
        return URL(string: defaultServerURLString)!
    }

    static var serverURLString: String { serverURL.absoluteString }

    /// Returns a normalised http(s) URL, or nil if the string is not usable.
    static func validatedURL(from string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host != nil else {
            return nil
        }
        return url
    }

    /// Persists (or clears, when passed nil/empty) the user server override.
    /// This only touches the URL preference — web data is never cleared.
    static func setServerURLOverride(_ string: String?) {
        guard let string, validatedURL(from: string) != nil else {
            UserDefaults.standard.removeObject(forKey: serverURLDefaultsKey)
            return
        }
        UserDefaults.standard.set(string.trimmingCharacters(in: .whitespacesAndNewlines),
                                  forKey: serverURLDefaultsKey)
    }

    /// First page to load. UI tests (and debugging) may pass
    /// `-inkmic-start-path /search` to deep-link a route on the server.
    static var startURL: URL {
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-inkmic-start-path"),
           index + 1 < args.count {
            let path = args[index + 1]
            if path.hasPrefix("/"),
               let url = URL(string: path, relativeTo: serverURL)?.absoluteURL {
                return url
            }
        }
        return serverURL
    }

    static var shouldShowSettingsOnLaunch: Bool {
        ProcessInfo.processInfo.arguments.contains("-inkmic-show-settings")
    }

    /// Host listed in Info.plist WKAppBoundDomains. The service worker
    /// (offline reading/downloads) only runs when navigations are limited
    /// to app-bound domains, so a custom server on another host cannot
    /// have offline support until it is added to that list in an update.
    static let appBoundHost = "inkstack-162-35-186-116.sslip.io"

    static var serverIsAppBound: Bool {
        serverURL.host?.lowercased() == appBoundHost
    }

    static var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }
}
