import SwiftUI

/// Orange → pink "AI" palette.
enum AIGlow {
    static let colors: [Color] = [
        Color(red: 1.00, green: 0.55, blue: 0.20), // orange
        Color(red: 1.00, green: 0.38, blue: 0.45), // coral
        Color(red: 0.98, green: 0.30, blue: 0.62), // pink
        Color(red: 1.00, green: 0.72, blue: 0.35), // peach
        Color(red: 1.00, green: 0.55, blue: 0.20), // back to orange (seamless loop)
    ]
    static let linear = LinearGradient(colors: [colors[0], colors[2]], startPoint: .leading, endPoint: .trailing)
    static let diagonal = LinearGradient(colors: [colors[0], colors[2], colors[3]], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// A slowly rotating orange-pink gradient border with a soft glow, like AI SaaS cards.
/// Performance: the glow is static (blur is expensive), only the thin border animates,
/// and it's rendered with Metal (drawingGroup). Animation stops when off-screen.
struct AIGlowBorder: ViewModifier {
    var cornerRadius: CGFloat = 18
    var lineWidth: CGFloat = 1.6
    @State private var rotation: Double = 0
    @State private var visible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous) }

    func body(content: Content) -> some View {
        content
            .background(
                shape.fill(LinearGradient(colors: [AIGlow.colors[0].opacity(0.07), AIGlow.colors[2].opacity(0.07)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
            )
            .background(.background, in: shape)
            .overlay(
                spinningGradient
                    .mask(shape.strokeBorder(lineWidth: lineWidth))
                    .drawingGroup()
            )
            .background(
                // Static glow: blurred once, not every frame.
                shape.fill(AIGlow.diagonal)
                    .blur(radius: 14)
                    .opacity(0.28)
                    .allowsHitTesting(false)
            )
            .onAppear {
                visible = true
                guard !reduceMotion else { return }
                rotation = 0
                withAnimation(.linear(duration: 6).repeatForever(autoreverses: false)) { rotation = 360 }
            }
            .onDisappear {
                visible = false
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { rotation = 0 }
            }
    }

    private var spinningGradient: some View {
        GeometryReader { geo in
            let side = hypot(geo.size.width, geo.size.height)
            AngularGradient(colors: AIGlow.colors, center: .center)
                .frame(width: side, height: side)
                .rotationEffect(.degrees(visible ? rotation : 0))
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .allowsHitTesting(false)
    }
}

extension View {
    func aiGlowBorder(cornerRadius: CGFloat = 18) -> some View {
        modifier(AIGlowBorder(cornerRadius: cornerRadius))
    }
}

/// Just the spinning AI border (no fill) — for showing "AI is working" on top of a control.
struct AIGlowStroke: View {
    var cornerRadius: CGFloat = 18
    var lineWidth: CGFloat = 2
    @State private var rotation: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        GeometryReader { geo in
            let side = hypot(geo.size.width, geo.size.height)
            AngularGradient(colors: AIGlow.colors, center: .center)
                .frame(width: side, height: side)
                .rotationEffect(.degrees(rotation))
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .mask(shape.strokeBorder(lineWidth: lineWidth))
        .background(shape.stroke(AIGlow.diagonal, lineWidth: 6).blur(radius: 8).opacity(0.45))
        .drawingGroup()
        .allowsHitTesting(false)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 2.5).repeatForever(autoreverses: false)) { rotation = 360 }
        }
    }
}
