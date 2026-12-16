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

            // Minimal shell chrome: one small settings button, hidden in the
            // reader so it never covers a page. Everything else is the web UI.
            if !model.isReaderRoute && !model.showOffline {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            model.showSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(model.pageIsDark == true ? .white : .black)
                                .frame(width: 36, height: 36)
                                .background(
                                    (model.pageIsDark == true ? Color.black : Color.white)
                                        .opacity(0.55)
                                )
                                .clipShape(Circle())
                        }
                        .accessibilityIdentifier("inkmic.settingsButton")
                        .accessibilityLabel("Inkmic settings")
                        .padding(.trailing, 14)
                        .padding(.bottom, 84) // above the web tab bar, not on Search
                    }
                }
            }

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
        // Status bar follows the web theme once the page reports one.
        .preferredColorScheme(model.pageIsDark.map { $0 ? ColorScheme.dark : ColorScheme.light })
        .sheet(isPresented: $model.showSettings) {
            SettingsView()
                .environmentObject(model)
        }
    }
}
