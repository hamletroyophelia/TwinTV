import Foundation
import Testing
@testable import TwinTV

struct BiliSharedLinkTests {
    @Test func sharedEpisodesArePlayableByEpisodeID() throws {
        let item = VideoCardItem.Target.season(id: 123, epID: 456)
        let url = try #require(item.shareURL)
        let match = try #require(LinkRouter.parse(url + "?t=2m05s"))
        #expect(match.target == .season(id: 0, epID: 456))
        #expect(match.startTime == 125)
        #expect(match.target.shareURL == url)
        #expect(LinkRouter.parse("EP456")?.target == match.target)
        for value in ["ep", "ep+33", "ep0", "ep5a", "ep-3", "ep18446744073709551616"] {
            #expect(LinkRouter.parse(value) == nil)
        }
    }

    @Test func shareTextDoesNotForwardTrackingFields() throws {
        let match = try #require(LinkRouter.parse("【演示】 哔哩哔哩 https://b23.tv/Ab3d_E?t=72&p=2&share_source=test"))
        #expect(match.target == .web(URL(string: "https://b23.tv/Ab3d_E")!))
        #expect(match.startTime == 72 && match.part == 2)
        #expect(LinkRouter.parse("b23.tv/Ab3d_E/")?.target == match.target)
        #expect(LinkRouter.parse("http://b23.tv/Ab3d_E/")?.target == match.target)
        for value in ["https://evilb23.tv/a23", "https://b23.tv.example.org/abc", "https://b23.tv:444/abc",
                      "https://b23.tv/x/abc", "https://b23.tv/a%2Fb", "https://b23.tv//abc", "https://me@b23.tv/abc",
                      "https://user:password@www.bilibili.com/video/BV1xx411c7mD",
                      "twintv://open?url=twintv%3A%2F%2Fopen%3Furl%3Dep123"] {
            #expect(LinkRouter.parse(value) == nil)
        }
    }

    @Test func onlyKnownBiliMediaRoutesAreAcceptedAsRedirects() throws {
        let match = try #require(BiliShortLink.destination("https://www.bilibili.com/video/BV1xx411c7mD?p=4&t=3m"))
        #expect(match.target == .video(bvid: "BV1xx411c7mD"))
        #expect(match.part == 4 && match.startTime == 180)
        #expect(BiliShortLink.destination("https://live.bilibili.com/234")?.target == .live(roomID: 234))
        #expect(BiliShortLink.destination("https://m.bilibili.com/bangumi/play/ep456")?.target == .season(id: 0, epID: 456))
        for url in ["http://www.bilibili.com/video/BV1xx411c7mD", "https://b23.tv/abc", "https://example.org/",
                    "https://bilibili.com.evil.local/video/BV1xx411c7mD", "https://www.bilibili.com/",
                    "twintv://live/45", "https://youtu.be/xyz_ABC-123", "file:///etc/passwd"] {
            #expect(BiliShortLink.destination(url) == nil)
        }
    }
}
