import Foundation
import Testing
@testable import TwinTV

@MainActor struct IdentityIsolationTests {
    @Test func searchHistoryScopedClearAndBoundedStorage() throws {
        let name = "TwinTV.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let history = SearchHistory(defaults: defaults)
        defaults.set(Data([1]), forKey: "searchHistory")
        for n in 0...30 { history.record("term\(n)", in: "bili-1") }
        history.record("  term18 ", in: "bili-1")
        history.record("https://example.org/q?code=ignored", in: "bili-1")
        history.record(String(repeating: "x", count: 257), in: "bili-1")
        history.record("other", in: "bili-2")
        history.record("yt", in: "yt-guest")
        #expect(history.entries("bili-1").count == 20)
        #expect(history.entries("bili-1").first == "term18")
        #expect(Set(history.entries("bili-1")).count == 20)
        #expect(history.entries("bili-guest").isEmpty)
        let revision = history.revision
        history.clear(["yt-guest", "bili-1"])
        #expect(history.entries("bili-1").isEmpty && history.entries("yt-guest").isEmpty)
        #expect(history.entries("bili-2") == ["other"])
        #expect(history.revision > revision && history.hasLegacy)
        history.clear([], legacy: true)
        #expect(!history.hasLegacy)
    }

    @Test func profileReopenDelayedCallbacksAndClearAreIdentityScoped() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("activity.json")
        try AtomicJSONStore.save([WatchEvent(platform: .bilibili, id: "legacy")], to: url)
        let keys = RecommendationIdentities([.bilibili: "guest", .youtube: "guest"])
        let history = InterestStore(storageURL: url, identities: keys)
        defer { history.flushForTesting() }
        #expect(history.events(.bilibili).isEmpty)
        history.record(WatchEvent(platform: .bilibili, id: "a", author: "First"), scope: "guest")
        history.record(WatchEvent(platform: .youtube, id: "y"))
        keys.select("second", for: .bilibili)
        history.record(WatchEvent(platform: .bilibili, id: "a", author: "Second"))
        history.updateProgress(.bilibili, id: "a", fraction: 0.88, scope: "guest")
        history.markInteraction(.bilibili, id: "a", liked: true, scope: "guest")
        history.record(WatchEvent(platform: .bilibili, id: "stale"), scope: "guest")
        #expect(history.events(.bilibili).map(\.author) == ["Second"])
        #expect(history.events(.bilibili).first?.watched == nil)
        #expect(history.events(.bilibili).first?.liked == nil)
        history.clear(.bilibili)
        #expect(history.events(.bilibili).isEmpty)
        #expect(history.events(.youtube).count == 1)
        keys.select("guest", for: .bilibili)
        #expect(history.events(.bilibili).map(\.author) == ["First"])
        history.flushForTesting()
        let reopened = InterestStore(storageURL: url, identities: keys)
        #expect(reopened.events(.bilibili).map(\.author) == ["First"])
        #expect(InterestStore(storageURL: url).events(.bilibili).map(\.id) == ["legacy"])
    }

    @Test func recommendationFeedbackAndFavoritesAreNotSharedAcrossLogins() throws {
        let name = "TwinTV.Tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let keys = RecommendationIdentities([.youtube: "guest"])
        let creators = CreatorPreferenceStore(defaults: defaults, identities: keys)
        let feedback = RecFeedback(defaults: defaults, identities: keys)
        let card = VideoCardItem(youtube: .init(id: "0123456789A", title: "Earth", channel: "Earth Science"))
        feedback.dislike(card, platform: .youtube)
        #expect(creators.toggleBoost("Science", platform: .youtube))
        keys.select("user", for: .youtube)
        #expect(feedback.count(.youtube) == 0 && creators.boostedAuthors(.youtube).isEmpty)
        feedback.dislike(card, platform: .youtube)
        #expect(feedback.snapshot(.youtube).ids.count == 1)
        creators.clear(.youtube)
        feedback.clear(.youtube)
        keys.select("guest", for: .youtube)
        let fresh = RecFeedback(defaults: defaults, identities: keys)
        #expect(fresh.count(.youtube) == 1)
        #expect(creators.isBoosted("Science", platform: .youtube))
    }
}
