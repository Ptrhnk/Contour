import AppKit
import SwiftUI

/// Rounds the menu-bar panel like a macOS window: 16 pt, continuous.
///
/// The system rounds this borderless window by a small circular radius. Its
/// frame view already clips to its bounds, so giving that view's layer a larger
/// continuous radius is enough; the shadow is then recomputed to follow it.
/// Applied on the next turn of the main loop, because the window is still
/// being set up when the view first moves into it. Same technique as
/// claude-vitals' popover.
struct PanelCorners: NSViewRepresentable {
    static let radius: CGFloat = 16

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let frameView = nsView.window?.contentView?.superview else { return }
            frameView.wantsLayer = true
            guard let layer = frameView.layer, layer.cornerRadius != Self.radius else { return }
            layer.cornerRadius = Self.radius
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
            nsView.window?.invalidateShadow()
        }
    }
}

extension View {
    func panelCorners() -> some View {
        background(PanelCorners().frame(width: 0, height: 0))
    }
}
