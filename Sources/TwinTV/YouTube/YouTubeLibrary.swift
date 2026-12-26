import Foundation
import Observation

/// Local lists are per Google channel (or guest). They do not claim to edit the user's YouTube account.
@MainActor @Observable
final class YouTubeLibrary {
    static let shared = YouTubeLibrary()
    enum ListKind: String, CaseIterable { case watched, later, star, channels }
    private let defaults: UserDefaults
    private let explicitScope: String?
    private(set) var revision = 0
    private(set) var channelRevision = 0
    var scope: String { explicitScope ?? YouTubeAccount.shared.scope }

    init(defaults: UserDefaults = .standard, scope: String? = nil) {
        self.defaults = defaults
        self.explicitScope = scope
    }

    private func key(_ kind: ListKind) -> String { "youtube.local.\(scope).\(kind.rawValue)" }

    func ids(_ kind: ListKind) -> [String] {
        _ = revision
        let entries = defaults.stringArray(forKey: key(kind)) ?? []
        return entries.filter(kind == .channels ? YouTubeAPI.isChannelID : YouTubeAPI.isValidVideoID)
    }

    func contains(_ id: String, in kind: ListKind) -> Bool { ids(kind).contains(id) }

    func set(_ id: String, in kind: ListKind, enabled: Bool) {
        guard kind == .channels ? YouTubeAPI.isChannelID(id) : YouTubeAPI.isValidVideoID(id) else { return }
        let old = ids(kind)
        if enabled ? old.first == id : !old.contains(id) { return }
        var list = old.filter { $0 != id }
        if enabled { list.insert(id, at: 0) }
        if kind == .watched { list = Array(list.prefix(300)) }
        defaults.set(list, forKey: key(kind))
        if kind == .channels { channelRevision += 1 }
        revision += 1
    }

    func channelName(_ id: String) -> String? {
        if let name = YouTubePublicFeed.featured.first(where: { $0.id == id })?.title { return name }
        return labels.values.first { $0.channelID == id && !$0.channel.isEmpty }?.channel
    }

    /// Pre-1.0 stored positions and watched IDs without an identity. Never guess the owner.
    var hasLegacyOriginals: Bool {
        _ = revision
        return ["youtube.watchHistory", "youtube.resumePositions", "youtube.resumeOrder"].contains {
            defaults.object(forKey: $0) != nil
        }
    }

    var canImportLegacy: Bool {
        _ = revision
        let history = defaults.stringArray(forKey: "youtube.watchHistory") ?? []
        return (!defaults.bool(forKey: "youtube.legacyHistoryImported") && !history.isEmpty)
            || PlaybackProgress(scope: scope, defaults: defaults).hasLegacyPositions
    }

    func importLegacy() -> (watched: Int, positions: Int) {
        let transferred = PlaybackProgress(scope: scope, defaults: defaults).importLegacyPositions()
        var current = ids(.watched)
        let previous = current.count
        if !defaults.bool(forKey: "youtube.legacyHistoryImported"),
           let history = defaults.stringArray(forKey: "youtube.watchHistory") {
            var seen = Set(current)
            for id in history where current.count < 300 {
                guard YouTubeAPI.isValidVideoID(id), seen.insert(id).inserted else { continue }
                current.append(id)
            }
            if current.count > previous { defaults.set(current, forKey: key(.watched)) }
            defaults.set(true, forKey: "youtube.legacyHistoryImported")
        }
        revision += 1
        return (current.count - previous, transferred)
    }

    func removeLegacyOriginals() {
        for key in ["youtube.watchHistory", "youtube.resumePositions", "youtube.resumeOrder",
                    "youtube.legacyHistoryImported", "youtube.legacyProgressImported"] {
            defaults.removeObject(forKey: key)
        }
        revision += 1
    }

    func clearHistory() {
        let retained = Set(ids(.later) + ids(.star))
        let kept = labels.filter { retained.contains($0.key) }
        if kept.isEmpty { defaults.removeObject(forKey: labelKey) }
        else if let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: labelKey) }
        defaults.removeObject(forKey: key(.watched))
        revision += 1
    }

    func clearLabels() {
        defaults.removeObject(forKey: labelKey)
        revision += 1
    }

    func clearLocalData() {
        for kind in ListKind.allCases { defaults.removeObject(forKey: key(kind)) }
        clearLabels()
        channelRevision += 1
        PlaybackProgress(scope: scope, defaults: defaults).clear()
        if self === Self.shared {
            SearchHistory.shared.clear([scope])
            InterestStore.shared.clear(.youtube)
            RecFeedback.shared.clear(.youtube)
            CreatorPreferenceStore.shared.clear(.youtube)
        } else {
            SearchHistory(defaults: defaults).clear([scope])
        }
    }

    /// Prune the stored value too, even if the user only reads the library.
    static func trimDisplayCache(defaults: UserDefaults) {
        let now = Date()
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("youtube.local.yt-") && key.hasSuffix(".labels") {
            guard let data = defaults.data(forKey: key),
                  let old = try? JSONDecoder().decode([String: Labels].self, from: data) else { continue }
            let fresh = old.filter { now.timeIntervalSince($0.value.timestamp) < 7 * 86_400 }
            if fresh.isEmpty { defaults.removeObject(forKey: key) }
            else if fresh.count < old.count, let value = try? JSONEncoder().encode(fresh) {
                defaults.set(value, forKey: key)
            }
        }
    }

    func records(_ kind: ListKind, page: String?) -> YouTubePage {
        let entries = ids(kind)
        let start = max(0, min(Int(page ?? "") ?? 0, entries.count))
        let end = min(start + 30, entries.count)
        let table = labels
        return YouTubePage(videos: entries[start..<end].map { id in
            if let video = table[id] { return video.video(id) }
            return YouTubeVideo(id: id, title: "YouTube · \(id)", thumbnail: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg")
        }, continuation: end < entries.count ? String(end) : nil)
    }

    /// The only durable data is the user's list of IDs. Cache display labels for up to 7 days.
    private struct Labels: Codable {
        let title: String
        let channel: String
        let channelID: String
        let timestamp: Date

        func video(_ id: String) -> YouTubeVideo {
            YouTubeVideo(id: id, title: title, channel: channel, channelID: channelID,
                         thumbnail: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg")
        }
    }

    private var labelKey: String { "youtube.local.\(scope).labels" }
    private var labels: [String: Labels] {
        guard let data = defaults.data(forKey: labelKey),
              let old = try? JSONDecoder().decode([String: Labels].self, from: data) else { return [:] }
        return old.filter { $0.value.timestamp.timeIntervalSinceNow > -7 * 86400 }
    }

    func remember(id: String, title: String, channel: String, channelID: String) {
        guard YouTubeAPI.isValidVideoID(id), !title.isEmpty else { return }
        var table = labels
        table[id] = Labels(title: title, channel: channel, channelID: channelID, timestamp: Date())
        if table.count > 320, let first = table.min(by: { $0.value.timestamp < $1.value.timestamp }) {
            table.removeValue(forKey: first.key)
        }
        if let data = try? JSONEncoder().encode(table) { defaults.set(data, forKey: labelKey) }
    }

    func cached(_ id: String) -> YouTubeVideo? {
        labels[id]?.video(id)
    }
}

@MainActor
enum YouTubeWatchHistory {
    static var ids: [String] { YouTubeLibrary.shared.ids(.watched) }
    static func add(_ id: String) { YouTubeLibrary.shared.set(id, in: .watched, enabled: true) }
}
