import Foundation
import Network
import Synchronization
import Testing
@testable import TwinTV

/// 2026-11-21 优化回归测试：UpstreamSession 释放、LoopbackServer 断连取消上游、异步缓存读取、
/// FeedFilter 规则缓存、下载番剧直达对应集、全屏弹幕互动回调。
@Suite(.serialized) struct LoopbackOptimizationTests {
    /// 假上游：记录收到请求与被取消的事件。
    private final class HangingProtocol: URLProtocol {
        struct State {
            var started = 0
            var stopped = 0
        }
        static let state = Mutex(State())

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.state.withLock { $0.started += 1 }
            // 返回 206 头与一小段数据后挂起，等待客户端断开触发取消。
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Range": "bytes 0-999999/1000000", "Content-Length": "1000000"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(repeating: 0xAB, count: 64))
        }

        override func stopLoading() {
            Self.state.withLock { $0.stopped += 1 }
        }
    }

    @Test func UpstreamSession_invalidate后打破循环引用被释放() async {
        weak var weakUpstream: UpstreamSession?
        do {
            let upstream = UpstreamSession(protocolClasses: [HangingProtocol.self])
            weakUpstream = upstream
            let req = URLRequest(url: URL(string: "https://example.invalid/seg.m4s")!)
            _ = upstream.start(req, onResponse: { _ in }, onData: { _ in }, onComplete: { _ in })
            try? await Task.sleep(for: .milliseconds(50))
            upstream.invalidate()
        }
        // 等待 URLSession 异步完成失效并释放 delegate。
        for _ in 0..<20 where weakUpstream != nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(weakUpstream == nil)
    }

    @Test func 客户端提前断开连接时立刻取消上游任务() async throws {
        HangingProtocol.state.withLock { $0 = .init() }
        let upstream = UpstreamSession(protocolClasses: [HangingProtocol.self])
        let server = LoopbackServer(
            playlists: [:],
            tracks: ["/t/0": [URL(string: "https://example.invalid/video.m4s")!]],
            upstreamHeaders: [:],
            upstream: upstream)
        defer { server.stop() }
        let port = try await server.start()

        // 用 NWConnection 发起请求，收到响应头后立刻断开（模拟 AVPlayer seek / 切画质）。
        let conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let queue = DispatchQueue(label: "test.loopback.client")
        conn.start(queue: queue)
        let req = "GET /t/0 HTTP/1.1\r\nHost: 127.0.0.1\r\nRange: bytes=0-999999\r\n\r\n"
        conn.send(content: Data(req.utf8), completion: .idempotent)

        // 等上游真正开始加载。
        for _ in 0..<40 where HangingProtocol.state.withLock({ $0.started }) == 0 {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(HangingProtocol.state.withLock { $0.started } == 1)

        // 断开客户端连接，上游应当在短时间内收到 stopLoading。
        conn.cancel()
        for _ in 0..<40 where HangingProtocol.state.withLock({ $0.stopped }) == 0 {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(HangingProtocol.state.withLock { $0.stopped } >= 1)
    }

    @Test func MediaCache_readAsync能正确读回写入的分段() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("twintv-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = MediaCache(directory: dir)
        let key = MediaCache.key(path: "/test/seg1.m4s", range: "bytes=0-15")
        let body = Data((0..<16).map { UInt8($0) })
        cache.write(key, contentRange: "bytes 0-15/100", body: body)

        let entry: MediaCache.Entry? = await withCheckedContinuation { cont in
            cache.readAsync(key) { cont.resume(returning: $0) }
        }
        #expect(entry?.contentRange == "bytes 0-15/100")
        #expect(entry?.body == body)
    }
}

@Suite(.serialized) struct FeedFilterCacheTests {
    @Test func 过滤规则按设置缓存并在修改后失效() {
        let name = "FeedFilterTests." + UUID().uuidString
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }

        d.set("/第\\d+集/\n推广", forKey: FeedFilter.keywordsKey)
        d.set("某UP", forKey: FeedFilter.blockedUpsKey)
        let first = FeedFilter.Rules.current(defaults: d)
        let second = FeedFilter.Rules.current(defaults: d)
        #expect(first.keywords == ["推广"])
        #expect(first.regexes.count == 1)
        #expect(first.regexes.first === second.regexes.first)
        #expect(first.blockedUps == ["某UP"])

        d.set("/[a-z]+/", forKey: FeedFilter.keywordsKey)
        let updated = FeedFilter.Rules.current(defaults: d)
        #expect(updated.keywords.isEmpty)
        #expect(updated.regexes.first?.pattern == "[a-z]+")
        #expect(updated.regexes.first !== first.regexes.first)
    }
}

