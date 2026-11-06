import Foundation

/// The list of AutoEq's published curves, read from `results/INDEX.md` in its
/// GitHub repository, which is the one public and stable-enough form of it:
/// autoeq.app's backend is undocumented.
///
/// ```
/// - [Sennheiser HD 600](./oratory1990/over-ear/Sennheiser%20HD%20600) by oratory1990
/// ```
public struct AutoEqCatalog: Sendable {

    public static let indexURL = URL(string: "\(repositoryRoot)/INDEX.md")!

    private static let repositoryRoot =
        "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results"

    public struct Entry: Identifiable, Hashable, Sendable {
        public let name: String
        /// Who measured it and on what, such as "crinacle on 711". One
        /// headphone can have several, and they are different curves.
        public let measurement: String
        public let curveURL: URL

        fileprivate let nameKey: String
        fileprivate let measurementKey: String

        public var id: URL { curveURL }
    }

    public let entries: [Entry]

    /// Rows it cannot read are left out, so a changed format gives an empty
    /// catalog, and the caller can keep the one it already has.
    public init(index: String) {
        entries = index.split(whereSeparator: \.isNewline).compactMap(Self.entry)
    }

    private static func entry(fromRow row: Substring) -> Entry? {
        // Backwards for the end of the link: the path has parentheses of its own.
        guard row.hasPrefix("- ["),
              let nameEnd = row.range(of: "](./"),
              let linkEnd = row.range(of: ") by ", options: .backwards),
              nameEnd.upperBound <= linkEnd.lowerBound
        else { return nil }

        let name = String(row[row.index(row.startIndex, offsetBy: 3)..<nameEnd.lowerBound])
        let measurement = String(row[linkEnd.upperBound...])
        // Used as the index wrote it. It is already escaped, and escaping it
        // again would turn %20 into %2520 and miss the file.
        let path = row[nameEnd.upperBound..<linkEnd.lowerBound]
        guard let folder = path.split(separator: "/").last,
              let url = URL(string: "\(repositoryRoot)/\(path)/\(folder)%20ParametricEQ.txt")
        else { return nil }

        return Entry(name: name,
                     measurement: measurement,
                     curveURL: url,
                     nameKey: searchKey(name),
                     measurementKey: searchKey(measurement))
    }

    /// Every entry containing every word of the query. Names starting with the
    /// query come first, then names with it at the start of a word. Within each,
    /// the index's order is kept, since AutoEq lists its most trusted measurement
    /// of a headphone first.
    public func search(_ query: String) -> [Entry] {
        let words = query.split(whereSeparator: \.isWhitespace)
            .map { Self.searchKey(String($0)) }
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }

        let matches = entries.filter { entry in
            words.allSatisfy { entry.nameKey.contains($0) || entry.measurementKey.contains($0) }
        }
        let joined = words.joined()
        var atNameStart: [Entry] = [], atWordStart: [Entry] = [], elsewhere: [Entry] = []
        for entry in matches {
            if entry.nameKey.hasPrefix(joined) {
                atNameStart.append(entry)
            } else if Self.hasWord(in: entry.name, startingWith: joined) {
                atWordStart.append(entry)
            } else {
                elsewhere.append(entry)
            }
        }
        return atNameStart + atWordStart + elsewhere
    }

    /// The key has lost its word breaks, so this goes back to the name for them.
    private static func hasWord(in name: String, startingWith key: String) -> Bool {
        let words = name.split { !$0.isLetter && !$0.isNumber }.map { searchKey(String($0)) }
        return words.indices.contains { words[$0...].joined().hasPrefix(key) }
    }

    /// Lowercase, no accents, letters and digits only, so that "hd600" finds
    /// "HD 600" and "wh1000xm4" finds "WH-1000XM4".
    private static func searchKey(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return String(String.UnicodeScalarView(
            folded.unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }
}
