import SwiftUI
import ImageIO

// MARK: - Content

/// One onboarding page. Character art is picked up automatically from Resources:
/// drop `Onboarding1.png` … `Onboarding5.png` (or .heic / .jpg) into the Resources folder.
/// Until then a glowing 🎩 orb stands in.
struct OnboardingPage: Identifiable {
    let id: Int
    let image: String
    let emoji: String
    let title: String
    let subtitle: String
    let palette: OnboardingPalette

    static func all(name: String) -> [OnboardingPage] {
        [
            OnboardingPage(id: 0, image: "Onboarding1", emoji: "🎩",
                           title: LF("Hi, I'm %@", name),
                           subtitle: L("Your email sidekick. I read the inbox, so you don't have to."),
                           palette: .init(a: [1.00, 0.55, 0.20], b: [0.98, 0.30, 0.62], c: [1.00, 0.72, 0.35])),
            OnboardingPage(id: 1, image: "Onboarding2", emoji: "📬",
                           title: L("Only what matters"),
                           subtitle: L("I sort every email and tell you what needs you today. Everything else can wait."),
                           palette: .init(a: [0.55, 0.35, 1.00], b: [0.30, 0.35, 0.95], c: [0.90, 0.40, 0.85])),
            OnboardingPage(id: 2, image: "Onboarding3", emoji: "✍️",
                           title: L("Replies that sound like you"),
                           subtitle: L("Say what you mean in a few words. I'll write it the way you would."),
                           palette: .init(a: [1.00, 0.38, 0.45], b: [0.85, 0.30, 0.75], c: [1.00, 0.60, 0.30])),
            OnboardingPage(id: 3, image: "Onboarding4", emoji: "🗓️",
                           title: L("Your day, planned"),
                           subtitle: L("Meetings and promises in one calm calendar, so nothing slips."),
                           palette: .init(a: [0.20, 0.75, 0.80], b: [0.25, 0.45, 1.00], c: [0.40, 0.90, 0.70])),
            OnboardingPage(id: 4, image: "Onboarding5", emoji: "🔒",
                           title: L("Your mail stays yours"),
                           subtitle: L("Your password lives in this device's Keychain and goes only to your Exchange server."),
                           palette: .init(a: [1.00, 0.75, 0.30], b: [1.00, 0.50, 0.25], c: [0.95, 0.45, 0.55])),
        ]
    }
}

struct OnboardingPalette {
    var a: SIMD3<Double>
    var b: SIMD3<Double>
    var c: SIMD3<Double>

    func mixed(with o: OnboardingPalette, _ t: Double) -> OnboardingPalette {
        .init(a: a + (o.a - a) * t, b: b + (o.b - b) * t, c: c + (o.c - c) * t)
    }
}

// MARK: - Onboarding

/// Shown once, on first launch, before login.
struct OnboardingView: View {
    @Environment(MailStore.self) private var store
    var onFinish: () -> Void

    @State private var page: Int? = 0
    /// Fractional page index that follows the finger, drives the background and dots.
    @State private var progress: CGFloat = 0

    private var pages: [OnboardingPage] { OnboardingPage.all(name: store.memory.assistantName) }
    private var current: Int { page ?? 0 }
    private var isLast: Bool { current == pages.count - 1 }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(pages) { p in
                        OnboardingPageView(page: p)
                            .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $page)
            .onScrollGeometryChange(for: CGFloat.self) { g in
                g.containerSize.width > 0 ? g.contentOffset.x / g.containerSize.width : 0
            } action: { _, new in
                progress = new
            }
            controls
        }
        .foregroundStyle(.white)
        .background { OnboardingBackground(progress: progress, palettes: pages.map(\.palette)) }
        .preferredColorScheme(.dark)
        .sensoryFeedback(.selection, trigger: page)
    }

    private var topBar: some View {
        HStack {
            Spacer()
            Button(L("Skip"), action: onFinish)
                .font(.body.weight(.medium))
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 16)
                .frame(height: 44)
                .opacity(isLast ? 0 : 1)
                .disabled(isLast)
        }
        .padding(.horizontal, 8)
        .animation(.easeInOut(duration: 0.25), value: isLast)
    }

    private var controls: some View {
        VStack(spacing: 24) {
            PageDots(count: pages.count, progress: progress)

            Button(action: next) {
                ZStack {
                    Text(L("Continue")).opacity(isLast ? 0 : 1)
                    Text(L("Get started")).opacity(isLast ? 1 : 0)
                }
                .font(.body.weight(.semibold))
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 17)
                .background(.white, in: Capsule())
                .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
            }
            .buttonStyle(PressableStyle())
            .animation(.easeInOut(duration: 0.25), value: isLast)
        }
        .frame(maxWidth: 460)
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private func next() {
        if isLast {
            onFinish()
        } else {
            withAnimation(.smooth(duration: 0.45)) { page = current + 1 }
        }
    }
}

// MARK: - Page

private struct OnboardingPageView: View {
    let page: OnboardingPage

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 8)

            CharacterArt(name: page.image, emoji: page.emoji)
                .frame(maxWidth: 360, maxHeight: 380)
                .scrollTransition(axis: .horizontal) { c, phase in
                    c.offset(x: phase.value * -70)
                        .scaleEffect(1 - abs(phase.value) * 0.18)
                        .opacity(1 - abs(phase.value) * 0.7)
                }

            Spacer(minLength: 28)

            VStack(spacing: 14) {
                Text(page.title)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8)
                Text(page.subtitle)
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.78))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 440)
            .scrollTransition(axis: .horizontal) { c, phase in
                c.offset(x: phase.value * 140)
                    .opacity(1 - abs(phase.value) * 1.2)
            }

            Spacer(minLength: 20)
        }
        .padding(.horizontal, 32)
    }
}

