import SwiftUI

/// Two-channel peak meter, drawn in a single `Canvas` pass.
///
/// The scale runs to **+6 dBFS**, not 0. Everything upstream is 32-bit float,
/// where 0 dBFS is just the value 1.0 and not a ceiling — real material with
/// intersample overs sits above it routinely. Stopping the bar at 0 would pin
/// it at full width and throw away exactly the information worth seeing. The
/// 0 dB line is marked so "how far over" is readable at a glance.
struct LevelMeter: View {
    var left: ChannelMeter
    var right: ChannelMeter
    var isActive: Bool = true

    private let floor = Decibels.silenceFloor
    private let ceiling: Float = 6
    private let barHeight: CGFloat = 5
    private let spacing: CGFloat = 2

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            draw(&context, size: size, meter: left, row: 0)
            draw(&context, size: size, meter: right, row: 1)
            drawUnityMark(&context, size: size)
        }
        .frame(height: barHeight * 2 + spacing)
        .opacity(isActive ? 1 : 0.35)
        .accessibilityLabel("Level")
        .accessibilityValue(String(format: "%.0f decibels", max(left.level, right.level)))
    }

    private func fraction(_ db: Float) -> CGFloat {
        CGFloat(max(0, min(1, (db - floor) / (ceiling - floor))))
    }

    private func draw(_ context: inout GraphicsContext,
                      size: CGSize,
                      meter: ChannelMeter,
                      row: Int) {
        let y = CGFloat(row) * (barHeight + spacing)
        let track = CGRect(x: 0, y: y, width: size.width, height: barHeight)
        context.fill(Path(roundedRect: track, cornerRadius: barHeight / 2, style: .continuous),
                     with: .color(.primary.opacity(0.08)))

        let level = fraction(meter.level)
        if level > 0 {
            // The gradient spans the whole track and the bar only reveals it,
            // so a colour always means the same level whatever the bar's length.
            let filled = CGRect(x: 0, y: y, width: size.width * level, height: barHeight)
            context.fill(Path(roundedRect: filled, cornerRadius: barHeight / 2, style: .continuous),
                         with: .linearGradient(gradient,
                                               startPoint: .zero,
                                               endPoint: CGPoint(x: size.width, y: 0)))
        }

        let hold = fraction(meter.hold)
        if hold > 0 {
            let x = min(size.width * hold, size.width - 1.5)
            let tick = CGRect(x: x, y: y, width: 1.5, height: barHeight)
            context.fill(Path(tick), with: .color(color(for: meter.hold).opacity(0.9)))
        }
    }

    /// 0 dBFS: below it nothing can clip, above it the float→integer conversion
    /// into the interface will.
    private func drawUnityMark(_ context: inout GraphicsContext, size: CGSize) {
        let x = size.width * fraction(0)
        var path = Path()
        path.move(to: CGPoint(x: x, y: -1))
        path.addLine(to: CGPoint(x: x, y: barHeight * 2 + spacing + 1))
        context.stroke(path, with: .color(.primary.opacity(0.45)),
                       style: StrokeStyle(lineWidth: 1, dash: [1.5, 1.5]))
    }

    /// Northern lights: green to teal to blue to violet across the safe range,
    /// then red from 0 dBFS. Red stays because violet does not read as "over".
    private static let stops: [(db: Float, color: Color)] = [
        (-60, Aurora.green),
        (-30, Color(red: 0.141, green: 0.776, blue: 0.788)),  // #24C6C9
        (-14, Aurora.blue),
        (-1, Color(red: 0.616, green: 0.420, blue: 0.941)),   // #9D6BF0
        (0, Aurora.red),
        (6, Aurora.red),
    ]

    private var gradient: Gradient {
        Gradient(stops: Self.stops.map {
            .init(color: $0.color, location: fraction($0.db))
        })
    }

    /// The hold tick takes the colour of the band it sits in.
    private func color(for level: Float) -> Color {
        Self.stops.first { level <= $0.db }?.color ?? Aurora.red
    }
}

/// The northern-lights palette, shared beyond the meters so "good", "over"
/// and the app's highlight colour look the same wherever they appear.
enum Aurora {
    /// The app's accent, in place of the system one. `Color.accentColor`
    /// follows System Settings, so it was off-palette even when it was blue,
    /// and orange or pink when the user had chosen those. #4EA8DE.
    static let blue = Color(red: 0.306, green: 0.659, blue: 0.871)
    /// The bottom of the meter, and the popover's Running dot. #2BD99F.
    static let green = Color(red: 0.169, green: 0.851, blue: 0.624)
    /// Above 0 dBFS, on the bar and on the clip readout. #FF5C7A.
    static let red = Color(red: 1.0, green: 0.361, blue: 0.478)
}
