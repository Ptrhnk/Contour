import Foundation

/// The frequencies the EQ is confined to: two lines on the curve.
///
/// Inside the range the curve applies as drawn; outside it the signal bypasses
/// the EQ through a three-way crossover (`RangeCrossover`). Lines at 20 Hz and
/// 20 kHz mean the range is off and the crossover does not run at all.
///
/// The crossovers sit half an octave *inside* each line rather than on it. A
/// Linkwitz-Riley crossover is −6 dB at its frequency, so one placed on the
/// line would leave the EQ half-applied there; inset, the curve has mostly
/// returned to 0 dB by the line, which is what a line on a graph suggests.
///
/// The lines stay at least two octaves apart, which keeps the two crossovers an
/// octave apart. Closer than that, the middle band all but vanishes and the
/// crossovers start to overlap.
public struct EQRange: Codable, Equatable, Sendable {
    /// Hz.
    public var low: Double
    /// Hz.
    public var high: Double

    public init(low: Double, high: Double) {
        self.low = low
        self.high = high
    }

    public static let full = EQRange(low: EQBand.frequencyRange.lowerBound,
                                     high: EQBand.frequencyRange.upperBound)
    public static let minimumRatio = 4.0
    public static let crossoverInset = 2.0.squareRoot()
    /// A line dragged within a sixth of an octave of its edge snaps onto it,
    /// so turning a side off does not need pixel precision.
    static let snapRatio = pow(2, 1.0 / 6)

    public var isLowActive: Bool { low > Self.full.low * 1.0001 }
    public var isHighActive: Bool { high < Self.full.high / 1.0001 }
    public var isActive: Bool { isLowActive || isHighActive }

    public var lowCrossover: Double { low * Self.crossoverInset }
    public var highCrossover: Double { high / Self.crossoverInset }

    public func contains(_ frequency: Double) -> Bool {
        frequency >= low && frequency <= high
    }

    /// Inside 20 Hz–20 kHz with the lines at least `minimumRatio` apart. A range
    /// too narrow keeps its low line and widens upward, and only if that runs
    /// out of room does the low line come down.
    public func clamped() -> EQRange {
        let bounds = EQBand.frequencyRange
        var low = min(max(low, bounds.lowerBound), bounds.upperBound)
        var high = min(max(high, bounds.lowerBound), bounds.upperBound)
        if high < low * Self.minimumRatio {
            high = min(low * Self.minimumRatio, bounds.upperBound)
            low = min(low, high / Self.minimumRatio)
        }
        return EQRange(low: low, high: high)
    }

    public func movingLow(to frequency: Double) -> EQRange {
        var value = min(max(frequency, Self.full.low), high / Self.minimumRatio)
        if value < Self.full.low * Self.snapRatio { value = Self.full.low }
        return EQRange(low: value, high: high)
    }

    public func movingHigh(to frequency: Double) -> EQRange {
        var value = max(min(frequency, Self.full.high), low * Self.minimumRatio)
        if value > Self.full.high / Self.snapRatio { value = Self.full.high }
        return EQRange(low: low, high: value)
    }
}
