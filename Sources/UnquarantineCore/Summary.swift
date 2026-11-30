import Foundation

/// Looks up UI text. The English text is the key; `Resources/<lang>.lproj/Localizable.strings` holds the translations.
public struct Strings: Sendable {
    let bundle: Bundle
    public init(bundle: Bundle) { self.bundle = bundle }
    /// The app bundle. build.sh copies the `.lproj` folders into `Contents/Resources`.
    public static let app = Strings(bundle: .main)

    public func callAsFunction(_ key: String) -> String {
        bundle.localizedString(forKey: key, value: key, table: nil)
    }

    public func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: self(key), locale: Locale.current, arguments: arguments)
    }
}

/// One finished item, for the window list and the summary.
public struct ItemResult: Equatable, Sendable {
    public let url: URL
    public let outcome: ItemOutcome
    public init(url: URL, outcome: ItemOutcome) { self.url = url; self.outcome = outcome }
    public var name: String { url.lastPathComponent }
}

/// The text that reports a batch, in a notification or an alert. Both removed and failed items are named.
public struct ResultSummary: Equatable, Sendable {
    public let title: String
    public let body: String
    public let failures: [String]

    /// How many names a line lists before "and N more".
    public static let nameLimit = 3

    public init(_ results: [ItemResult], strings: Strings = .app) {
        let done = results.filter { $0.outcome.succeeded }.map(\.name)
        let cancelled = results.contains { $0.outcome == .cancelled }
        let failed = results.filter { !$0.outcome.succeeded }.map(\.name)
        failures = failed

        func list(_ names: [String]) -> String {
            let shown = names.prefix(Self.nameLimit).joined(separator: ", ")
            let more = names.count - Self.nameLimit
            return more > 0 ? strings.format("%@ and %d more", shown, more) : shown
        }

        if failed.isEmpty {
            title = done.count == 1 ? strings("Removed from quarantine") : strings.format("Removed %d items from quarantine", done.count)
            body = list(done)
        } else if done.isEmpty {
            title = cancelled ? strings("Nothing was changed") : strings("Couldn't remove quarantine")
            body = strings.format("Failed: %@", list(failed))
        } else {
            title = strings.format("Removed %d of %d items from quarantine", done.count, results.count)
            body = strings.format("Removed: %@", list(done)) + "\n" + strings.format("Failed: %@", list(failed))
        }
    }
}
