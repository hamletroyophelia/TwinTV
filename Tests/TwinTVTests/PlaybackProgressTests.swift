import Foundation
import Testing
@testable import TwinTV

@MainActor @Suite struct PlaybackProgressTests {
    @Test func explicitLinkTimeAndPartPropagate() throws {
        let bili = try #require(LinkRouter.parse("https://www.bilibili.com/video/BV1xx411c7mD/?p=3&t=87.5"))
        #expect(bili.cardItem.initialPart == 3 && bili.cardItem.startTime == 87.5)
        #expect(LinkRouter.parse("https://youtu.be/xyz_ABC-123?t=1h02m03s")?.cardItem.startTime == 3723)
        #expect(LinkRouter.parse("https://www.youtube.com/watch?v=xyz_ABC-123#t=35s")?.startTime == 35)
        #expect(LinkRouter.parse("twintv://youtube/xyz_ABC-123?start=0")?.startTime == 0)
        #expect(LinkRouter.parse("https://live.bilibili.com/123?t=120")?.startTime == nil)
        for text in ["nan", "-1", "infinity", "1s2m", "s", "666666666666666666", "10s5", "3.14.1"] {
            #expect(LinkRouter.timestamp(text) == nil)
        }
    }

    @Test func progressIsBoundedAndScoped() {
        let suite = "progress." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let guest = PlaybackProgress(scope: "yt-guest", defaults: defaults)
        let a = PlaybackProgress(scope: "yt-1", defaults: defaults)
        let b = PlaybackProgress(scope: "yt-2", defaults: defaults)
        let bili = PlaybackProgress(scope: "bili-1", defaults: defaults)
        let id = "test"
        a.save(id, time: 750, duration: 2400)
        a.save(id, time: 0, duration: 0)
        a.save(id, time: .nan, duration: 2400)
        a.save(id, time: 821, duration: 1200, live: true)
        #expect(guest.position(id) == nil && b.position(id) == nil && bili.position(id) == nil)
        let restored = PlaybackProgress(scope: "yt-1", defaults: defaults)
        #expect(restored.start(id, explicit: nil) == 750)
        #expect(restored.start(id, explicit: 0, remote: 1200) == 0)
        #expect(restored.start(id, explicit: nil, remote: 1200) == 1200)
        #expect(restored.start(id, explicit: 108, remote: 1200, enabled: false) == 108)
        #expect(restored.start(id, explicit: nil, enabled: false) == nil)
        #expect(restored.start(id, explicit: nil, duration: 753) == nil)
        #expect(restored.start(id, explicit: 20, live: true) == nil)
        a.save(id, time: 2395, duration: 2400)
        #expect(a.position(id) == nil)
        a.save(id, time: 300, duration: 2400)
        a.save(id, time: 0, duration: 0, finished: true)
        #expect(a.position(id) == nil)
    }

    @Test func userChoosesIdentityForLegacyPositions() {
        let suite = "migration." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let guest = PlaybackProgress(scope: "yt-guest", defaults: defaults)
        let account = PlaybackProgress(scope: "yt-A", defaults: defaults)
        let id = "xyz_ABC-123"
        defaults.set([id: 750.0, "bad": 100.0], forKey: "youtube.resumePositions")
        #expect(guest.position(id) == nil && account.position(id) == nil)
        #expect(account.importLegacyPositions() == 1)
        #expect(account.position(id) == 750)
        #expect(!guest.hasLegacyPositions && guest.importLegacyPositions() == 0 && guest.position(id) == nil)
        #expect(defaults.dictionary(forKey: "youtube.resumePositions") != nil)
    }

    @Test func clearIgnoresLatePlayerWritesUntilTheNextVideo() throws {
        let suite = "clear." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for scope in ["yt-guest", "bili-2"] {
            let original = PlaybackProgress(scope: scope, defaults: defaults)
            original.save("media", time: 12, duration: 190)
            PlaybackProgress(scope: scope, defaults: defaults).clear()
            original.save("media", time: 20, duration: 190)
            #expect(original.position("media") == nil)
            let next = PlaybackProgress(scope: scope, defaults: defaults)
            next.save("media", time: 38, duration: 190)
            original.save("media", time: 190, duration: 190, finished: true)
            #expect(next.position("media") == 38)
        }
    }

    @Test func explicitLegacyImportAndCleanupLeaveCurrentLibraryIntact() throws {
        let name = "legacy." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let id = "0123456789A"
        let second = "xyz_ABC-123"
        let guest = YouTubeLibrary(defaults: defaults, scope: "yt-guest")
        let account = YouTubeLibrary(defaults: defaults, scope: "yt-signed-in")
        defaults.set([id, "invalid", second, second], forKey: "youtube.watchHistory")
        defaults.set([id: 19.0], forKey: "youtube.resumePositions")
        defaults.set([id], forKey: "youtube.resumeOrder")
        #expect(account.ids(.watched).isEmpty && account.canImportLegacy)
        guest.set(second, in: .watched, enabled: true)
        let result = guest.importLegacy()
        #expect(result.watched == 1 && result.positions == 1)
        #expect(guest.ids(.watched) == [second, id])
        #expect(guest.hasLegacyOriginals && !account.canImportLegacy)
        #expect(account.importLegacy().watched == 0 && account.ids(.watched).isEmpty)
        guest.removeLegacyOriginals()
        #expect(!guest.hasLegacyOriginals)
        #expect(defaults.object(forKey: "youtube.resumeOrder") == nil)
        #expect(PlaybackProgress(scope: guest.scope, defaults: defaults).position(id) == 19)
        #expect(guest.ids(.watched) == [second, id])
    }
}
