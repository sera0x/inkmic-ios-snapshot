# Inkmic iOS shell

Native SwiftUI + WKWebView shell packaging the live Inkmic web app as-is
(no redesign): `https://inkstack-162-35-186-116.sslip.io/`

- Display name **Inkmic**, bundle id **app.inkmic.reader**, iOS **16+**
  (THEMIS pattern: `app.themis.player`).
- Persistent `WKWebsiteDataStore.default()` — login/library/offline data
  survive relaunches; the shell never clears website data (there is
  deliberately no "clear data" button anywhere).

## Generate / build

```sh
brew install xcodegen
xcodegen generate        # creates Inkmic.xcodeproj from project.yml
open Inkmic.xcodeproj
```

Raw sources are all in `Inkmic/` + `InkmicUITests/` if the coordinator
prefers to wire them into an existing project instead. Signing is not
baked in (`CODE_SIGN_STYLE: Automatic`, no team) — the integrating lane
owns the unsigned/sideload flow.

## How it works

- **App-Bound Domains (critical):** `WKAppBoundDomains` in Info.plist lists
  the exact host `inkstack-162-35-186-116.sslip.io` and the web view sets
  `limitsNavigationsToAppBoundDomains = true` when the configured server is
  that host. Without this the service worker never runs in WKWebView and
  offline reading / downloaded chapters break silently. Consequences:
  external links are intercepted and opened in `SFSafariViewController`
  (off-domain navigation inside the web view is blocked), and a custom
  server on another host works online-only until that host is added to
  `WKAppBoundDomains` in an app update (the in-app settings say so).
  Changing hostname also orphans per-origin library/downloads — decide the
  final domain before users accumulate state.
- **Server URL:** Info.plist `InkmicServerURL`, overridable via the iOS
  Settings bundle or the in-app settings (gear button, bottom-right, hidden
  in the reader); both write the `inkmic.serverURL` preference.
- **Navigation:** back/forward swipe gestures; SPA pushState history works
  with `goBack()`. Pull-to-refresh reloads, disabled on `/read/` and
  `/reader/` routes so it never fights reader scrolling.
- **External links:** different host (incl. `target="_blank"`) →
  `SFSafariViewController`; `mailto:`/`tel:`/`sms:`/`facetime:` → system.
- **Downloads / CBZ:** the web export is a `blob:` URL + `<a download>`
  click, which surfaces as `shouldPerformDownload` → `.download` with a
  `WKDownloadDelegate` (iOS 14.5+). Files save to **Documents**
  (`UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace`, so they
  show in Files) and the share sheet is presented on finish. Attachment /
  non-displayable MIME responses download the same way.
- **JS dialogs:** `WKUIDelegate` implements alert/confirm/prompt panels
  (the web app uses `window.alert/confirm` in 9 places; confirm returns the
  real Bool, which partial-CBZ and delete flows depend on).
- **Theme:** injected MutationObserver watches the `theme-color` meta
  (rewritten `#000000`/`#ffffff` by the web app) and posts to native;
  status bar, shell background and Safari VC tint follow, and the last
  theme is persisted (`inkmic.lastThemeDark`) to seed cold start.
- **Install button:** injected CSS hides `#install-app` (its
  Add-to-Home-Screen instructions are wrong inside the IPA).
- **Viewport/zoom:** web view is full-bleed (`viewport-fit=cover` +
  safe-area envs are real). Pinch zoom is left completely alone — no
  `user-scalable=no`, no zoom-scale locks — so reader zoom works.
- **Offline:** B/W error screen with Retry only when no page has loaded
  yet; failures after a page is on screen show a transient banner instead
  of replacing readable content.
- **Launch screen:** system background (white light / black dark),
  "Inkmic" wordmark + `LaunchLogo` image (light/dark variants merged
  from the asset lane into `Inkmic/Assets.xcassets`, with the full
  AppIcon set; `AccentColor` black/white retained).

## UI tests

`InkmicUITests` (7 tests): launch/home, search, series, reader, native
settings, library, settings-button sheet. They drive the real site through
the web view (`waitForExistence` on web view/web text, tapping web links),
deep-link routes via the shell's `-inkmic-start-path` launch argument, and
attach an `XCTAttachment` screenshot per screen. They need network access
to the server; if it is unreachable they assert the offline screen instead,
so an outage is distinguishable from a broken shell.

```sh
xcodebuild test -scheme Inkmic -destination 'platform=iOS Simulator,name=iPhone 15'
```
