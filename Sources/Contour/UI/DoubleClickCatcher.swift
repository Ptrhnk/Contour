import AppKit
import SwiftUI

/// Adds a double-click action to a control that already handles single clicks,
/// such as a slider.
///
/// A SwiftUI tap gesture never sees the clicks, because `NSSlider` takes the
/// mouse in its own tracking loop. This overlay is invisible to everything but
/// the second click of a double click, so the first click still reaches the
/// slider and moves it, and the second one runs the action. That is the reset
/// convention in every DAW: the value lands on its default either way.
struct DoubleClickCatcher: NSViewRepresentable {
    var action: () -> Void

    func makeNSView(context: Context) -> NSView {
        CatcherView(action: action)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? CatcherView else { return }
        view.action = action
        // `.disabled` does not reach an AppKit view by itself.
        view.isEnabled = context.environment.isEnabled
    }
}

private final class CatcherView: NSView {
    var action: () -> Void
    var isEnabled = true

    init(action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isEnabled,
              let event = NSApp.currentEvent,
              event.type == .leftMouseDown,
              event.clickCount == 2
        else { return nil }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        action()
    }
}

extension View {
    /// Double-click to run `action`, leaving single clicks to the view beneath.
    func onDoubleClick(perform action: @escaping () -> Void) -> some View {
        overlay(DoubleClickCatcher(action: action))
    }
}
