import Accelerate
import Foundation

/// The realtime side of `RangeCrossover`: splits a stereo block so only the
/// middle part goes through the EQ, then adds the outside parts back.
///
///     let didSplit = splitter.split(left:right:frames:)   // left/right now hold the middle
///     kernel.process(left:right:frames:)
///     if didSplit { splitter.merge(left:right:frames:) }  // adds low + high back
///
/// Five vDSP cascades over the crossover's section order: the low side is
/// low-pass (0–1) and rest (3–4) from the input; the high side is the allpass
/// (2) on the low part, and mid (5–6) and high (7–8) from rest. Filtering is in
/// Double, since crossovers near 20 Hz are noisy in Float.
///
/// **Each side fades as a signal, not as coefficients.** A side switching on
/// or off crossfades over `fadeFrames` between "split here" and "not split
/// here", with its filters already at their real settings. Ramping the
/// coefficients from the off sections instead passes through blends that are
/// not crossovers at all, and audibly jumps. The fade is linear because both
/// ends carry the same signal, as in the master bypass.
///
/// **Line moves ramp the coefficients**, by hand, every `chunk` frames.
/// `vDSP_biquadm_SetTargetsDoubleD` would be the obvious call, but on a Double
/// setup it does not ramp: it lands on the target at the next sample. Each step
/// is a convex blend of two stable sections, so every one in between is stable.
///
/// **Idle.** With both sides off and faded out the splitter does nothing at
/// all, so a chain that never uses a range pays nothing for it.
public final class RangeSplitter: @unchecked Sendable {

    public let maximumFrames: Int

    private static let channels = 2
    /// Doubles in one flattened coefficient set.
    private static let flatCount = RangeCrossover.sectionCount * channels * 5
    /// Frames between coefficient ramp steps: short enough that one step is
    /// inaudible.
    private static let chunk = 32
    /// Fraction of the remaining distance left after one chunk: 0.995 per
    /// frame, `EQKernel`'s intended rate.
    private static let chunkRetention = pow(0.995, Double(chunk))
    private static let arrivalThreshold = 1e-9
    /// ~21 ms at 48 kHz.
    private static let fadeFrames = 1_024.0
    /// Six stereo buffers: input, low, rest, delayed low, mid, high.
    private static let bufferCount = 6

    private let lowPassSetup: vDSP_biquadm_SetupD
    private let restSetup: vDSP_biquadm_SetupD
    private let allPassSetup: vDSP_biquadm_SetupD
    private let midSetup: vDSP_biquadm_SetupD
    private let highSetup: vDSP_biquadm_SetupD

    private let current: UnsafeMutablePointer<Double>
    private let target: UnsafeMutablePointer<Double>
    private let scratch: UnsafeMutablePointer<Double>
    /// low + high, as Float, waiting for `merge`.
    private let outside: UnsafeMutablePointer<Float>
    private let pointers: UnsafeMutablePointer<UnsafeMutablePointer<Double>>
    /// `pointers`, advanced to the chunk being filtered.
    private let chunkPointers: UnsafeMutablePointer<UnsafeMutablePointer<Double>>

    /// Touched only by the realtime thread.
    private var isIdle = true
    private var isRamping = false
    private var lowWanted = false
    private var highWanted = false
    /// How much of each side's split is heard, 0…1.
    private var lowMix = 0.0
    private var highMix = 0.0

    public init(maximumFrames: Int) {
        self.maximumFrames = maximumFrames
        let channels = Self.channels

        let off = EQKernel.flatten(RangeCrossover.off,
                                   sections: RangeCrossover.sectionCount,
                                   channels: channels)
        let currentStorage = UnsafeMutablePointer<Double>.allocate(capacity: Self.flatCount)
        let targetStorage = UnsafeMutablePointer<Double>.allocate(capacity: Self.flatCount)
        off.withUnsafeBufferPointer {
            currentStorage.initialize(from: $0.baseAddress!, count: Self.flatCount)
            targetStorage.initialize(from: $0.baseAddress!, count: Self.flatCount)
        }
        current = currentStorage
        target = targetStorage

        let buffers = Self.bufferCount
        scratch = .allocate(capacity: buffers * channels * maximumFrames)
        scratch.initialize(repeating: 0, count: buffers * channels * maximumFrames)
        outside = .allocate(capacity: channels * maximumFrames)
        outside.initialize(repeating: 0, count: channels * maximumFrames)
        pointers = .allocate(capacity: buffers * channels)
        for index in 0..<(buffers * channels) {
            (pointers + index).initialize(to: scratch + index * maximumFrames)
        }
        chunkPointers = .allocate(capacity: buffers * channels)
        chunkPointers.initialize(from: pointers, count: buffers * channels)

        let start = UnsafePointer(currentStorage)
        let count = vDSP_Length(channels)
        lowPassSetup = vDSP_biquadm_CreateSetupD(start + Self.offset(0), 2, count)!
        allPassSetup = vDSP_biquadm_CreateSetupD(start + Self.offset(2), 1, count)!
        restSetup = vDSP_biquadm_CreateSetupD(start + Self.offset(3), 2, count)!
        midSetup = vDSP_biquadm_CreateSetupD(start + Self.offset(5), 2, count)!
        highSetup = vDSP_biquadm_CreateSetupD(start + Self.offset(7), 2, count)!
    }

