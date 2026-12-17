import Foundation
import Testing
@testable import TwinTV

@Suite("YouTube 广告屏蔽与双平台空降助手测试")
struct AdBlockAndSponsorBlockTests {
    @Test("YouTubeAdBlocker 内容拦截规则为有效 JSON 且准确区分广告与正常域名")
    func adBlockerRulesAndHosts() throws {
        let data = Data(YouTubeAdBlocker.contentRuleListJSON.utf8)
        let rules = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(rules.count >= 5)
        for rule in rules {
            let trigger = try #require(rule["trigger"] as? [String: Any])
            let action = try #require(rule["action"] as? [String: Any])
            #expect((trigger["url-filter"] as? String)?.isEmpty == false)
            #expect(action["type"] as? String == "block")
        }

        #expect(YouTubeAdBlocker.isAdHost("doubleclick.net"))
        #expect(YouTubeAdBlocker.isAdHost("googleads.g.doubleclick.net"))
        #expect(YouTubeAdBlocker.isAdHost("pagead2.googlesyndication.com"))
        #expect(YouTubeAdBlocker.isAdHost("www.googleadservices.com"))

        #expect(!YouTubeAdBlocker.isAdHost("www.youtube.com"))
        #expect(!YouTubeAdBlocker.isAdHost("rr1---sn-abc.googlevideo.com"))
        #expect(!YouTubeAdBlocker.isAdHost("i.ytimg.com"))
    }

    @Test("SponsorBlock.parseVideoData 同时支持 B 站分 P 过滤、YouTube 片段与高能空降点")
    func parseBilibiliAndYouTubeData() throws {
        let json = """
        [
          {
            "videoID": "BV1test12345",
            "segments": [
              {"cid": "1001", "category": "outro", "actionType": "skip", "segment": [280.0, 300.0]},
              {"cid": "1001", "category": "sponsor", "actionType": "skip", "segment": [45.0, 75.5]},
              {"cid": "9999", "category": "sponsor", "actionType": "skip", "segment": [10.0, 20.0]},
              {"cid": "1001", "category": "poi_highlight", "actionType": "poi", "segment": [125.0, 125.0]}
            ]
          },
          {
            "videoID": "dQw4w9WgXcQ",
            "segments": [
              {"category": "music_offtopic", "actionType": "skip", "segment": [0.0, 18.0]},
              {"category": "interaction", "actionType": "skip", "segment": [190.0, 205.0]},
              {"category": "poi_highlight", "actionType": "poi", "segment": [43.0, 43.0]}
            ]
          }
        ]
        """
        let data = Data(json.utf8)

        let bili = SponsorBlock.parseVideoData(data: data, videoID: "BV1test12345", cid: 1001)
        #expect(bili.segments.count == 2)
        #expect(bili.segments[0].category == .sponsor)
        #expect(bili.segments[0].from == 45.0)
        #expect(bili.segments[1].category == .outro)
        #expect(bili.highlight?.time == 125.0)

        let yt = SponsorBlock.parseVideoData(data: data, videoID: "dQw4w9WgXcQ", cid: nil)
        #expect(yt.segments.count == 2)
        #expect(yt.segments[0].category == .musicOfftopic)
        #expect(yt.segments[1].category == .interaction)
        #expect(yt.highlight?.time == 43.0)

        let prefix = SponsorBlock.hashPrefix(for: "dQw4w9WgXcQ")
        #expect(prefix.count == 4)
        #expect(prefix.allSatisfy { $0.isHexDigit })
    }

