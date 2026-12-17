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

    @Test("YouTubeAPI.parseChannelInfo 解析新旧两种频道头部结构与订阅状态")
    func parseChannelInfoSupportsModernAndLegacyHeaders() {
        let legacyJSON: [String: Any] = [
            "header": [
                "c4TabbedHeaderRenderer": [
                    "title": ["simpleText": "Legacy Channel"],
                    "avatar": ["thumbnails": [["url": "https://yt3.ggpht.com/a.jpg"]]],
                    "subscriberCountText": ["simpleText": "12.3万位订阅者"],
                ]
            ],
            "metadata": [
                "channelMetadataRenderer": [
                    "description": "Channel bio"
                ]
            ],
            "subscribeButton": [
                "subscribeButtonRenderer": ["subscribed": true]
            ],
        ]
        let legacy = YouTubeAPI.parseChannelInfo(legacyJSON, channelID: "UClegacy")
        #expect(legacy.name == "Legacy Channel")
        #expect(legacy.avatar == "https://yt3.ggpht.com/a.jpg")
        #expect(legacy.subscribers == "12.3万位订阅者")
        #expect(legacy.description == "Channel bio")
        #expect(legacy.isSubscribed == true)

        let modernJSON: [String: Any] = [
            "header": [
                "pageHeaderViewModel": [
                    "title": ["dynamicTextViewModel": ["text": ["content": "Modern Channel"]]],
                    "image": ["decoratedAvatarViewModel": ["avatar": ["avatarViewModel": ["image": ["sources": [["url": "https://yt3.ggpht.com/b.jpg"]]]]]]],
                    "metadata": [
                        "contentMetadataViewModel": [
                            "metadataRows": [
                                ["metadataParts": [["text": ["content": "@modern"]]]],
                                ["metadataParts": [["text": ["content": "1.5M subscribers"]]]],
                            ]
                        ]
                    ],
                ]
            ],
            "subscribeButtonViewModel": ["isSubscribed": true],
        ]
        let modern = YouTubeAPI.parseChannelInfo(modernJSON, channelID: "UCmodern")
        #expect(modern.name == "Modern Channel")
        #expect(modern.avatar == "https://yt3.ggpht.com/b.jpg")
        #expect(modern.subscribers == "1.5M subscribers")
        #expect(modern.isSubscribed == true)
    }
}
