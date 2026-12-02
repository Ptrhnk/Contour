import AppKit
import ContourDSP
import SwiftUI

/// Maps between the curve's pixel space and (frequency, dB).
struct EQGeometry {
    var size: CGSize
    var minimumFrequency = 20.0
    var maximumFrequency = 20_000.0
    /// A little wider than the ±15 dB band range so handles never sit on the edge.
    var displayDB = 18.0

    private var logMin: Double { log10(minimumFrequency) }
    private var logMax: Double { log10(maximumFrequency) }

    func x(frequency: Double) -> CGFloat {
        let clamped = min(max(frequency, minimumFrequency), maximumFrequency)
        return CGFloat((log10(clamped) - logMin) / (logMax - logMin)) * size.width
    }

    func frequency(x: CGFloat) -> Double {
        let t = Double(min(max(x, 0), size.width) / max(size.width, 1))
        return pow(10, logMin + t * (logMax - logMin))
    }

    func y(db: Double) -> CGFloat {
        let clamped = min(max(db, -displayDB), displayDB)
        return size.height * CGFloat(0.5 - clamped / (2 * displayDB))
    }

    func db(y: CGFloat) -> Double {
        let t = Double(min(max(y, 0), size.height) / max(size.height, 1))
        return (0.5 - t) * 2 * displayDB
    }
}

/// Holds the cached per-band curves so a drag only recomputes the band it moved.
///
/// Kept on the main actor deliberately: a full rebuild is 10 bands × 256 points
/// of biquad magnitude, a few tens of thousands of flops. The expensive thing in
/// this kind of view is the spectrum analyser behind the curve, and there isn't
/// one (§5.3).
@MainActor
@Observable
final class EQCurveModel {
    private let cache = EQCurveCache()
    /// The curve at 100%, built only while Amount is elsewhere. The handles show
    /// the bands as set, so without it they float off the curve with nothing
    /// to sit on.
    private let fullCache = EQCurveCache()
    private(set) var points: [Double] = []
    private(set) var fullPoints: [Double]?
    /// Each band's own response, for drawing bands in their own colours.
    private(set) var bandPoints: [[Double]] = []
    private(set) var sampleRate: Double = 44_100

    var frequencies: [Double] { cache.frequencies }
    var maximumBoostDB: Double { cache.maximumBoostDB }

    func rebuild(_ settings: EQSettings, sampleRate: Double) {
        self.sampleRate = sampleRate
        cache.rebuild(bands: settings.isEnabled ? settings.effectiveBands : [],
                      adaptiveQ: settings.adaptiveQ,
                      sampleRate: sampleRate,
                      range: settings.isEnabled ? settings.range : .full)
        points = cache.composite
        bandPoints = cache.bandMagnitudes
        if settings.isEnabled, settings.amount != 1 {
            fullCache.rebuild(bands: settings.bandsInRange,
                              adaptiveQ: settings.adaptiveQ,
                              sampleRate: sampleRate,
                              range: settings.range)
            fullPoints = fullCache.composite
        } else {
            fullPoints = nil
        }
    }

    func update(bandAt index: Int, settings: EQSettings) {
        guard settings.isEnabled, index < settings.bands.count else {
            rebuild(settings, sampleRate: sampleRate)
            return
        }
        cache.update(bandAt: index,
                     band: settings.effectiveBands[index],
                     adaptiveQ: settings.adaptiveQ)
        points = cache.composite
        bandPoints = cache.bandMagnitudes
        if fullPoints != nil {
            fullCache.update(bandAt: index, band: settings.bandsInRange[index],
                             adaptiveQ: settings.adaptiveQ)
            fullPoints = fullCache.composite
        }
    }
}

struct EQCurveView: View {
    @Binding var settings: EQSettings
    @Binding var selectedBand: Int
    var model: EQCurveModel
    var sampleRate: Double

    @AppStorage(BandColors.storageKey) private var colorBands = false

    @State private var draggingBand: Int?
    @State private var draggingLine: RangeSide?
    /// The band's values and the cursor position when the drag began. Everything
    /// moves by an offset from these, so grabbing a handle off-centre does not
    /// snap it under the cursor.
    @State private var dragAnchor: (frequency: Double, gain: Double, q: Double,
                                    start: CGPoint)?

    /// Handles scale with the view so the large window is easier to hit.
    var handleRadius: CGFloat = 7.5

