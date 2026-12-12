import SwiftUI
import ImageIO

private struct SystemColorSchemeKey: EnvironmentKey {
    static let defaultValue: ColorScheme = .light
}

extension EnvironmentValues {
    /// The real light/dark setting, for sheets opened from the always-dark Home.
    var systemColorScheme: ColorScheme {
        get { self[SystemColorSchemeKey.self] }
        set { self[SystemColorSchemeKey.self] = newValue }
    }
}

/// Home's landscape photo, darkened so text and cards stay readable.
/// 195 KB HEIC, decoded once off the main thread and downsampled to the screen.
struct HomeBackground: View {
    @State private var image: CGImage? = Self.cached

    @MainActor private static var cached: CGImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(red: 0.05, green: 0.07, blue: 0.08)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .transition(.opacity)
                }
                // Darker at the bottom, where the chat and cards are.
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.42), location: 0),
                    .init(color: .black.opacity(0.58), location: 0.35),
                    .init(color: .black.opacity(0.80), location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .task {
            guard image == nil, let url = Self.url else { return }
            let loaded = await Task.detached(priority: .utility) { Self.decode(url) }.value
            Self.cached = loaded
            withAnimation(.easeOut(duration: 0.4)) { image = loaded }
        }
    }

    /// The resource can sit in the main bundle or in SwiftPM's resource bundle.
    private static var url: URL? {
        let name = "HomeBackground", ext = "heic"
        if let url = Bundle.main.url(forResource: name, withExtension: ext) { return url }
        for bundleURL in Bundle.main.urls(forResourcesWithExtension: "bundle", subdirectory: nil) ?? [] {
            if let url = Bundle(url: bundleURL)?.url(forResource: name, withExtension: ext) { return url }
        }
        return Bundle.allBundles.lazy.compactMap { $0.url(forResource: name, withExtension: ext) }.first
    }

    nonisolated private static func decode(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 2000,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
