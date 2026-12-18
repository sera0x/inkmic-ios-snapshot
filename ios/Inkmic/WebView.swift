import SafariServices
import SwiftUI
import UIKit
import WebKit

/// WKWebView wrapper for the live Inkmic web app, packaged as-is.
///
/// Shell behaviour implemented here:
/// - Persistent `WKWebsiteDataStore.default()` (login/library/offline data
///   survive relaunches; this code NEVER clears website data).
/// - Back/forward swipe gestures.
/// - Pull-to-refresh, disabled on reader routes (`/read/`, `/reader/`).
/// - External hosts and mailto:/tel:/sms: open outside the app (Safari).
/// - Downloads via WKDownload (the web CBZ export is a blob: URL +
///   `<a download>` click, which surfaces as `shouldPerformDownload`),
///   saved to Documents (Files-visible) and handed to the share sheet.
/// - Offline/error reporting to the model (full screen only when no page
///   has loaded yet; otherwise a transient banner).
/// - Page theme-color observation so chrome/status bar follow the web UI.
struct WebView: UIViewRepresentable {
    @ObservedObject var model: WebViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // Persistent store: cookies, localStorage, IndexedDB and cache all
        // persist across launches. Do not replace with .nonPersistent()
        // and never call removeData(...) — offline reading depends on it.
        configuration.websiteDataStore = .default()
        // App-Bound Domains (Info.plist WKAppBoundDomains): without this the
        // service worker never runs in WKWebView and offline reading /
        // downloaded chapters break silently. Only enabled when the
        // configured server is the app-bound host — limiting navigations
        // would otherwise block a custom server outright. External links
        // are intercepted below and opened in SFSafariViewController,
        // since off-domain navigations are blocked in this web view.
        configuration.limitsNavigationsToAppBoundDomains = AppConfig.serverIsAppBound
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.applicationNameForUserAgent = "Inkmic/1.0"

