import Foundation

public enum EQBandType: String, Codable, CaseIterable, Sendable {
    case lowCut
    case lowShelf
    case bell
    case highShelf
    case highCut
    case notch

    public var title: String {
        switch self {
        case .lowCut: "Low Cut"
        case .lowShelf: "Low Shelf"
        case .bell: "Bell"
        case .highShelf: "High Shelf"
        case .highCut: "High Cut"
        case .notch: "Notch"
        }
    }

    public var symbol: String {
        switch self {
        case .lowCut: "chevron.up.forward"
        case .lowShelf: "square.righthalf.filled"
        case .bell: "bell"
        case .highShelf: "square.lefthalf.filled"
        case .highCut: "chevron.up.backward"
        case .notch: "arrow.down.to.line"
        }
    }

    /// Q the UI will let you dial in, which is narrower than what the design
    /// accepts.
    ///
    /// An RBJ shelf becomes resonant above Q = 1/√2: it overshoots the
    /// requested gain and dips by a matching amount on the far side of the
    /// corner. A "+6 dB" shelf at Q = 18 actually swings +25 to −19 dB. That is
    /// correct behaviour for the filter, and almost never what anyone wants, so
    /// the control stops at the point where the shelf is steepest without
    /// overshooting. Bells and cuts keep the full range, where high Q is the
    /// entire point.
    public var editableQRange: ClosedRange<Double> {
        switch self {
        case .lowShelf, .highShelf: 0.1...(1 / 2.0.squareRoot())
        case .bell, .lowCut, .highCut, .notch: EQBand.qRange
        }
    }

    /// Cuts and notches have no gain parameter.
    public var usesGain: Bool {
        switch self {
        case .lowCut, .highCut, .notch: false
        case .lowShelf, .bell, .highShelf: true
        }
    }
}

public struct EQBand: Codable, Equatable, Sendable, Identifiable {
    public var id: Int
    public var type: EQBandType
    /// Hz.
    public var frequency: Double
    public var gainDB: Double
    public var q: Double
    /// Disabled bands are rendered as identity sections rather than being
    /// removed, so toggling one ramps instead of clicking. See `EQKernel`.
    public var isEnabled: Bool

    public static let frequencyRange: ClosedRange<Double> = 20...20_000
    public static let gainRange: ClosedRange<Double> = -15...15
    public static let qRange: ClosedRange<Double> = 0.1...18
    /// What the design accepts: `gainRange` widened by the most
    /// `EQSettings.amount` can scale it, so 150% of a +15 dB band is +22.5 dB
    /// rather than being clipped back to +15.
    public static let designGainRange: ClosedRange<Double> =
        (gainRange.lowerBound * EQSettings.amountRange.upperBound)...(
            gainRange.upperBound * EQSettings.amountRange.upperBound)

    public init(id: Int,
                type: EQBandType,
                frequency: Double,
                gainDB: Double = 0,
                q: Double = 0.7,
                isEnabled: Bool = false) {
        self.id = id
        self.type = type
        self.frequency = frequency
        self.gainDB = gainDB
        self.q = q
        self.isEnabled = isEnabled
    }

    /// The range the controls offer for *this* band.
    ///
    /// Widened when the band already carries a higher Q, so importing an AutoEq
    /// or Equalizer APO curve with a resonant shelf keeps its exact value
    /// instead of being silently pulled down the moment the control is touched.
    public var editableQRange: ClosedRange<Double> {
        let base = type.editableQRange
        return base.lowerBound...Swift.max(base.upperBound, q)
    }

    public var clamped: EQBand { clamped(gainRange: Self.gainRange) }

    public func clamped(gainRange: ClosedRange<Double>) -> EQBand {
        var band = self
        band.frequency = min(max(frequency, Self.frequencyRange.lowerBound),
                             Self.frequencyRange.upperBound)
        band.gainDB = min(max(gainDB, gainRange.lowerBound), gainRange.upperBound)
        band.q = min(max(q, Self.qRange.lowerBound), Self.qRange.upperBound)
        return band
    }

