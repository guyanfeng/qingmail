import AppKit
import SwiftUI

enum Theme {
    private static let accentLight = nsColor(0x3B5F7A)
    private static let accentDark = nsColor(0x8FB6D1)
    private static let accentFillLight = nsColor(0x3B5F7A)
    private static let accentFillDark = nsColor(0x4F7A99)
    private static let paperLightColor = nsColor(0xFBFBF8)
    private static let paperDarkColor = nsColor(0x1C1D1E)
    private static let paperInkLightColor = nsColor(0x1D1D1F)
    private static let paperInkDarkColor = nsColor(0xE7E4DD)
    private static let paperMutedLightColor = nsColor(0x63625D)
    private static let paperMutedDarkColor = nsColor(0xA7A39A)
    private static let paperTertiaryLightColor = nsColor(0x8C8A83)
    private static let paperTertiaryDarkColor = nsColor(0x77746D)
    private static let paperHairlineLightColor = NSColor.black.withAlphaComponent(0.08)
    private static let paperHairlineDarkColor = NSColor.white.withAlphaComponent(0.08)
    private static let avatarInkLightColor = NSColor.white
    private static let avatarInkDarkColor = nsColor(0x17191B)

    static let accent = dynamic(accentLight, accentDark)
    static let accentFill = dynamic(accentFillLight, accentFillDark)
    static let onAccent = Color.white
    static let accentSoft = dynamic(
        accentLight.withAlphaComponent(0.12),
        accentDark.withAlphaComponent(0.12)
    )
    static let ink = Color(nsColor: .labelColor)
    static let muted = Color(nsColor: .secondaryLabelColor)
    static let tertiary = Color(nsColor: .tertiaryLabelColor)
    static let hairline = Color(nsColor: .separatorColor)
    static let pane = Color(nsColor: .windowBackgroundColor)
    static let card = Color(nsColor: .textBackgroundColor)
    static let cardBorder = Color(nsColor: .separatorColor)
    static let paper = dynamic(paperLightColor, paperDarkColor)
    static let paperInk = dynamic(paperInkLightColor, paperInkDarkColor)
    static let paperMuted = dynamic(paperMutedLightColor, paperMutedDarkColor)
    static let paperTertiary = dynamic(paperTertiaryLightColor, paperTertiaryDarkColor)
    static let paperHairline = dynamic(paperHairlineLightColor, paperHairlineDarkColor)
    static let paperBorder = dynamic(
        NSColor.black.withAlphaComponent(0.10),
        NSColor.white.withAlphaComponent(0.14)
    )
    static let warning = Color(nsColor: .systemOrange)
    static let warningSoft = dynamic(
        NSColor.systemOrange.withAlphaComponent(0.10),
        NSColor.systemOrange.withAlphaComponent(0.14)
    )
    static let warningBorder = dynamic(
        NSColor.systemOrange.withAlphaComponent(0.24),
        NSColor.systemOrange.withAlphaComponent(0.30)
    )
    static let destructive = Color(nsColor: .systemRed)
    static let destructiveSoft = dynamic(
        NSColor.systemRed.withAlphaComponent(0.12),
        NSColor.systemRed.withAlphaComponent(0.18)
    )
    static let inputFill = dynamic(
        NSColor.black.withAlphaComponent(0.05),
        NSColor.white.withAlphaComponent(0.08)
    )
    static let readOnlyFill = dynamic(
        NSColor.black.withAlphaComponent(0.035),
        NSColor.white.withAlphaComponent(0.055)
    )
    static let controlHover = dynamic(
        NSColor.black.withAlphaComponent(0.06),
        NSColor.white.withAlphaComponent(0.09)
    )
    static let list = Color(nsColor: .controlBackgroundColor)
    static let control = Color(nsColor: .controlBackgroundColor)
    static let rowHover = dynamic(
        NSColor.black.withAlphaComponent(0.05),
        NSColor.white.withAlphaComponent(0.06)
    )
    static let selectionFill = dynamic(nsColor(0xE8EDF0), nsColor(0x27343D))
    static let selectionIndicator = accent
    static let avatarInk = dynamic(avatarInkLightColor, avatarInkDarkColor)
    static let listInset: CGFloat = 14
    static let paneInset: CGFloat = 24