    var body: some View {
        GeometryReader { proxy in
            let geometry = EQGeometry(size: proxy.size)
            Canvas(rendersAsynchronously: false) { context, size in
                draw(&context, geometry: EQGeometry(size: size))
            }
            .contentShape(Rectangle())
            // A plain click only selects. Movement needs a deliberate drag, so
            // clicking a handle to inspect it cannot nudge the curve.
            .gesture(dragGesture(geometry))
            .simultaneousGesture(
                SpatialTapGesture(count: 1).onEnded { value in
                    if let band = nearestBand(to: value.location, geometry: geometry) {
                        selectedBand = band
                    }
                })
            .simultaneousGesture(
                SpatialTapGesture(count: 2).onEnded { value in
                    if let band = nearestBand(to: value.location, geometry: geometry) {
                        settings.bands[band].isEnabled.toggle()
                        selectedBand = band
                        model.update(bandAt: band, settings: settings)
                    }
                })
        }
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
        .onAppear { model.rebuild(settings, sampleRate: sampleRate) }
        .onChange(of: settings) { model.rebuild(settings, sampleRate: sampleRate) }
        .onChange(of: sampleRate) { model.rebuild(settings, sampleRate: sampleRate) }
    }

    // MARK: - Drawing

    private func draw(_ context: inout GraphicsContext, geometry: EQGeometry) {
        drawGrid(&context, geometry: geometry)
        drawRangeShade(&context, geometry: geometry)
        if colorBands { drawBandCurves(&context, geometry: geometry) }
        drawFullCurve(&context, geometry: geometry)
        drawCurve(&context, geometry: geometry)
        drawRangeLines(&context, geometry: geometry)
        drawHandles(&context, geometry: geometry)
    }

