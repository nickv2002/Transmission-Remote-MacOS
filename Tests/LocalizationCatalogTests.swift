import Foundation
import Testing

/// Every string in the catalog is translated into each shipped language, with the
/// same format arguments as its key.
struct LocalizationCatalogTests {
    private struct Catalog: Decodable {
        struct Entry: Decodable { let localizations: [String: Localization] }
        struct Localization: Decodable {
            let stringUnit: Unit?
            let variations: Variations?
        }
        struct Variations: Decodable { let plural: [String: Form] }
        struct Form: Decodable { let stringUnit: Unit }
        struct Unit: Decodable { let state: String; let value: String }
        let strings: [String: Entry]
    }

    private static func catalog() throws -> Catalog {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Localizable.xcstrings")
        return try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
    }

    /// Argument types by position, so a translation may reorder them.
    private static func arguments(_ format: String) -> [Int: Substring] {
        var result: [Int: Substring] = [:]
        var next = 1
        for match in format.replacingOccurrences(of: "%%", with: "").matches(of: /%(?:(\d+)\$)?(lld|ld|d|@|f)/) {
            result[match.1.flatMap { Int($0) } ?? next] = match.2
            next += 1
        }
        return result
    }

    @Test(arguments: ["ru", "uk"])
    func everyStringIsTranslatedWithMatchingArguments(language: String) throws {
        for (key, entry) in try Self.catalog().strings {
            let localization = entry.localizations[language]
            let plural = localization?.variations?.plural
            if let plural {
                #expect(Set(plural.keys) == ["one", "few", "many", "other"], "\(language) plural forms: \(key)")
            }
            let units = plural.map { $0.values.map(\.stringUnit) } ?? [localization?.stringUnit].compactMap { $0 }
            #expect(!units.isEmpty, "\(language) is missing: \(key)")
            for unit in units {
                #expect(unit.state == "translated" && !unit.value.isEmpty, "\(language) is unfinished: \(key)")
                #expect(Self.arguments(unit.value) == Self.arguments(key), "\(language) arguments differ: \(key)")
            }
        }
    }
}