    private static let paletteLight = [
        nsColor(0x5A6C7A),
        nsColor(0x687C68),
        nsColor(0x806A55),
        nsColor(0x8A7436),
        nsColor(0x765F73),
        nsColor(0x4F7471),
    ]
    private static let paletteDark = [
        nsColor(0x8FA8BA),
        nsColor(0x9BB39B),
        nsColor(0xC0A78E),
        nsColor(0xC7AE6B),
        nsColor(0xBBA2B8),
        nsColor(0x8DB5B1),
    ]
    private static let palette = zip(paletteLight, paletteDark).map(dynamic)

    static func avatar(_ address: String) -> Color {
        paletteColor(for: address)
    }

    static func avatar(_ address: String, isLight: Bool) -> Color {
        paletteColor(for: address, isLight: isLight)
    }

    static func accountColor(for accountID: UUID) -> Color {
        paletteColor(for: accountID.uuidString)
    }

    static func accountColor(for accountID: UUID, isLight: Bool) -> Color {
        paletteColor(for: accountID.uuidString, isLight: isLight)
    }

    static func avatarInk(isLight: Bool) -> Color {
        Color(nsColor: isLight ? avatarInkLightColor : avatarInkDarkColor)
    }

    static func paper(isLight: Bool) -> Color {
        Color(nsColor: paperNSColor(isLight: isLight))
    }

    static func paperInk(isLight: Bool) -> Color {
        Color(nsColor: isLight ? paperInkLightColor : paperInkDarkColor)
    }

    static func paperMuted(isLight: Bool) -> Color {
        Color(nsColor: isLight ? paperMutedLightColor : paperMutedDarkColor)
    }

    static func paperTertiary(isLight: Bool) -> Color {
        Color(nsColor: isLight ? paperTertiaryLightColor : paperTertiaryDarkColor)
    }

    static func paperHairline(isLight: Bool) -> Color {
        Color(nsColor: isLight ? paperHairlineLightColor : paperHairlineDarkColor)
    }

    static func paperNSColor(isLight: Bool) -> NSColor {
        isLight ? paperLightColor : paperDarkColor
    }

    static func readingPaperNSColor(isLight: Bool) -> NSColor {
        paperNSColor(isLight: isLight)
    }

    static func dynamic(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: dynamicNSColor(light, dark))
    }

    static func dynamicNSColor(_ light: NSColor, _ dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? dark : light
        }
    }

    private static func paletteColor(for key: String) -> Color {
        palette[paletteIndex(for: key)]
    }

    private static func paletteColor(for key: String, isLight: Bool) -> Color {
        let colors = isLight ? paletteLight : paletteDark
        return Color(nsColor: colors[paletteIndex(for: key)])
    }

    private static func paletteIndex(for key: String) -> Int {
        var hash: UInt32 = 2_166_136_261
        for byte in key.lowercased().utf8 {
            hash ^= UInt32(byte)
            hash &*= 16_777_619
        }
        return Int(hash % UInt32(paletteLight.count))
    }

    private static func nsColor(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
    }
}

struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.backgroundColor = .windowBackgroundColor
            window.toolbarStyle = .unifiedCompact
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

struct HoverIconButton: View {
    let systemImage: String
    var size: CGFloat = 28
    var iconSize: CGFloat = 12.5
    var isDestructive: Bool = false
    var isDisabled: Bool = false
    var foreground: Color = Theme.muted
    var hoverForeground: Color = Theme.ink
    var helpText: String? = nil
    var accessibilityLabel: String? = nil
    let action: () -> Void

    @StateObject private var local = HoverIconButtonState()

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(resolvedForeground)
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(resolvedBackground)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.38 : 1)
        .onHover { hovering in
            local.isHovered = hovering
        }
        .animation(.easeOut(duration: 0.12), value: local.isHovered)
        .modifier(OptionalHelpModifier(text: helpText))
        .modifier(OptionalAccessibilityLabelModifier(text: accessibilityLabel))
    }

    private var resolvedForeground: Color {
        guard !isDisabled, local.isHovered else { return foreground }
        return isDestructive ? Theme.destructive : hoverForeground
    }

    private var resolvedBackground: Color {
        guard !isDisabled, local.isHovered else { return .clear }
        return isDestructive ? Theme.destructiveSoft : Theme.controlHover
    }
}

@MainActor
private final class HoverIconButtonState: ObservableObject {
    @Published var isHovered = false
}

private struct OptionalHelpModifier: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if let text, !text.isEmpty {
            content.help(text)
        } else {
            content
        }
    }
}

private struct OptionalAccessibilityLabelModifier: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if let text, !text.isEmpty {
            content.accessibilityLabel(text)
        } else {
            content
        }
    }
}
