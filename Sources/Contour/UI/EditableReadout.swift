import SwiftUI

/// A value readout that becomes a text field on double-click.
///
/// Double-click is the DAW convention for typing a value, and it pairs with
/// double-clicking the slider beside it to reset. A single click does nothing,
/// so the first click of a double-click cannot change the value on its own.
/// Return or clicking away commits, Escape cancels, and what was typed is
/// clamped to `range`.
struct EditableReadout: View {
    /// What is shown while not editing.
    let text: String
    /// The value the field starts from, in the units typed.
    let value: Double
    let range: ClosedRange<Double>
    /// How the starting value is written into the field.
    var format = "%.1f"
    let onCommit: (Double) -> Void

    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        if isEditing {
            TextField("", text: $draft)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .focused($isFocused)
                .onSubmit(commit)
                .onExitCommand { isEditing = false }
                .onChange(of: isFocused) { if !isFocused { commit() } }
                .onAppear {
                    draft = String(format: format, value)
                    isFocused = true
                }
        } else {
            Text(text)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { isEditing = true }
        }
    }

    private func commit() {
        guard isEditing else { return }
        isEditing = false
        guard let typed = Self.parse(draft) else { return }
        onCommit(min(max(typed, range.lowerBound), range.upperBound))
    }

    /// Accepts what people type for a level or a percentage: "-3", "−3 dB",
    /// "+2,5", "80%". Units and spaces are ignored.
    static func parse(_ text: String) -> Double? {
        let cleaned = text
            .replacingOccurrences(of: "\u{2212}", with: "-")
            .replacingOccurrences(of: ",", with: ".")
            .filter { "0123456789.+-".contains($0) }
        return Double(cleaned)
    }
}
