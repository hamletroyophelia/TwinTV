import Foundation
import Testing
@testable import TwinTV

@MainActor
@Suite struct FeedNavigationTests {
    nonisolated private static func card(_ id: String, ad: Bool = false) -> VideoCardItem {
        VideoCardItem(id: id, cover: nil, title: "Video \(id)", author: "Test", viewCount: "0",
                      danmakuCount: "", rightBottomBadge: "01:12", reason: "", promotionMark: nil,
                      target: .video(bvid: id), isAd: ad)
    }

    private func loaded(_ presenter: FeedPresenter) async throws {
        for _ in 0..<200 where presenter.requesting {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!presenter.requesting)
    }

    @Test func stalePageCannotAdvanceAfterRefresh() async throws {
        actor Requests {
            var tokens = [String]()
            var delayed = false
            func fetch(_ page: Int, _ refresh: Bool, _ cursor: FeedPresenter.Cursor) async -> FeedPresenter.FeedPage {
                if page == 1 {
                    let id = refresh ? "new" : "old"
                    return .init(items: [FeedNavigationTests.card(id)], noMore: false, next: .init(token: id))
                }
                let token = cursor.token ?? "missing"
                tokens.append(token)
                if token == "old" {
                    delayed = true
                    try? await Task.sleep(for: .seconds(2))
                    return .init(items: [FeedNavigationTests.card("stale")], noMore: false, next: .init(token: "wrong"))
                }
                return .init(items: [FeedNavigationTests.card("new"), FeedNavigationTests.card("end")], noMore: true)
            }
        }
        let requests = Requests()
        let presenter = FeedPresenter(unfiltered: true) { page, refresh, cursor in
            await requests.fetch(page, refresh, cursor)
        }
        presenter.loadIfNeeded()
        try await loaded(presenter)
        presenter.requestData()
        for _ in 0..<200 where await !requests.delayed { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await requests.delayed)
        presenter.requestData(refresh: true)
        try await loaded(presenter)
        presenter.requestData()
        try await loaded(presenter)
        #expect(await requests.tokens == ["old", "new"])
        #expect(presenter.items.map(\.id) == ["new", "end"])
        #expect(presenter.refreshCount == 1 && presenter.reachedEnd)
    }

    @Test func pageFailureAndRefreshFailureKeepItemsAndRetrySameRequest() async throws {
        actor Counter {
            var attempt = 0
            func count() -> Int { attempt += 1; return attempt }
        }
        let counter = Counter()
        let presenter = FeedPresenter(unfiltered: true) { page, refresh, cursor in
            let attempt = await counter.count()
            if attempt == 1 { return .init(items: [Self.card("a")], noMore: false, next: .init(token: "page2")) }
            if attempt == 2 || attempt == 4 { throw URLError(.timedOut) }
            if attempt == 3 {
                #expect(!refresh && page == 2 && cursor.token == "page2")
                return .init(items: [Self.card("b")], noMore: true)
            }
            #expect(refresh && page == 1 && cursor.token == nil)
            return .init(items: [Self.card("c")], noMore: true)
        }
        presenter.loadIfNeeded()
        try await loaded(presenter)
        presenter.requestData()
        try await loaded(presenter)
        #expect(presenter.items.map(\.id) == ["a"])
        #expect(presenter.state == .error(URLError(.timedOut).twinUserMessage))
        presenter.retry()
        try await loaded(presenter)
        presenter.requestData(refresh: true)
        try await loaded(presenter)
        #expect(presenter.items.map(\.id) == ["a", "b"])
        #expect(presenter.reachedEnd)
        presenter.retry()
        try await loaded(presenter)
        #expect(presenter.items.map(\.id) == ["c"])
        #expect(presenter.state == .loaded && presenter.reachedEnd)
    }

    @Test func duplicateAdOnlyAndEmptyPagesAreBoundedAndRecoverable() async throws {
        let presenter = FeedPresenter(unfiltered: true) { page, _ in
            if page == 1 { return .init(items: [Self.card("ad", ad: true)], noMore: false) }
            if page <= 4 { return .init(items: [], noMore: false) }
            return .init(items: [Self.card("visible"), Self.card("visible")], noMore: true)
        }
        presenter.loadIfNeeded()
        try await loaded(presenter)
        #expect(!presenter.reachedEnd && presenter.nonAdItems.isEmpty)
        presenter.requestData()
        try await loaded(presenter)
        #expect(presenter.reachedEnd && presenter.nonAdItems.map(\.id) == ["visible"])
    }

    @Test func repeatContinuationNeverLoops() async throws {
        let presenter = FeedPresenter(unfiltered: true) { page, _, _ in
            .init(items: [Self.card("\(page)")], noMore: false, next: .init(token: "repeat"))
        }
        presenter.loadIfNeeded()
        try await loaded(presenter)
        presenter.requestData()
        try await loaded(presenter)
        guard case .error(let message) = presenter.state else { Issue.record("未报错"); return }
        #expect(message.contains("重复") && presenter.items.count == 1)
    }

    @Test func pageAllPublicChannelsOnce() {
        let ids = (0..<14).map { "UC" + String(format: "%022d", $0) }
        let all = ["not-a-channel"] + ids + ids
        let first = YouTubeAPI.channelBatch(all, continuation: nil)
        let second = YouTubeAPI.channelBatch(all, continuation: first.next)
        let last = YouTubeAPI.channelBatch(all, continuation: second.next)
        #expect(first.ids + second.ids + last.ids == ids)
        #expect(last.next == nil)
        #expect(YouTubeAPI.channelBatch(all, continuation: String(Int.max)).ids.isEmpty)
    }

    @Test func videoMetadataAndMalformedDurations() throws {
        let json = Data(#"{"bvid":"BV1demo","type":"video","mid":973,"author":"Example","duration":"5:03"}"#.utf8)
        let hit = try JSONDecoder().decode(SearchItem.self, from: json)
        #expect(hit.mid == 973 && VideoCardItem.seconds(hit.duration) == 303)
        let card = VideoCardItem(youtube: .init(id: "0123456789A", channel: "Space", channelID: "UCLA_DiR1FfKNvjuUpBHmylQ"))
        #expect(YouTubeAPI.isChannelID(card.channelID) && card.authorName == "Space")
        for invalid in ["", "1:xx", "1:2:3:4", "-1:20", ":", "\(Int.max):01", "1:\(Int.max)"] {
            #expect(VideoCardItem.seconds(invalid) == nil)
        }
    }
}