    deinit {
        vDSP_biquadm_DestroySetupD(lowPassSetup)
        vDSP_biquadm_DestroySetupD(allPassSetup)
        vDSP_biquadm_DestroySetupD(restSetup)
        vDSP_biquadm_DestroySetupD(midSetup)
        vDSP_biquadm_DestroySetupD(highSetup)
        current.deallocate()
        target.deallocate()
        scratch.deallocate()
        outside.deallocate()
        pointers.deallocate()
        chunkPointers.deallocate()
    }

    // MARK: - Coefficients

    private static func isLowSection(_ section: Int) -> Bool {
        section == 0 || section == 1 || section == 3 || section == 4
    }

    /// Realtime-safe: takes a flattened set (`EQKernel.flatten` order) of
    /// `RangeCrossover.sectionCount` sections and allocates nothing.
    public func setTargets(raw coefficients: UnsafePointer<Double>) {
        // A side is built when its outer branch is not silent.
        let low = coefficients[Self.offset(0)] != 0
        let high = coefficients[Self.offset(7)] != 0
        let lowStartsSilent = low && lowMix == 0
        let highStartsSilent = high && highMix == 0

        for section in 0..<RangeCrossover.sectionCount {
            let isLow = Self.isLowSection(section)
            // A side being switched off keeps the filters it has and fades out.
            guard isLow ? low : high else { continue }
            let first = Self.offset(section), count = Self.channels * 5
            (target + first).update(from: coefficients + first, count: count)
            if isLow ? lowStartsSilent : highStartsSilent {
                // Not heard yet, so take the new settings at once; the fade
                // covers whatever the filters make of the change.
                (current + first).update(from: coefficients + first, count: count)
            }
        }
        if lowStartsSilent { resetLow() }
        if highStartsSilent { resetHigh() }
        if lowStartsSilent || highStartsSilent { apply(UnsafePointer(current), keepingState: false) }

        lowWanted = low
        highWanted = high
        isRamping = true
        if low || high { isIdle = false }
    }

    /// For tests and setup. Allocates — never call on the audio thread.
    public func setTargets(_ sections: [BiquadCoefficients]) {
        let flat = EQKernel.flatten(sections,
                                    sections: RangeCrossover.sectionCount,
                                    channels: Self.channels)
        flat.withUnsafeBufferPointer { setTargets(raw: $0.baseAddress!) }
    }

    /// Clears filter history. No allocation, so safe on the realtime thread.
    public func reset() {
        resetLow()
        resetHigh()
    }

    private func resetLow() {
        vDSP_biquadm_ResetStateD(lowPassSetup)
        vDSP_biquadm_ResetStateD(restSetup)
    }

    private func resetHigh() {
        vDSP_biquadm_ResetStateD(allPassSetup)
        vDSP_biquadm_ResetStateD(midSetup)
        vDSP_biquadm_ResetStateD(highSetup)
    }

    /// Where section `index` starts in a flattened set.
    private static func offset(_ section: Int) -> Int { section * channels * 5 }

    /// One ramp step: `current` moves toward `target` and is applied. Lands
    /// exactly on the target once within `arrivalThreshold`.
    private func stepRamp() {
        var largest = 0.0
        for index in 0..<Self.flatCount {
            let distance = target[index] - current[index]
            largest = max(largest, abs(distance))
            current[index] = target[index] - distance * Self.chunkRetention
        }
        if largest < Self.arrivalThreshold {
            current.update(from: target, count: Self.flatCount)
            isRamping = false
        }
        apply(UnsafePointer(current), keepingState: true)
    }

    // Written out per cascade rather than looped over a list: a literal array
    // here would allocate on the audio thread.
    private func apply(_ coefficients: UnsafePointer<Double>, keepingState: Bool) {
        apply(coefficients + Self.offset(0), sections: 2, to: lowPassSetup, keepingState)
        apply(coefficients + Self.offset(2), sections: 1, to: allPassSetup, keepingState)
        apply(coefficients + Self.offset(3), sections: 2, to: restSetup, keepingState)
        apply(coefficients + Self.offset(5), sections: 2, to: midSetup, keepingState)
        apply(coefficients + Self.offset(7), sections: 2, to: highSetup, keepingState)
    }

