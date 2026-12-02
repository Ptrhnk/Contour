import Foundation

/// The three-way split that confines the EQ to an `EQRange`.
///
///     x ─┬─ LP LP (low) ── AP (high) ─────────────────────┐
///        └─ HP HP (low) ─┬─ LP LP (high) ── EQ ───────────┼─ Σ
///                        └─ HP HP (high) ─────────────────┘
///
/// Each LP/HP pair is a 4th-order Linkwitz-Riley filter: two Butterworth
/// sections at Q = 1/√2. LR4 low-pass plus high-pass is exactly a 2nd-order
/// allpass at the same frequency and Q, so the low part is delayed through that
/// allpass to stay in phase with the upper split, and with a flat EQ the sum is
/// flat in magnitude. Under the bilinear transform that identity survives
/// exactly, since every section here is the RBJ design of the analogue one.
///
/// Sections are flattened in one fixed order so a single coefficient handoff
/// can feed all four cascades:
///
///     0 1   low-pass at the low crossover
///     2     allpass at the high crossover
///     3 4   high-pass at the low crossover
///     5 6   low-pass at the high crossover
///     7 8   high-pass at the high crossover
///
/// A side whose line sits on its edge takes its `off` entries: its outer
/// branch silent, its inner branch passthrough. With both sides off the
/// network is exactly the EQ.
public enum RangeCrossover {

    public static let sectionCount = 9

    static let q = 1 / 2.0.squareRoot()

    public static let off: [BiquadCoefficients] = [
        .zero, .zero, .identity,
        .identity, .identity,
        .identity, .identity,
        .zero, .zero,
    ]

    public static func sections(for range: EQRange, sampleRate: Double) -> [BiquadCoefficients] {
        guard range.isActive, sampleRate > 0 else { return off }
        // At or past Nyquist an RBJ section goes unstable while its
        // coefficients stay finite. A headset in call mode runs at 16 or 24 kHz,
        // where a high line at 17 kHz puts its crossover there, so a side that
        // cannot be built is treated as off.
        let limit = sampleRate * EQDesign.maximumNormalizedFrequency
        var sections = off
        if range.isLowActive, range.lowCrossover < limit {
            let w0 = 2 * Double.pi * range.lowCrossover / sampleRate
            let lowPass = EQDesign.lowPass(w0: w0, q: q)
            let highPass = EQDesign.highPass(w0: w0, q: q)
            sections[0] = lowPass
            sections[1] = lowPass
            sections[3] = highPass
            sections[4] = highPass
        }
        if range.isHighActive, range.highCrossover < limit {
            let w0 = 2 * Double.pi * range.highCrossover / sampleRate
            let lowPass = EQDesign.lowPass(w0: w0, q: q)
            let highPass = EQDesign.highPass(w0: w0, q: q)
            sections[2] = EQDesign.allPass(w0: w0, q: q)
            sections[5] = lowPass
            sections[6] = lowPass
            sections[7] = highPass
            sections[8] = highPass
        }
        return sections.allSatisfy(\.isFinite) ? sections : off
    }

    /// The whole network's response, given the EQ's own.
    public static func response(sections: [BiquadCoefficients],
                                eq: Complex,
                                normalizedFrequency: Double) -> Complex {
        guard sections.count == sectionCount else { return eq }
        let h = sections.map { $0.response(atNormalizedFrequency: normalizedFrequency) }
        let low = h[0] * h[1] * h[2]
        let rest = h[3] * h[4]
        return low + rest * (h[5] * h[6] * eq + h[7] * h[8])
    }
}
