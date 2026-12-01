import AppKit

/// Ends text editing when the user clicks anywhere outside the field.
///
/// AppKit only moves focus to a view that accepts first responder, and almost
/// nothing in Contour does: the curve, the knobs and the backgrounds are
/// SwiftUI drawing. So a click beside a numeric field left it focused, still
/// outlined and still holding the uncommitted text. Resigning commits the value
/// the same way Return does.
@MainActor
enum FocusReleaser {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { event in
            releaseIfOutside(event)
            return event
        }
    }

    private static func releaseIfOutside(_ event: NSEvent) {
        guard let window = event.window,
              let editor = window.firstResponder as? NSTextView,
              editor.isFieldEditor,
              let field = editor.delegate as? NSView,
              let frameView = window.contentView?.superview
        else { return }
        let point = frameView.convert(event.locationInWindow, from: nil)
        guard let hit = frameView.hitTest(point) else { return }
        // A click in the field itself, or in another text view that will take
        // focus on its own, is left to AppKit.
        if hit.isDescendant(of: field) || hit is NSTextView || hit is NSTextField { return }
        window.makeFirstResponder(nil)
    }
}
