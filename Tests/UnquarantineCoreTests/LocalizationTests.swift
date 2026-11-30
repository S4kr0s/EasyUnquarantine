import Foundation
import XCTest

/// Every string the app shows goes through `String(localized:)` (app) or `strings(…)` / `strings.format(…)`
/// (core) with its English text as the key. These tests fail when a key is missing from a language or a
/// language has a stale key.
final class LocalizationTests: XCTestCase {
    static let languages = ["en", "de"]

    private func table(_ language: String) throws -> [String: String] {
        let url = packageRoot.appendingPathComponent("Resources/\(language).lproj/Localizable.strings")
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
    }

    /// Keys used in the sources, with Swift string escapes resolved.
    private func sourceKeys() throws -> Set<String> {
        let pattern = try NSRegularExpression(pattern: #"(?:String\(localized: |\bstrings(?:\.format)?\()"((?:[^"\\]|\\.)*)""#)
        var keys = Set<String>()
        for folder in ["Sources/EasyUnquarantine", "Sources/UnquarantineCore"] {
            let dir = packageRoot.appendingPathComponent(folder)
            let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }
            XCTAssertFalse(files.isEmpty, folder)
            for file in files {
                let text = try String(contentsOf: file, encoding: .utf8)
                for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    let raw = String(text[Range(match.range(at: 1), in: text)!])
                    keys.insert(raw.replacingOccurrences(of: #"\n"#, with: "\n")
                        .replacingOccurrences(of: #"\""#, with: "\"")
                        .replacingOccurrences(of: #"\\"#, with: "\\"))
                }
            }
        }
        return keys
    }

    func testEveryKeyIsTranslated() throws {
        let keys = try sourceKeys()
        XCTAssertGreaterThan(keys.count, 40)
        for language in Self.languages {
            let table = try table(language)
            XCTAssertEqual(Set(table.keys).subtracting(keys), [], "\(language): stale keys")
            XCTAssertEqual(keys.subtracting(table.keys), [], "\(language): missing keys")
            for (key, value) in table {
                XCTAssertFalse(value.isEmpty, "\(language): \(key)")
                XCTAssertEqual(placeholders(value), placeholders(key), "\(language): placeholders of \(key)")
            }
        }
    }

    /// The format arguments of a string, in argument order, whether positional (`%2$d`) or not.
    private func placeholders(_ text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"%(?:(\d)\$)?([@d])"#)
        var plain = 0
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match -> (Int, String) in
            let kind = String(text[Range(match.range(at: 2), in: text)!])
            if let position = Range(match.range(at: 1), in: text) { return (Int(text[position])!, kind) }
            plain += 1
            return (plain, kind)
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }
}
