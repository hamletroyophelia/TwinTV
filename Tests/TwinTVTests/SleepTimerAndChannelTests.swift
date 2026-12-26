import Foundation
import Testing
@testable import TwinTV

@Suite("睡眠定时与 YouTube 频道主页")
struct SleepTimerAndChannelTests {
    @Test("SleepTimer 时间格式化正确")
    @MainActor
    func sleepTimerFormatting() {
        #expect(SleepTimer.format(0) == "00:00")
        #expect(SleepTimer.format(5) == "00:05")
        #expect(SleepTimer.format(900) == "15:00")
        #expect(SleepTimer.format(5400) == "1:30:00")
    }

    @Test("SleepTimer 倒计时结束触发回调，取消后不触发")
    @MainActor
    func sleepTimerFiresAndCancelsCleanly() async {
        var fired = false
        let timer = SleepTimer { fired = true }

        timer.start(seconds: 2)
        #expect(timer.isActive)
        #expect(timer.remainingSeconds == 2)
        timer.cancel()
        #expect(!timer.isActive)
        try? await Task.sleep(for: .milliseconds(1200))
        #expect(!fired)

        timer.start(seconds: 1)
        let deadline = Date().addingTimeInterval(2.5)
        while !fired, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(fired)
        #expect(!timer.isActive)
    }

    @Test("频道订阅关系和公开资料分开解析，支持隐藏订阅数")
    func parseChannelSubscription() throws {
        let page = try YouTubeDataClient.decode(Data(#"{"items":[{"id":"subscription","snippet":{"resourceId":{"kind":"youtube#channel","channelId":"UCabc"}}},{"id":"UCabc","snippet":{"title":"测试频道"}}]}"#.utf8), status: 200)
        #expect(page.items.first?.snippet?.resourceId?.channelId == "UCabc")
        let channel = try #require(page.items.last?.channel)
        #expect(channel.id == "UCabc" && channel.name == "测试频道")
        #expect(!channel.isSubscribed && channel.subscribers == "")
    }
}
