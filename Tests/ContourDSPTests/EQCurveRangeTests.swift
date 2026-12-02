import Foundation
import Testing
@testable import ContourDSP

@Suite("Curve and level follow the range")
struct EQCurveRangeTests {

    let sampleRate = 48_000.0

    private var shelf: [EQBand] {
        var bands = EQBand.defaultBands.map { band -> EQBand in
            var off = band
            off.isEnabled = false
            return off
        }
        bands[1] = EQBand(id: 1, type: .lowShelf, frequency: 300, gainDB: 6, q: 0.7,
                          isEnabled: true)
        return bands
    }

    private func nearest(_ frequency: Double, in cache: EQCurveCache) -> Int {
        cache.frequencies.indices.min {
            abs(log(cache.frequencies[$0] / frequency)) < abs(log(cache.frequencies[$1] / frequency))
        }!
    }

    @Test("The drawn curve fades to 0 dB outside the range")
    func compositeShowsTheFade() {
        let ranged = EQCurveCache(sampleRate: sampleRate)
        ranged.rebuild(bands: shelf, adaptiveQ: false,
                       range: EQRange(low: 200, high: 20_000))
        let plain = EQCurveCache(sampleRate: sampleRate)
        plain.rebuild(bands: shelf, adaptiveQ: false)

        let low = nearest(30, in: ranged)
        #expect(plain.composite[low] > 5)
        #expect(abs(ranged.composite[low]) < 0.5)
        let mid = nearest(1_000, in: ranged)
        #expect(abs(ranged.composite[mid] - plain.composite[mid]) < 0.3)
    }

    @Test("Range off draws exactly today's curve")
    func inactiveRangeIsUnchanged() {
        let ranged = EQCurveCache(sampleRate: sampleRate)
        ranged.rebuild(bands: shelf, adaptiveQ: false, range: .full)
        let plain = EQCurveCache(sampleRate: sampleRate)
        plain.rebuild(bands: shelf, adaptiveQ: false)
        #expect(ranged.composite == plain.composite)
    }

    @Test("A drag after a ranged rebuild keeps the range")
    func updateKeepsTheRange() {
        let cache = EQCurveCache(sampleRate: sampleRate)
        cache.rebuild(bands: shelf, adaptiveQ: false, range: EQRange(low: 200, high: 20_000))
        var moved = shelf[1]
        moved.gainDB = 9
        cache.update(bandAt: 1, band: moved, adaptiveQ: false)
        #expect(abs(cache.composite[nearest(30, in: cache)]) < 0.7)
    }

    private var boostedBelowRange: EQSettings {
        var bands = shelf
        bands[1].isEnabled = false
        bands[2] = EQBand(id: 2, type: .bell, frequency: 50, gainDB: 12, q: 1, isEnabled: true)
        return EQSettings(bands: bands, range: EQRange(low: 100, high: 20_000))
    }

    @Test("A boost outside the range counts toward trim only as far as it reaches in")
    func boostOutsideRangeCountsOnlyInside() {
        let settings = boostedBelowRange
        let ranged = EQCurveCache.maximumBoostDB(settings: settings, sampleRate: sampleRate)
        // Measured 0.82 dB: the bell's skirt above the line, through the fade.
        #expect(ranged > 0.3)
        #expect(ranged < 2)
        var unranged = settings
        unranged.range = .full
        #expect(EQCurveCache.maximumBoostDB(settings: unranged, sampleRate: sampleRate) > 11)
    }

    @Test("Average gain for Match sees the range")
    func averageGainSeesTheRange() {
        let settings = boostedBelowRange
        #expect(abs(EQCurveCache.averageGainDB(settings: settings, sampleRate: sampleRate)) < 0.5)
        var unranged = settings
        unranged.range = .full
        #expect(EQCurveCache.averageGainDB(settings: unranged, sampleRate: sampleRate) > 1)
    }

    @Test("The level measures see the fade of bands inside the range")
    func boostNearLineIsFaded() {
        let settings = EQSettings(bands: shelf, range: EQRange(low: 200, high: 20_000))
        let ranged = EQCurveCache.maximumBoostDB(settings: settings, sampleRate: sampleRate)
        let plain = EQCurveCache.maximumBoostDB(bands: shelf, adaptiveQ: false,
                                                sampleRate: sampleRate)
        #expect(ranged < plain - 0.5)
    }
}
