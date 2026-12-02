import Accelerate
import Foundation

/// The realtime side of `RangeCrossover`: splits a stereo block so only the
/// middle part goes through the EQ, then adds the outside parts back.
///
///     let didSplit = splitter.split(left:right:frames:)   // left/right now hold the middle
///     kernel.process(left:right:frames:)
///     if didSplit { splitter.merge(left:right:frames:) }  // adds low + high back
///
/// Four vDSP cascades over the crossover's fixed section order: low (0–2) and
/// rest (3–4) from the input, mid (5–6) and high (7–8) from rest. Filtering is
/// in Double, since crossovers near 20 Hz are noisy in Float.
///
/// **Idle.** With the range off the splitter does nothing at all, so a chain
/// that never uses a range pays nothing for it. Switching off ramps the
/// sections to `RangeCrossover.off`, which is exact passthrough, and only once
/// that ramp has had `settleFrames` to finish does `split` stop running.
/// Switching on from idle starts from that same passthrough, with the filter
/// state cleared, and ramps from there — so neither direction clicks.
public final class RangeSplitter: @unchecked Sendable {

    public static let settleFrames = 16_384
    public let maximumFrames: Int

    private static let channels = 2
    /// Doubles in one flattened coefficient set.
    private static let flatCount = RangeCrossover.sectionCount * channels * 5
    /// Same as `EQKernel`, so the crossover moves at the speed the bands do.
    private static let interpolationRate = 0.995
    private static let interpolationThreshold = 1e-9

    private let lowSetup: vDSP_biquadm_SetupD
    private let restSetup: vDSP_biquadm_SetupD
    private let midSetup: vDSP_biquadm_SetupD
    private let highSetup: vDSP_biquadm_SetupD

    private let offCoefficients: UnsafeMutablePointer<Double>
    private let scratch: UnsafeMutablePointer<Double>
    /// low + high, as Float, waiting for `merge`.
    private let outside: UnsafeMutablePointer<Float>
    private let pointers: UnsafeMutablePointer<UnsafeMutablePointer<Double>>

    /// Touched only by the realtime thread.
    private var isIdle = true
    private var targetIsOff = true
    private var framesSinceOff = 0

    public init(maximumFrames: Int) {
        self.maximumFrames = maximumFrames
        let channels = Self.channels

        let offStorage = UnsafeMutablePointer<Double>.allocate(capacity: Self.flatCount)
        let off = EQKernel.flatten(RangeCrossover.off,
                                   sections: RangeCrossover.sectionCount,
                                   channels: channels)
        off.withUnsafeBufferPointer {
            offStorage.initialize(from: $0.baseAddress!, count: Self.flatCount)
        }
        offCoefficients = offStorage

        // Five stereo buffers: input, low, rest, mid, high.
        let buffers = 5
        scratch = .allocate(capacity: buffers * channels * maximumFrames)
        scratch.initialize(repeating: 0, count: buffers * channels * maximumFrames)
        outside = .allocate(capacity: channels * maximumFrames)
        outside.initialize(repeating: 0, count: channels * maximumFrames)
        pointers = .allocate(capacity: buffers * channels)
        for index in 0..<(buffers * channels) {
            (pointers + index).initialize(to: scratch + index * maximumFrames)
        }

        let start = UnsafePointer(offCoefficients)
        lowSetup = vDSP_biquadm_CreateSetupD(start + Self.offset(0), 3, vDSP_Length(channels))!
        restSetup = vDSP_biquadm_CreateSetupD(start + Self.offset(3), 2, vDSP_Length(channels))!
        midSetup = vDSP_biquadm_CreateSetupD(start + Self.offset(5), 2, vDSP_Length(channels))!
        highSetup = vDSP_biquadm_CreateSetupD(start + Self.offset(7), 2, vDSP_Length(channels))!
    }

    deinit {
        vDSP_biquadm_DestroySetupD(lowSetup)
        vDSP_biquadm_DestroySetupD(restSetup)
        vDSP_biquadm_DestroySetupD(midSetup)
        vDSP_biquadm_DestroySetupD(highSetup)
        offCoefficients.deallocate()
        scratch.deallocate()
        outside.deallocate()
        pointers.deallocate()
    }

    // MARK: - Coefficients

    /// Realtime-safe: takes a flattened set (`EQKernel.flatten` order) of
    /// `RangeCrossover.sectionCount` sections and allocates nothing.
    public func setTargets(raw coefficients: UnsafePointer<Double>) {
        var off = true
        for index in 0..<Self.flatCount where coefficients[index] != offCoefficients[index] {
            off = false
            break
        }
        targetIsOff = off

        if isIdle {
            guard !off else { return }
            // Resume from exact passthrough with no history, then ramp.
            reset()
            apply(UnsafePointer(offCoefficients), ramped: false)
            isIdle = false
        }
        if off { framesSinceOff = 0 }
        apply(coefficients, ramped: true)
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
        vDSP_biquadm_ResetStateD(lowSetup)
        vDSP_biquadm_ResetStateD(restSetup)
        vDSP_biquadm_ResetStateD(midSetup)
        vDSP_biquadm_ResetStateD(highSetup)
    }

    /// Where section `index` starts in a flattened set.
    private static func offset(_ section: Int) -> Int { section * channels * 5 }

    // Written out per cascade rather than looped over a list: a literal array
    // here would allocate on the audio thread.
    private func apply(_ coefficients: UnsafePointer<Double>, ramped: Bool) {
        apply(coefficients + Self.offset(0), sections: 3, to: lowSetup, ramped: ramped)
        apply(coefficients + Self.offset(3), sections: 2, to: restSetup, ramped: ramped)
        apply(coefficients + Self.offset(5), sections: 2, to: midSetup, ramped: ramped)
        apply(coefficients + Self.offset(7), sections: 2, to: highSetup, ramped: ramped)
    }

    private func apply(_ start: UnsafePointer<Double>,
                       sections: Int,
                       to setup: vDSP_biquadm_SetupD,
                       ramped: Bool) {
        let channels = vDSP_Length(Self.channels)
        if ramped {
            vDSP_biquadm_SetTargetsDoubleD(setup, start,
                                           Self.interpolationRate,
                                           Self.interpolationThreshold,
                                           0, 0, vDSP_Length(sections), channels)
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
        if targetIsOff {
            framesSinceOff += frames
            if framesSinceOff >= Self.settleFrames {
                isIdle = true
                return false
            }
        }
        let count = vDSP_Length(frames)
        let input = pointers, low = pointers + 2, rest = pointers + 4
        let mid = pointers + 6, high = pointers + 8

        vDSP_vspdp(left, 1, input[0], 1, count)
        vDSP_vspdp(right, 1, input[1], 1, count)

        input.withMemoryRebound(to: UnsafePointer<Double>.self, capacity: 2) { input in
            vDSP_biquadmD(lowSetup, input, 1, low, 1, count)
            vDSP_biquadmD(restSetup, input, 1, rest, 1, count)
        }
        rest.withMemoryRebound(to: UnsafePointer<Double>.self, capacity: 2) { rest in
            vDSP_biquadmD(midSetup, rest, 1, mid, 1, count)
            vDSP_biquadmD(highSetup, rest, 1, high, 1, count)
        }

        for channel in 0..<Self.channels {
            vDSP_vaddD(low[channel], 1, high[channel], 1, low[channel], 1, count)
            vDSP_vdpsp(low[channel], 1, outside + channel * maximumFrames, 1, count)
        }
        vDSP_vdpsp(mid[0], 1, left, 1, count)
        vDSP_vdpsp(mid[1], 1, right, 1, count)
        return true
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
