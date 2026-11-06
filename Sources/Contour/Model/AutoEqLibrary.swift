import ContourDSP
import Foundation
import Observation
import os

/// Downloads AutoEq's list of curves and keeps a copy on disk.
///
/// Nothing here touches the network or holds the list until a search is opened,
/// so anyone not searching pays neither the RAM nor the request.
@MainActor
@Observable
final class AutoEqLibrary {

    static let shared = AutoEqLibrary()

    private(set) var catalog: AutoEqCatalog?
    private(set) var isLoading = false
    /// Only set when there is no list to search at all. With an older copy on
    /// disk a failed refresh changes nothing you can see, so it just logs.
    private(set) var loadError: String?

    private static let log = Logger(subsystem: "com.nahak.contour", category: "autoeq")
    private static let refreshInterval: TimeInterval = 7 * 24 * 60 * 60

    enum Failure: LocalizedError {
        case http(Int)
        case unreadableList

        var errorDescription: String? {
            switch self {
            case .http(let status): "AutoEq's server answered with error \(status)."
            case .unreadableList: "AutoEq's list has a format Contour can't read."
            }
        }
    }

    func prepare() {
        guard !isLoading else { return }
        isLoading = true
        loadError = nil
        Task {
            await load()
            isLoading = false
        }
    }

    func curveText(for entry: AutoEqCatalog.Entry) async throws -> String {
        String(decoding: try await Self.download(entry.curveURL), as: UTF8.self)
    }

    private func load() async {
        var isFresh = false
        if catalog == nil, let cached = await Self.readCache() {
            catalog = cached.catalog
            isFresh = Date().timeIntervalSince(cached.modified) < Self.refreshInterval
        }
        guard !isFresh else { return }

        do {
            catalog = try await Self.downloadCatalog()
        } catch {
            Self.log.notice("AutoEq list refresh failed: \(error.localizedDescription, privacy: .public)")
            if catalog == nil { loadError = error.localizedDescription }
        }
    }

    // MARK: - Off the main actor

    private nonisolated static var cacheURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Contour/AutoEq-INDEX.md")
    }

    private nonisolated static func readCache() async -> (catalog: AutoEqCatalog, modified: Date)? {
        guard let text = try? String(contentsOf: cacheURL, encoding: .utf8),
              let modified = try? FileManager.default
                .attributesOfItem(atPath: cacheURL.path)[.modificationDate] as? Date
        else { return nil }
        let catalog = AutoEqCatalog(index: text)
        return catalog.entries.isEmpty ? nil : (catalog, modified)
    }

    /// The copy on disk is only replaced by a list that parsed, so a changed
    /// format or an error page can't destroy a working search.
    private nonisolated static func downloadCatalog() async throws -> AutoEqCatalog {
        let data = try await download(AutoEqCatalog.indexURL)
        let catalog = AutoEqCatalog(index: String(decoding: data, as: UTF8.self))
        guard !catalog.entries.isEmpty else { throw Failure.unreadableList }

        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
        return catalog
    }

    private nonisolated static func download(_ url: URL) async throws -> Data {
        let request = URLRequest(url: url, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw Failure.http(http.statusCode)
        }
        return data
    }
}
