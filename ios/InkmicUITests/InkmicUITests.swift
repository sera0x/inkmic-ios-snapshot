import XCTest

/// UI tests for the Inkmic shell.
///
/// The web UI is packaged as-is, so these tests drive the real live site
/// through the WKWebView: they wait for the web view / web text to exist,
/// navigate by tapping web links where possible, and attach a screenshot
/// of every screen. Deep-link routes are opened with the shell's
/// `-inkmic-start-path` launch argument so each screen is reachable
/// deterministically even if the web nav changes.
///
/// Note: these need network access to the Inkmic server. If the server is
/// unreachable the shell shows its offline screen; tests then assert that
/// screen (with its Retry button) instead of web content, so a network
/// outage is distinguishable from a broken shell in the attachments.
final class InkmicUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    override func tearDownWithError() throws {
        app = nil
    }

    // MARK: - Helpers

    @discardableResult
    private func launch(startPath: String? = nil, showSettings: Bool = false) -> XCUIApplication {
        if let startPath {
            app.launchArguments += ["-inkmic-start-path", startPath]
        }
        if showSettings {
            app.launchArguments += ["-inkmic-show-settings"]
        }
        app.launch()
        return app
    }

    private var webView: XCUIElement {
        app.webViews.firstMatch
    }

    private var offlineRetry: XCUIElement {
        app.buttons["inkmic.retryButton"]
    }

    /// True only when the SPA has rendered real content — a list of links
    /// or several text elements. The web view element itself exists from
    /// the first frame (blank/spinner included), so existence alone must
    /// never count as "loaded".
    private var hasRealWebContent: Bool {
        webView.exists && !offlineRetry.exists
            && (app.links.count >= 3 || app.staticTexts.count >= 5)
    }

    /// Waits until either real web content or the offline screen is on
    /// screen. Returns true if web content loaded. Generous by default:
    /// first load is network + service-worker registration.
    @discardableResult
    private func waitForContent(timeout: TimeInterval = 45) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        _ = webView.waitForExistence(timeout: timeout)
        while Date() < deadline {
            if offlineRetry.exists { return false }
            // First-launch onboarding sheet covers every screen; Skip it
            // so screenshots show the real page (build 3 run: overlay on
            // 10/12 shots while tests passed behind it).
            if app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS[c] %@", "Are you an otaku"))
                .firstMatch.exists,
               let skip = webElement(containing: ["Skip"]) {
                skip.tap()
                Thread.sleep(forTimeInterval: 1)
                continue
            }
            if hasRealWebContent { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return hasRealWebContent
    }

    /// Polls for a tappable web element containing any of `texts`.
    private func waitForWebElement(containing texts: [String],
                                   timeout: TimeInterval = 20) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let element = webElement(containing: texts) { return element }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return webElement(containing: texts)
    }

    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Polls until any element label contains `text` (case-insensitive).
    @discardableResult
    private func waitForText(_ text: String, timeout: TimeInterval = 60) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        let predicate = NSPredicate(format: "label CONTAINS[c] %@", text)
        while Date() < deadline {
            // descendants(.any): theme options expose as radio/other
            // elements, not staticText/button (run 49788026681).
            if app.descendants(matching: .any).matching(predicate).firstMatch.exists {
                return true
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    private func settle(_ seconds: TimeInterval = 2) {
        Thread.sleep(forTimeInterval: seconds)
    }

    /// Finds a tappable web element whose label contains any of `texts`.
    private func webElement(containing texts: [String]) -> XCUIElement? {
        for text in texts {
            let predicate = NSPredicate(format: "label CONTAINS[c] %@", text)
            for query in [app.links, app.buttons, app.staticTexts, app.descendants(matching: .any)] {
                let element = query.matching(predicate).firstMatch
                if element.exists && element.isHittable {
                    return element
                }
            }
        }
        return nil
    }

    private func assertShellAlive(_ context: String) {
        XCTAssertTrue(
            webView.exists || offlineRetry.exists,
            "\(context): neither the web view nor the offline screen is visible"
        )
    }

    // MARK: - Tests

    func testLaunchHome() throws {
        launch()
        let loaded = waitForContent(timeout: 60)
        // Accessibility tree can report content before first paint
        // (run 49783220399: 01-home was blank white). Require the real
        // heading, then settle so the screenshot shows rendered pixels.
        let heading = waitForText("What are you reading", timeout: 60)
        settle(3)
        attachScreenshot(named: "01-home")
        assertShellAlive("home")
        XCTAssertTrue(loaded && heading, "home: heading never rendered")
        XCTAssertFalse(offlineRetry.exists, "home: offline screen shown despite load")
        // Covers live below the fold: scroll until the Manga shelf shows.
        for _ in 0..<4 { app.swipeUp(); settle(1) }
        settle(2)
        attachScreenshot(named: "01-home-covers")
        XCTAssertTrue(hasRealWebContent, "home covers: no real content after scroll")
    }

    func testSearch() throws {
        launch(startPath: "/search")
        let loaded = waitForContent()
        attachScreenshot(named: "02-search")
        assertShellAlive("search")
        if loaded {
            let searchField = app.textFields.firstMatch.exists
                ? app.textFields.firstMatch
                : app.searchFields.firstMatch
            XCTAssertTrue(searchField.waitForExistence(timeout: 15),
                          "search: no search field rendered")
            if searchField.isHittable {
                searchField.tap()
                searchField.typeText("one piece\n")
                // Results are a network round-trip: wait generously
                // (well over 6s) for a matching result or a result list,
                // and only then screenshot — never the spinner/typing state.
                // 88 sources take a while: wait until the "Searching"
                // state is gone AND a One Piece result is on screen.
                var resultsShown = false
                let deadline = Date().addingTimeInterval(120)
                while Date() < deadline {
                    let searching = app.staticTexts
                        .matching(NSPredicate(format: "label CONTAINS[c] %@", "Searching 88"))
                        .firstMatch.exists
                    if !searching && waitForText("One Piece", timeout: 2) {
                        resultsShown = true
                        break
                    }
                    Thread.sleep(forTimeInterval: 1)
                }
                settle(2)
                attachScreenshot(named: "02-search-results")
                XCTAssertTrue(resultsShown,
                              "search: results never rendered (links=\(app.links.count), texts=\(app.staticTexts.count))")
            }
            // Still in the shell after interacting with search.
            XCTAssertTrue(webView.exists, "search: left the web view")
        }
    }

    func testSeries() throws {
        // Deterministic deep link: tapping "first link" on home landed on
        // Browse in run 49783220399, never a series page.
        launch(startPath: "/series/mangadex/32d76d19-8a05-4db0-9fc2-e0b0648fe9d0")
        let loaded = waitForContent(timeout: 60)
        let title = waitForText("Na Honjaman Level-Up", timeout: 60)
        settle(3)
        attachScreenshot(named: "03-series")
        assertShellAlive("series")
        XCTAssertTrue(loaded && title, "series: title never rendered")
        for _ in 0..<3 { app.swipeUp(); settle(1) }
        let chapters = waitForText("Chapter", timeout: 30)
        settle(2)
        attachScreenshot(named: "03-series-chapters")
        XCTAssertTrue(chapters, "series: chapter list never rendered")
    }

    func testReader() throws {
        launch(startPath: "/read/mangadex/b05d81f7-ea38-4b36-8ad5-802169d61b38?from=32d76d19-8a05-4db0-9fc2-e0b0648fe9d0")
        let loaded = waitForContent(timeout: 60)
        // Page images load over the network after the shell renders.
        settle(8)
        attachScreenshot(named: "04-reader")
        assertShellAlive("reader")
        XCTAssertTrue(loaded, "reader: page never rendered real content")
        XCTAssertFalse(offlineRetry.exists, "reader: offline screen shown")
        // Shell hides its settings gear in the reader.
        XCTAssertFalse(app.buttons["inkmic.settingsButton"].exists,
                       "reader: floating shell gear must not exist")
        app.swipeUp()
        settle(3)
        attachScreenshot(named: "04-reader-scrolled")
    }

    func testSettings() throws {
        launch(showSettings: true)
        let title = app.navigationBars["Inkmic Settings"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15), "settings: sheet did not appear")
        let serverField = app.textFields["inkmic.serverURLField"]
        XCTAssertTrue(serverField.waitForExistence(timeout: 5), "settings: server URL field missing")
        XCTAssertTrue(
            (serverField.value as? String)?.contains("sslip.io") == true
                || (serverField.value as? String)?.hasPrefix("http") == true,
            "settings: server URL field should show the configured server"
        )
        attachScreenshot(named: "05-settings")
        app.buttons["inkmic.settingsDoneButton"].tap()
        _ = waitForContent(timeout: 30)
        attachScreenshot(named: "05-settings-dismissed")
        assertShellAlive("settings dismissed")
    }

    func testLibrary() throws {
        launch(startPath: "/library")
        let loaded = waitForContent()
        attachScreenshot(named: "06-library")
        assertShellAlive("library")
        if loaded {
            XCTAssertTrue(hasRealWebContent,
                          "library: no real web content rendered (links=\(app.links.count), texts=\(app.staticTexts.count))")
            XCTAssertFalse(offlineRetry.exists, "library: offline screen shown despite load")
        }
    }

    func testNoFloatingGearOnHome() throws {
        launch()
        _ = waitForContent()
        settle(2)
        XCTAssertFalse(app.buttons["inkmic.settingsButton"].exists,
                       "home: floating shell gear must not exist (settings is in the web tab pill)")
        attachScreenshot(named: "07-home-no-gear")
    }

    func testWebSettingsTheme() throws {
        launch(startPath: "/settings")
        _ = waitForContent(timeout: 60)
        let light = waitForText("Light mode", timeout: 60)
        settle(2)
        attachScreenshot(named: "08-web-settings-light")
        XCTAssertTrue(light, "web settings: Light mode option missing")
        if let black = waitForWebElement(containing: ["Black mode"], timeout: 15) {
            black.tap()
            settle(3)
            attachScreenshot(named: "08-web-settings-black")
            // Restore light so later runs start from the default theme.
            if let lightBtn = waitForWebElement(containing: ["Light mode"], timeout: 15) {
                lightBtn.tap()
                settle(2)
            }
        } else {
            XCTFail("web settings: Black mode option not tappable")
        }
    }

    /// Build 6: native background downloads. Launch arg seeds one queued
    /// native record; the web queue hands its pages to the shell's
    /// background URLSession and Settings must show it downloading/done.
    func testBackgroundDownload() throws {
        app.launchArguments += ["-inkmic-test-downloads"]
        launch(startPath: "/downloads")
        _ = waitForContent(timeout: 60)
        let seeded = waitForText("Background Test", timeout: 60)
        attachScreenshot(named: "09-bg-download-queued")
        XCTAssertTrue(seeded, "bg download: seeded record never showed in Settings")
        // 6 small pages from the live server: should finish, but accept
        // an in-progress state on a slow runner — either proves the
        // native session is driving progress into the web list.
        var progressed = false
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            if waitForText("Downloaded", timeout: 5) { progressed = true; break }
            if waitForText("Downloading", timeout: 5) { progressed = true; break }
            app.swipeUp()
            settle(1)
        }
        settle(2)
        attachScreenshot(named: "09-bg-download-progress")
        XCTAssertTrue(progressed, "bg download: no downloading/downloaded state in Settings")
        XCTAssertFalse(app.buttons["inkmic.settingsButton"].exists,
                       "bg download: floating shell gear must not exist")
    }
}
