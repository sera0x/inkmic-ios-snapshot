import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: WebViewModel
    @State private var splashVisible = true

    var body: some View {
        ZStack {
            // Follows the web page's theme-color once reported.
            model.pageBackground
                .ignoresSafeArea()

            // Respect the top safe area: the web header does not pad for
            // the status bar, so full-bleed put "Inkmic" under the clock
            // (seen in simulator screenshots, run 49783220399). Bottom
            // stays edge-to-edge so the web tab bar sits at the edge.
            WebView(model: model)
                .ignoresSafeArea(.container, edges: .bottom)
                .accessibilityIdentifier("inkmic.webview")

            // No progress bar anywhere (Excel, 2026-12-16): loading is
            // covered by the drop splash, then the page itself.

            if model.showOffline {
                OfflineView(message: model.offlineMessage) {
                    model.reload()
                }
            }

            if let banner = model.bannerMessage {
                VStack {
                    Spacer()
                    Text(banner)
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.85))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal, 24)
                        .padding(.bottom, 96)
                }
                .transition(.opacity)
            }

            // No floating gear (Excel, 2026-12-16): settings lives in
            // the web tab pill only. Shell settings sheet remains
            // reachable via launch arg / iOS Settings bundle.

            // Native splash: runs on the first frame, before/independent
            // of the web load, then removes itself (~0.95s). The web
            // splash is suppressed in-shell (WebView document-start
            // script) so it never replays after the page arrives.
            if splashVisible {
                SplashView(isDark: model.pageIsDark) { splashVisible = false }
                    .zIndex(10)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.bannerMessage)
        // Explicit Light/Black locks the scheme; System (auto) leaves
        // it nil so the phone's dark mode reaches the web view.
        .preferredColorScheme(model.preferredScheme)
        .sheet(isPresented: $model.showSettings) {
            SettingsView()
                .environmentObject(model)
        }
    }
}
