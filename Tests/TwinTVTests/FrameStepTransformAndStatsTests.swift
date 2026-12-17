import Foundation
import QuartzCore
import Testing
@testable import TwinTV

@Suite("逐帧步进、画面变换与观看统计测试")
struct FrameStepTransformAndStatsTests {
    @Test("formatFrameTime 精确输出百分秒并安全处理非法值")
    @MainActor
    func formatFrameTimePrecision() {
        #expect(PlaybackControlsModel.formatFrameTime(0) == "00:00.00")
        #expect(PlaybackControlsModel.formatFrameTime(65.334) == "01:05.33")
        #expect(PlaybackControlsModel.formatFrameTime(-3.5) == "00:00.00")
        #expect(PlaybackControlsModel.formatFrameTime(.nan) == "00:00.00")
    }

    @Test("VideoTransform 规范化角度、旋转、镜像与还原行为正确")
    func videoTransformBehavior() {
        var vt = PlayerPreferences.VideoTransform()
        #expect(vt.isIdentity)
        #expect(vt.summary == "正常")
        #expect(CATransform3DIsIdentity(vt.layerTransform()))

        vt.rotateClockwise()
        #expect(vt.rotationDegrees == 90)
        #expect(vt.summary == "90°")
        #expect(!CATransform3DIsIdentity(vt.layerTransform()))

        vt.isMirrored = true
        #expect(vt.summary == "镜像 · 90°")

        let normalized = PlayerPreferences.VideoTransform(isMirrored: false, rotationDegrees: -90)
        #expect(normalized.rotationDegrees == 270)

        vt.reset()
        #expect(vt.isIdentity)
        #expect(vt.summary == "正常")
    }

    @Test("WatchStats 准确汇总近 7/30 天观看数、平均完播率与活跃时段")
    func watchStatsSummary() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(secondsFromGMT: 8 * 3600))
        let nowDate = try #require(cal.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 21, minute: 0)))
        let now = nowDate.timeIntervalSince1970

        let e1 = WatchEvent(platform: .bilibili, id: "BV1", time: now - 3600, watched: 0.8)          // 晚间 20:00（近7天）
        let e2 = WatchEvent(platform: .bilibili, id: "BV2", time: now - 2 * 86_400, watched: 0.6)  // 晚间 21:00（近7天）
        let e3 = WatchEvent(platform: .bilibili, id: "BV3", time: now - 15 * 86_400, watched: 1.0) // 晚间 21:00（近30天）
        let eOld = WatchEvent(platform: .bilibili, id: "BV4", time: now - 45 * 86_400, watched: 0.1) // 超过30天

        let stats = WatchStats.summarize(events: [e1, e2, e3, eOld], now: now, calendar: cal)
        #expect(stats.last7DaysCount == 2)
        #expect(stats.last30DaysCount == 3)
        #expect(stats.completionText == "80%")
        #expect(stats.peakPeriodLabel == "晚间")

        let empty = WatchStats.summarize(events: [], now: now, calendar: cal)
        #expect(empty.last30DaysCount == 0)
        #expect(empty.completionText == "—")
        #expect(empty.peakPeriodLabel == "—")
    }
}
