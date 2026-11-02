import AppKit
import SwiftUI

// Design tokens. Palette follows the ui-ux-pro-max "Minimalism & Swiss" system for a
// productivity tool (teal brand), tuned so every text pair meets WCAG AA (4.5:1) in
// both light and dark mode. Components use these names, never raw colors.

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        }
    }
}

enum Theme {
    /// Brand fill (switches, selected segments, focus). White text on it is 5.5:1.
    static let accent = Color(nsColor: .dynamic(light: 0x0F766E, dark: 0x0F766E))
    /// Brand-colored text and links (light 5.5:1 on white, dark 10.6:1 on card).
    static let accentText = Color(nsColor: .dynamic(light: 0x0F766E, dark: 0x5EEAD4))
    /// Record action. White text on it is 4.8:1.
    static let record = Color(nsColor: .dynamic(light: 0xDC2626, dark: 0xDC2626))
    static let recordPressed = Color(nsColor: .dynamic(light: 0xB91C1C, dark: 0xB91C1C))
    /// Paused state (always paired with a "Paused" label, never color alone).
    static let paused = Color(nsColor: .dynamic(light: 0xB45309, dark: 0xF59E0B))
    /// Neutral filled action (Stop). White text ≥ 10:1.
    static let neutralAction = Color(nsColor: .dynamic(light: 0x27272A, dark: 0x3F3F46))
    static let neutralActionPressed = Color(nsColor: .dynamic(light: 0x18181B, dark: 0x52525B))
    static let success = Color(nsColor: .dynamic(light: 0x15803D, dark: 0x4ADE80))
    static let warning = Color(nsColor: .dynamic(light: 0xB45309, dark: 0xFBBF24))
    static let danger = Color(nsColor: .dynamic(light: 0xB91C1C, dark: 0xF87171))

    static let textPrimary = Color(nsColor: .labelColor)
    /// Secondary text: zinc-600 / zinc-400 → ≥ 6.1:1 on cards and surfaces in both modes.
    static let textSecondary = Color(nsColor: .dynamic(light: 0x52525B, dark: 0xA1A1AA))

    static let surface = Color(nsColor: .dynamic(light: 0xF4F4F5, dark: 0x18181B))
    static let card = Color(nsColor: .dynamic(light: 0xFFFFFF, dark: 0x232326))
    static let cardHover = Color(nsColor: .dynamic(light: 0xF4F4F5, dark: 0x2E2E32))
    static let border = Color(nsColor: .dynamic(light: 0xD4D4D8, dark: 0x3F3F46))
    static let selectedFill = Color(nsColor: .dynamic(light: 0xF0FDFA, dark: 0x0F2E2B))

    // Floating overlays (HUD, bubble controls, countdown) are always dark, like a
    // video player's controls, so they read the same over any wallpaper.
    static let overlay = Color(nsColor: NSColor(hex: 0x0B0B0D, alpha: 0.94))
    static let overlayStroke = Color.white.opacity(0.14)
    static let overlayText = Color.white
    static let overlaySecondary = Color.white.opacity(0.75)
    static let overlayHover = Color.white.opacity(0.14)
    static let overlayPressed = Color.white.opacity(0.24)
}

enum Space {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
}

enum Radius {
    static let sm: CGFloat = 6
    static let md: CGFloat = 10
    static let lg: CGFloat = 14
}

/// Type scale (macOS body is 13 pt). 11 pt is reserved for keycaps and badges.
enum TypeScale {
    static let badge = Font.system(size: 11, weight: .semibold)
    static let footnote = Font.system(size: 12)
    static let body = Font.system(size: 13)
    static let label = Font.system(size: 13, weight: .medium)
    static let headline = Font.system(size: 13, weight: .semibold)
    static let title = Font.system(size: 15, weight: .semibold)
    static let display = Font.system(size: 17, weight: .bold)
    static let timer = Font.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit()
}

enum Motion {
    /// Hover / press feedback.
    static let quick = Animation.easeOut(duration: 0.15)
    /// State changes (expand, select).
    static let standard = Animation.spring(response: 0.3, dampingFraction: 0.86)

    static func animation(_ base: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : base
    }
}

// MARK: - Button styles

/// The one primary action on a screen.
struct PrimaryButtonStyle: ButtonStyle {
    var fill: Color = Theme.record
    var pressedFill: Color = Theme.recordPressed
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .background(RoundedRectangle(cornerRadius: Radius.md).fill(configuration.isPressed ? pressedFill : fill))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .opacity(isEnabled ? 1 : 0.55)
            .animation(Motion.animation(Motion.quick, reduceMotion: reduceMotion), value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: Radius.md))
    }
}

/// Icon-only button with a visible hover/press state and a ≥ 28 pt hit area.
struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 28
    var onOverlay = false
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? 1 : 0.4)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: Radius.sm).fill(background(configuration.isPressed)))
            .contentShape(RoundedRectangle(cornerRadius: Radius.sm))
            .onHover { hovering = $0 }
            .animation(Motion.quick, value: hovering)
    }

    private func background(_ pressed: Bool) -> Color {
        if onOverlay { return pressed ? Theme.overlayPressed : (hovering ? Theme.overlayHover : .clear) }
        return pressed ? Theme.border : (hovering ? Theme.cardHover : .clear)
    }
}

/// Keyboard shortcut shown as a keycap.
struct Keycap: View {
    let text: String
    var onDark = true

    var body: some View {
        Text(text)
            .font(TypeScale.badge)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(onDark ? Color.black.opacity(0.22) : Theme.cardHover))
            .accessibilityHidden(true)
    }
}

/// Brand-tinted switch (AppKit switches ignore `.tint`). VoiceOver and keyboard users get
/// the native toggle through `accessibilityRepresentation`.
struct BrandSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.labelsVisibility) private var labelsVisibility

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Space.sm) {
            if labelsVisibility != .hidden {
                configuration.label
                Spacer(minLength: 0)
            }
            Button {
                withAnimation(Motion.animation(Motion.quick, reduceMotion: reduceMotion)) { configuration.isOn.toggle() }
            } label: {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(configuration.isOn ? Theme.accent : Theme.border)
                    Circle()
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                        .padding(2)
                }
                .frame(width: 34, height: 20)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}
