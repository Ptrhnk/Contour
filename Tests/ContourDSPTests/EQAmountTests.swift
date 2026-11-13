import Foundation
import Testing
@testable import ContourDSP

@Suite("Amount scales the curve")
struct EQAmountTests {

    let sampleRate = 48_000.0

    private func settings(amount: Double) -> EQSettings {
        var bands = EQBand.defaultBands
        bands[0].isEnabled = true                         // low cut
        bands[1].isEnabled = true; bands[1].gainDB = 4    // low shelf
        bands[2].gainDB = 6                               // bell
        bands[3].gainDB = -8                              // bell
        bands[9].isEnabled = true                         // high cut
        return EQSettings(bands: bands, amount: amount)
    }

    @Test("Bells and shelves scale; cuts keep everything")
    func scalesGainBandsOnly() {
        let full = settings(amount: 1)
        let half = settings(amount: 0.5).effectiveBands

        #expect(half[1].gainDB == 2)
        #expect(half[2].gainDB == 3)
        #expect(half[3].gainDB == -4)
        #expect(half[0] == full.bands[0])
        #expect(half[9] == full.bands[9])
        #expect(zip(half, full.bands).allSatisfy { $0.frequency == $1.frequency && $0.q == $1.q })
    }

    @Test("100% is the curve as drawn")
    func unityIsIdentity() {
        let full = settings(amount: 1)
        #expect(full.effectiveBands == full.bands)
    }

    @Test("150% of a +15 dB bell is +22.5 dB, not clipped back to the band range")
    func overdriveIsNotClamped() {
        var bands = EQBand.defaultBands.map { band -> EQBand in
            var band = band
            band.isEnabled = false
            return band
        }
        bands[2].isEnabled = true
        bands[2].gainDB = 15
        let scaled = EQSettings(bands: bands, amount: 1.5)

        let peak = EQCurveCache.maximumBoostDB(bands: scaled.effectiveBands,
                                               adaptiveQ: false,
                                               sampleRate: sampleRate,
                                               pointCount: 512)
        #expect(abs(peak - 22.5) < 0.3, "got \(peak)")
    }

    @Test("0% leaves no boost")
    func zeroIsFlat() {
        let peak = EQCurveCache.maximumBoostDB(bands: settings(amount: 0).effectiveBands,
                                               adaptiveQ: false,
                                               sampleRate: sampleRate)
        #expect(abs(peak) < 0.01, "got \(peak)")
    }

    @Test("Settings saved before Amount existed load at 100%")
    func decodesLegacyAt100() throws {
        let legacy = #"{"isEnabled":true,"adaptiveQ":false,"bands":[]}"#
        let decoded = try JSONDecoder().decode(EQSettings.self, from: Data(legacy.utf8))
        #expect(decoded.amount == 1)
    }

    @Test("Amount round-trips")
    func roundTrips() throws {
        let original = settings(amount: 0.6)
        let decoded = try JSONDecoder().decode(EQSettings.self,
                                               from: JSONEncoder().encode(original))
        #expect(decoded.amount == 0.6)
    }
}
