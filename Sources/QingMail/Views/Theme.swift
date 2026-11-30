import AppKit
import SwiftUI

enum Theme {
    static let accent = Color.accentColor
    static let accentSoft = Color.accentColor.opacity(0.12)
    static let ink = Color(nsColor: .labelColor)
    static let muted = Color(nsColor: .secondaryLabelColor)
    static let tertiary = Color(nsColor: .tertiaryLabelColor)
    static let hairline = Color(nsColor: .separatorColor)
    static let pane = Color(nsColor: .windowBackgroundColor)
    static let card = Color(nsColor: .textBackgroundColor)
    static let cardBorder = Color(nsColor: .separatorColor)
    static let paper = Color.white
    static let paperInk = Color(red: 0.11, green: 0.11, blue: 0.12)
    static let paperMuted = Color(red: 0.42, green: 0.42, blue: 0.45)
    static let paperTertiary = Color(red: 0.60, green: 0.60, blue: 0.63)
    static let paperHairline = Color.black.opacity(0.08)
    static let paperBorder = Color(red: 0.80, green: 0.827, blue: 0.863)
    static let list = Color(nsColor: .controlBackgroundColor)
    static let control = Color(nsColor: .controlBackgroundColor)
    static let paneInset: CGFloat = 20

    static func avatar(_ address: String) -> Color {
        Color(nsColor: .tertiaryLabelColor)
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
