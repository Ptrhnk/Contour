import AppKit
import SwiftUI

/// The dark grey-navy behind both the popover and the EQ window.
enum WindowBackground {
    static let color = NSColor(srgbRed: 0.106, green: 0.129, blue: 0.180, alpha: 1)
}

extension View {
    /// Fills the view with the shared background and forces its window dark.
    ///
    /// Dark is forced along with the colour because in light mode the system's
    /// black text and controls would be unreadable on it. A SwiftUI
    /// `colorScheme` alone is not enough: segmented pickers, sliders and menus
    /// are AppKit controls and follow the window's `NSAppearance` instead.
    func contourWindowBackground() -> some View {
        background {
            Color(nsColor: WindowBackground.color)
                .ignoresSafeArea()
                .background(DarkAppearance().frame(width: 0, height: 0))
        }
    }
}

private struct DarkAppearance: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { AppearanceView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class AppearanceView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.appearance = NSAppearance(named: .darkAqua)
    }
}
