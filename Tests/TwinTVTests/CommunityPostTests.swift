import Foundation
import Testing
@testable import TwinTV

@Suite("CommunityPostAPI")
struct CommunityPostTests {

    @Test("BiliAPI 解析图文(Opus)、经典相簿(Draw)、转发带视频动态，并过滤纯视频投稿")
    func parseBiliDynamics() throws {
        let json: [String: Any] = [
            "code": 0,
            "data": [
                "has_more": true,
                "offset": "987654321",
                "items": [
                    // 1. 纯视频动态应被过滤
                    [
                        "id_str": "100",
                        "type": "DYNAMIC_TYPE_AV",
                        "modules": [
                            "module_author": ["name": "UP0", "mid": 1001, "pub_time": "1小时前"],
                            "module_dynamic": ["desc": ["text": "新视频"]],
                        ],
                    ],
                    // 2. 新版 Opus 多图动态
                    [
                        "id_str": "200",
                        "type": "DYNAMIC_TYPE_DRAW",
                        "basic": [
                            "comment_id_str": "88990011",
                            "comment_type": 11,
                        ],
                        "modules": [
                            "module_author": [
                                "name": "摄影师小王",
                                "mid": 2002,
                                "face": "//i0.hdslb.com/bfs/face/avatar.jpg",
                                "pub_time": "2小时前",
                            ],
                            "module_dynamic": [
                                "major": [
                                    "type": "MAJOR_TYPE_OPUS",
                                    "opus": [
                                        "title": "秋日随拍",
                                        "summary": ["text": "今天天气真好"],
                                        "pics": [
                                            ["url": "http://i0.hdslb.com/bfs/new_dyn/1.jpg"],
                                            ["url": "//i0.hdslb.com/bfs/new_dyn/2.jpg"],
                                        ],
                                    ],
                                ],
                            ],
                            "module_stat": [
                                "like": ["count": 12500],
                                "comment": ["count": 320],
                                "forward": ["count": 45],
                            ],
                        ],
                    ],
                    // 3. 转发动态（含引用正文 + 附带视频）
                    [
                        "id_str": "300",
                        "type": "DYNAMIC_TYPE_FORWARD",
                        "modules": [
                            "module_author": ["name": "转发者", "mid": 3003, "pub_time": "3小时前"],
                            "module_dynamic": ["desc": ["text": "太强了！"]],
                        ],
                        "orig": [
                            "modules": [
                                "module_author": ["name": "原作者", "mid": 4004],
                                "module_dynamic": [
                                    "desc": ["text": "原动态内容"],
                                    "major": [
                                        "type": "MAJOR_TYPE_ARCHIVE",
                                        "archive": [
                                            "bvid": "BV1xx411c7mD",
                                            "title": "演示视频",
                                            "cover": "https://i0.hdslb.com/bfs/archive/cover.jpg",
                                            "duration_text": "05:20",
                                            "stat": ["play": "1.2万"],
                                        ],
                                    ],
                                ],
                            ],
                        ],
                    ],
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        let page = BiliAPI.parseBiliDynamicPosts(data)

        #expect(page.hasMore == true)
        #expect(page.nextCursor == "987654321")
        #expect(page.items.count == 2)

        let opus = page.items[0]
        #expect(opus.id == "bili-post-200")
        #expect(opus.platform == .bilibili)
        #expect(opus.authorName == "摄影师小王")
        #expect(opus.authorID == "2002")
        #expect(opus.authorAvatar?.absoluteString == "https://i0.hdslb.com/bfs/face/avatar.jpg" + BiliImage.faceExt)
        #expect(opus.text.contains("秋日随拍"))
        #expect(opus.text.contains("今天天气真好"))
        #expect(opus.images.count == 2)
        #expect(opus.images[0].absoluteString == "https://i0.hdslb.com/bfs/new_dyn/1.jpg")
        #expect(opus.images[1].absoluteString == "https://i0.hdslb.com/bfs/new_dyn/2.jpg")
        #expect(opus.commentText == "320")
        #expect(opus.forwardText == "45")
        #expect(opus.commentTarget == .bilibili(oid: 88990011, type: 11))

        let fwd = page.items[1]
        #expect(fwd.id == "bili-post-300")
        #expect(fwd.commentTarget == .bilibili(oid: 300, type: 17))
        #expect(fwd.text == "太强了！")
        #expect(fwd.quoted?.authorName == "原作者")
        #expect(fwd.quoted?.text == "原动态内容")
        #expect(fwd.videoAttachment?.target == .video(bvid: "BV1xx411c7mD"))
        #expect(fwd.videoAttachment?.title == "演示视频")
    }

    @Test("YouTube 受限功能只提供明确、固定目标的官网入口")
    func communityUsesExplicitWebsiteLink() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/TwinTV")
        let source = try String(contentsOf: root.appendingPathComponent("UI/YouTubeChannelView.swift"), encoding: .utf8)
        #expect(source.contains("/posts"))
        #expect(source.contains("YouTubeAccessNotice"))
        let model = try String(contentsOf: root.appendingPathComponent("API/CommunityPostAPI.swift"), encoding: .utf8)
        #expect(!model.contains("feedCommunityPosts") && !model.contains("youtubei"))
    }

    @Test("官方评论含原始文本、作者、点赞、回复数和分页信息")
    func parseYouTubeThread() throws {
        let data = Data(#"{"items":[{"snippet":{"topLevelComment":{"id":"c1","snippet":{"authorDisplayName":"Alice","authorProfileImageUrl":"https://example.com/a","textDisplay":"hello & 世界","publishedAt":"2026-01-02T12:00:00Z","likeCount":42}},"totalReplyCount":4}}],"nextPageToken":"n","pageInfo":{"totalResults":60}}"#.utf8)
        let page = try YouTubeDataClient.decode(data, status: 200)
        let item = try #require(page.items.first?.comment)
        #expect(item.id == "c1" && item.author == "Alice" && item.avatar == "https://example.com/a")
        #expect(item.text == "hello & 世界" && item.likes == "42" && item.replies == "4")
        #expect(page.nextPageToken == "n" && page.pageInfo?.totalResults == 60)
    }

    @Test("BiliHTTP.validateEnvelope 放行 code=0 并对 -352/-101 抛 BiliError")
    func validateBiliEnvelope() throws {
        let okData = Data(#"{"code":0,"message":"0","data":{"items":[]}}"#.utf8)
        try BiliHTTP.validateEnvelope(okData)

        let riskData = Data(#"{"code":-352,"message":"风控校验失败"}"#.utf8)
        do {
            try BiliHTTP.validateEnvelope(riskData)
            Issue.record("预期抛出 -352 BiliError")
        } catch let err as BiliError {
            #expect(err.code == -352)
            #expect(err.message == "风控校验失败")
        }

        let noLoginData = Data(#"{"code":-101,"msg":"账号未登录"}"#.utf8)
        do {
            try BiliHTTP.validateEnvelope(noLoginData)
            Issue.record("预期抛出 -101 BiliError")
        } catch let err as BiliError {
            #expect(err.code == -101)
            #expect(err.message == "账号未登录")
        }

        let headers = BiliHTTP.browserHeaders(
            referer: "https://space.bilibili.com/946974/dynamic",
            origin: "https://space.bilibili.com"
        )
        #expect(headers["User-Agent"]?.contains("Chrome/") == true)
        #expect(headers["Referer"] == "https://space.bilibili.com/946974/dynamic")
        #expect(headers["Origin"] == "https://space.bilibili.com")
    }

    @Test("CommunityPostPresenter 遇接口报错进入 error 状态而非卡死在加载中")
    @MainActor
    func communityPostPresenterSurfacesError() async {
        let presenter = CommunityPostPresenter { _ in
            throw BiliError(message: "风控校验失败", code: -352)
        }
        #expect(presenter.state == .idle)
        presenter.loadIfNeeded()
        for _ in 0..<50 {
            if case .error = presenter.state { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(presenter.state == .error("请求过于频繁或触发风控限制，请稍后重试或刷新登录状态"))
        #expect(presenter.isRefreshing == false)
    }

    @Test("FeedPresenter 首次 loadIfNeeded 正确加载并脱离 idle 骨架态")
    @MainActor
    func feedPresenterLoadsFromIdle() async {
        let presenter = FeedPresenter(unfiltered: true) { _, _ in
            FeedPresenter.FeedPage(
                items: [
                    VideoCardItem(
                        id: "dyn-1", cover: nil, title: "动态视频", author: "UP",
                        viewCount: "100", danmakuCount: "5", rightBottomBadge: "03:00",
                        reason: "", promotionMark: nil, target: .video(bvid: "BV1xx411c7mD"))
                ],
                noMore: true
            )
        }
        #expect(presenter.state == .idle)
        presenter.loadIfNeeded()
        for _ in 0..<50 {
            if presenter.state == .loaded { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(presenter.state == .loaded)
        #expect(presenter.items.count == 1)
    }

    @Test("评论关闭与配额错误不伪装成空列表，不回显响应中的凭据")
    func commentAndQuotaErrors() {
        for (reason, expected) in [("commentsDisabled", "关闭评论"), ("quotaExceeded", "配额")] {
            let data = Data(#"{"error":{"message":"sensitive-body","errors":[{"reason":"\#(reason)"}]}}"#.utf8)
            do {
                _ = try YouTubeDataClient.decode(data, status: 403)
                Issue.record("Expected API error")
            } catch {
                #expect(error.localizedDescription.contains(expected))
                #expect(!error.localizedDescription.contains("sensitive-body"))
            }
        }
    }
}
