import AppKit

/// Ends text editing when the user clicks anywhere outside the field, and
/// refuses the focus AppKit hands out by itself.
///
/// When a window becomes key, AppKit puts the first text field in it into edit
/// mode: on launch the EQ window opened with Freq focused. Nothing in Contour
/// should start out editing, so that automatic focus is dropped. Only fields
/// with no placeholder — the numeric entries — are touched; the AutoEq search
/// and the preset name focus themselves on purpose and carry placeholders.
///
/// AppKit only moves focus to a view that accepts first responder, and almost
/// nothing in Contour does: the curve, the knobs and the backgrounds are
/// SwiftUI drawing. So a click beside a numeric field left it focused, still
/// outlined and still holding the uncommitted text. Resigning commits the value
/// the same way Return does.
@MainActor
enum FocusReleaser {
    private static var monitor: Any?
    private static var keyObserver: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { event in
            releaseIfOutside(event)
            return event
        }
        keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { note in
            guard let window = note.object as? NSWindow else { return }
            // AppKit picks its first responder after this notification, so look
            // once it has.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { dropAutomaticFocus(in: window) }
            }
        }
    }

    private static func dropAutomaticFocus(in window: NSWindow) {
        // A click into a field is the user choosing it.
        if let event = NSApp.currentEvent, event.type == .leftMouseDown { return }
        guard let editor = window.firstResponder as? NSTextView,
              editor.isFieldEditor,
              let field = editor.delegate as? NSTextField,
              (field.placeholderString ?? "").isEmpty
        else { return }
        window.makeFirstResponder(nil)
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
