import Foundation
import Synchronization
import Testing
@testable import TwinTV

@MainActor struct PlayQueueTests {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("twintv-queue-\(UUID().uuidString)")
            .appendingPathComponent("play-queue.json")
    }

    @Test func switchingPlatformsSkipsUnavailableItemsWithoutRemovingThem() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PlayQueueStore(storageURL: url)
        let first = PlayQueueItem(kind: .bilibiliVideo(bvid: "BV1A"), title: "A")
        let second = PlayQueueItem(kind: .youtube(id: "0123456789A"), title: "B")
        let third = PlayQueueItem(kind: .bilibiliSeason(seasonID: 8, epID: 10), title: "C")
        [first, second, third].forEach { _ = store.append($0) }
        store.markPlaying(kind: second.kind)
        store.configure(bilibili: true, youtube: false)
        #expect(store.nextAfter(kind: first.kind) == third)
        #expect(store.firstPlayable == third)
        #expect(store.startPlaylist([second.cardItem], next: nil) == nil)
        #expect(store.items == [first, second, third])
        store.configure(bilibili: false, youtube: true)
        #expect(store.nextAfter(kind: second.kind) == nil)
        #expect(store.firstPlayable == second)
        store.configure(bilibili: true, youtube: true)
        #expect(store.nextAfter(kind: first.kind) == second)
        #expect(PlayQueueStore(storageURL: url).items == store.items)
    }

    @Test func 跨平台清单去重排序推进与持久化() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let store = PlayQueueStore(storageURL: url)
        let bv1 = PlayQueueItem(kind: .bilibiliVideo(bvid: "BV1A"), title: "B站视频1", author: "UP1")
        let yt1 = PlayQueueItem(kind: .youtube(id: "dQw4w9WgXcQ"), title: "YouTube视频", author: "Ch1")
        let ep1 = PlayQueueItem(kind: .bilibiliSeason(seasonID: 100, epID: 2001), title: "番剧第1集", author: "番剧")

        #expect(store.append(bv1))
        #expect(!store.append(bv1))  // 去重
        #expect(store.append(yt1))
        #expect(store.items.map(\.id) == [bv1.id, yt1.id])

        // 正在播 bv1 时，“下一首播放” ep1 应插到 bv1 之后、yt1 之前
        store.markPlaying(kind: bv1.kind)
        #expect(store.currentID == bv1.id)
        store.playNext(ep1)
        #expect(store.items.map(\.id) == [bv1.id, ep1.id, yt1.id])
        #expect(store.nextAfter(kind: bv1.kind)?.id == ep1.id)
        #expect(store.nextAfter(kind: ep1.kind)?.id == yt1.id)
        #expect(store.nextAfter(kind: yt1.kind) == nil)
        // 不在清单里的视频不强行接清单
        #expect(store.nextAfter(kind: .bilibiliVideo(bvid: "BV_OTHER")) == nil)

        // 上移 / 下移
        store.moveUp(id: yt1.id)
        #expect(store.items.map(\.id) == [bv1.id, yt1.id, ep1.id])
        store.moveDown(id: bv1.id)
        #expect(store.items.map(\.id) == [yt1.id, bv1.id, ep1.id])

        // 重启恢复持久化
        let restored = PlayQueueStore(storageURL: url)
        #expect(restored.items.map(\.id) == [yt1.id, bv1.id, ep1.id])
        #expect(restored.currentID == bv1.id)

        // 移除与清空
        restored.remove(id: bv1.id)
        #expect(restored.currentID == nil)
        #expect(restored.items.count == 2)
        restored.clear()
        #expect(restored.items.isEmpty)
    }

    @Test func 播放策略语义与映射正确() {
        #expect(PlayStrategy(rawValue: 0) == .recommend)
        #expect(PlayStrategy(rawValue: 1) == .sequence)
        #expect(PlayStrategy(rawValue: 2) == .loop)
        #expect(PlayStrategy(rawValue: 3) == .pause)

        #expect(PlayStrategy.recommend.autoAdvances)
        #expect(PlayStrategy.recommend.allowsRecommendFallback)
        #expect(PlayStrategy.sequence.autoAdvances)
        #expect(!PlayStrategy.sequence.allowsRecommendFallback)
        #expect(!PlayStrategy.loop.autoAdvances)
        #expect(!PlayStrategy.pause.autoAdvances)
    }
}


