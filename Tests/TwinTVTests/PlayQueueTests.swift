import Foundation
import Testing
@testable import TwinTV

@MainActor struct PlayQueueTests {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("twintv-queue-\(UUID().uuidString)")
            .appendingPathComponent("play-queue.json")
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
