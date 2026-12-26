import Foundation
import Observation

/// Search terms are not sent to a new account. Pre-1.0 history has no reliable owner.
@MainActor @Observable
final class SearchHistory {
    static let shared = SearchHistory()
    private let defaults: UserDefaults
    private(set) var revision = 0

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    private func key(_ scope: String) -> String { "searchHistory." + scope }

    func entries(_ scope: String) -> [String] {
        _ = revision
        return defaults.stringArray(forKey: key(scope)) ?? []
    }

    var hasLegacy: Bool {
        _ = revision
        return !(defaults.data(forKey: "searchHistory") ?? Data()).isEmpty
    }

    func record(_ query: String, in scope: String) {
        let word = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, word.count <= 256, !word.contains("://") else { return }
        let fresh = [word] + Array(entries(scope).filter { $0 != word }.prefix(19))
        defaults.set(fresh, forKey: key(scope))
        revision &+= 1
    }

    func clear(_ scopes: [String], legacy: Bool = false) {
        for scope in scopes { defaults.removeObject(forKey: key(scope)) }
        if legacy { defaults.removeObject(forKey: "searchHistory") }
        revision &+= 1
    }
}