    /// `SetCoefficientsDoubleD` clears the filter history — measured: re-applying
    /// identical coefficients mid-signal jumped by 0.24 on a 0.5 sine — so it is
    /// used only where the history was just reset anyway. Everywhere else
    /// `SetTargetsDoubleD`, which keeps the history and, on a Double setup,
    /// lands on the target at once; the ramp comes from calling it per chunk.
    private func apply(_ start: UnsafePointer<Double>,
                       sections: Int,
                       to setup: vDSP_biquadm_SetupD,
                       _ keepingState: Bool) {
        let channels = vDSP_Length(Self.channels)
        if keepingState {
            vDSP_biquadm_SetTargetsDoubleD(setup, start, 0, 0, 0, 0,
                                           vDSP_Length(sections), channels)
        } else {
            vDSP_biquadm_SetCoefficientsDoubleD(setup, start, 0, 0,
                                                vDSP_Length(sections), channels)
        }
    }

    // MARK: - Processing

    /// Replaces left/right with the middle part and holds the rest for `merge`.
    /// Returns false, having touched nothing, while idle.
    public func split(left: UnsafeMutablePointer<Float>,
                      right: UnsafeMutablePointer<Float>,
                      frames: Int) -> Bool {
        guard !isIdle, frames > 0, frames <= maximumFrames else { return false }
        if !lowWanted, !highWanted, lowMix == 0, highMix == 0 {
            // Both sides faded out: the output is the input, so stop running.
            isIdle = true
            return false
        }
        let count = vDSP_Length(frames)
        let input = pointers, outsideParts = pointers + 2, mid = pointers + 8

        vDSP_vspdp(left, 1, input[0], 1, count)
        vDSP_vspdp(right, 1, input[1], 1, count)

        var start = 0
        while start < frames {
            let length = min(Self.chunk, frames - start)
            if isRamping { stepRamp() }
            for index in 0..<(Self.bufferCount * Self.channels) {
                chunkPointers[index] = pointers[index] + start
            }
            process(frames: length)
            start += length
        }

        for channel in 0..<Self.channels {
            vDSP_vdpsp(outsideParts[channel], 1, outside + channel * maximumFrames, 1, count)
        }
        vDSP_vdpsp(mid[0], 1, left, 1, count)
        vDSP_vdpsp(mid[1], 1, right, 1, count)
        return true
    }

    /// One chunk. Leaves the middle part in the mid buffers and low + high in
    /// the low buffers.
    private func process(frames length: Int) {
        let count = vDSP_Length(length)
        let input = chunkPointers, low = chunkPointers + 2, rest = chunkPointers + 4
        let delayed = chunkPointers + 6, mid = chunkPointers + 8, high = chunkPointers + 10

        input.withMemoryRebound(to: UnsafePointer<Double>.self, capacity: 2) { input in
            vDSP_biquadmD(lowPassSetup, input, 1, low, 1, count)
            vDSP_biquadmD(restSetup, input, 1, rest, 1, count)
        }
        // Low side, faded by a: low = a·LP(x), rest = (1−a)·x + a·HP(x).
        let lowStep = (lowWanted ? 1 : -1) / Self.fadeFrames
        for n in 0..<length {
            lowMix = min(max(lowMix + lowStep, 0), 1)
            for channel in 0..<Self.channels {
                let x = input[channel][n]
                low[channel][n] *= lowMix
                rest[channel][n] = x + lowMix * (rest[channel][n] - x)
            }
        }

        low.withMemoryRebound(to: UnsafePointer<Double>.self, capacity: 2) { low in
            vDSP_biquadmD(allPassSetup, low, 1, delayed, 1, count)
        }
        rest.withMemoryRebound(to: UnsafePointer<Double>.self, capacity: 2) { rest in
            vDSP_biquadmD(midSetup, rest, 1, mid, 1, count)
            vDSP_biquadmD(highSetup, rest, 1, high, 1, count)
        }
        // High side, faded by b: mid = (1−b)·rest + b·LP(rest), high = b·HP(rest),
        // and the low part moves onto the allpass by the same b.
        let highStep = (highWanted ? 1 : -1) / Self.fadeFrames
        for n in 0..<length {
            highMix = min(max(highMix + highStep, 0), 1)
            for channel in 0..<Self.channels {
                let r = rest[channel][n]
                mid[channel][n] = r + highMix * (mid[channel][n] - r)
                let l = low[channel][n]
                low[channel][n] = l + highMix * (delayed[channel][n] - l + high[channel][n])
            }
        }
    }

    /// Adds back what `split` held. Only after a `split` that returned true.
    public func merge(left: UnsafeMutablePointer<Float>,
                      right: UnsafeMutablePointer<Float>,
                      frames: Int) {
        guard frames > 0, frames <= maximumFrames else { return }
        let count = vDSP_Length(frames)
        vDSP_vadd(left, 1, outside, 1, left, 1, count)
        vDSP_vadd(right, 1, outside + maximumFrames, 1, right, 1, count)
    }
}
