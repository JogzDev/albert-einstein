import SwiftUI

/// The V1 identity, aligned with the designers' Metal project (JP, 13/11): light on black, luminous greens.
/// The names are left over from the botanical plate ("paper" is now the black ground, "ink" the light that draws);
/// rename them when the designers' frontend lands in December.
enum BotanicalStyle {
    static let paper = Color.black
    static let ink = Color(hex: 0xE4FFE8)
    /// The bright head of a growing thread.
    static let wetInk = Color(hex: 0xF4FFF5)
    static let graphite = Color.white.opacity(0.62)
    static let paperShade = Color(hex: 0x0E1A10)
    /// Primary action, as in the designers' buttons (black text on it).
    static let accent = Color(hex: 0x8FE070)
    /// Halo around light: threads, nodes, selected things.
    static let glow = Color(hex: 0xBFFFC4)
    static let sheet = Color(hex: 0x070D08)
    static let polaroidPaper = Color(hex: 0xFAF9F6)
    static let polaroidCaption = Color(hex: 0x302D28)
    /// Person threads: the luminous tones of the designers' forest (leaves, flowers, wings), all readable on black.
    static let palette: [Color] = [
        Color(hex: 0xB8FF9A),
        Color(hex: 0x4CC9C0),
        Color(hex: 0xF2B134),
        Color(hex: 0xC9B6FF),
        Color(hex: 0x8FE070),
        Color(hex: 0xF4A6C1),
        Color(hex: 0x9DB8FF),
        Color(hex: 0xFFF2A8),
    ]
}

/// Type: SF Rounded bold for titles, plain SF for the rest. No serif.
extension Font {
    static func title(_ style: Font.TextStyle = .title) -> Font { .system(style, design: .rounded).weight(.bold) }
}

/// The designers' primary button: black text on an accent capsule; it shrinks a little when pressed.
struct AccentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Label(configuration: configuration) }

    private struct Label: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.black.opacity(0.85))
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .frame(minHeight: 44)
                .background(BotanicalStyle.accent, in: Capsule())
                .opacity(isEnabled ? 1 : 0.4)
                .scaleEffect(configuration.isPressed ? 0.94 : 1)
                .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
        }
    }
}

/// The designers' secondary controls: white symbol or text on a glass capsule (a circle when it holds one symbol).
struct GlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 12)
            .frame(minWidth: 40, minHeight: 40)
            .background(.ultraThinMaterial, in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

extension View {
    /// The designers' panel: glass with a hairline edge.
    func glassPanel(cornerRadius: CGFloat = 28) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return padding(16)
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
    }
}

extension GraphicsContext {
    /// Light, not ink: a blurred halo under a bright core, the designers' bloom in Canvas.
    /// One blur layer per call: batch every segment of one color into one path before calling.
    func strokeGlowing(_ path: Path, with color: Color, lineWidth: CGFloat, glow: CGFloat = 1) {
        let round = { (width: CGFloat) in StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }
        if glow > 0 {
            drawLayer { halo in
                halo.addFilter(.blur(radius: max(lineWidth * 2.5, 3) * glow))
                halo.stroke(path, with: .color(color.opacity(0.55)), style: round(lineWidth * 2.4))
            }
        }
        stroke(path, with: .color(color), style: round(lineWidth))
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, opacity: opacity
        )
    }
}

/// FNV-1a is stable across launches, devices, and Swift's randomized hashing.
nonisolated enum BotanicalSeed {
    static func hash(_ text: String) -> UInt64 {
        text.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }

    static func unit(_ seed: UInt64, _ salt: UInt64) -> CGFloat {
        var value = seed &+ salt &* 0x9E3779B97F4A7C15
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        value ^= value >> 31
        return CGFloat(value & 0xFFFF) / 65_535
    }
}

/// The ground: black with the faint green center of the designers' network screen.
struct BotanicalPaper: View {
    var body: some View {
        RadialGradient(
            colors: [BotanicalStyle.paperShade, BotanicalStyle.paper],
            center: .center, startRadius: 0, endRadius: 520
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
