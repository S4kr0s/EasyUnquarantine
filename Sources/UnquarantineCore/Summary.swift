import Foundation

public struct Strings: Sendable {
    let bundle: Bundle
    public init(bundle: Bundle) { self.bundle = bundle }
    public static let app = Strings(bundle: .main)
    public func callAsFunction(_ key: String) -> String { bundle.localizedString(forKey: key, value: key, table: nil) }
    public func format(_ key: String, _ arguments: CVarArg...) -> String { String(format: self(key), locale: .current, arguments: arguments) }
}

public struct ItemResult: Identifiable, Equatable, Sendable {
    public let id: UUID, url: URL, outcome: ItemOutcome
    public init(id: UUID = UUID(), url: URL, outcome: ItemOutcome) { self.id = id; self.url = url; self.outcome = outcome }
    public var name: String { url.lastPathComponent }
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.url == rhs.url && lhs.outcome == rhs.outcome }
}

public struct ResultSummary: Equatable, Sendable {
    public let title: String, body: String, failures: [String]
    public static let nameLimit = 3

    public init(_ results: [ItemResult], strings: Strings = .app) {
        let removed = results.filter { $0.outcome == .removed }.map(\.name)
        let clean = results.filter { $0.outcome == .notQuarantined }.map(\.name)
        let failed = results.filter { !$0.outcome.succeeded }.map(\.name)
        failures = failed

        func list(_ names: [String]) -> String {
            let shown = names.prefix(Self.nameLimit).joined(separator: ", "), more = names.count - Self.nameLimit
            return more > 0 ? strings.format("%@ and %d more", shown, more) : shown
        }

        if failed.isEmpty && removed.isEmpty {
            title = clean.count == 1 ? strings("Wasn't quarantined") : strings.format("%d items weren't quarantined", clean.count)
            body = list(clean)
        } else if failed.isEmpty {
            title = removed.count == 1 ? strings("Removed from quarantine") : strings.format("Removed %d items from quarantine", removed.count)
            body = list(removed)
        } else if removed.isEmpty {
            title = results.contains { $0.outcome == .cancelled } ? strings("Removal cancelled") : strings("Couldn't remove quarantine")
            body = strings.format("Failed: %@", list(failed))
        } else {
            title = strings.format("Removed %d of %d items from quarantine", removed.count, results.count)
            body = strings.format("Removed: %@", list(removed)) + "\n" + strings.format("Failed: %@", list(failed))
        }
    }
}
