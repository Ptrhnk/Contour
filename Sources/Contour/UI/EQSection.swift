import AppKit
import ContourDSP
import SwiftUI
import UniformTypeIdentifiers

/// Curve plus numeric editing for the selected band.
///
/// Numeric entry is not a nicety: transcribing a curve from AutoEq or an
/// existing EQ Eight preset needs exact values, which dragging cannot give.
struct EQSection: View {
    @Binding var settings: ChainSettings
    var sampleRate: Double

    @State private var model = EQCurveModel()
    @State private var selectedBand = 2
    @AppStorage(BandColors.storageKey) private var colorBands = false

    private var bandTint: Color { BandColors.tint(selectedBand, colored: colorBands) }

    @State private var transferMessage: String?

    /// All three the same width, so the middle knob's centre *is* the group's
    /// centre. With 60/52/48 the group centred correctly but Gain sat about six
    /// points right of it, which is exactly the sort of near-miss that reads as
    /// broken.
    private static let knobColumnWidth: CGFloat = 56

    private static let trimRange =
        Double(ChainSettings.trimRange.lowerBound)...Double(ChainSettings.trimRange.upperBound)

    /// Trim and Amount share it so their sliders start at the same x.
    private static let rowLabelWidth: CGFloat = 44

    private var band: Binding<EQBand> {
        Binding(get: { settings.eq.bands[min(selectedBand, settings.eq.bands.count - 1)] },
                set: { settings.eq.bands[min(selectedBand, settings.eq.bands.count - 1)] = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The curve has no intrinsic height any more, so the popover sets
            // one; the large window lets it fill instead.
            header
            EQCurveView(settings: $settings.eq,
                        selectedBand: $selectedBand,
                        model: model,
                        sampleRate: sampleRate)
                .frame(height: 150)
                .opacity(settings.eq.isEnabled ? 1 : 0.4)
                .onDrop(of: [.fileURL, .plainText], isTargeted: nil, perform: handleDrop)
                .disabled(!settings.eq.isEnabled)

            bandEditor
                .disabled(!settings.eq.isEnabled)
                .opacity(settings.eq.isEnabled ? 1 : 0.4)
            trimRow
            EQAmountRow(amount: $settings.eq.amount, labelWidth: Self.rowLabelWidth, valueWidth: 52)
                .controlSize(.small)
                .disabled(!settings.eq.isEnabled)
                .opacity(settings.eq.isEnabled ? 1 : 0.4)

            if let transferMessage {
                Text(transferMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 6) {
            // The processing list moved below the EQ, so its copy of this
            // toggle is now past the panel it controls. This one stays live
            // while everything else in the header greys, because it is the way
            // back on.
            PowerToggle(isOn: $settings.eq.isEnabled, diameter: 18)
                .help(settings.eq.isEnabled ? "EQ on" : "EQ off")
            Text("EQ").font(.callout.weight(.medium))
                .opacity(settings.eq.isEnabled ? 1 : 0.4)
            Spacer()
            // Gains only. Frequencies, Qs, types and enabled flags survive, so a
            // curve you have shaped can be flattened and rebuilt without losing
            // where the bands sit.
            Button("Flatten") {
                for index in settings.eq.bands.indices {
                    settings.eq.bands[index].gainDB = 0
                }
            }
            .controlSize(.small)
            .disabled(!settings.eq.isEnabled
                      || settings.eq.bands.allSatisfy { $0.gainDB == 0 })
            .opacity(settings.eq.isEnabled ? 1 : 0.4)
            .help("Set every band's gain to 0 dB. Frequencies and Q are kept.")
            AutoEqSearchButton(settings: $settings) { transferMessage = $0 }
                .disabled(!settings.eq.isEnabled)
                .opacity(settings.eq.isEnabled ? 1 : 0.4)
            AutoEqTransferButton(settings: $settings, offersFiles: false) { transferMessage = $0 }
                .disabled(!settings.eq.isEnabled)
                .opacity(settings.eq.isEnabled ? 1 : 0.4)

            // A divider, because what follows is state rather than an action.
            // Filled means "currently on", which Flatten can never be.
            Divider().frame(height: 12)
                .opacity(settings.eq.isEnabled ? 1 : 0.4)

            Toggle("Match", isOn: $settings.loudnessMatch)
                .toggleStyle(AuroraButtonToggleStyle())
                .controlSize(.small)
                .disabled(!settings.eq.isEnabled)
                .opacity(settings.eq.isEnabled ? 1 : 0.4)
                .help(Self.matchHelp(isOn: settings.loudnessMatch, db: matchDB))

            Toggle("Adapt. Q", isOn: $settings.eq.adaptiveQ)
                .toggleStyle(AuroraButtonToggleStyle())
                .controlSize(.small)
                .disabled(!settings.eq.isEnabled)
                .opacity(settings.eq.isEnabled ? 1 : 0.4)
                .help("Q widens as gain approaches zero. AutoEq import switches it off, "
                      + "since those curves need their exact Q values.")

            BandColorToggle()
                .controlSize(.small)
        }
    }

    // MARK: - Band editor

    private var bandEditor: some View {
        VStack(spacing: 10) {
            // Spread across the full width so the selectors line up with the
            // curve above them.
            HStack(spacing: 4) {
                ForEach(Array(settings.eq.bands.enumerated()), id: \.element.id) { index, item in
                    Button {
                        selectedBand = index
                    } label: {
                        Text("\(index + 1)")
                            .font(.caption.monospacedDigit())
                            .frame(maxWidth: .infinity)
                            .frame(height: 20)
                            .background(BandColors.selectorFill(
                                            index, isEnabled: item.isEnabled,
                                            isSelected: index == selectedBand,
                                            colored: colorBands),
                                        in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(item.isEnabled ? .primary : .secondary)
                    }
                    .buttonStyle(.plain)
                    .onRightClick { settings.eq.bands[index].isEnabled.toggle() }
                    .help(item.isEnabled
                          ? "\(item.type.title) — right-click to disable"
                          : "\(item.type.title) (off) — right-click to enable")
                }
            }

            // Both sides take whatever is left over, equally, so the knob group
            // lands on the true centre without anyone having to guess widths.
            // Fixed side columns plus HStack spacing added up to more than the
            // popover is wide, which collapsed the spacers and pushed the whole
            // row off centre.
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Band \(selectedBand + 1)")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                    FilterTypePicker(type: band.type, tint: bandTint)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(alignment: .top, spacing: 10) {
                    knobColumn(title: "Freq",
                               value: band.frequency,
                               range: EQBand.frequencyRange,
                               logarithmic: true,
                               defaultValue: nil,
                               fieldWidth: Self.knobColumnWidth)

                    knobColumn(title: "Gain",
                               value: band.gainDB,
                               range: EQBand.gainRange,
                               logarithmic: false,
                               defaultValue: 0,
                               fieldWidth: Self.knobColumnWidth)
                        .disabled(!band.wrappedValue.type.usesGain)
                        .opacity(band.wrappedValue.type.usesGain ? 1 : 0.4)

                    knobColumn(title: "Q",
                               value: band.q,
                               range: band.wrappedValue.editableQRange,
                               logarithmic: true,
                               defaultValue: 0.7,
                               fieldWidth: Self.knobColumnWidth)
                }

                PowerToggle(isOn: band.isEnabled, diameter: 26, tint: bandTint)
                    .padding(.top, 14)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help(band.wrappedValue.isEnabled
                          ? "Band on. Disabled bands leave the cascade entirely."
                          : "Band off")
            }
        }
    }

    /// Knob over its numeric field. Both edit the same value: the knob for
    /// feel, the field for transcribing an exact curve.
    private func knobColumn(title: String,
                            value: Binding<Double>,
                            range: ClosedRange<Double>,
                            logarithmic: Bool,
                            defaultValue: Double?,
                            fieldWidth: CGFloat) -> some View {
        VStack(spacing: 3) {
            Knob(title: title,
                 value: value,
                 range: range,
                 logarithmic: logarithmic,
                 defaultValue: defaultValue,
                 tint: bandTint)
            Text(title)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
            numberFieldOnly(value: value, range: range, width: fieldWidth)
        }
        // Fixed width: without it the columns size to their contents and the
        // narrowest one loses its label to compression, taking its vertical
        // alignment with it.
        .frame(width: fieldWidth)
    }

    private func numberFieldOnly(value: Binding<Double>,
                                 range: ClosedRange<Double>,
                                 width: CGFloat) -> some View {
        TextField("", value: Binding(get: { value.wrappedValue },
                                     set: { value.wrappedValue =
                                         min(max($0, range.lowerBound), range.upperBound) }),
                  format: .number.precision(.fractionLength(0...2)))
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .font(.caption.monospacedDigit())
            .multilineTextAlignment(.trailing)
            .frame(width: width)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }

        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            // NSURL, not URL: only the former conforms to NSItemProviderReading.
            _ = provider.loadObject(ofClass: NSURL.self) { item, _ in
                guard let url = item as? URL,
                      let text = try? String(contentsOf: url, encoding: .utf8) else { return }
                Task { @MainActor in importDropped(text) }
            }
            return true
        }
        _ = provider.loadObject(ofClass: NSString.self) { text, _ in
            guard let text = text as? String else { return }
            Task { @MainActor in importDropped(text) }
        }
        return true
    }

