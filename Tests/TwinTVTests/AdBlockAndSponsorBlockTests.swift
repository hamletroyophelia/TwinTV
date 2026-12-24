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

    @Test("Re:BSB 官方审核节点与 v4 社区节点列表解析、去重与优先级排序")
    func serverListParsingAndRanking() throws {
        let officialJSON = """
        {
          "nodes": [
            {"url": "https://bsb.prts.cc/", "type": "primary", "name": "PRTS", "online": true, "ready": true},
            {"url": "https://offline.example.com", "type": "mirror", "name": "Offline", "online": false, "ready": true},
            {"url": "https://notready.example.com", "type": "mirror", "name": "NotReady", "online": true, "ready": false},
            {"url": "https://bsb.tongle.dev/", "role": "mirror", "name": "Tongle", "online": true, "ready": true}
          ],
          "updatedAt": "2026-12-24T00:00:00Z"
        }
        """
        let official = try #require(SponsorBlock.parseOfficialMirrorNodes(Data(officialJSON.utf8)))
        #expect(official.map(\.url) == ["https://bsb.prts.cc", "https://bsb.tongle.dev"])
        #expect(official.allSatisfy { $0.audited })
        #expect(official[0].role == .primary)
        #expect(official[1].role == .mirror)

        let communityJSON = """
        {
          "schemaVersion": 4,
          "updatedAt": "2026-12-24",
          "servers": [
            {"url": "https://bsb.nkbe.top/", "role": "mirror", "region": "CN", "mode": "read-only", "ipStack": "IPv6"},
            {"url": "https://bsb.tongle.dev", "role": "mirror", "region": "HK", "mode": "read-only", "ipStack": "All"},
            {"url": "https://community.example.com/", "role": "mirror", "region": "JP", "mode": "read-only", "ipStack": "IPv4"},
            {"url": "https://bsb.mugendaimewtype.com", "role": "primary", "region": "SG", "mode": "read-write", "ipStack": "All"}
          ]
        }
        """
        let community = try #require(SponsorBlock.parseCommunityServerList(Data(communityJSON.utf8)))
        #expect(community.count == 4)

        let ranked = SponsorBlock.mergeAndRankNodes(official: official, community: community)
        // 主节点优先，其次已审核在线镜像，其次普通 IPv4/All 镜像，最后 IPv6-only 镜像
        #expect(ranked.map(\.url) == [
            "https://bsb.prts.cc",
            "https://bsb.mugendaimewtype.com",
            "https://bsb.tongle.dev",
            "https://community.example.com",
            "https://bsb.nkbe.top",
        ])
        #expect(ranked.first(where: { $0.url == "https://bsb.tongle.dev" })?.audited == true)

        // 当远程列表均为空时，回退至内置主节点与已审核镜像
        let fallback = SponsorBlock.mergeAndRankNodes(official: [], community: [])
        #expect(fallback == SponsorBlock.builtInNodes)
    }

    @Test("Re:BSB 响应解析支持 UUID/空 cid/full 忽略/单双元素 poi 与非法 JSON 识别")
    func reBSBResponseParsingEdgeCases() throws {
        let bsbJSON = """
        [
          {
            "videoID": "BV1Yo3sz6EbG",
            "segments": [
              {"UUID": "u1", "segment": [0, 0], "category": "exclusive_access", "actionType": "full", "cid": "30808542485", "locked": 0, "votes": 1},
              {"UUID": "u2", "segment": [30.0, 45.979], "category": "sponsor", "actionType": "skip", "cid": "30808542485", "description": "", "locked": 0, "videoDuration": 141.233, "votes": 0},
              {"UUID": "u3", "segment": [10.0, 20.0], "category": "intro", "actionType": "skip", "cid": ""},
              {"UUID": "u4", "segment": [50.0, 60.0], "category": "outro", "actionType": "skip", "cid": "999999"},
              {"UUID": "u5", "segment": [110.5], "category": "poi_highlight", "actionType": "poi", "cid": "30808542485"}
            ]
          }
        ]
        """
        let decoded = try #require(SponsorBlock.decodeVideoData(
            data: Data(bsbJSON.utf8),
            videoID: "BV1Yo3sz6EbG",
            cid: 30808542485))
        #expect(decoded.segments.count == 2)
        #expect(decoded.segments[0] == SponsorBlock.Segment(category: .intro, from: 10.0, to: 20.0))
        #expect(decoded.segments[1] == SponsorBlock.Segment(category: .sponsor, from: 30.0, to: 45.979))
        #expect(decoded.highlight?.time == 110.5)

        // 空数组是合法空响应，HTML 是非法 JSON（应返回 nil 触发故障切换）
        let empty = try #require(SponsorBlock.decodeVideoData(data: Data("[]".utf8), videoID: "BV1Yo3sz6EbG", cid: 1))
        #expect(empty.isEmpty)
        #expect(SponsorBlock.decodeVideoData(data: Data("<html>502</html>".utf8), videoID: "BV1Yo3sz6EbG", cid: 1) == nil)
    }

    @Test("BilibiliSponsorRouter 自动故障切换、禁止 ?cid 参数、404/[] 不重试且支持主节点恢复")
    func bilibiliRouterFailoverAndRecovery() async throws {
        final class Clock: @unchecked Sendable {
            var current = Date(timeIntervalSince1970: 1_700_000_000)
        }
        final class Recorder: @unchecked Sendable {
            var requests: [URL] = []
            var primaryHealthy = false
        }
        let clock = Clock()
        let recorder = Recorder()

        let bvid = "BV1Yo3sz6EbG"
        let prefix = SponsorBlock.hashPrefix(for: bvid)
        let validBody = Data("""
        [{"videoID":"\(bvid)","segments":[{"segment":[30,45],"category":"sponsor","actionType":"skip","cid":"1001"}]}]
        """.utf8)

        let router = BilibiliSponsorRouter(
            initialNodes: [
                .init(url: "https://primary.test", role: .primary, audited: true),
                .init(url: "https://badjson.test", role: .mirror, audited: true),
                .init(url: "https://healthy.test", role: .mirror, audited: true),
            ],
            transport: { request in
                guard let url = request.url else { return nil }
                recorder.requests.append(url)
                let s = url.absoluteString
                // 发现接口返回空以测试内置/已有节点路由
                if s.contains("/api/mirror/nodes") || s.contains("servers.v4.json") || s.contains("servers.json") {
                    return nil
                }
                if s.hasPrefix("https://primary.test/api/ready") {
                    return recorder.primaryHealthy ? (200, Data("ok".utf8)) : (503, Data())
                }
                if s.hasPrefix("https://primary.test/api/skipSegments/") {
                    return recorder.primaryHealthy ? (200, validBody) : (502, Data("bad gateway".utf8))
                }
                if s.hasPrefix("https://badjson.test/api/skipSegments/") {
                    return (200, Data("<html>not json</html>".utf8))
                }
                if s.hasPrefix("https://healthy.test/api/skipSegments/") {
                    return (200, validBody)
                }
                return nil
            },
            now: { clock.current },
            useJitter: false,
            recordHealth: false
        )

        // 1. 主节点 502、次节点 200 非法 JSON -> 自动切换到 healthy.test 成功，且不带任何 query 参数
        let first = try #require(await router.fetchVideoData(bvid: bvid, cid: 1001))
        #expect(first.segments == [SponsorBlock.Segment(category: .sponsor, from: 30, to: 45)])
        #expect(await router.activeNodeURL == "https://healthy.test")
        let skipURLs = recorder.requests.filter { $0.path.contains("/api/skipSegments/") }
        #expect(skipURLs.count == 3)
        #expect(skipURLs.allSatisfy { $0.query == nil && $0.lastPathComponent == prefix })

        // 2. 下一次查询直接命中活跃节点 healthy.test，不再重打已退避的故障节点
        recorder.requests.removeAll()
        _ = await router.fetchVideoData(bvid: bvid, cid: 1001)
        let secondSkipURLs = recorder.requests.filter { $0.path.contains("/api/skipSegments/") }
        #expect(secondSkipURLs.map(\.host) == ["healthy.test"])

        // 3. 主节点恢复：15 分钟退避到期后，每 5 分钟探测 /api/ready，连续 2 次 200 后恢复主节点
        recorder.primaryHealthy = true
        clock.current = clock.current.addingTimeInterval(16 * 60)
        _ = await router.fetchVideoData(bvid: bvid, cid: 1001)
        #expect(await router.activeNodeURL == "https://healthy.test") // 1 次成功尚未恢复
        clock.current = clock.current.addingTimeInterval(6 * 60)
        _ = await router.fetchVideoData(bvid: bvid, cid: 1001)
        #expect(await router.activeNodeURL == "https://primary.test") // 第 2 次成功恢复主节点

        // 4. 404 与 200 [] 视为健康空响应，不触发多节点重试
        final class Counter: @unchecked Sendable { var value = 0 }
        let fourOhFourCalls = Counter()
        let emptyRouter = BilibiliSponsorRouter(
            initialNodes: [
                .init(url: "https://n1.test", role: .primary, audited: true),
                .init(url: "https://n2.test", role: .mirror, audited: true),
            ],
            transport: { request in
                guard let url = request.url, url.path.contains("/api/skipSegments/") else { return nil }
                fourOhFourCalls.value += 1
                return (404, Data("Not Found".utf8))
            },
            now: { clock.current },
            useJitter: false,
            recordHealth: false
        )
        let emptyResult = try #require(await emptyRouter.fetchVideoData(bvid: bvid, cid: 1001))
        #expect(emptyResult.isEmpty)
        #expect(fourOhFourCalls.value == 1)
    }

    @Test("BiliSponsorSessionState 保护远程数据不被迟到弹幕/评论覆盖，且回退更新保留已跳过状态")
    func remotePrecedenceAndLocalFallbackStatePreservation() {
        let modes: (SponsorBlock.Category) -> SponsorBlock.Mode = { $0 == .sponsor ? .auto : .manual }
        let remoteSeg = SponsorBlock.Segment(category: .sponsor, from: 30, to: 60)
        let localSeg = SponsorBlock.Segment(category: .sponsor, from: 120, to: 180)
        let localRefinedSeg = SponsorBlock.Segment(category: .sponsor, from: 119, to: 181)
        let localSecondSeg = SponsorBlock.Segment(category: .sponsor, from: 300, to: 340)

        // 场景 A：远程有数据 -> 迟到的本地弹幕/评论不得覆盖，且已跳过状态保持
        var remoteSession = BiliSponsorSessionState()
        #expect(remoteSession.applyLocalFallback(.init(segments: [localSeg])) == false) // 远程未返回前不抢跑
        #expect(remoteSession.applyRemote(.init(segments: [remoteSeg])) == true)
        #expect(remoteSession.engine.evaluate(at: 35, enabled: true, modeFor: modes) == .autoSkip(segment: remoteSeg))
        #expect(remoteSession.applyLocalFallback(.init(segments: [localSeg])) == false)
        #expect(remoteSession.engine.segments == [remoteSeg])
        #expect(remoteSession.engine.evaluate(at: 36, enabled: true, modeFor: modes) == .none)

        // 场景 B：远程返回空或不可达 -> 启用本地回退，后续评论补充片段时不重置已跳过状态
        var fallbackSession = BiliSponsorSessionState()
        #expect(fallbackSession.applyRemote(SponsorBlock.VideoData()) == false)
        #expect(fallbackSession.applyLocalFallback(.init(segments: [localSeg])) == true)
        #expect(fallbackSession.engine.evaluate(at: 125, enabled: true, modeFor: modes) == .autoSkip(segment: localSeg))
        // 评论到达后微调了第一段起止时间并新增第二段
        #expect(fallbackSession.applyLocalFallback(.init(segments: [localRefinedSeg, localSecondSeg])) == true)
        // 第一段虽有 1s 微调仍视为已处理，不重复自动跳过
        #expect(fallbackSession.engine.evaluate(at: 126, enabled: true, modeFor: modes) == .none)
        // 新增的第二段正常触发自动跳过
        #expect(fallbackSession.engine.evaluate(at: 305, enabled: true, modeFor: modes) == .autoSkip(segment: localSecondSeg))
    }
}