    @Test("空降服务下线的 HTML 404 和“这个前缀没有片段”的 JSON 404 要分开")
    func discontinuedServerIsNotAnEmptyPrefix() {
        let html = Data("<html><title>404 Not Found</title></html>".utf8)
        let json = Data(#"{"status":404}"#.utf8)
        #expect(SponsorBlock.classifyServer(status: 404, body: html) == .discontinued)
        #expect(SponsorBlock.classifyServer(status: 410, body: html) == .discontinued)
        #expect(SponsorBlock.classifyServer(status: 404, body: json) == .online)
        #expect(SponsorBlock.classifyServer(status: 200, body: Data("[]".utf8)) == .online)
        #expect(SponsorBlock.classifyServer(status: 500, body: html) == .unreachable)
    }

    @Test("SponsorSkipEngine 自动跳过只触发一次、手动提示可消除且高能空降点按进度自动收起")
    func skipEngineBehavior() {
        let sponsor = SponsorBlock.Segment(category: .sponsor, from: 30, to: 60)
        let intro = SponsorBlock.Segment(category: .intro, from: 5, to: 15)
        let highlight = SponsorBlock.Highlight(time: 90, title: "高能空降点")

        var engine = SponsorSkipEngine()
        engine.reset(with: .init(segments: [intro, sponsor], highlight: highlight))

        let modes: (SponsorBlock.Category) -> SponsorBlock.Mode = { cat in
            switch cat {
            case .sponsor: .auto
            case .intro: .manual
            default: .off
            }
        }

        // 手动跳过片段
        #expect(engine.evaluate(at: 8, enabled: true, modeFor: modes) == .manualPrompt(segment: intro))
        // 自动跳过片段：第一次触发
        #expect(engine.evaluate(at: 32, enabled: true, modeFor: modes) == .autoSkip(segment: sponsor))
        // 撤销回到片段内后，不再重复自动跳过
        #expect(engine.evaluate(at: 33, enabled: true, modeFor: modes) == .none)

        // 高能空降点：到达前显示，到达后自动隐藏
        #expect(engine.activeHighlight(at: 20, enabled: true) == highlight)
        #expect(engine.activeHighlight(at: 89, enabled: true) == nil)
        #expect(engine.activeHighlight(at: 20, enabled: false) == nil)
    }

    @Test("BiliLocalAirdropDetector 从弹幕聚类与高赞评论区间识别恰饭片段与空降点，且忽略无关噪音")
    func localDanmakuAndCommentAirdropDetection() {
        #expect(BiliLocalAirdropDetector.parseTimestamp("02:35") == 155)
        #expect(BiliLocalAirdropDetector.parseTimestamp("2：05") == 125)
        #expect(BiliLocalAirdropDetector.parseTimestamp("1:02:10") == 3730)
        #expect(BiliLocalAirdropDetector.parseTimestamp("3分15秒") == 195)

        let danmaku: [BiliLocalAirdropDetector.DanmakuSample] = [
            .init(time: 40, text: "哈哈哈 02:30 好笑"), // 无空降关键词，应忽略
            .init(time: 120, text: "空降 03:20 跳过恰饭"),
            .init(time: 122, text: "恰饭广告指路 3:21"),
            .init(time: 201, text: "空降成功 感谢指挥部"),
        ]
        let comments: [BiliLocalAirdropDetector.CommentSample] = [
            .init(text: "课代表省流：\n05:10-06:25 商单广告\n正片很精彩", likes: 480, isTop: true),
        ]

        let result = BiliLocalAirdropDetector.detect(danmaku: danmaku, comments: comments, duration: 600)
        #expect(result.segments.count == 2)
        // 第一段来自弹幕聚类（~120s -> ~200s）
        #expect(result.segments[0].category == .sponsor)
        #expect(result.segments[0].from >= 118 && result.segments[0].from <= 122)
        #expect(result.segments[0].to >= 199 && result.segments[0].to <= 202)
        // 第二段来自置顶评论显式区间（05:10-06:25）
        #expect(result.segments[1].category == .sponsor)
        #expect(result.segments[1].from == 310)
        #expect(result.segments[1].to == 385)
        // 空降点指向聚类目标
        #expect(result.highlight != nil)
        #expect(abs((result.highlight?.time ?? 0) - 200) <= 2)
    }
}