    private func importDropped(_ text: String) {
        var updated = settings
        transferMessage = AutoEqTransfer.apply(text, to: &updated)
        settings = updated
    }

    // MARK: - Trim

    /// Shown value: the derived one when auto is on, the manual one otherwise.
    /// Shared with the EQ window so both explain Match the same way.
    static func matchHelp(isOn: Bool, db: Double) -> String {
        "Loudness match: offsets the EQ's average level change, so switching the "
            + "EQ off compares how it sounds, not how loud it is. "
            + (isOn ? String(format: "Now %+.1f dB. ", db) : "")
            + "Unlike trim, which only stops boosts clipping, this also "
            + "makes up for a curve of cuts sounding quieter."
    }

    private var matchDB: Double {
        -EQCurveCache.averageGainDB(bands: settings.eq.effectiveBands,
                                    adaptiveQ: settings.eq.adaptiveQ,
                                    sampleRate: sampleRate)
    }

    /// Independent of the EQ's on/off state, so toggling the EQ does not change
    /// the level and spoil the comparison.
    private var shownTrimDB: Float {
        settings.autoTrim ? autoTrimDB : settings.inputTrimDB
    }

    private var autoTrimDB: Float {
        let boost = EQCurveCache.maximumBoostDB(bands: settings.eq.effectiveBands,
                                                adaptiveQ: settings.eq.adaptiveQ,
                                                sampleRate: sampleRate)
        return Float(max(min(-boost, 0), Double(ChainSettings.trimRange.lowerBound)))
    }