extension PlayQueueTests {
    private nonisolated static func entry(_ value: Int) -> PlayQueueItem {
        PlayQueueItem(kind: value.isMultiple(of: 2) ? .youtube(id: String(format: "q%010d", value))
                      : .bilibiliVideo(bvid: String(format: "BV%010d", value)), title: "\(value)")
    }

    @Test func threePagesContinueAfterGridClosesAndRestore() async throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PlayQueueStore(storageURL: url)
        let origin = PlaylistCursor { page, token, _ in
            #expect(token == (page == 1 ? nil : "cursor-\(page)"))
            let ids = (page * 50 - 49)...(page * 50)
            return .init(cards: ids.map { Self.entry($0).cardItem }, next: page < 3 ? "cursor-\(page + 1)" : nil)
        }
        var grid: FeedPresenter? = .playlist(origin)
        grid?.loadIfNeeded()
        for _ in 0..<100 {
            if grid?.state == .loaded { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let cards = try #require(grid?.items)
        #expect(cards.count == 50)
        let first = store.startPlaylist(cards, next: grid?.playlistNext)
        grid?.cancel()
        grid = nil
        await store.waitForPages()
        #expect(first?.target == Self.entry(1).cardItem.target)
        #expect(store.items.map(\.id) == (1...150).map { Self.entry($0).id })
        #expect(store.nextAfter(kind: Self.entry(50).kind) == Self.entry(51))
        #expect(store.nextAfter(kind: Self.entry(100).kind) == Self.entry(101))
        #expect(!store.filling && store.pageError == nil)
        let reopened = PlayQueueStore(storageURL: url)
        #expect(reopened.items == store.items && reopened.currentID == Self.entry(1).id)
    }

    @Test func retryPreservesManualOrderAndRemovals() async throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PlayQueueStore(storageURL: url)
        let attempts = Mutex<[Int]>([])
        let cursor = PlaylistCursor { page, _, _ in
            let index = attempts.withLock { $0.append(page); return $0.count }
            if page == 2 && index == 2 { throw URLError(.timedOut) }
            let ids = page == 1 ? [1,2] : page == 2 ? [2,3,3,4] : [4,5]
            return .init(cards: ids.map { Self.entry($0).cardItem }, next: page < 3 ? "\(page)" : nil)
        }
        let batch = try await cursor.fetch()
        store.startPlaylist(batch.cards, next: batch.next)
        await store.waitForPages()
        #expect(store.canRetryPage && store.waitingForNext(Self.entry(2).kind))
        store.remove(id: Self.entry(2).id)
        store.playNext(Self.entry(4))
        store.retryPage()
        await store.waitForPages()
        #expect(attempts.withLock { $0 } == [1,2,2,3])
        #expect(store.items.map(\.id) == [1,4,3,5].map { Self.entry($0).id })
        #expect(!store.canRetryPage && !store.filling)
    }

    @Test func ignoredStalePageAndEmptyPlaylist() async throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = PlayQueueStore(storageURL: url)
        for clear in [true, false] {
            let (started, signal) = AsyncStream.makeStream(of: Bool.self)
            let (delayed, release) = AsyncStream.makeStream(of: Bool.self)
            let cursor = PlaylistCursor { _, _, _ in
                signal.yield(true)
                for await _ in delayed { break }
                return .init(cards: [Self.entry(99).cardItem], next: nil)
            }
            store.startPlaylist([Self.entry(1).cardItem], next: cursor)
            for await _ in started { break }
            #expect(store.startPlaylist([], next: nil) == nil)
            #expect(store.items == [Self.entry(1)])
            if clear { store.clear() } else { store.startPlaylist([Self.entry(8).cardItem], next: nil) }
            release.yield(true)
            await Task.yield()
            #expect(store.items == (clear ? [] : [Self.entry(8)]))
        }
    }

    @Test func unavailablePagesAndRepeatedCursor() async throws {
        let cursor = PlaylistCursor { page, _, _ in
            .init(cards: page == 1 ? [] : [Self.entry(3).cardItem], next: page == 1 ? "a" : "b")
        }
        let first = try await cursor.fetch()
        #expect(first.cards.count == 1 && first.next?.page == 3)
        await #expect(throws: BiliError.self) { try await first.next?.fetch() }
    }
}
