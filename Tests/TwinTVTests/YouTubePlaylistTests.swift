import Foundation
import Testing
@testable import TwinTV

@Suite("YouTube 频道播单解析与 UI 对齐")
struct YouTubePlaylistTests {
    @Test("官方播单响应保留下一页、标题、封面和条目数，略过不可用项")
    func parsePlaylists() throws {
        let data = Data(#"{"items":[{"id":"PL123","snippet":{"title":"Space","channelTitle":"NASA","thumbnails":{"medium":{"url":"https://i.ytimg.com/m"},"high":{"url":"https://i.ytimg.com/h"}}},"contentDetails":{"itemCount":73}},{"id":"oops"}],"nextPageToken":"second"}"#.utf8)
        let result = try YouTubeDataClient.decode(data, status: 200)
        let lists = result.items.compactMap(\.playlist)
        #expect(result.nextPageToken == "second")
        #expect(lists.count == 1)
        let first = try #require(lists.first)
        #expect(first.id == "PL123" && first.title == "Space" && first.channelName == "NASA")
        #expect(first.cover == "https://i.ytimg.com/h" && first.videoCountText == "73 个视频")
    }

    @Test("官方接口按页码令牌加载长播单，授权信息不写入地址")
    func requestContinuation() throws {
        let client = YouTubeDataClient(access: .key("test-key"))
        let request = try client.request(.playlistItems, ["playlistId":"PL123", "maxResults":"50"], page: "opaque==")
        #expect(request.value(forHTTPHeaderField: "X-Goog-Api-Key") == "test-key")
        let url = try #require(request.url)
        #expect(url.host == "youtube.googleapis.com")
        #expect(url.path.hasSuffix("/playlistItems"))
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(fields.first(where: { $0.name == "pageToken" })?.value == "opaque==")
        #expect(!url.absoluteString.contains("test-key"))
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    }

    @Test("播放条目与视频元数据分开解析，隐藏已删除和私密视频")
    func parsePlaylistItemsAndVideos() throws {
        let playlist = Data(#"{"items":[{"id":"item","contentDetails":{"videoId":"Abcdefg1234"}}],"nextPageToken":"more"}"#.utf8)
        let page = try YouTubeDataClient.decode(playlist, status: 200)
        #expect(page.items.first?.videoID == "Abcdefg1234")
        #expect(page.nextPageToken == "more")
        let data = Data(#"{"items":[{"id":"Abcdefg1234","snippet":{"title":"Test","channelTitle":"NASA","publishedAt":"2024-01-01T00:00:00Z"},"statistics":{"viewCount":"42"},"contentDetails":{"duration":"PT1M37S"}},{"id":"AAAAAAAAAAA","snippet":{"title":"Private video"}},{"id":"BBBBBBBBBBB","status":{"privacyStatus":"private"},"snippet":{"title":"Hidden"}}]}"#.utf8)
        let videos = try YouTubeDataClient.decode(data, status: 200).items.compactMap(\.video)
        #expect(videos.count == 1)
        let video = try #require(videos.first)
        #expect(video.channel == "NASA" && video.title == "Test" && video.published == "2024-01-01")
        #expect(video.views == "42" && video.duration == TwinFormat.sec2Time(97))
    }

    @Test("YouTubeChannelView 包含视频、播单、帖子三个标签")
    func youtubeChannelTabsIncludePlaylists() {
        #expect(YouTubeChannelView.Tab.allCases == [.videos, .playlists, .posts])
        #expect(YouTubeChannelView.Tab.playlists.title == "播单")
    }
}