    private var trimRow: some View {
        HStack(spacing: 8) {
            Text("Trim").font(.caption).foregroundStyle(.secondary)
                .frame(width: Self.rowLabelWidth, alignment: .leading)
            AuroraSlider(value: Binding(get: { Double(shownTrimDB) },
                                  set: { settings.inputTrimDB = Float($0) }),
                   in: Self.trimRange, defaultValue: 0)
                .controlSize(.small)
                .disabled(settings.autoTrim)
            EditableReadout(text: String(format: "%.1f dB", shownTrimDB),
                            value: Double(shownTrimDB),
                            range: Self.trimRange) { settings.inputTrimDB = Float($0) }
                .font(.caption.monospacedDigit())
                .frame(width: 52, alignment: .trailing)
                .foregroundStyle(settings.autoTrim ? Aurora.blue : .primary)
                .disabled(settings.autoTrim)
            // Sticky: trim follows −(peak boost) on every EQ move, up as well as
            // down. Boosts raise peak level, and attenuating digitally before
            // the DAC is free — make the level back up on the hardware knob.
            Toggle("Auto", isOn: $settings.autoTrim)
                .toggleStyle(AuroraButtonToggleStyle())
                .controlSize(.small)
                .help("Keep trim at \u{2212}(maximum EQ boost) automatically, "
                      + "so the EQ can never clip")
        }
    }
}

/// How much of the curve is applied, shared by the popover and the EQ window.
struct EQAmountRow: View {
    @Binding var amount: Double
    var labelWidth: CGFloat
    var valueWidth: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            Text("Amount").font(.caption).foregroundStyle(.secondary)
                .frame(width: labelWidth, alignment: .leading)
            AuroraSlider(value: Binding(get: { amount }, set: { amount = Self.snapped($0) }),
                   in: EQSettings.amountRange, defaultValue: 1)
            // Accent while not at 100%, so a scaled curve is never mistaken for
            // the one drawn.
            EditableReadout(text: String(format: "%.0f%%", amount * 100),
                            value: amount * 100,
                            range: (EQSettings.amountRange.lowerBound * 100)...(
                                EQSettings.amountRange.upperBound * 100),
                            format: "%.0f") { amount = $0 / 100 }
                .font(.caption.monospacedDigit())
                .foregroundStyle(amount == 1 ? Color.primary : Aurora.blue)
                .frame(width: valueWidth, alignment: .trailing)
        }
        .help("How much of the curve is applied. Scales every bell and shelf; "
              + "cuts and notches stay at full strength. Double-click the slider to reset "
              + "to 100%, or the value to type one.")
    }

    /// Whole percent, with a detent at 100% so the curve as drawn is easy to
    /// land on by hand.
    static func snapped(_ value: Double) -> Double {
        let percent = (value * 100).rounded()
        return abs(percent - 100) <= 3 ? 1 : percent / 100
    }
}
