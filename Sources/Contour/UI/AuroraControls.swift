import AppKit
import SwiftUI

// Controls drawn in SwiftUI so they take the aurora palette.
//
// The AppKit-backed ones — `.toggleStyle(.button)`, `.checkbox`, `Slider` —
// fill with the system accent from System Settings and ignore `.tint` set
// further up the hierarchy, so a root `.tint(Aurora.blue)` left them blue
// beside everything else.

extension Aurora {
    /// Text or glyph colour for something drawn on a `fill`: the window's navy
    /// on a light fill, white on a dark one. White on the aurora blue is about
    /// 2.6:1, and on a yellow or mint band barely visible.
    static func ink(on fill: Color) -> Color {
        guard let rgb = NSColor(fill).usingColorSpace(.sRGB) else { return .white }
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.redComponent)
            + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.25 ? Color(nsColor: WindowBackground.color) : .white
    }
}

/// A toggle drawn as a push button that fills when on. Replaces
/// `.toggleStyle(.button)`.
struct AuroraButtonToggleStyle: ToggleStyle {
    var onColor: Color = Aurora.blue

    func makeBody(configuration: Configuration) -> some View {
        AuroraToggleButton(configuration: configuration, onColor: onColor)
    }
}

private struct AuroraToggleButton: View {
    let configuration: ToggleStyleConfiguration
    let onColor: Color
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    private var isSmall: Bool { controlSize == .small || controlSize == .mini }

    var body: some View {
        let isOn = configuration.isOn
        Button { configuration.isOn.toggle() } label: {
            configuration.label
                .font(.system(size: isSmall ? 11 : 13))
                .padding(.horizontal, isSmall ? 7 : 9)
                .frame(minHeight: isSmall ? 19 : 22)
                .background(isOn ? onColor : Color.primary.opacity(0.16),
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .foregroundStyle(isOn ? Aurora.ink(on: onColor) : Color.primary)
                .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.5)
    }
}

/// A one-shot button drawn like an `AuroraButtonToggleStyle` toggle that is off,
/// so actions such as Flatten sit in a row of toggles without looking foreign.
struct AuroraButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        AuroraActionButton(configuration: configuration)
    }
}

private struct AuroraActionButton: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    private var isSmall: Bool { controlSize == .small || controlSize == .mini }

    var body: some View {
        configuration.label
            .font(.system(size: isSmall ? 11 : 13))
            .padding(.horizontal, isSmall ? 7 : 9)
            .frame(minHeight: isSmall ? 19 : 22)
            .background(Color.primary.opacity(configuration.isPressed ? 0.28 : 0.16),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .foregroundStyle(Color.primary)
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .opacity(isEnabled ? 1 : 0.5)
    }
}

/// A checkbox that fills with the aurora blue. Replaces `.toggleStyle(.checkbox)`.
struct AuroraCheckboxToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .fill(configuration.isOn ? Aurora.blue : Color.primary.opacity(0.12))
                    .overlay {
                        if configuration.isOn {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Aurora.ink(on: Aurora.blue))
                        } else {
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.3), lineWidth: 1)
                        }
                    }
                    .frame(width: 14, height: 14)
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A horizontal slider filled with the aurora blue. Replaces `Slider`.
///
/// Clicking anywhere on the track jumps there and keeps tracking the drag,
/// which is what `NSSlider` does. With a `defaultValue`, a double-click
/// anywhere on it, the handle included, resets to that value.
///
/// The double-click is read from the drag gesture's own mouse-down rather than
/// from an AppKit overlay: an overlay above a SwiftUI control missed clicks on
/// the handle.
struct AuroraSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var defaultValue: Double?

    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled
    @State private var isTracking = false
    /// Set by a reset, so the rest of that click does not drag the value away.
    @State private var ignoresDrag = false

    init(value: Binding<Double>, in range: ClosedRange<Double>, defaultValue: Double? = nil) {
        _value = value
        self.range = range
        self.defaultValue = defaultValue
    }

    /// `clickCount` is only defined on mouse events; asking any other event
    /// raises.
    private var isDoubleClick: Bool {
        guard let event = NSApp.currentEvent, event.type == .leftMouseDown else { return false }
        return event.clickCount == 2
    }

    private var thumb: CGFloat { controlSize == .small || controlSize == .mini ? 12 : 16 }

    private var fraction: CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return CGFloat(min(max((value - range.lowerBound) / span, 0), 1))
    }

    var body: some View {
        GeometryReader { geometry in
            let usable = max(geometry.size.width - thumb, 1)
            let x = thumb / 2 + usable * fraction
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.15))
                    .frame(height: 4)
                Capsule().fill(isEnabled ? Aurora.blue : Color.secondary)
                    .frame(width: x, height: 4)
                Circle()
                    .fill(Color(white: 0.85))
                    .shadow(color: .black.opacity(0.35), radius: 1, y: 0.5)
                    .frame(width: thumb, height: thumb)
                    .offset(x: x - thumb / 2)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !isTracking {
                            isTracking = true
                            if let defaultValue, isDoubleClick {
                                value = defaultValue
                                ignoresDrag = true
                            }
                        }
                        guard !ignoresDrag else { return }
                        let t = Double(min(max((drag.location.x - thumb / 2) / usable, 0), 1))
                        value = range.lowerBound + t * (range.upperBound - range.lowerBound)
                    }
                    .onEnded { _ in
                        isTracking = false
                        ignoresDrag = false
                    })
        }
        .frame(height: thumb + 4)
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityRepresentation {
            Slider(value: $value, in: range)
        }
    }
}
