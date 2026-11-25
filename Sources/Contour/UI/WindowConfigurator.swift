import AppKit
import SwiftUI

/// Reaches the hosting `NSWindow` to raise it and optionally keep it above
/// other applications.
///
/// Contour is `LSUIElement`, so it has no Dock icon and does not appear in
/// ⌘-Tab: nothing else can bring this window back once it falls behind another
/// app. Rather than keeping it permanently above everything, the menu bar icon
/// raises it on demand — which is what this makes possible.
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ConfiguringView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class ConfiguringView: NSView {

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        apply()
        raise()
    }

    func apply() {
        guard let window else { return }
        window.level = .normal
        // Follow to whichever Space is in front rather than dragging the user back.
        window.collectionBehavior.insert(.moveToActiveSpace)

        // Dark grey-navy behind the whole window, title bar included. The
        // appearance is forced dark with it: in light mode the system's black
        // text and controls would be unreadable on this colour.
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Self.background
        window.titlebarAppearsTransparent = true
    }

    private static let background = NSColor(srgbRed: 0.106, green: 0.129, blue: 0.180, alpha: 1)

    /// `openWindow` alone does not bring an LSUIElement app forward.
    func raise() {
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }
}