struct SeasonInitialEpisodeTests {
    private static func makeSeason() throws -> Season {
        let json = """
        {
          "season_id": 100,
          "title": "测试番剧",
          "episodes": [
            {"id": 1001, "aid": 1, "cid": 11, "title": "1"},
            {"id": 1002, "aid": 2, "cid": 12, "title": "2"}
          ],
          "section": [
            {
              "title": "PV",
              "episodes": [
                {"id": 2001, "aid": 3, "cid": 13, "title": "预告"}
              ]
            }
          ]
        }
        """
        return try JSONDecoder().decode(Season.self, from: Data(json.utf8))
    }

    @Test func 指定epID时选中正片或分区对应集否则退回第一集() throws {
        let season = try Self.makeSeason()
        #expect(SeasonDetailModel.initialEpisode(in: season, epID: 1002)?.id == 1002)
        #expect(SeasonDetailModel.initialEpisode(in: season, epID: 2001)?.id == 2001)
        #expect(SeasonDetailModel.initialEpisode(in: season, epID: 9999)?.id == 1001)
        #expect(SeasonDetailModel.initialEpisode(in: season, epID: nil)?.id == 1001)
    }
}

@MainActor struct FullScreenDanmakuWiringTests {
    @Test func wireDanmakuActions会为全屏弹幕层接上提示与点赞回调() {
        let coordinator = PlayerView.Coordinator()
        let fsOverlay = DanmakuOverlayView(frame: .zero)
        // 无 stream（直播）时只接提示，不接点赞。
        coordinator.wireDanmakuActions(on: fsOverlay)
        #expect(fsOverlay.onNotice != nil)
        #expect(fsOverlay.onLike == nil)

        // 有 stream（点播）时提示与点赞都接上。
        let player = PlayerModel()
        coordinator.stream = player
        coordinator.wireDanmakuActions(on: fsOverlay)
        #expect(fsOverlay.onNotice != nil)
        #expect(fsOverlay.onLike != nil)
    }
}

