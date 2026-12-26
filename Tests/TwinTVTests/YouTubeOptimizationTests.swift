import Foundation
import Testing
@testable import TwinTV

@Suite("YouTube 与播放器去重优化")
struct YouTubeOptimizationTests {
    @Test("有限的公开频道内容交错排列并保留全部条目")
    func interleaveFiniteChannelFeed() {
        let input = (0..<60).map { i in
            VideoCardItem(youtube: .init(id: String(format: "%011d", i), title: "Demo", channel: "Channel \(i / 15)"))
        }
        let ordered = RecTuning.diversify(input, cap: nil)
        #expect(ordered.count == input.count)
        #expect(Set(ordered.prefix(4).map(\.authorName)).count == 4)
        #expect(Set(ordered.map(\.id)) == Set(input.map(\.id)))
        #expect(zip(ordered, ordered.dropFirst()).allSatisfy { $0.authorName != $1.authorName })
        #expect(RecTuning.diversify(input, cap: 3).count == 12)
        #expect(RecTuning.diversify(Array(input.prefix(15)), cap: nil).count == 15)
    }

    @Test("提取各类 YouTube 链接中的 11 位视频 ID")
    func extractVideoIDFromSupportedURLs() {
        let cases: [(String, String?)] = [
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "dQw4w9WgXcQ"),
            ("https://m.youtube.com/watch?v=abcDEF_123-&t=42", "abcDEF_123-"),
            ("https://youtu.be/dQw4w9WgXcQ?si=xyz", "dQw4w9WgXcQ"),
            ("https://www.youtube.com/shorts/9bZkp7q19f0", "9bZkp7q19f0"),
            ("https://www.youtube-nocookie.com/embed/9bZkp7q19f0", "9bZkp7q19f0"),
            ("https://www.youtube.com/live/jfKfPfyJRdk", "jfKfPfyJRdk"),
            ("https://www.youtube.com/watch?v=short", nil),
            ("https://www.youtube.com/@channel", nil),
            ("https://example.com/watch?v=dQw4w9WgXcQ", nil),
        ]
        for (raw, expected) in cases {
            let url = URL(string: raw)!
            #expect(YouTubeAPI.extractVideoID(from: url) == expected, "URL: \(raw)")
        }
    }

    @Test("官方视频资料保留点赞统计、本机操作与官方操作分开")
    func watchStatistics() throws {
        let page = try YouTubeDataClient.decode(Data(#"{"items":[{"id":"AAAAAAAAAAA","snippet":{"title":"Title","description":"About","channelId":"UCname"},"statistics":{"viewCount":"48","likeCount":"32"}}]}"#.utf8), status: 200)
        let item = try #require(page.items.first)
        #expect(item.statistics?.likeCount == "32" && item.video?.views == "48")
        #expect(item.snippet?.description == "About" && item.video?.channelID == "UCname")
    }

    @Test("YouTube 直播流与已结束录像状态不同")
    func liveAndEnded() throws {
        let page = try YouTubeDataClient.decode(Data(#"{"items":[{"id":"AAAAAAAAAAA","snippet":{"title":"Live","liveBroadcastContent":"live"},"liveStreamingDetails":{"activeLiveChatId":"chat"}},{"id":"BBBBBBBBBBB","snippet":{"title":"Archive"},"liveStreamingDetails":{"actualStartTime":"1","actualEndTime":"2"}}]}"#.utf8), status: 200)
        #expect(page.items.compactMap(\.video).map(\.isLive) == [true,false])
        #expect(page.items.first?.liveStreamingDetails?.activeLiveChatId == "chat")
    }

    @Test("YouTube 播放页与嵌入播放器不再调用 NSWorkspace.shared.open 跳转外部浏览器")
    func youtubePlayerDoesNotJumpToExternalBrowser() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/TwinTV/UI")
        for file in ["YouTubePlayerView.swift", "YouTubeEmbedPlayer.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            #expect(!source.contains("NSWorkspace.shared.open"), "\(file) 不应再调用 NSWorkspace.shared.open")
        }
    }

    @Test("PlayerSettingsPanel 包含弹幕、字幕与画面三栏")
    func playerSettingsPanelHasNoDuplicatePlaybackTab() {
        #expect(PlayerSettingsPanel.Tab.allCases == [.danmaku, .subtitle, .video])
    }

    @Test("双击视频画面默认绑定全屏放大与缩小还原")
    func doubleClickDefaultsToFullScreen() {
        #expect(PlayerPreferences.MouseTrigger.doubleClick.defaultAction == .fullScreen)
        #expect(PlayerPreferences.MouseTrigger.singleClick.defaultAction == .playPause)
        #expect(PlayerPreferences.MouseTrigger.scrollUp.defaultAction == .none)
        #expect(PlayerPreferences.MouseTrigger.scrollDown.defaultAction == .none)
        let key = PlayerPreferences.MouseTrigger.doubleClick.key
        let saved = UserDefaults.standard.object(forKey: key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        UserDefaults.standard.removeObject(forKey: key)
        #expect(PlayerPreferences.action(for: .doubleClick) == .fullScreen)
    }

    @Test("公开 Atom 频道支持 UTF-8 实体、重复项和有效视频校验")
    func parsePublicFeed() throws {
        let channel = "UCLA_DiR1FfKNvjuUpBHmylQ"
        let entry = """
        <entry><yt:videoId>xyz_ABC-123</yt:videoId><yt:channelId>\(channel)</yt:channelId>
        <title>空间站 &amp; Science</title><author><name>NASA</name></author><published>2026-12-24T12:34:56Z</published>
        <media:thumbnail url="https://i.ytimg.com/vi/xyz_ABC-123/hqdefault.jpg"/><media:statistics views="492"/></entry>
        """
        let xml = """
        <feed xmlns:yt="urn:yt" xmlns:media="urn:media"><title>NASA</title>
        \(entry)\(entry)<entry><yt:videoId>invalid</yt:videoId><title>X</title></entry></feed>
        """
        let feed = try YouTubePublicFeed.parse(Data(xml.utf8), channel: channel)
        #expect(feed.videos.count == 1 && feed.name == "NASA")
        let video = try #require(feed.videos.first)
        #expect(video.title == "空间站 & Science" && video.channelID == channel)
        #expect(video.views == "492" && video.published == "2026-12-24")
        #expect(video.thumbnail == "https://i.ytimg.com/vi/xyz_ABC-123/hqdefault.jpg")
    }

    @Test("只使用服务端顶层分页标记，忽略条目内额外字段")
    func pageUsesTopLevelToken() throws {
        let page = try YouTubeDataClient.decode(Data(#"{"items":[{"nextPageToken":"bad","id":{"videoId":"Abcdefg1234"},"snippet":{"title":"Clip"}}],"nextPageToken":"good"}"#.utf8), status: 200)
        #expect(page.nextPageToken == "good")
        #expect(page.items.first?.video?.id == "Abcdefg1234")
    }

    @Test("公开频道与链接拒绝伪造域名、跨频道条目和非频道响应")
    func channelInputAndFeedValidation() throws {
        let id = "UCLA_DiR1FfKNvjuUpBHmylQ"
        #expect(YouTubeAPI.channelID("https://www.youtube.com/channel/\(id)/videos") == id)
        #expect(YouTubeAPI.channelID("https://notyoutube.com/channel/\(id)") == nil)
        #expect(YouTubeAPI.channelID("UCx") == nil)
        let xml = #"<feed xmlns:yt="urn:yt"><title>Feed</title><entry><yt:channelId>wrong</yt:channelId><yt:videoId>AAAAAAAAAAA</yt:videoId><title>test</title></entry></feed>"#
        #expect(try YouTubePublicFeed.parse(Data(xml.utf8), channel: id).videos.isEmpty)
        #expect(throws: BiliError.self) { try YouTubePublicFeed.parse(Data("<html/>".utf8), channel: id) }
        #expect(throws: BiliError.self) { try YouTubePublicFeed.parse(Data("<!DOCTYPE feed><feed/>".utf8), channel: id) }
    }
}
