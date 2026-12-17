import Foundation
import Testing
@testable import TwinTV

@Suite("P2：跨平台搜索与链接直达路由")
struct LinkRouterAndSearchTests {
    @Test("LinkRouter 正确识别 B 站与 YouTube 各类链接和编号")
    func parseSupportedLinks() {
        #expect(LinkRouter.parse("BV1xx411c7mD")?.target == .video(bvid: "BV1xx411c7mD"))
        #expect(LinkRouter.parse("https://www.bilibili.com/video/BV1xx411c7mD?p=2")?.target == .video(bvid: "BV1xx411c7mD"))
        #expect(LinkRouter.parse("m.bilibili.com/video/BV1xx411c7mD")?.target == .video(bvid: "BV1xx411c7mD"))
        #expect(LinkRouter.parse("ss12345")?.target == .season(id: 12345, epID: nil))
        #expect(LinkRouter.parse("https://www.bilibili.com/bangumi/play/ss28228")?.target == .season(id: 28228, epID: nil))
        #expect(LinkRouter.parse("https://live.bilibili.com/7777")?.target == .live(roomID: 7777))
        #expect(LinkRouter.parse("https://www.youtube.com/watch?v=dQw4w9WgXcQ")?.target == .youtube(id: "dQw4w9WgXcQ"))
        #expect(LinkRouter.parse("https://youtu.be/dQw4w9WgXcQ")?.target == .youtube(id: "dQw4w9WgXcQ"))
        #expect(LinkRouter.parse("https://www.youtube.com/shorts/9bZkp7q19f0")?.target == .youtube(id: "9bZkp7q19f0"))
    }

    @Test("LinkRouter 支持 twintv:// 自定义协议与嵌套 open?url=")
    func parseCustomScheme() {
        #expect(LinkRouter.parse("twintv://video/BV1xx411c7mD")?.target == .video(bvid: "BV1xx411c7mD"))
        #expect(LinkRouter.parse("twintv://season/28228/123456")?.target == .season(id: 28228, epID: 123456))
        #expect(LinkRouter.parse("twintv://live/7777")?.target == .live(roomID: 7777))
        #expect(LinkRouter.parse("twintv://youtube/dQw4w9WgXcQ")?.target == .youtube(id: "dQw4w9WgXcQ"))
        #expect(
            LinkRouter.parse("twintv://open?url=https%3A%2F%2Fyoutu.be%2FdQw4w9WgXcQ")?.target
                == .youtube(id: "dQw4w9WgXcQ")
        )
    }

    @Test("LinkRouter 拒绝非法或非视频输入")
    func rejectInvalidLinks() {
        #expect(LinkRouter.parse("") == nil)
        #expect(LinkRouter.parse("随便搜个关键词") == nil)
        #expect(LinkRouter.parse("BV123") == nil)
        #expect(LinkRouter.parse("https://example.com/video/BV1xx411c7mD") == nil)
        #expect(LinkRouter.parse("twintv://unknown/123") == nil)
    }

    @Test("SearchView.availableKinds 正确响应平台开关并包含 YouTube 搜索")
    @MainActor
    func searchViewAvailableKinds() {
        #expect(SearchView.availableKinds(bilibiliOn: true, youtubeOn: true) == [.video, .user, .bangumi, .cinema, .youtube])
        #expect(SearchView.availableKinds(bilibiliOn: true, youtubeOn: false) == [.video, .user, .bangumi, .cinema])
        #expect(SearchView.availableKinds(bilibiliOn: false, youtubeOn: true) == [.youtube])
    }
}