    private func drawGrid(_ context: inout GraphicsContext, geometry: EQGeometry) {
        let decades: [Double] = [50, 100, 500, 1_000, 5_000, 10_000]
        for frequency in decades {
            var path = Path()
            let x = geometry.x(frequency: frequency)
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: geometry.size.height))
            context.stroke(path, with: .color(.primary.opacity(0.07)), lineWidth: 1)
        }
        for db in [-12.0, -6, 6, 12] {
            var path = Path()
            let y = geometry.y(db: db)
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: geometry.size.width, y: y))
            context.stroke(path, with: .color(.primary.opacity(0.07)), lineWidth: 1)
        }
        var zero = Path()
        let y = geometry.y(db: 0)
        zero.move(to: CGPoint(x: 0, y: y))
        zero.addLine(to: CGPoint(x: geometry.size.width, y: y))
        context.stroke(zero, with: .color(.primary.opacity(0.2)), lineWidth: 1)
    }

    private func drawCurve(_ context: inout GraphicsContext, geometry: EQGeometry) {
        let points = model.points
        let frequencies = model.frequencies
        guard points.count == frequencies.count, points.count > 1 else { return }

        var path = Path()
        for (index, db) in points.enumerated() {
            let point = CGPoint(x: geometry.x(frequency: frequencies[index]),
                                y: geometry.y(db: db))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }

        // Coloured bands carry their own fills, and a composite fill on top
        // of them muddies every colour it crosses.
        if colorBands {
            context.stroke(path, with: .color(.primary.opacity(0.85)), lineWidth: 1.5)
        } else {
            context.fill(closedToZero(path, geometry: geometry),
                         with: .color(Aurora.blue.opacity(0.15)))
            context.stroke(path, with: .color(Aurora.blue), lineWidth: 1.5)
        }
    }

    /// Dashed: the curve as drawn, when Amount scales what is heard.
    private func drawFullCurve(_ context: inout GraphicsContext, geometry: EQGeometry) {
        let frequencies = model.frequencies
        guard let points = model.fullPoints,
              points.count == frequencies.count, points.count > 1 else { return }
        var path = Path()
        for (index, db) in points.enumerated() {
            let point = CGPoint(x: geometry.x(frequency: frequencies[index]),
                                y: geometry.y(db: db))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        context.stroke(path, with: .color(.primary.opacity(0.35)),
                       style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
    }

    /// Each enabled band's own response, filled to 0 dB in its colour, under
    /// the composite. Reads rows the cache already holds for the composite, so
    /// it costs drawing only, and only when the curve redraws.
    private func drawBandCurves(_ context: inout GraphicsContext, geometry: EQGeometry) {
        let frequencies = model.frequencies
        guard settings.isEnabled else { return }
        for (index, band) in settings.bands.enumerated()
        where band.isEnabled && settings.range.contains(band.frequency) {
            guard index < model.bandPoints.count,
                  model.bandPoints[index].count == frequencies.count else { continue }
            var path = Path()
            for (point, db) in model.bandPoints[index].enumerated() {
                let location = CGPoint(x: geometry.x(frequency: frequencies[point]),
                                       y: geometry.y(db: db))
                if point == 0 { path.move(to: location) } else { path.addLine(to: location) }
            }
            let color = BandColors.color(index)
            let emphasis = index == selectedBand ? 1.6 : 1.0
            context.fill(closedToZero(path, geometry: geometry),
                         with: .color(color.opacity(0.16 * emphasis)))
            context.stroke(path, with: .color(color.opacity(0.6 * emphasis)), lineWidth: 1)
        }
    }

    private func closedToZero(_ path: Path, geometry: EQGeometry) -> Path {
        var fill = path
        fill.addLine(to: CGPoint(x: geometry.size.width, y: geometry.y(db: 0)))
        fill.addLine(to: CGPoint(x: 0, y: geometry.y(db: 0)))
        fill.closeSubpath()
        return fill
    }

    private func drawHandles(_ context: inout GraphicsContext, geometry: EQGeometry) {
        for (index, band) in settings.bands.enumerated() {
            let isSelected = index == selectedBand
            // A disabled band contributes nothing to the curve, so its handle is
            // only clutter — unless it is the selected one, where a ghost is
            // what you aim at to bring it back.
            guard band.isEnabled || isSelected else { continue }

            let center = position(of: band, geometry: geometry)
            // Outside the range a band is not heard, so it reads as disabled,
            // but stays grabbable so it can be dragged back in.
            let isHeard = band.isEnabled && settings.range.contains(band.frequency)
            // One size, always. The selected handle used to swell by 20%, which
            // moved its edge under the pointer mid-drag.
            let circle = Path(ellipseIn: CGRect(x: center.x - handleRadius,
                                                y: center.y - handleRadius,
                                                width: handleRadius * 2,
                                                height: handleRadius * 2))
            let fill = colorBands ? BandColors.color(index) : Aurora.blue
            context.fill(circle,
                         with: .color(isHeard
                                      ? fill.opacity(isSelected ? 1 : 0.75)
                                      : .secondary.opacity(0.3)))
            if isSelected {
                context.stroke(circle, with: .color(.primary.opacity(0.8)), lineWidth: 1.5)
            }
            let label = Text("\(index + 1)")
                .font(.system(size: handleRadius * 1.2, weight: .bold))
                .foregroundStyle(isHeard ? Color.white : Color.secondary)
            context.drawLayer { layer in
                // White on yellow or mint is unreadable without an edge.
                if colorBands, isHeard {
                    layer.addFilter(.shadow(color: .black.opacity(0.7), radius: 1))
                }
                layer.draw(label, at: center)
            }
        }
    }

    /// Dims what lies outside the range, where the EQ does not reach.
    private func drawRangeShade(_ context: inout GraphicsContext, geometry: EQGeometry) {
        let lowX = geometry.x(frequency: settings.range.low)
        let highX = geometry.x(frequency: settings.range.high)
        let shade = GraphicsContext.Shading.color(.primary.opacity(0.06))
        let height = geometry.size.height
        if lowX > 0 {
            context.fill(Path(CGRect(x: 0, y: 0, width: lowX, height: height)), with: shade)
        }
        if highX < geometry.size.width {
            context.fill(Path(CGRect(x: highX, y: 0, width: geometry.size.width - highX,
                                     height: height)),
                         with: shade)
        }
    }

    /// The two range lines, each with a grip. A line on its edge keeps its grip
    /// fully inside the view, so the range can be found and dragged at all.
    private func drawRangeLines(_ context: inout GraphicsContext, geometry: EQGeometry) {
        let width = geometry.size.width, height = geometry.size.height
        for side in [RangeSide.low, .high] {
            let frequency = side == .low ? settings.range.low : settings.range.high
            let x = min(max(geometry.x(frequency: frequency), 0.75), width - 0.75)
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: height))
            let isDragging = draggingLine == side
            context.stroke(line, with: .color(.primary.opacity(isDragging ? 0.7 : 0.45)),
                           lineWidth: 1.5)

            let gripX = min(max(x, 3), width - 3)
            let grip = Path(roundedRect: CGRect(x: gripX - 3, y: height / 2 - 8,
                                                width: 6, height: 16),
                            cornerRadius: 3)
            context.fill(grip, with: .color(.primary.opacity(isDragging ? 0.8 : 0.55)))

            if isDragging {
                let label = Text(Self.frequencyLabel(frequency))
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                let anchor: UnitPoint = side == .low ? .leading : .trailing
                let labelX = side == .low ? gripX + 7 : gripX - 7
                context.draw(label, at: CGPoint(x: labelX, y: 10), anchor: anchor)
            }
        }
    }

    private static func frequencyLabel(_ frequency: Double) -> String {
        frequency < 1_000
            ? "\(Int(frequency.rounded())) Hz"
            : String(format: "%.1f kHz", frequency / 1_000)
    }

    private func position(of band: EQBand, geometry: EQGeometry) -> CGPoint {
        CGPoint(x: geometry.x(frequency: band.frequency),
                y: geometry.y(db: band.type.usesGain ? band.gainDB : 0))
    }

    // MARK: - Interaction

    private func nearestBand(to location: CGPoint, geometry: EQGeometry) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for (index, band) in settings.bands.enumerated() {
            // Only what is drawn can be grabbed. Hidden disabled bands would
            // otherwise still win the hit test and be dragged invisibly.
            guard band.isEnabled || index == selectedBand else { continue }
            let center = position(of: band, geometry: geometry)
            let distance = hypot(center.x - location.x, center.y - location.y)
            if best == nil || distance < best!.distance { best = (index, distance) }
        }
        guard let best, best.distance < handleRadius * 3.5 else { return nil }
        return best.index
    }

    /// The range line a drag starting here should move, if any. A band handle
    /// right under the pointer wins, so a band sitting on a line stays reachable.
    private func rangeLine(at location: CGPoint, geometry: EQGeometry) -> RangeSide? {
        if let band = nearestBand(to: location, geometry: geometry) {
            let center = position(of: settings.bands[band], geometry: geometry)
            if hypot(center.x - location.x, center.y - location.y) <= handleRadius {
                return nil
            }
        }
        let width = geometry.size.width
        let lowX = min(max(geometry.x(frequency: settings.range.low), 0), width)
        let highX = min(max(geometry.x(frequency: settings.range.high), 0), width)
        let lowDistance = abs(location.x - lowX)
        let highDistance = abs(location.x - highX)
        let reach: CGFloat = 8
        guard min(lowDistance, highDistance) <= reach else { return nil }
        return lowDistance <= highDistance ? .low : .high
    }

    private func dragGesture(_ geometry: EQGeometry) -> some Gesture {
        // A few points of slop: below this it is a click, not a drag.
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                let modifiers = NSEvent.modifierFlags
                if draggingBand == nil, draggingLine == nil,
                   let line = rangeLine(at: value.startLocation, geometry: geometry) {
                    draggingLine = line
                }
                if let line = draggingLine {
                    let frequency = geometry.frequency(x: value.location.x)
                    settings.range = line == .low
                        ? settings.range.movingLow(to: frequency)
                        : settings.range.movingHigh(to: frequency)
                    return
                }
                if draggingBand == nil {
                    // Grab the nearest handle, or fall back to the selected one
                    // so a drag in empty space still does something predictable.
                    let band = nearestBand(to: value.startLocation, geometry: geometry)
                        ?? selectedBand
                    draggingBand = band
                    selectedBand = band
                    let current = settings.bands[band]
                    dragAnchor = (current.frequency, current.gainDB, current.q,
                                  value.startLocation)
                }
                guard let index = draggingBand, let anchor = dragAnchor,
                      index < settings.bands.count else { return }

                let fine = modifiers.contains(.shift) ? 0.25 : 1.0

                if modifiers.contains(.option) {
                    // ⌥-drag adjusts Q. Vertical distance is exponential so the
                    // whole range is reachable without a huge throw.
                    let delta = Double(anchor.start.y - value.location.y) / 40 * fine
                    let range = settings.bands[index].editableQRange
                    settings.bands[index].q =
                        min(max(anchor.q * pow(2, delta), range.lowerBound), range.upperBound)
                } else {
                    // Offset from where the drag began, not the cursor position,
                    // so the handle keeps its grab point.
                    let dx = (value.location.x - anchor.start.x) * fine
                    let anchorX = geometry.x(frequency: anchor.frequency)
                    settings.bands[index].frequency =
                        clampFrequency(geometry.frequency(x: anchorX + dx))

                    if settings.bands[index].type.usesGain {
                        let dy = (value.location.y - anchor.start.y) * fine
                        let anchorY = geometry.y(db: anchor.gain)
                        settings.bands[index].gainDB = clampGain(geometry.db(y: anchorY + dy))
                    }
                }
                model.update(bandAt: index, settings: settings)
            }
            .onEnded { _ in
                draggingBand = nil
                draggingLine = nil
                dragAnchor = nil
            }
    }

    private func clampFrequency(_ value: Double) -> Double {
        min(max(value, EQBand.frequencyRange.lowerBound), EQBand.frequencyRange.upperBound)
    }

    private func clampGain(_ value: Double) -> Double {
        min(max(value, EQBand.gainRange.lowerBound), EQBand.gainRange.upperBound)
    }
}

private enum RangeSide {
    case low, high
}
