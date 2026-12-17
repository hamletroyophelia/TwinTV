import Foundation
import Synchronization
import Testing
@testable import TwinTV

/// 2026-11-21 可靠性与资源清理测试：直播弹幕重连退避与主机轮换、字幕后台翻译取消、PlayerModel 停止清理。
struct LiveDanmakuReconnectTests {
    @Test func 断线退避按指数增长并封顶且连上后重置() {
        var policy = LiveDanmakuReconnectPolicy(maxDelay: 15)
        #expect(policy.hostIndex(count: 3) == 0)
        #expect(policy.nextDelay() == 1)
        #expect(policy.hostIndex(count: 3) == 1)
        #expect(policy.nextDelay() == 2)
        #expect(policy.hostIndex(count: 3) == 2)
        #expect(policy.nextDelay() == 4)
        #expect(policy.hostIndex(count: 3) == 0)
        #expect(policy.nextDelay() == 8)
        #expect(policy.nextDelay() == 15)
        #expect(policy.nextDelay() == 15)

        policy.reset()
        #expect(policy.hostIndex(count: 3) == 0)
        #expect(policy.nextDelay() == 1)
    }

    @Test func 主机列表为空时返回零不越界() {
        let policy = LiveDanmakuReconnectPolicy()
        #expect(policy.hostIndex(count: 0) == 0)
    }
}

struct SubtitleTranslationCancelTests {
    @Test func cancel会终止后台翻译任务且不再处理后续批次() async {
        // 构造 120 条字幕（跨越多个 40 条后台批次）
        let lines = (0..<120).map { i in (Double(i * 2), Double(i * 2 + 1), "Line \(i).") }
        let track = SubtitleTrack(name: "English", language: "en", lines: lines)
        let batchCount = Mutex(0)
        let job = SubtitleTranslationJob(
            source: track,
            from: Locale.Language(identifier: "en"),
            to: Locale.Language(identifier: "zh-Hans"),
            translator: { items in
                batchCount.withLock { $0 += 1 }
                try? await Task.sleep(for: .milliseconds(40))
                return items.map { ($0.0, "译:\($0.1)") }
            })

        // 请求第 0 段触发后台任务
        let vtt = await job.vtt(segment: 0, bilingual: false, mediaStart: 0)
        #expect(vtt.contains("译:Line 0."))

        // 立刻取消，等待一段时间后确认后台没有继续跑完所有批次
        await job.cancel()
        #expect(await job.isCancelled)
        let countAfterCancel = batchCount.withLock { $0 }
        try? await Task.sleep(for: .milliseconds(120))
        let countLater = batchCount.withLock { $0 }
        // 最多允许取消前已进入执行的那 1 批结束，绝不会继续跑后续批次
        #expect(countLater <= countAfterCancel + 1)
        #expect(countLater < 4)
    }
}
