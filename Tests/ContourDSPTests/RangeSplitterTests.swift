import Foundation
import Testing
@testable import ContourDSP

@Suite("Range splitter")
struct RangeSplitterTests {

    let sampleRate = 48_000.0
    let block = 512

    /// Runs a sine through the splitter block by block. `merge` false leaves
    /// only the middle part. Returns input and output.
    private func run(_ splitter: RangeSplitter,
                     frequency: Double,
                     seconds: Double,
                     merge: Bool = true,
                     startFrame: Int = 0) -> (input: [Float], output: [Float]) {
        let frames = Int(seconds * sampleRate) / block * block
        var input = [Float](repeating: 0, count: frames)
        for n in 0..<frames {
            input[n] = Float(0.5 * sin(2 * Double.pi * frequency * Double(n + startFrame) / sampleRate))
        }
        var left = input, right = input
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                var offset = 0
                while offset < frames {
                    let lp = l.baseAddress! + offset, rp = r.baseAddress! + offset
                    if splitter.split(left: lp, right: rp, frames: block), merge {
                        splitter.merge(left: lp, right: rp, frames: block)
                    }
                    offset += block
                }
            }
        }
        #expect(left == right)
        return (input, left)
    }

    private func rmsDB(_ samples: ArraySlice<Float>) -> Double {
        let power = samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count)
        return 10 * log10(power)
    }

    private func tail(_ samples: [Float]) -> ArraySlice<Float> {
        samples.suffix(Int(0.5 * sampleRate))
    }

    @Test("Never switched on, it stays idle and touches nothing")
    func idleWhenNeverActive() {
        let splitter = RangeSplitter(maximumFrames: block)
        var left = [Float](repeating: 0.25, count: block)
        var right = left
        let didSplit = splitter.split(left: &left, right: &right, frames: block)
        #expect(!didSplit)
        #expect(left == [Float](repeating: 0.25, count: block))
    }

    @Test("Split then merge with nothing between is flat")
    func splitPlusMergeIsFlat() {
        let splitter = RangeSplitter(maximumFrames: block)
        splitter.setTargets(RangeCrossover.sections(for: EQRange(low: 100, high: 5_000),
                                                    sampleRate: sampleRate))
        let (input, output) = run(splitter, frequency: 1_000, seconds: 2)
        #expect(abs(rmsDB(tail(output)) - rmsDB(tail(input))) < 0.05)
    }

    @Test("The middle part leaves out what is below the range")
    func midPartIsBandLimited() {
        let splitter = RangeSplitter(maximumFrames: block)
        splitter.setTargets(RangeCrossover.sections(for: EQRange(low: 100, high: 5_000),
                                                    sampleRate: sampleRate))
        let (input, output) = run(splitter, frequency: 30, seconds: 2, merge: false)
        #expect(rmsDB(tail(output)) < rmsDB(tail(input)) - 30)
    }

    @Test("Switched off, it settles back to idle and passes audio untouched")
    func goesIdleAfterSwitchingOff() {
        let splitter = RangeSplitter(maximumFrames: block)
        splitter.setTargets(RangeCrossover.sections(for: EQRange(low: 100, high: 5_000),
                                                    sampleRate: sampleRate))
        _ = run(splitter, frequency: 1_000, seconds: 0.5)
        splitter.setTargets(RangeCrossover.off)
        _ = run(splitter, frequency: 1_000, seconds: Double(16_384 + 512) / sampleRate)

        var left = [Float](repeating: 0.25, count: block)
        var right = left
        #expect(!splitter.split(left: &left, right: &right, frames: block))
        #expect(left == [Float](repeating: 0.25, count: block))
    }

    private func largestStep(_ samples: [Float]) -> Float {
        zip(samples, samples.dropFirst()).map { abs($1 - $0) }.max() ?? 0
    }

    // 200 Hz at 0.5 moves at most ~0.013 per sample. The switch lands at frame
    // 4608, which is not a whole number of 200 Hz cycles.
    @Test("Switching on mid-cycle at a low frequency does not click")
    func switchOnLowFrequencyIsSmooth() {
        let splitter = RangeSplitter(maximumFrames: block)
        let (_, before) = run(splitter, frequency: 200, seconds: 0.1)
        splitter.setTargets(RangeCrossover.sections(for: EQRange(low: 100, high: 5_000),
                                                    sampleRate: sampleRate))
        let (_, after) = run(splitter, frequency: 200, seconds: 0.1, startFrame: before.count)
        #expect(largestStep(before + after) < 0.03)
    }

    @Test("Switching off mid-cycle at a low frequency does not click")
    func switchOffLowFrequencyIsSmooth() {
        let splitter = RangeSplitter(maximumFrames: block)
        splitter.setTargets(RangeCrossover.sections(for: EQRange(low: 100, high: 5_000),
                                                    sampleRate: sampleRate))
        let (_, before) = run(splitter, frequency: 200, seconds: 0.5)
        splitter.setTargets(RangeCrossover.off)
        let (_, after) = run(splitter, frequency: 200, seconds: 0.5, startFrame: before.count)
        #expect(largestStep(Array(before.suffix(4_800)) + after) < 0.03)
    }

    @Test("Moving a line while playing does not jump")
    func movingLineIsSmooth() {
        let splitter = RangeSplitter(maximumFrames: block)
        splitter.setTargets(RangeCrossover.sections(for: EQRange(low: 100, high: 5_000),
                                                    sampleRate: sampleRate))
        let (_, before) = run(splitter, frequency: 200, seconds: 0.5)
        splitter.setTargets(RangeCrossover.sections(for: EQRange(low: 400, high: 5_000),
                                                    sampleRate: sampleRate))
        let (_, after) = run(splitter, frequency: 200, seconds: 0.2, startFrame: before.count)
        #expect(largestStep(Array(before.suffix(4_800)) + after) < 0.03)
    }

    // 1 kHz at 0.5 moves at most ~0.065 per sample.
    @Test("Bringing in the second line while playing does not jump")
    func secondSideIsSmooth() {
        let splitter = RangeSplitter(maximumFrames: block)
        splitter.setTargets(RangeCrossover.sections(for: EQRange(low: 100, high: 20_000),
                                                    sampleRate: sampleRate))
        let (_, before) = run(splitter, frequency: 1_000, seconds: 0.5)
        splitter.setTargets(RangeCrossover.sections(for: EQRange(low: 100, high: 4_000),
                                                    sampleRate: sampleRate))
        let (_, after) = run(splitter, frequency: 1_000, seconds: 0.2, startFrame: before.count)
        #expect(largestStep(Array(before.suffix(4_800)) + after) < 0.08)
    }

    @Test("Switching on from idle does not click")
    func resumeFromIdleIsSmooth() {
        let splitter = RangeSplitter(maximumFrames: block)
        let (_, before) = run(splitter, frequency: 1_000, seconds: 0.1)
        splitter.setTargets(RangeCrossover.sections(for: EQRange(low: 100, high: 5_000),
                                                    sampleRate: sampleRate))
        let (_, after) = run(splitter, frequency: 1_000, seconds: 0.1, startFrame: before.count)
        // A 0.5 sine at 1 kHz moves at most ~0.066 per sample; a click jumps.
        let joined = before + after
        let largestStep = zip(joined, joined.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        #expect(largestStep < 0.1)
    }
}
