# EQ range: apply the curve only between two lines

## Intent

Two vertical lines on the EQ curve, one near each edge, dragged to set a
frequency range. The EQ applies inside the range and leaves the signal alone
outside it. One control confines the whole curve, instead of reshaping several
bands to stop a boost spilling into the sub-bass or a correction reaching where
it is not wanted.

## Goals

- Drag a low and a high line on the curve, in the popover and the EQ window.
- Inside the range the curve applies as drawn.
- Outside the range the EQ has no effect, approximately: the curve eases to
  0 dB around each line rather than hitting a hard 0 at it. The user accepted
  this explicitly.
- The drawn curve is what is heard, fade included.

## Non-goals

- A hard edge. No finite filter can be exactly flat beyond a point while
  shaping the signal inside it; a bell's skirt always extends past its centre.
- Long FIR / linear-phase EQ. It would give a near-hard edge but means
  rewriting the EQ engine, more CPU, and added latency.
- Confining AU plugins. The range belongs to the built-in EQ only.

## Anti-goals

- Any change in sound or CPU when the range is not in use.
- Old settings or presets loading differently.

## Approaches

1. **Three-way crossover (chosen).** Linkwitz-Riley crossovers split the signal
   into low, mid, high; only the mid goes through the EQ cascade; the three
   are summed. Exact magnitude inside, smooth fade at each edge, a small
   constant phase rotation on the whole signal while in use.
2. **Difference band.** Band-pass only the EQ's difference, `x + BP(EQ(x) - x)`.
   Exact passthrough with a flat EQ, but the in-range curve is less accurate,
   increasingly so for big boosts near a line.
3. **Long FIR.** Rejected, see non-goals.

The user picked 1.

## Design

- **Model.** `EQSettings` gains `rangeLow` and `rangeHigh` in Hz, defaulting to
  20 Hz and 20 kHz. At those defaults the range is off. Decoded with
  `decodeIfPresent` and those defaults, so older settings and presets load
  unchanged. Persisted with the chain and its presets like every other EQ
  field.
- **Bands outside the range are skipped.** *Changed after trying it: bands
  stay on and the crossover decides what is heard, so a band dragged across a
  line fades out instead of dropping out. The text below is the original.* A band whose frequency lies outside
  `[rangeLow, rangeHigh]` is excluded from the cascade, the same way a
  disabled band is, and drawn greyed. Widening the range brings it back.
- **Audio.** With the range in use, LR4 crossovers split the signal, the EQ
  cascade runs on the mid band, and the low band is allpass-compensated for the
  upper crossover so the sum stays flat. With the range off, the current path
  runs exactly as today. Coefficient changes ramp as the EQ's already do.
- **Fade placement (builder's call, recorded).** Each crossover sits about half
  an octave inside its line, so the curve has mostly reached 0 dB at the line
  rather than being half-applied there. Clamp so the two crossovers cannot
  cross when the lines are close.
- **Curve.** Computed as the complex response of the whole network, so the
  drawn curve is the one heard. Auto-trim, Match and the clipping estimate read
  the same response.
- **UI.** Two full-height draggable lines on the curve in both the popover and
  the window, with the area outside them shaded.
- **AutoEq export (builder's call, recorded).** Writes only the bands inside the
  range, and says that the fade cannot be expressed in the format.

## Cost

About nine extra biquad sections per channel while in use, about the same as
the ten EQ bands: the EQ goes from ~0.3% to ~0.6% of one core, the app from
~1.7% to ~2%. Nothing when off. A few kilobytes of memory.

## Tests

- Flat EQ with the range in use: the split sums to flat magnitude.
- Inside the range the response matches the band curve.
- Outside the range the response is approximately 0 dB.
- Old records without the range fields decode with the range off.

## Left to the builder

Where the crossover lives (inside `ChainEQ` or a new DSP type in
`ContourDSP`), the exact half-octave offset and clamp, line hit-testing and
drawing style, and the tolerance used in the tests.