/// The character image, gently floating. Falls back to a glowing glass orb with an emoji.
private struct CharacterArt: View {
    let name: String
    let emoji: String

    @State private var image: CGImage?
    @State private var floating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 16)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                placeholder
            }
        }
        .offset(y: floating ? -8 : 8)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 3).repeatForever(autoreverses: true)) { floating = true }
        }
        .task {
            if image == nil, let loaded = await OnboardingArt.load(name) {
                withAnimation(.easeOut(duration: 0.3)) { image = loaded }
            }
        }
    }

    private var placeholder: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height) * 0.78
            ZStack {
                Circle()
                    .fill(.white.opacity(0.22))
                    .blur(radius: 40)
                    .frame(width: side * 1.1, height: side * 1.1)
                Circle()
                    .fill(.ultraThinMaterial)
                    .overlay(Circle().strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.05)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1.2))
                    .frame(width: side, height: side)
                    .shadow(color: .black.opacity(0.25), radius: 30, y: 18)
                Text(emoji)
                    .font(.system(size: side * 0.42))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Loads onboarding art from the app's resources, decoded off the main thread and cached.
enum OnboardingArt {
    @MainActor private static var cache: [String: CGImage] = [:]

    @MainActor static func load(_ name: String) async -> CGImage? {
        if let cached = cache[name] { return cached }
        guard let url = url(name) else { return nil }
        let image = await Task.detached(priority: .userInitiated) { decode(url) }.value
        cache[name] = image
        return image
    }

    private static func url(_ name: String) -> URL? {
        let exts = ["png", "heic", "jpg", "jpeg"]
        let bundles = [Bundle.main]
            + (Bundle.main.urls(forResourcesWithExtension: "bundle", subdirectory: nil) ?? []).compactMap(Bundle.init(url:))
            + Bundle.allBundles
        for bundle in bundles {
            for ext in exts {
                if let url = bundle.url(forResource: name, withExtension: ext) { return url }
            }
        }
        return nil
    }

    private static func decode(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1400,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

// MARK: - Pieces

/// Dots that stretch into a pill as you swipe toward them.
private struct PageDots: View {
    let count: Int
    let progress: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<count, id: \.self) { i in
                let active = max(0, 1 - abs(progress - CGFloat(i)))
                Capsule()
                    .fill(.white.opacity(0.35 + 0.65 * active))
                    .frame(width: 8 + 18 * active, height: 8)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

/// A slowly drifting mesh gradient. Its colors follow the swipe from page to page.
private struct OnboardingBackground: View {
    let progress: CGFloat
    let palettes: [OnboardingPalette]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let base = SIMD3<Double>(0.04, 0.04, 0.07)
    private static let start = Date()

    private var palette: OnboardingPalette {
        guard !palettes.isEmpty else { return .init(a: Self.base, b: Self.base, c: Self.base) }
        let p = min(max(Double(progress), 0), Double(palettes.count - 1))
        let i = Int(p.rounded(.down))
        let j = min(i + 1, palettes.count - 1)
        return palettes[i].mixed(with: palettes[j], p - Double(i))
    }

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { ctx in
            let t = reduceMotion ? 0 : ctx.date.timeIntervalSince(Self.start)
            MeshGradient(width: 3, height: 3, points: points(t), colors: colors)
        }
        .overlay {
            // Extra depth behind the text and button.
            LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    private var colors: [Color] {
        let p = palette, base = Self.base
        func mix(_ c: SIMD3<Double>, _ t: Double) -> Color {
            let v = base + (c - base) * t
            return Color(red: v.x, green: v.y, blue: v.z)
        }
        return [
            mix(p.b, 0.55), mix(p.a, 0.85), mix(p.c, 0.50),
            mix(p.a, 0.65), mix(p.c, 0.75), mix(p.b, 0.65),
            mix(p.b, 0.10), mix(p.a, 0.22), mix(p.c, 0.10),
        ]
    }

    private func points(_ t: Double) -> [SIMD2<Float>] {
        func s(_ speed: Double, _ amp: Double, _ phase: Double) -> Float { Float(sin(t * speed + phase) * amp) }
        func pt(_ x: Float, _ y: Float) -> SIMD2<Float> { SIMD2<Float>(x, y) }
        let swipe = Float(sin(Double(progress) * .pi) * 0.06)
        let topX = 0.5 + s(0.35, 0.12, 0)
        let leftY = 0.45 + s(0.4, 0.08, 1)
        let midX = 0.5 + s(0.3, 0.14, 2) + swipe
        let midY = 0.45 + s(0.45, 0.1, 3)
        let rightY = 0.5 + s(0.33, 0.08, 4)
        let bottomX = 0.5 + s(0.28, 0.12, 5)
        return [
            pt(0, 0), pt(topX, 0), pt(1, 0),
            pt(0, leftY), pt(midX, midY), pt(1, rightY),
            pt(0, 1), pt(bottomX, 1), pt(1, 1),
        ]
    }
}
