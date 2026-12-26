import Foundation
import Synchronization
import Testing
@testable import TwinTV

@MainActor struct InboxTests {
    nonisolated private static func page(_ json: String) throws -> InboxPage {
        try JSONDecoder().decode(InboxPage.self, from: Data(json.utf8))
    }

    @Test func likeEnvelopeAndOnlyOfficialDestinations() throws {
        let page = try Self.page(#"{"total":{"items":[{"id":"12","like_time":31,"counts":5,"users":[{"nickname":"A"}],"item":{"uri":"//www.bilibili.com/video/BV1234567890?t=36","title":"Test"}},{"id":0}],"cursor":{"is_end":true}}}"#)
        let item = try #require(page.items.first)
        #expect(page.items.count == 1 && item.users == ["A"] && page.isEnd)
        #expect(item.id == 12 && item.time == 31 && item.action == "等5人")
        let link = try #require(item.destination)
        #expect(link.scheme == "https")
        #expect(LinkRouter.parse(link)?.startTime == 36)
        for bad in ["https://notbilibili.com/", "https://bilibili.com.example/", "file:///tmp/example",
                    "https://someone@bilibili.com/", "httpx://www.bilibili.com/", "https://www.bilibili.com:8888/"] {
            let entry = InboxFeedItem(id: 2, users: [], avatar: "", action: "", content: "", target: "", uri: bad, time: 0)
            #expect(entry.destination == nil)
        }
    }

    @Test func failedPageRetriesSameCursorAndStopsOnRepeat() async throws {
        let attempts = Mutex<[String]>([])
        let model = InboxModel(kind: .reply) { _, id, time in
            let count = attempts.withLock { list in list.append("\(id)-\(time)"); return list.count }
            if count == 2 { throw URLError(.timedOut) }
            if count == 1 {
                return try Self.page(#"{"items":[{"id":1,"reply_time":12,"user":{"nickname":"B"}}],"cursor":{"is_end":false,"id":3,"time":12}}"#)
            }
            return try Self.page(#"{"items":[{"id":1},{"id":7}],"cursor":{"is_end":false,"id":3,"time":12}}"#)
        }
        model.loadMore()
        await model.waitForLoad()
        #expect(model.items.map(\.id) == [1] && !model.isEnd)
        model.loadMore()
        await model.waitForLoad()
        #expect(model.error != nil && model.items.count == 1)
        model.retry()
        await model.waitForLoad()
        #expect(model.error == nil && model.isEnd && model.items.map(\.id) == [1, 7])
        #expect(attempts.withLock { $0 } == ["0-0", "3-12", "3-12"])
    }

    @Test func replacedFetchCannotOverwriteNewNotifications() async throws {
        let n = Mutex(0)
        let model = InboxModel(kind: .at) { _, _, _ in
            let i = n.withLock { value in value += 1; return value }
            if i == 1 {
                try? await Task.sleep(for: .milliseconds(110))
                return try Self.page(#"{"items":[{"id":1,"at_time":10}]}"#)
            }
            return try Self.page(#"{"items":[{"id":12,"at_time":40}]}"#)
        }
        model.loadMore()
        while n.withLock({ $0 }) == 0 { await Task.yield() }
        model.loadMore(refresh: true)
        await model.waitForLoad()
        #expect(model.items.map(\.id) == [12] && model.items.first?.time == 40 && !model.loading)
    }
}