    /// EQ Eight's layout with two more bells: 1–2 cut/shelf, 3–8 bells, 9–10
    /// shelf/cut. Ten because that is what AutoEq emits for Equalizer APO — a
    /// low shelf, eight peaks and a high shelf — and with fewer bands an
    /// imported curve loses its last filters.
    ///
    /// The first four bells start enabled so a curve can be dragged
    /// immediately; everything else is off until asked for.
    public static let defaultBands: [EQBand] = [
        EQBand(id: 0, type: .lowCut, frequency: 40, q: 0.7),
        EQBand(id: 1, type: .lowShelf, frequency: 120, q: 0.7),
        EQBand(id: 2, type: .bell, frequency: 250, q: 1.0, isEnabled: true),
        EQBand(id: 3, type: .bell, frequency: 800, q: 1.0, isEnabled: true),
        EQBand(id: 4, type: .bell, frequency: 2_500, q: 1.0, isEnabled: true),
        EQBand(id: 5, type: .bell, frequency: 6_000, q: 1.0, isEnabled: true),
        EQBand(id: 6, type: .bell, frequency: 500, q: 1.0),
        EQBand(id: 7, type: .bell, frequency: 4_000, q: 1.0),
        EQBand(id: 8, type: .highShelf, frequency: 10_000, q: 0.7),
        EQBand(id: 9, type: .highCut, frequency: 18_000, q: 0.7),
    ]

    public static let count = defaultBands.count

    /// Brings saved bands to exactly `count`, numbered by position.
    ///
    /// The kernel and the curve cache are sized from `count`, so a saved
    /// settings record or preset with any other number would leave them out of
    /// step with the bands. Eight-band records predate the two extra bells,
    /// which go in where the defaults put them — ahead of the high shelf and
    /// cut — so every saved band keeps its neighbours.
    public static func normalized(_ bands: [EQBand]) -> [EQBand] {
        var result = bands
        if result.count == 8 {
            result.insert(contentsOf: defaultBands[6...7], at: 6)
        }
        while result.count < count {
            result.append(defaultBands[result.count])
        }
        return result.prefix(count).enumerated().map { index, band in
            var band = band
            band.id = index
            return band
        }
    }
}

/// The whole EQ for one chain.
public struct EQSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var bands: [EQBand]
    /// EQ Eight's "Adapt. Q": Q widens as gain approaches zero, so small moves
    /// stay broad and large ones stay surgical.
    ///
    /// Off by default and deliberately so — an AutoEq or EQ Eight preset
    /// specifies exact Q values, and silently reinterpreting them would make
    /// imported curves wrong.
    public var adaptiveQ: Bool
    /// How much of the drawn curve is applied: every band's gain is multiplied
    /// by this before design. 1 is the curve as drawn, 0 is flat.
    ///
    /// A gain scale rather than a dry/wet mix. The EQ is minimum-phase, so
    /// mixing it with the dry signal partially cancels near every band and a
    /// half-wet cut becomes a lumpy shelf. Scaling keeps the shape and makes it
    /// shallower. Cuts and notches have no gain and stay at full strength.
    public var amount: Double

    /// The frequencies the curve is confined to. `.full` is off.
    public var range: EQRange

    public static let amountRange: ClosedRange<Double> = 0...1.5

    public init(isEnabled: Bool = true,
                bands: [EQBand] = EQBand.defaultBands,
                adaptiveQ: Bool = false,
                amount: Double = 1,
                range: EQRange = .full) {
        self.isEnabled = isEnabled
        self.bands = bands
        self.adaptiveQ = adaptiveQ
        self.amount = amount
        self.range = range
    }

    /// `bands` with every band outside `range` switched off. The bands keep
    /// their own enabled flags, so widening the range brings them back.
    public var bandsInRange: [EQBand] {
        guard range.isActive else { return bands }
        return bands.map { band in
            guard !range.contains(band.frequency) else { return band }
            var dropped = band
            dropped.isEnabled = false
            return dropped
        }
    }

    /// The bands as heard: outside the range dropped, gains scaled by
    /// `amount`. Everything that designs coefficients or measures the response
    /// reads these; the editor and the curve's handles read `bands`, which hold
    /// what was set.
    public var effectiveBands: [EQBand] {
        let scale = min(max(amount, Self.amountRange.lowerBound), Self.amountRange.upperBound)
        guard scale != 1 else { return bandsInRange }
        return bandsInRange.map { band in
            guard band.type.usesGain else { return band }
            var scaled = band
            scaled.gainDB *= scale
            return scaled
        }
    }

    enum CodingKeys: String, CodingKey {
        case isEnabled, bands, adaptiveQ, amount, range
    }

    /// Normalises the band count on the way in, which covers saved chain
    /// settings and presets alike.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        bands = EQBand.normalized(
            try container.decodeIfPresent([EQBand].self, forKey: .bands) ?? [])
        adaptiveQ = try container.decodeIfPresent(Bool.self, forKey: .adaptiveQ) ?? false
        amount = try container.decodeIfPresent(Double.self, forKey: .amount) ?? 1
        range = (try container.decodeIfPresent(EQRange.self, forKey: .range) ?? .full).clamped()
    }
}
