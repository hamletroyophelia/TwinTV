import Foundation

/// One bounded record per identity and platform. Keep the scope fixed on each play
/// session so closing a player after switching accounts cannot write to the new one.
@MainActor
struct PlaybackProgress {
    private struct Entry: Codable { let key: String; let seconds: Double }
    private let defaults: UserDefaults
    private let storageKey: String
    private let generation: UInt64
    // Clearing a scope invalidates its open players without writing a persistent account marker.
    private static var generations: [String: UInt64] = [:]

    init(scope: String, defaults: UserDefaults = .standard) {
        storageKey = "playback.positions.v1.\(scope)"
        generation = Self.generations[storageKey, default: 0]
        self.defaults = defaults
    }

    private var entries: [Entry] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return decoded
    }

    func position(_ key: String) -> Double? {
        entries.first(where: { $0.key == key })?.seconds
    }

    func start(_ key: String, explicit: Double?, remote: Double? = nil, duration: Double = 0,
               live: Bool = false, enabled: Bool = true) -> Double? {
        guard !live else { return nil }
        if let explicit, explicit.isFinite, explicit >= 0 {
            return duration.isFinite && duration > 0 ? min(explicit, max(0, duration - 1)) : explicit
        }
        guard enabled else { return nil }
        let local = position(key)
        let last = [local, remote].compactMap { $0 }.filter { $0.isFinite && $0 >= 3 }.max()
        guard let last, duration <= 0 || !duration.isFinite || !Self.isComplete(last, duration) else { return nil }
        return last
    }

    private static func isComplete(_ position: Double, _ duration: Double) -> Bool {
        duration > 0 && duration.isFinite && duration - position <= min(10, duration * 0.1)
    }

    func save(_ key: String, time: Double, duration: Double, live: Bool = false, finished: Bool = false) {
        guard generation == Self.generations[storageKey, default: 0], !key.isEmpty, !live else { return }
        if finished { remove(key); return }
        guard time.isFinite, time >= 3, duration.isFinite, duration > 0 else { return }
        if Self.isComplete(time, duration) { remove(key); return }
        var ordered = entries
        if ordered.first?.key == key, ordered.first?.seconds == time.rounded() { return }
        ordered.removeAll { $0.key == key }
        ordered.insert(Entry(key: key, seconds: time.rounded()), at: 0)
        persist(Array(ordered.prefix(300)))
    }

    func remove(_ key: String) {
        let old = entries
        let updated = old.filter { $0.key != key }
        if old.count != updated.count { persist(updated) }
    }

    func clear() {
        Self.generations[storageKey, default: 0] &+= 1
        defaults.removeObject(forKey: storageKey)
    }

    private func persist(_ records: [Entry]) {
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: storageKey) }
    }

    /// Versions before 1.0 stored YouTube progress without an account ID. Only an
    /// explicit import by the user can assign it, and existing positions take priority.
    var hasLegacyPositions: Bool {
        !(defaults.dictionary(forKey: "youtube.resumePositions") ?? [:]).isEmpty &&
            !defaults.bool(forKey: "youtube.legacyProgressImported")
    }

    @discardableResult
    func importLegacyPositions() -> Int {
        guard hasLegacyPositions else { return 0 }
        let old = defaults.dictionary(forKey: "youtube.resumePositions") as? [String: Double] ?? [:]
        let order = (defaults.stringArray(forKey: "youtube.resumeOrder") ?? []).reversed() + old.keys.sorted()
        var result = entries
        var ids = Set(result.map(\.key))
        let count = result.count
        for id in order where result.count < 300 {
            guard YouTubeAPI.isValidVideoID(id), let seconds = old[id], seconds.isFinite, seconds >= 3,
                  ids.insert(id).inserted else { continue }
            result.append(Entry(key: id, seconds: seconds))
        }
        persist(result)
        defaults.set(true, forKey: "youtube.legacyProgressImported")
        return result.count - count
    }
}