struct UIAndMetadataPerformanceTests {
    @Test func FluidAmbientBackground在后台不可见或减弱动态时自动暂停() {
        #expect(FluidAmbientBackground.shouldAnimate(
            isPlaying: true, reduceMotion: false, environmentActive: true, appActive: true, isVisible: true))
        #expect(!FluidAmbientBackground.shouldAnimate(
            isPlaying: false, reduceMotion: false, environmentActive: true, appActive: true, isVisible: true))
        #expect(!FluidAmbientBackground.shouldAnimate(
            isPlaying: true, reduceMotion: true, environmentActive: true, appActive: true, isVisible: true))
        #expect(!FluidAmbientBackground.shouldAnimate(
            isPlaying: true, reduceMotion: false, environmentActive: false, appActive: true, isVisible: true))
        #expect(!FluidAmbientBackground.shouldAnimate(
            isPlaying: true, reduceMotion: false, environmentActive: true, appActive: false, isVisible: true))
        #expect(!FluidAmbientBackground.shouldAnimate(
            isPlaying: true, reduceMotion: false, environmentActive: true, appActive: true, isVisible: false))
    }

    @MainActor
    @Test func FeedPresenter预缓存无广告列表并单调推进预加载游标() async throws {
        let cards = (0..<24).map { idx in
            VideoCardItem(
                id: "card-\(idx)",
                cover: nil,
                title: "Video \(idx)",
                author: "UP \(idx)",
                viewCount: "1万",
                danmakuCount: "100",
                rightBottomBadge: "05:00",
                reason: "",
                promotionMark: nil,
                target: .video(bvid: "BV1000000\(idx)"),
                isAd: idx % 5 == 0
            )
        }
        let presenter = FeedPresenter(unfiltered: true) { page, _ in
            page == 1 ? .init(items: cards, noMore: true) : .init(items: [], noMore: true)
        }
        presenter.requestData()
        for _ in 0..<40 where presenter.state != .loaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(presenter.items.count == 24)
        #expect(presenter.nonAdItems.count == cards.filter { !$0.isAd }.count)
        #expect(presenter.lastPrefetchedEndIndex == 16)

        // 连续对前几张卡片触发预加载不会回退游标，滚到第 10 张才扩展到 23。
        presenter.prefetchUpcomingCovers(after: cards[2])
        #expect(presenter.lastPrefetchedEndIndex == 16)
        presenter.prefetchUpcomingCovers(after: cards[10])
        #expect(presenter.lastPrefetchedEndIndex == 23)

        presenter.remove { $0.id == "card-1" }
        #expect(presenter.items.count == 23)
        #expect(presenter.nonAdItems.count == cards.filter { !$0.isAd }.count - 1)
    }

    @Test func BiliFeedRanker预计算上下文重排与单条打分完全一致() {
        let now: TimeInterval = 1_750_000_000
        var profile = InterestProfile()
        profile.total = 15
        profile.tags = [.init(name: "Swift", count: 8, score: 12), .init(name: "性能", count: 5, score: 7)]
        profile.categories = [.init(name: "科技", count: 6, score: 9)]
        profile.authors = [.init(name: "常看UP", count: 10, score: 14)]
        profile.creatorAffinities = [
            InterestProfile.CreatorAffinity(
                name: "核心UP", authorID: "1", watchCount: 5, score: 20,
                avgCompletion: 0.85, totalWatchSeconds: 1800, lastWatched: now - 3600, activeDays: 3),
            InterestProfile.CreatorAffinity(
                name: "低完播UP", authorID: "2", watchCount: 4, score: 5,
                avgCompletion: 0.10, totalWatchSeconds: 40, lastWatched: now - 7200, activeDays: 2),
        ]
        profile.averageWatchSeconds = 600
        let config = BiliFeedRanker.Config(smartRank: true, antiClickbait: true, durationPreference: .any)
        let items: [VideoCardItem] = [
            VideoCardItem(
                id: "v0", cover: nil, title: "震惊！千万别错过", author: "低完播UP",
                viewCount: "", danmakuCount: "", rightBottomBadge: "", reason: "", promotionMark: nil,
                target: .video(bvid: "BV1"), durationSeconds: 20, authorName: "低完播UP", pubdate: Int(now - 86_400)),
            VideoCardItem(
                id: "v1", cover: nil, title: "Swift 性能优化实战", author: "核心UP",
                viewCount: "", danmakuCount: "", rightBottomBadge: "", reason: "高赞", promotionMark: nil,
                target: .video(bvid: "BV2"), durationSeconds: 700, authorName: "核心UP",
                viewCountRaw: 50_000, danmakuCountRaw: 500, pubdate: Int(now - 86_400),
                likeCount: 4000, coinCount: 1000, favoriteCount: 1500),
            VideoCardItem(
                id: "v2", cover: nil, title: "普通科技视频", author: "常看UP",
                viewCount: "", danmakuCount: "", rightBottomBadge: "", reason: "", promotionMark: nil,
                target: .video(bvid: "BV3"), durationSeconds: 500, authorName: "常看UP", pubdate: Int(now - 400_000)),
        ]
        let reranked = BiliFeedRanker.rerank(items, profile: profile, config: config, boostedAuthors: ["核心UP"], now: now)
        let manual = items.enumerated()
            .map { ($0.element, BiliFeedRanker.score($0.element, originalIndex: $0.offset, totalCount: items.count, profile: profile, config: config, boostedAuthors: ["核心UP"], now: now)) }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
        #expect(reranked.map(\.id) == manual.map(\.id))
        #expect(reranked.first?.id == "v1")
    }

    @Test func YouTubeAPI频道元数据缓存命中与失效() async throws {
        await YouTubeAPI.invalidateChannelInfoCache()
        let scope = await MainActor.run {
            let acct = YouTubeAccount.shared
            return "\(acct.isLoggedIn ? "auth" : "anon")-\(acct.sessionVersion)"
        }
        let sample = YouTubeChannelInfo(
            id: "UC_TEST_CACHE_01",
            name: "Cached Creator",
            avatar: "https://example.invalid/a.jpg",
            banner: "https://example.invalid/b.jpg",
            handle: "@cached",
            subscribers: "10万订阅",
            videoCount: "42个视频",
            description: "bio",
            isSubscribed: true
        )
        let key = YouTubeAPI.channelInfoCacheKey(channelID: sample.id, scope: scope)
        let encoded = try JSONEncoder().encode(sample)
        await YouTubeAPI.channelInfoCache.set(key, data: encoded, ttl: 60)

        let hit = try await YouTubeAPI.channelInfo(sample.id)
        #expect(hit == sample)

        await YouTubeAPI.invalidateChannelInfoCache(channelID: sample.id)
        #expect(await YouTubeAPI.channelInfoCache.get(key) == nil)
    }
}
