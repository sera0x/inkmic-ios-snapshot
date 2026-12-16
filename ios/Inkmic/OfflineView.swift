import SwiftUI

/// Black-and-white offline/error screen, shown only when no page content
/// has loaded yet (so it never replaces a readable cached page).
struct OfflineView: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                Text("Inkmic")
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(.white)
                Image(systemName: "wifi.slash")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.white.opacity(0.7))
                Text(message)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
                Button(action: onRetry) {
                    Text("Try Again")
                        .font(.headline)
                        .foregroundStyle(.black)
                        .padding(.horizontal, 32)
                        .padding(.vertical, 12)
                        .background(Color.white)
                        .clipShape(Capsule())
                }
                .accessibilityIdentifier("inkmic.retryButton")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inkmic.offlineView")
    }
}
