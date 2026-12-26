import Foundation
import Synchronization
import Testing
@testable import TwinTV

/// 2026-11-21 接口调度与取消优化测试：FeedPresenter 刷新取消旧任务、PlayerModel.stop 取消全部在途任务。
@MainActor struct SchedulingTests {
    @Test func FeedPresenter刷新时立刻取消旧请求并只保留新结果() async {
        let firstCancelled = Mutex(false)
        let callCount = Mutex(0)
        let presenter = FeedPresenter(unfiltered: true) { page, refresh in
            let n = callCount.withLock { c -> Int in c += 1; return c }
            if n == 1 {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch is CancellationError {
                    firstCancelled.withLock { $0 = true }
                    throw CancellationError()
                }
            }
            let card = VideoCardItem(
                id: "v-\(n)-\(page)", cover: nil, title: "视频 \(n)", author: "UP",
                viewCount: "", danmakuCount: "", rightBottomBadge: "", reason: "", promotionMark: nil,
                target: .video(bvid: "BV1\(n)"))
            return FeedPresenter.FeedPage(items: [card], noMore: true)
        }

        presenter.requestData()
        try? await Task.sleep(for: .milliseconds(30))
        // 触发刷新：应立刻取消第 1 次慢请求，并采用第 2 次结果。
        presenter.requestData(refresh: true)
        for _ in 0..<40 where presenter.items.isEmpty {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(firstCancelled.withLock { $0 })
        #expect(presenter.items.map(\.title) == ["视频 2"])
        #expect(presenter.state == .loaded)
    }

    @Test func FeedPresenter_cancel取消在途请求且再次进入能恢复() async {
        let cancelled = Mutex(false)
        let requests = Mutex<[Int]>([])
        let presenter = FeedPresenter(unfiltered: true) { page, _ in
            requests.withLock { $0.append(page) }
            if cancelled.withLock({ $0 }) { return FeedPresenter.FeedPage(items: [], noMore: true) }
            do {
                try await Task.sleep(for: .seconds(5))
            } catch is CancellationError {
                cancelled.withLock { $0 = true }
                throw CancellationError()
            }
            return FeedPresenter.FeedPage(items: [], noMore: true)
        }
        presenter.requestData()
        try? await Task.sleep(for: .milliseconds(20))
        presenter.cancel()
        for _ in 0..<30 where !cancelled.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(cancelled.withLock { $0 })
        #expect(!presenter.requesting && !presenter.isRefreshing)
        // A cancelled first page must become eligible for loadIfNeeded when its view returns.
        #expect(presenter.state == .idle)
        presenter.loadIfNeeded()
        for _ in 0..<30 where presenter.requesting { try? await Task.sleep(for: .milliseconds(15)) }
        #expect(requests.withLock { $0 } == [1, 1])
        #expect(presenter.state == .loaded && presenter.reachedEnd)
    }

    @Test func PlayerModel_stop取消全部在途后台任务() async {
        let model = PlayerModel()
        let cancelled = Mutex(0)
        for _ in 0..<3 {
            model.trackTask {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch is CancellationError {
                    cancelled.withLock { $0 += 1 }
                } catch {}
            }
        }
        #expect(model.activeTaskCount == 3)
        try? await Task.sleep(for: .milliseconds(20))
        model.stop()
        #expect(model.activeTaskCount == 0)
        for _ in 0..<30 where cancelled.withLock({ $0 }) < 3 {
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(cancelled.withLock { $0 } == 3)
    }
}
