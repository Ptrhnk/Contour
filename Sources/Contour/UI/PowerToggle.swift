import AppKit
import SwiftUI

/// On/off for a thing that processes audio — a band, the EQ, a plugin.
///
/// Deliberately distinct from a checkbox. Checkboxes are settings; this is a
/// signal path being switched in or out, and it appears in enough places that
/// it is worth being the same control every time.
struct PowerToggle: View {
    @Binding var isOn: Bool
    var diameter: CGFloat = 18
    var tint: Color = Aurora.blue

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Image(systemName: "power")
                .font(.system(size: diameter * 0.6, weight: .semibold))
                .frame(width: diameter, height: diameter)
                .background(isOn ? tint : Color.primary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: diameter * 0.25))
                .foregroundStyle(isOn ? glyph : Color.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// White on a dark fill, the window's navy on a light one. White on the
    /// aurora blue is about 2.6:1, and on a yellow or mint band barely there.
    private var glyph: Color {
        guard let rgb = NSColor(tint).usingColorSpace(.sRGB) else { return .white }
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.redComponent)
            + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.25 ? Color(nsColor: WindowBackground.color) : .white
    }
}
