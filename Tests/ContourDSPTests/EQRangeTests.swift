import Foundation
import Testing
@testable import ContourDSP

@Suite("EQ range model")
struct EQRangeTests {

    @Test("Lines at the edges mean the range is off")
    func fullIsInactive() {
        #expect(!EQRange.full.isActive)
        #expect(EQRange(low: 100, high: 20_000).isLowActive)
        #expect(!EQRange(low: 100, high: 20_000).isHighActive)
        #expect(EQRange(low: 100, high: 20_000).isActive)
    }

    @Test("Crossovers sit half an octave inside each line")
    func crossoversSitHalfAnOctaveInside() {
        let range = EQRange(low: 100, high: 8_000)
        #expect(abs(range.lowCrossover - 141.421) < 0.01)
        #expect(abs(range.highCrossover - 5_656.85) < 0.01)
    }

    @Test("A dragged line stops two octaves from the other")
    func movingLowClampsAgainstHigh() {
        let low = EQRange(low: 100, high: 4_000).movingLow(to: 3_000)
        #expect(low.low == 1_000)
        #expect(low.high == 4_000)
        let high = EQRange(low: 1_000, high: 8_000).movingHigh(to: 500)
        #expect(high.high == 4_000)
        #expect(high.low == 1_000)
    }

    @Test("A line near its edge snaps to it")
    func movingSnapsToEdge() {
        #expect(EQRange.full.movingLow(to: 21).low == 20)
        #expect(EQRange.full.movingHigh(to: 19_000).high == 20_000)
        #expect(EQRange.full.movingLow(to: 30).low == 30)
    }

    @Test("Clamping repairs an inverted or out-of-bounds range")
    func clampedRepairs() {
        let inverted = EQRange(low: 5_000, high: 1_000).clamped()
        #expect(inverted.high >= inverted.low * EQRange.minimumRatio)
        let outside = EQRange(low: 5, high: 40_000).clamped()
        #expect(outside == .full)
        let tooHigh = EQRange(low: 10_000, high: 12_000).clamped()
        #expect(tooHigh.high == 20_000)
        #expect(tooHigh.low == 5_000)
    }

    @Test("Bands outside the range are dropped from what is heard, not from what was set")
    func bandsOutsideRangeAreDropped() {
        var bands = EQBand.defaultBands
        bands[0].isEnabled = true             // low cut 40 Hz
        bands[2].gainDB = 6                   // bell 250 Hz
        var settings = EQSettings(bands: bands, range: EQRange(low: 100, high: 20_000))
        #expect(!settings.effectiveBands[0].isEnabled)
        #expect(settings.effectiveBands[2].isEnabled)
        #expect(settings.bands[0].isEnabled)
        #expect(!settings.bandsInRange[0].isEnabled)
        settings.amount = 0.5
        #expect(settings.effectiveBands[2].gainDB == 3)
        #expect(!settings.effectiveBands[0].isEnabled)
    }

    @Test("Settings saved before the range existed load with it off")
    func decodesWithoutRange() throws {
        let saved = try JSONEncoder().encode(EQSettings(range: EQRange(low: 100, high: 10_000)))
        var object = try #require(try JSONSerialization.jsonObject(with: saved) as? [String: Any])
        object.removeValue(forKey: "range")
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(EQSettings.self, from: data).range == .full)
    }

    @Test("The range survives encoding")
    func rangeRoundTrips() throws {
        let settings = EQSettings(range: EQRange(low: 80, high: 12_000))
        let back = try JSONDecoder().decode(EQSettings.self,
                                            from: JSONEncoder().encode(settings))
        #expect(back.range == settings.range)
    }
}