        // Downloaded pages served from the app container (offline reader).
        configuration.setURLSchemeHandler(DownloadSchemeHandler(),
                                          forURLScheme: DownloadManager.scheme)
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "inkmicTheme")
        contentController.add(context.coordinator, name: "inkmicDownloads")
        // Document-start: the native shell owns the splash (SplashView,
        // first frame). Tell the web layer before any page script runs
        // so its splash never replays after load; onboarding still runs.
        contentController.addUserScript(
            WKUserScript(source: Self.nativeSplashScript,
                         injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        if ProcessInfo.processInfo.arguments.contains("-inkmic-test-downloads") {
            contentController.addUserScript(
                WKUserScript(source: Self.testDownloadSeedScript,
                             injectionTime: .atDocumentStart, forMainFrameOnly: true)
            )
        }
        for script in Self.injectedScripts {
            contentController.addUserScript(
                WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
            )
        }
        configuration.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        // Seed from last reported theme (persisted) to avoid a flash.
        let seedBackground: UIColor = model.pageIsDark == true ? .black : .white
        webView.backgroundColor = seedBackground
        webView.scrollView.backgroundColor = seedBackground
        // Pinch zoom is intentionally left alone: the page viewport has no
        // zoom lock and reader zoom must keep working. Bounces stay at the
        // default too (pull-to-refresh needs them).
        // The web layout owns its insets (viewport-fit=cover is ensured by
        // the injected script); SwiftUI extends the view edge-to-edge.
        webView.scrollView.contentInsetAdjustmentBehavior = .never

        let refresh = UIRefreshControl()
        refresh.addTarget(context.coordinator,
                          action: #selector(Coordinator.handlePullToRefresh),
                          for: .valueChanged)
        webView.scrollView.refreshControl = refresh
        context.coordinator.refreshControl = refresh

        context.coordinator.attach(to: webView)
        model.webView = webView
        webView.load(URLRequest(url: AppConfig.startURL))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        // State flows through the model/coordinator; nothing to re-apply.
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        // WKUserContentController retains its script message handlers and
        // the web view retains its configuration: break that chain (and
        // the KVO observations) instead of leaking the coordinator.
        webView.configuration.userContentController
            .removeScriptMessageHandler(forName: "inkmicTheme")
        webView.configuration.userContentController
            .removeScriptMessageHandler(forName: "inkmicDownloads")
        DownloadManager.shared.onEvent = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        coordinator.invalidateObservations()
    }

    // MARK: - Injected scripts

    private static let nativeSplashScript = """
    window.__inkmicNativeSplash = true;
    try { sessionStorage.setItem('inkmic:splash:v1', '1'); } catch (e) {}
    """

    /// Simulator proof only (-inkmic-test-downloads): seed one queued
    /// native download record (real server icon pages) so the bridge,
    /// background session and Settings list run end to end.
    private static let testDownloadSeedScript = """
    (function() {
      try {
        var key = 'inkstack:downloads:v1';
        var saved = JSON.parse(localStorage.getItem(key) || '{}');
        var records = Array.isArray(saved.records) ? saved.records : [];
        if (!records.some(function(r) { return r.id === 'testdl|series|ch1'; })) {
          var pages = [];
          for (var i = 0; i < 6; i++) {
            pages.push(location.origin + '/icons/splash-1290x2796.png?testdl=' + i);
          }
          records.push({
            id: 'testdl|series|ch1', source: 'testdl', seriesId: 'series',
            title: 'Background Test', cover: '', sourceName: 'Test',
            chapterId: 'ch1', chapterTitle: 'Chapter 1', chapterNumber: 1,
            nsfw: false, status: 'queued', native: true, pages: pages,
            donePages: pages.map(function() { return false; }),
            pageBytes: pages.map(function() { return 0; }),
            bytes: 0, error: '', queuedAt: Date.now(), attemptedAt: 0,
            downloadedAt: 0, updatedAt: Date.now()
          });
          localStorage.setItem(key, JSON.stringify({ records: records }));
        }
        if (!location.hash) location.hash = '#/settings';
      } catch (e) {}
    })();
    """

    private static let injectedScripts: [String] = [
        // 1. Viewport: edge-to-edge + no user zoom (native-app feel).
        """
        (function() {
          var meta = document.querySelector('meta[name="viewport"]');
          if (!meta) {
            meta = document.createElement('meta');
            meta.name = 'viewport';
            document.head.appendChild(meta);
          }
          var content = meta.getAttribute('content') || 'width=device-width, initial-scale=1';
          if (content.indexOf('viewport-fit') === -1) content += ', viewport-fit=cover';
          // Deliberately no user-scalable/maximum-scale: pinch zoom in the
          // reader must not be fought by the shell.
          meta.setAttribute('content', content);
        })();
        """,
        // 2. Theme reporting: theme-color meta, body background, colour scheme.
        """
        (function() {
          var lastSent = '';
          function send() {
            try {
              var meta = document.querySelector('meta[name="theme-color"]');
              var bodyBg = document.body ? getComputedStyle(document.body).backgroundColor : '';
              var payload = {
                themeColor: meta ? (meta.getAttribute('content') || '') : '',
                backgroundColor: bodyBg || '',
                dark: window.matchMedia('(prefers-color-scheme: dark)').matches,
                mode: (function() {
                  try { return localStorage.getItem('inkstack:theme') || 'auto'; }
                  catch (e) { return 'auto'; }
                })()
              };
              // The MutationObserver below fires on any class/style change
              // in the SPA; only post when the theme actually changed, or
              // native gets a message (and a UserDefaults write) per mutation.
              var key = payload.themeColor + '|' + payload.backgroundColor + '|' + payload.dark + '|' + payload.mode;
              if (key === lastSent) return;
              lastSent = key;
              window.webkit.messageHandlers.inkmicTheme.postMessage(payload);
            } catch (e) {}
          }
          send();
          window.addEventListener('load', send);
          setTimeout(send, 300);
          setTimeout(send, 1200);
          try {
            new MutationObserver(send).observe(document.documentElement, {
              attributes: true, childList: true, subtree: true,
              attributeFilter: ['content', 'class', 'style', 'data-theme']
            });
            window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', send);
          } catch (e) {}
        })();
        """,
        // 3. Hide the web "Install the app" button: inside the IPA its
        //    Add-to-Home-Screen instructions are wrong/confusing. The web
        //    app only hides it for standalone PWAs, which a WKWebView is
        //    not. Identified in the web source as #install-app.
        """
        (function() {
          // Re-apply on DOM changes: a one-shot style at document-end was
          // not enough (footer button still visible in simulator shots).
          function hide() {
            var style = document.getElementById('inkmic-hide-install');
            if (!style) {
              style = document.createElement('style');
              style.id = 'inkmic-hide-install';
              style.textContent = '#install-app, #install-app-settings { display: none !important; }';
              (document.head || document.documentElement).appendChild(style);
            }
            document.querySelectorAll('#install-app, #install-app-settings')
              .forEach(function(el) { el.style.setProperty('display', 'none', 'important'); });
          }
          hide();
          new MutationObserver(hide).observe(document.documentElement,
            { childList: true, subtree: true });
        })();
        """
    ]

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate,
                             WKDownloadDelegate, WKScriptMessageHandler {
        private let model: WebViewModel
        weak var refreshControl: UIRefreshControl?
        private var observations: [NSKeyValueObservation] = []

        init(model: WebViewModel) {
            self.model = model
        }

        func attach(to webView: WKWebView) {
            DownloadManager.shared.onEvent = { [weak self] payload in
                guard let self, let webView = self.model.webView,
                      let data = try? JSONSerialization.data(withJSONObject: payload),
                      let json = String(data: data, encoding: .utf8) else { return }
                webView.evaluateJavaScript(
                    "window.__inkmicNativeDownloadEvent && " +
                    "window.__inkmicNativeDownloadEvent(\(json))",
                    completionHandler: nil)
            }
            // Capture the (Sendable) values synchronously; capturing the
            // WKWebView itself in the Task is a concurrency error under
            // Swift 6 checking and can read a newer value than the change.
            observations = [
                webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
                    let url = webView.url
                    Task { @MainActor in self?.urlChanged(url) }
                },
                webView.observe(\.isLoading, options: [.new]) { [weak self] webView, _ in
                    let loading = webView.isLoading
                    Task { @MainActor in self?.model.isLoading = loading }
                },
                webView.observe(\.canGoBack, options: [.new]) { [weak self] webView, _ in
                    let canGoBack = webView.canGoBack
                    Task { @MainActor in self?.model.canGoBack = canGoBack }
                },
                webView.observe(\.canGoForward, options: [.new]) { [weak self] webView, _ in
                    let canGoForward = webView.canGoForward
                    Task { @MainActor in self?.model.canGoForward = canGoForward }
                }
            ]
        }

        func invalidateObservations() {
            observations.forEach { $0.invalidate() }
            observations = []
        }

        private func urlChanged(_ url: URL?) {
            model.currentURL = url
            updatePullToRefresh(for: url)
        }

        /// Pull-to-refresh must not fight reader scrolling.
        private func updatePullToRefresh(for url: URL?) {
            let path = url?.path.lowercased() ?? ""
            let isReader = path.contains("/read/") || path.contains("/reader/")
            refreshControl?.isEnabled = !isReader
        }

        @objc func handlePullToRefresh() {
            model.webView?.reload()
            // SPA reloads do not always fire navigation delegate callbacks;
            // never leave the spinner stuck.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if self?.model.isLoading != true {
                    self?.refreshControl?.endRefreshing()
                }
            }
        }

        // MARK: Navigation policy

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            if navigationAction.shouldPerformDownload {
                decisionHandler(.download)
                return
            }

            let scheme = url.scheme?.lowercased() ?? ""
            if ["mailto", "tel", "sms", "facetime"].contains(scheme) {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }

            // In-page schemes the web app may legitimately use.
            if ["about", "blob", "data", "javascript"].contains(scheme) {
                decisionHandler(.allow)
                return
            }

            let serverHost = AppConfig.serverURL.host?.lowercased()
            let isSameHost = url.host?.lowercased() == serverHost
            if !isSameHost {
                // Different host in the main frame (or a new window):
                // SFSafariViewController (required with App-Bound Domains,
                // where off-domain navigation in this web view is blocked;
                // also keeps the app on Inkmic). A cross-host subframe
                // (embed/iframe) must NOT hijack the user into Safari —
                // cancel it silently; app-bound domains block it anyway.
                if navigationAction.targetFrame?.isMainFrame ?? true {
                    openExternal(url)
                }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if shouldDownload(navigationResponse) {
                decisionHandler(.download)
            } else {
                decisionHandler(.allow)
            }
        }

        private func shouldDownload(_ response: WKNavigationResponse) -> Bool {
            if !response.canShowMIMEType {
                return true
            }
            if let http = response.response as? HTTPURLResponse,
               let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
               disposition.lowercased().contains("attachment") {
                return true
            }
            let mime = (response.response.mimeType ?? "").lowercased()
            let downloadMIMEs: Set<String> = [
                "application/octet-stream",
                "application/zip",
                "application/x-cbz",
                "application/vnd.comicbook+zip",
                "application/epub+zip"
            ]
            if downloadMIMEs.contains(mime) {
                return true
            }
            let ext = response.response.url?.pathExtension.lowercased() ?? ""
            return ["cbz", "cbr", "epub"].contains(ext)
        }

        // MARK: Load lifecycle / errors

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            model.hasLoadedPage = true
            model.showOffline = false
            model.currentURL = webView.url
            updatePullToRefresh(for: webView.url)
            refreshControl?.endRefreshing()
        }

        func webView(_ webView: WKWebView,
                     didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            handleLoadFailure(error)
        }

        func webView(_ webView: WKWebView,
                     didFail navigation: WKNavigation!,
                     withError error: Error) {
            handleLoadFailure(error)
        }

        private func handleLoadFailure(_ error: Error) {
            refreshControl?.endRefreshing()
            let nsError = error as NSError
            // Cancelled loads (redirects, superseded navigations) are noise.
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            // WebKitErrorDomain 102 (frame load interrupted) fires when a
            // navigation becomes a download or is policy-cancelled (e.g.
            // external link handed to Safari) — not a load failure, and
            // must not flash the offline screen/banner after a CBZ export.
            if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
                return
            }
            if model.hasLoadedPage {
                // A page is already on screen (possibly from cache/offline
                // storage) — don't replace readable content with an error.
                model.showBanner("Couldn’t load that page. Check your connection and try again.")
            } else {
                model.offlineMessage = Self.friendlyMessage(for: nsError)
                model.showOffline = true
            }
        }

        private static func friendlyMessage(for error: NSError) -> String {
            guard error.domain == NSURLErrorDomain else {
                return "Couldn’t load Inkmic."
            }
            switch error.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
                return "You’re offline. Inkmic needs a connection the first time it loads."
            case NSURLErrorTimedOut:
                return "The server took too long to respond."
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed:
                return "Couldn’t reach the Inkmic server."
            default:
                return "Couldn’t load Inkmic."
            }
        }

        // MARK: Downloads (WKDownload)

        func webView(_ webView: WKWebView,
                     navigationAction: WKNavigationAction,
                     didBecome download: WKDownload) {
            download.delegate = self
        }

        func webView(_ webView: WKWebView,
                     navigationResponse: WKNavigationResponse,
                     didBecome download: WKDownload) {
            download.delegate = self
        }

        func download(_ download: WKDownload,
                      decideDestinationUsing response: URLResponse,
                      suggestedFilename: String,
                      completionHandler: @escaping (URL?) -> Void) {
            // Documents + UIFileSharingEnabled/LSSupportsOpeningDocumentsInPlace
            // in Info.plist, so exported CBZs are visible in the Files app
            // as well as offered via the share sheet on finish.
            let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // suggestedFilename is server/page-controlled: strip any path
            // components so it cannot escape Documents.
            let rawName = (suggestedFilename as NSString).lastPathComponent
            let safeName = rawName.isEmpty || rawName == "." || rawName == ".."
                ? "download" : rawName
            var destination = directory.appendingPathComponent(safeName)
            if FileManager.default.fileExists(atPath: destination.path) {
                let base = destination.deletingPathExtension().lastPathComponent
                let ext = destination.pathExtension
                let unique = ext.isEmpty ? "\(base)-\(UUID().uuidString.prefix(8))"
                                         : "\(base)-\(UUID().uuidString.prefix(8)).\(ext)"
                destination = directory.appendingPathComponent(unique)
            }
            pendingDownloadURLs[ObjectIdentifier(download)] = destination
            completionHandler(destination)
        }

        func downloadDidFinish(_ download: WKDownload) {
            // The destination was chosen above; recover it from the response
            // is not possible, so track via the file the delegate wrote.
            // WKDownload has no destination property — see note in README:
            // we stash it in `pendingDownloadURLs` when deciding destination.
            if let url = pendingDownloadURLs.removeValue(forKey: ObjectIdentifier(download)) {
                model.share(items: [url])
            } else {
                model.showBanner("Download finished.")
            }
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            pendingDownloadURLs.removeValue(forKey: ObjectIdentifier(download))
            model.showBanner("Download failed. Check your connection and try again.")
        }

        /// Keyed by download identity: a single slot would share the wrong
        /// file if two exports overlap.
        private var pendingDownloadURLs: [ObjectIdentifier: URL] = [:]

        // MARK: Script messages (theme)

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            switch message.name {
            case "inkmicTheme":
                handleTheme(body)
            case "inkmicDownloads":
                DownloadManager.shared.handle(
                    action: body["action"] as? String ?? "",
                    id: body["id"] as? String ?? "",
                    urls: body["urls"] as? [String] ?? [])
            default:
                break
            }
        }

        private func handleTheme(_ body: [String: Any]) {
            let themeColor = body["themeColor"] as? String ?? ""
            let background = body["backgroundColor"] as? String ?? ""
            let prefersDark = body["dark"] as? Bool ?? false
        let mode = body["mode"] as? String ?? "auto"
            // Prefer an explicit theme-color; fall back to the body colour.
            guard let color = Self.parseCSSColor(themeColor) ?? Self.parseCSSColor(background) else {
                model.applyTheme(background: prefersDark ? .black : .white, isDark: prefersDark, mode: mode)
                return
            }
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
            model.applyTheme(background: color, isDark: luminance < 0.5, mode: mode)
            model.webView?.backgroundColor = color
            model.webView?.scrollView.backgroundColor = color
        }

        /// Parses #rgb, #rrggbb, #rrggbbaa and rgb()/rgba() CSS colours.
        /// Fully transparent colours return nil so the fallback can apply.
        static func parseCSSColor(_ string: String) -> UIColor? {
            let value = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if value.isEmpty || value == "transparent" { return nil }

            if value.hasPrefix("#") {
                let hex = String(value.dropFirst())
                guard let number = UInt64(hex, radix: 16) else { return nil }
                switch hex.count {
                case 3:
                    return UIColor(red: CGFloat((number >> 8) & 0xF) / 15,
                                   green: CGFloat((number >> 4) & 0xF) / 15,
                                   blue: CGFloat(number & 0xF) / 15, alpha: 1)
                case 6:
                    return UIColor(red: CGFloat((number >> 16) & 0xFF) / 255,
                                   green: CGFloat((number >> 8) & 0xFF) / 255,
                                   blue: CGFloat(number & 0xFF) / 255, alpha: 1)
                case 8:
                    let alpha = CGFloat(number & 0xFF) / 255
                    guard alpha > 0.05 else { return nil }
                    return UIColor(red: CGFloat((number >> 24) & 0xFF) / 255,
                                   green: CGFloat((number >> 16) & 0xFF) / 255,
                                   blue: CGFloat((number >> 8) & 0xFF) / 255, alpha: 1)
                default:
                    return nil
                }
            }

            if value.hasPrefix("rgb") {
                let numbers = value
                    .components(separatedBy: CharacterSet(charactersIn: "(),/ "))
                    .compactMap { Double($0) }
                guard numbers.count >= 3 else { return nil }
                if numbers.count >= 4 && numbers[3] <= 0.05 { return nil }
                return UIColor(red: CGFloat(numbers[0]) / 255,
                               green: CGFloat(numbers[1]) / 255,
                               blue: CGFloat(numbers[2]) / 255, alpha: 1)
            }
            return nil
        }

        // MARK: WKUIDelegate (target=_blank, JS dialogs)

        func webView(_ webView: WKWebView,
                     createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard let url = navigationAction.request.url else { return nil }
            let scheme = url.scheme?.lowercased() ?? ""
            if ["mailto", "tel", "sms", "facetime"].contains(scheme) {
                UIApplication.shared.open(url)
            } else if (scheme == "http" || scheme == "https")
                        && url.host?.lowercased() != AppConfig.serverURL.host?.lowercased() {
                // target=_blank to another host (all web external links):
                // WKWebView would otherwise ignore it / App-Bound Domains
                // would block it.
                openExternal(url)
            } else {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func webView(_ webView: WKWebView,
                     runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping () -> Void) {
            // WebKit requires the handler to be called exactly once; if
            // there is no presenter, call it immediately instead of hanging.
            if !presentAlert(title: nil, message: message, actions: [
                UIAlertAction(title: "OK", style: .default) { _ in completionHandler() }
            ]) {
                completionHandler()
            }
        }

        func webView(_ webView: WKWebView,
                     runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping (Bool) -> Void) {
            if !presentAlert(title: nil, message: message, actions: [
                UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) },
                UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) }
            ]) {
                completionHandler(false)
            }
        }

        func webView(_ webView: WKWebView,
                     runJavaScriptTextInputPanelWithPrompt prompt: String,
                     defaultText: String?,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping (String?) -> Void) {
            let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
            alert.addTextField { $0.text = defaultText }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
                completionHandler(alert.textFields?.first?.text)
            })
            if !present(alert) {
                completionHandler(nil)
            }
        }

        /// Opens an external http(s) link in SFSafariViewController so the
        /// user can read the source site and dismiss back into Inkmic.
        private func openExternal(_ url: URL) {
            guard url.scheme?.lowercased() == "http" || url.scheme?.lowercased() == "https" else {
                UIApplication.shared.open(url)
                return
            }
            let safari = SFSafariViewController(url: url)
            safari.preferredBarTintColor = model.pageIsDark == true ? .black : .white
            safari.preferredControlTintColor = model.pageIsDark == true ? .white : .black
            present(safari)
        }

        @discardableResult
        private func presentAlert(title: String?, message: String, actions: [UIAlertAction]) -> Bool {
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            actions.forEach(alert.addAction)
            return present(alert)
        }

        /// Returns false when there is no window to present from, so JS
        /// panel callers can still invoke their completion handler.
        @discardableResult
        private func present(_ controller: UIViewController) -> Bool {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
                    ?? scenes.flatMap(\.windows).first,
                  var top = window.rootViewController else {
                return false
            }
            while let presented = top.presentedViewController {
                top = presented
            }
            top.present(controller, animated: true)
            return true
        }
    }
}
