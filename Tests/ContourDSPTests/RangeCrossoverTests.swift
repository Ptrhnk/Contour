import Foundation
import Testing
@testable import ContourDSP

@Suite("Range crossover")
struct RangeCrossoverTests {

    let sampleRate = 48_000.0

    private var grid: [Double] {
        (0..<200).map { pow(10, log10(20.0) + Double($0) / 199 * 3) }
    }

    private func eqResponse(_ bands: [EQBand], at frequency: Double) -> Complex {
        bands.reduce(Complex.one) { product, band in
            product * EQDesign.coefficients(for: band, sampleRate: sampleRate)
                .response(atNormalizedFrequency: frequency / sampleRate)
        }
    }

    private func networkDB(_ range: EQRange, _ bands: [EQBand], at frequency: Double) -> Double {
        let sections = RangeCrossover.sections(for: range, sampleRate: sampleRate)
        let total = RangeCrossover.response(sections: sections,
                                            eq: eqResponse(bands, at: frequency),
                                            normalizedFrequency: frequency / sampleRate)
        return 20 * log10(total.magnitude)
    }

    private func db(_ bands: [EQBand], at frequency: Double) -> Double {
        20 * log10(eqResponse(bands, at: frequency).magnitude)
    }

    @Test("With a flat EQ the three parts sum to flat")
    func flatEQSumsFlat() {
        let range = EQRange(low: 100, high: 5_000)
        for frequency in grid {
            #expect(abs(networkDB(range, [], at: frequency)) < 0.01)
        }
    }

    @Test("Inside the range the curve applies as drawn")
    func insideRangeMatchesCurve() {
        let bell = [EQBand(id: 0, type: .bell, frequency: 1_000, gainDB: 6, q: 1, isEnabled: true)]
        let range = EQRange(low: 100, high: 10_000)
        #expect(abs(networkDB(range, bell, at: 1_000) - db(bell, at: 1_000)) < 0.2)
    }

    @Test("Far outside the range the EQ has no effect")
    func outsideRangeIsFlat() {
        let shelf = [EQBand(id: 0, type: .lowShelf, frequency: 300, gainDB: 6, q: 0.7,
                            isEnabled: true)]
        #expect(db(shelf, at: 30) > 5)
        #expect(abs(networkDB(EQRange(low: 200, high: 20_000), shelf, at: 30)) < 0.5)
    }

    @Test("Range off leaves the EQ exactly as it is")
    func offIsTheEQItself() {
        #expect(RangeCrossover.sections(for: .full, sampleRate: sampleRate) == RangeCrossover.off)
        let bell = [EQBand(id: 0, type: .bell, frequency: 1_000, gainDB: 6, q: 1, isEnabled: true)]
        for frequency in [50.0, 1_000, 12_000] {
            let eq = eqResponse(bell, at: frequency)
            let total = RangeCrossover.response(sections: RangeCrossover.off, eq: eq,
                                                normalizedFrequency: frequency / sampleRate)
            #expect(total == eq)
        }
    }

    @Test("Only the low line in use leaves the upper split unbuilt")
    func oneSidedLowOnly() {
        let sections = RangeCrossover.sections(for: EQRange(low: 100, high: 20_000),
                                               sampleRate: sampleRate)
        #expect(sections.count == RangeCrossover.sectionCount)
        #expect(sections[2] == .identity)
        #expect(sections[5] == .identity)
        #expect(sections[6] == .identity)
        #expect(sections[7] == .zero)
        #expect(sections[8] == .zero)
        #expect(sections[0] != .zero)
        #expect(sections[3] != .identity)
    }

    @Test("Stays stable at the low rates a Bluetooth headset can drop to",
          arguments: [16_000.0, 24_000.0])
    func staysStableAtLowSampleRates(rate: Double) {
        for high in [12_000.0, 15_000, 17_000, 19_000] {
            let sections = RangeCrossover.sections(for: EQRange(low: 20, high: high),
                                                   sampleRate: rate)
            for section in sections {
                #expect(abs(section.a2) < 1)
                #expect(abs(section.a1) < 1 + section.a2)
            }
        }
    }

    @Test("A disabled EQ asks for the full range, which builds no split")
    func disabledEQHasNoSplit() {
        #expect(RangeCrossover.sections(for: .full, sampleRate: sampleRate) == RangeCrossover.off)
        #expect(RangeCrossover.sections(for: EQRange(low: 100, high: 5_000), sampleRate: 0)
                == RangeCrossover.off)
    }
}
