import SwiftUI

/// Native splash: the approved drop animation, running on the very
/// first app frame instead of after the web page loads.
///
/// Spec (Excel-approved, same numbers as the web splash in
/// features-splash.js): real logo drop 110pt wide, starts 12pt above
/// its resting place, falls, squashes, flings 14 droplet copies of
/// itself ~312pt across with a splat pool + ripple ring, settles,
/// fades. ~0.95s total. No text, no progress bar.
///
/// The LaunchScreen shows the same drop at its resting place
/// (110x161pt, dead-centre), so launch -> splash is continuous.
/// The web splash is suppressed in-shell (see WebView's
/// document-start script) so it never replays after load.
struct SplashView: View {
    /// Last known web theme; nil on first ever launch (fall back to
    /// the system appearance, which is also what LaunchScreen used).
    let isDark: Bool?
    let onDone: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    @State private var finished = false

    private var dark: Bool { isDark ?? (colorScheme == .dark) }

    // Same droplet field as features-splash.js.
    private static let dropletX: [CGFloat] = [-142, -118, -96, -74, -52, -32, -14, 14, 32, 52, 74, 96, 118, 142]
    private static let dropletY: [CGFloat] = [-34, -72, -48, -96, -60, -110, -78, -78, -110, -60, -96, -48, -72, -34]
    private static let dropletW: [CGFloat] = [16, 24, 14, 28, 18, 32, 20, 20, 32, 18, 28, 14, 24, 16]
    private static let dropW: CGFloat = 110
    private static let dropH: CGFloat = 161 // 110 * 413/282 (real logo crop)

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSince(start)
            ZStack {
                (dark ? Color.black : Color.white).ignoresSafeArea()
                stage(t: t)
            }
            .opacity(overlayOpacity(t: t))
            .onChange(of: t) { _, newT in
                if newT >= totalDuration { finish() }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { finish() } // tap skips, like the web splash
        .accessibilityHidden(true)
        .accessibilityIdentifier("inkmic.splash")
        .onAppear {
            start = Date()
            // Hard cap: never hold the app hostage (web cap is 1.6s).
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { finish() }
        }
    }

    private var totalDuration: Double { reduceMotion ? 0.45 : 0.95 }

    private func finish() {
        guard !finished else { return }
        finished = true
        onDone()
    }

    private func overlayOpacity(t: Double) -> Double {
        if reduceMotion { return t < 0.3 ? 1 : max(0, 1 - (t - 0.3) / 0.15) }
        return t < 0.8 ? 1 : max(0, 1 - (t - 0.8) / 0.15)
    }

    @ViewBuilder
    private func stage(t: Double) -> some View {
        ZStack {
            if !reduceMotion {
                splat(t: t, delay: 0.18, maxScaleX: 2.9, peak: 0.9)
                splat(t: t, delay: 0.24, maxScaleX: 2.3, peak: 0.55)
                ring(t: t)
                ForEach(0..<Self.dropletX.count, id: \.self) { i in
                    droplet(i, t: t)
                }
            }
            drop(t: t)
        }
        .frame(width: Self.dropW, height: Self.dropH)
    }

    private func drop(t: Double) -> some View {
        let y: CGFloat
        var scaleX: CGFloat = 1
        var scaleY: CGFloat = 1
        if reduceMotion {
            y = 0
        } else if t < 0.18 {
            // Fall the last 12pt into the resting place (opaque from
            // frame one: the launch image already showed the drop).
            y = -12 * (1 - easeOut(t / 0.18))
        } else {
            y = 0
            if t < 0.27 {
                let p = easeOut((t - 0.18) / 0.09)
                scaleX = 1 + 0.22 * p
                scaleY = 1 - 0.22 * p
            } else if t < 0.67 {
                // Elastic settle back to rest (GSAP elastic.out approx).
                let dt = t - 0.27
                let decay = exp(-6 * dt) * cos(2 * .pi * 2.2 * dt)
                scaleX = 1 + 0.22 * decay
                scaleY = 1 - 0.22 * decay
            }
        }
        return Image("LaunchLogo")
            .resizable()
            .frame(width: Self.dropW, height: Self.dropH)
            .scaleEffect(x: scaleX, y: scaleY, anchor: UnitPoint(x: 0.5, y: 0.92))
            .offset(y: y)
    }

    private func droplet(_ i: Int, t: Double) -> some View {
        let local = t - 0.18 - Double(i) * 0.008
        let w = Self.dropletW[i]
        let h = w * Self.dropH / Self.dropW
        var x: CGFloat = 0
        var y: CGFloat = 0
        var opacity: Double = 0
        if local >= 0 {
            if local < 0.05 {
                opacity = local / 0.05
            } else if local < 0.31 {
                opacity = 1
                let p = easeOutPow3((local - 0.05) / 0.26)
                x = Self.dropletX[i] * p
                y = Self.dropletY[i] * p
            } else if local < 0.53 {
                let p = (local - 0.31) / 0.22
                opacity = 1 - p * p
                x = Self.dropletX[i]
                y = Self.dropletY[i] + 52 * CGFloat(p * p)
            }
        }
        // Droplets launch from the drop's base (web: bottom: 2px).
        let baseY = Self.dropH / 2 - 2 - h / 2
        return Image("LaunchLogo")
            .resizable()
            .frame(width: w, height: h)
            .rotationEffect(.degrees(Double(Self.dropletX[i]) * 0.35 * min(1, max(0, local / 0.31))))
            .offset(x: x, y: baseY + y)
            .opacity(opacity)
    }

    private func splat(t: Double, delay: Double, maxScaleX: CGFloat, peak: Double) -> some View {
        let local = t - delay
        var scaleX: CGFloat = 0.35
        var opacity: Double = 0
        if local >= 0 {
            let grow = easeOutPow3(min(1, local / 0.3))
            scaleX = 0.35 + (maxScaleX - 0.35) * grow
            opacity = peak * (local < 0.3 ? grow : max(0, 1 - (local - 0.3) / 0.28))
        }
        return Image("LaunchLogo")
            .resizable()
            .frame(width: Self.dropW, height: Self.dropH)
            .scaleEffect(x: scaleX, y: 0.16, anchor: .bottom)
            .offset(y: 8)
            .opacity(opacity)
    }

    private func ring(t: Double) -> some View {
        let local = t - 0.18
        var scaleX: CGFloat = 0.35
        var scaleY: CGFloat = 0.35
        var opacity: Double = 0
        if local >= 0 && local < 0.46 {
            let p = easeOutPow3(local / 0.46)
            scaleX = 0.35 + (2.9 - 0.35) * p
            scaleY = 0.35 + (1.7 - 0.35) * p
            opacity = 0.55 * (1 - local / 0.46)
        }
        return Ellipse()
            .stroke(dark ? Color.white : Color.black, lineWidth: 3)
            .frame(width: Self.dropW, height: 36)
            .scaleEffect(x: scaleX, y: scaleY)
            .offset(y: Self.dropH / 2 - 4)
            .opacity(opacity)
    }

    private func easeOut(_ p: Double) -> CGFloat {
        let c = min(1, max(0, p))
        return CGFloat(1 - pow(1 - c, 3))
    }

    private func easeOutPow3(_ p: Double) -> CGFloat {
        let c = min(1, max(0, p))
        return CGFloat(1 - pow(1 - c, 4))
    }
}
