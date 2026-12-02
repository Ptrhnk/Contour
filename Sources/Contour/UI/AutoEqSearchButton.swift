import AppKit
import ContourDSP
import SwiftUI

/// Finds a headphone in AutoEq's published curves and applies one to the chain.
/// Shared by both editors, for the same reason `AutoEqTransferButton` is.
struct AutoEqSearchButton: View {
    @Binding var settings: ChainSettings
    var onMessage: (String) -> Void

    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            Image(systemName: "magnifyingglass")
                .frame(height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Search AutoEq for a headphone and apply its curve to this chain.")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            AutoEqSearchPanel(settings: $settings, onMessage: onMessage) { showing = false }
        }
    }
}

private struct AutoEqSearchPanel: View {
    @Binding var settings: ChainSettings
    var onMessage: (String) -> Void
    var close: () -> Void

    private let library = AutoEqLibrary.shared
    /// Enough to find anything by scrolling. Past this, typing is quicker.
    private static let maxShown = 50

    /// Kept between searches, because the usual next step after trying a curve
    /// is trying another measurement of the same headphone.
    @AppStorage("autoEqSearchQuery") private var query = ""
    @State private var download: Task<Void, Never>?
    @State private var downloadingID: AutoEqCatalog.Entry.ID?
    @State private var curveError: String?
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search headphones", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($isSearchFocused)
                .overlay(alignment: .trailing) {
                    if !query.isEmpty {
                        Button {
                            query = ""
                            isSearchFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 5)
                        .help("Clear the search")
                    }
                }

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if let curveError {
                Text(curveError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        // Fixed, so the panel does not jump around as results come and go.
        .frame(width: 300, height: 320)
        .background(WindowKeyReporter { isSearchFocused = true }.frame(width: 0, height: 0))
        .onAppear { library.prepare() }
    }

    @ViewBuilder
    private var content: some View {
        if let catalog = library.catalog {
            let matches = catalog.search(query)
            if query.allSatisfy(\.isWhitespace) {
                note("\(catalog.entries.count.formatted()) curves from AutoEq. "
                     + "Type a name, and add a measurer's name to narrow it.")
            } else if matches.isEmpty {
                note("Nothing matches “\(query)”.")
            } else {
                results(matches)
            }
        } else if let error = library.loadError {
            VStack(alignment: .leading, spacing: 8) {
                note(error)
                Button("Try Again") { library.prepare() }
                    .controlSize(.small)
            }
        } else {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                note("Downloading AutoEq's list…")
            }
        }
    }

    private func results(_ matches: [AutoEqCatalog.Entry]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(matches.prefix(Self.maxShown)) { entry in
                    AutoEqResultRow(entry: entry,
                                    isDownloading: downloadingID == entry.id) { apply(entry) }
                }
                if matches.count > Self.maxShown {
                    note("Showing \(Self.maxShown) of \(matches.count.formatted()). "
                         + "Keep typing to narrow it.")
                        .padding(6)
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A second click replaces the first, so the curve you end up with is the
    /// last one you asked for, whichever download happens to finish first.
    private func apply(_ entry: AutoEqCatalog.Entry) {
        download?.cancel()
        downloadingID = entry.id
        curveError = nil
        download = Task {
            do {
                let text = try await library.curveText(for: entry)
                try Task.checkCancellation()
                var updated = settings
                let result = AutoEqTransfer.apply(text, to: &updated)
                settings = updated
                onMessage("\(entry.name), \(entry.measurement): \(result)")
                close()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                curveError = error.localizedDescription
            }
            downloadingID = nil
        }
    }
}

/// Makes the panel's window key, then says so. Focus requested from `onAppear`
/// does nothing in a popover: its window is not key yet, so the request is lost.
private struct WindowKeyReporter: NSViewRepresentable {
    var onKey: () -> Void

    func makeNSView(context: Context) -> NSView { ReportingView(onKey: onKey) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ReportingView: NSView {
        private let onKey: () -> Void

        init(onKey: @escaping () -> Void) {
            self.onKey = onKey
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            // The next pass of the run loop, after the popover has shown itself.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                window.makeKey()
                self.onKey()
            }
        }
    }
}

/// Its own view so hovering one row does not re-run the search above it.
private struct AutoEqResultRow: View {
    let entry: AutoEqCatalog.Entry
    let isDownloading: Bool
    var action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.name)
                        .font(.callout)
                        .lineLimit(1)
                    Text(entry.measurement)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if isDownloading {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHovered ? Color.primary.opacity(0.08) : .clear,
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("\(entry.name), measured by \(entry.measurement)")
    }
}
