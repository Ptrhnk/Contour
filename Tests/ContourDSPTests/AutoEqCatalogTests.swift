import Foundation
import Testing
@testable import ContourDSP

@Suite("AutoEq catalog")
struct AutoEqCatalogTests {

    /// Rows copied from the real `results/INDEX.md`, each for the quirk it carries.
    private static let index = """
        # Index
        This is a list of all equalization profiles. Target is in parentheses if there are results with multiple targets
        from the same source.

        - [1Custom SA02](./crinacle/711%20in-ear/1Custom%20SA02) by crinacle on 711
        - [1MORE Aero (ANC Off)](./HypetheSonics/GRAS%20RA0045%20in-ear/1MORE%20Aero%20(ANC%20Off)) by HypetheSonics on GRAS RA0045
        - [1MORE Comfobuds Mini](./DHRME/in-ear/1MORE%20ComfoBuds%20Mini) by DHRME
        - [1MORE Quad Driver](./HypetheSonics/Bruel%20&%20Kjaer%205128%20in-ear/1MORE%20Quad%20Driver) by HypetheSonics on Bruel & Kjaer 5128
        - [AAW x Custom Art Project 4+2 (bass filter)](./crinacle/711%20in-ear/AAW%20x%20Custom%20Art%20Project%204+2%20(bass%20filter)) by crinacle on 711
        - [Gaudio Tödi](./ToneDeafMonk/in-ear/Gaudio%20T%C3%B6di) by ToneDeafMonk
        - [Denon AH-D600](./Filk/over-ear/Denon%20AH-D600) by Filk
        - [Oldie Sennheiser Tribute](./Filk/over-ear/Oldie%20Sennheiser%20Tribute) by Filk
        - [Sennheiser HD 600](./oratory1990/over-ear/Sennheiser%20HD%20600) by oratory1990
        - [Sennheiser HD 600](./Filk/over-ear/Sennheiser%20HD%20600) by Filk
        - [Sony WH-1000XM4](./oratory1990/over-ear/Sony%20WH-1000XM4) by oratory1990
        """

    private let catalog = AutoEqCatalog(index: Self.index)

    private func names(_ query: String) -> [String] {
        catalog.search(query).map(\.name)
    }

    // MARK: - Parsing

    @Test("Reads every profile row and nothing else")
    func readsOnlyRows() {
        #expect(catalog.entries.count == 11)
    }

    @Test("Separates the name from who measured it")
    func nameAndMeasurement() throws {
        let entry = try #require(catalog.entries.first)
        #expect(entry.name == "1Custom SA02")
        #expect(entry.measurement == "crinacle on 711")
    }

    @Test("A source with no rig is still a measurement")
    func measurementWithoutRig() {
        #expect(catalog.entries[2].measurement == "DHRME")
    }

    @Test("Builds the raw URL of the ParametricEQ file")
    func curveURL() throws {
        let entry = try #require(catalog.entries.first)
        #expect(entry.curveURL.absoluteString == "https://raw.githubusercontent.com/"
            + "jaakkopasanen/AutoEq/master/results/crinacle/711%20in-ear/"
            + "1Custom%20SA02/1Custom%20SA02%20ParametricEQ.txt")
    }

    /// The name's own parentheses must not end the link early.
    @Test("Parentheses inside a path stay in the URL")
    func parenthesesInPath() {
        #expect(catalog.entries[1].name == "1MORE Aero (ANC Off)")
        #expect(catalog.entries[1].curveURL.absoluteString.hasSuffix(
            "/1MORE%20Aero%20(ANC%20Off)/1MORE%20Aero%20(ANC%20Off)%20ParametricEQ.txt"))
    }

    /// The index leaves these unescaped. Encoding them again would miss the file.
    @Test("Ampersand, plus and escapes in a path reach the URL untouched")
    func characterPassThrough() {
        #expect(catalog.entries[3].curveURL.absoluteString.contains("/Bruel%20&%20Kjaer%205128%20in-ear/"))
        #expect(catalog.entries[4].curveURL.absoluteString.contains("Project%204+2%20"))
        #expect(catalog.entries[5].curveURL.absoluteString.contains("/Gaudio%20T%C3%B6di/"))
    }

    @Test("Entries are unique per measurement, not per name")
    func identity() {
        let results = catalog.search("sennheiser hd 600")
        #expect(results.count == 2)
        #expect(results[0].id != results[1].id)
    }

    @Test("A format it cannot read gives no entries rather than a crash")
    func unknownFormat() {
        #expect(AutoEqCatalog(index: "<html>Not found</html>").entries.isEmpty)
        #expect(AutoEqCatalog(index: "- [broken row").entries.isEmpty)
    }

    // MARK: - Search

    @Test("An empty query finds nothing")
    func emptyQuery() {
        #expect(names("").isEmpty)
        #expect(names("   ").isEmpty)
        #expect(names("-").isEmpty)
    }

    @Test("Case does not matter")
    func caseInsensitive() {
        #expect(names("SONY").count == 1)
    }

    @Test("Accents do not matter")
    func accentInsensitive() {
        #expect(names("todi") == ["Gaudio Tödi"])
    }

    /// Nobody agrees on "HD600" against "HD 600", or "WH1000XM4" against "WH-1000XM4".
    @Test("Spaces and hyphens do not matter")
    func punctuationInsensitive() {
        #expect(names("hd600").filter { $0 == "Sennheiser HD 600" }.count == 2)
        #expect(names("wh1000xm4") == ["Sony WH-1000XM4"])
        #expect(names("wh-1000xm4") == ["Sony WH-1000XM4"])
    }

    @Test("Words can come in any order")
    func wordOrder() {
        #expect(names("600 sennheiser").count == 2)
    }

    @Test("Every word has to match")
    func allWordsRequired() {
        #expect(names("sennheiser xm4").isEmpty)
    }

    /// With several measurements of one headphone, this is how you pick one.
    @Test("Who measured it is searchable")
    func searchesMeasurement() {
        let results = catalog.search("sennheiser hd 600 filk")
        #expect(results.count == 1)
        #expect(results.first?.measurement == "Filk")
    }

    /// A word must not match by spanning the end of the name and the start of
    /// the measurement: "Project 4+2 (bass filter)" by crinacle is not "filtercrinacle".
    @Test("A word cannot span the name and the measurement")
    func noMatchAcrossFields() {
        #expect(names("filtercrinacle").isEmpty)
    }

    @Test("Names starting with the query rank first")
    func prefixRanksFirst() {
        #expect(names("sennheiser").first == "Sennheiser HD 600")
        #expect(names("sennheiser").last == "Oldie Sennheiser Tribute")
    }

    /// Ignoring punctuation makes "AH-D600" contain "hd600", which is a match,
    /// but nobody typing that means the Denon.
    @Test("A match at the start of a word beats one inside a word")
    func wordStartRanksAboveMidWord() {
        #expect(names("hd600") == ["Sennheiser HD 600", "Sennheiser HD 600", "Denon AH-D600"])
    }

    /// AutoEq lists its most trusted measurement of a headphone first.
    @Test("Otherwise the index's own order is kept")
    func keepsIndexOrder() {
        #expect(catalog.search("sennheiser hd 600").map(\.measurement) == ["oratory1990", "Filk"])
    }
}
