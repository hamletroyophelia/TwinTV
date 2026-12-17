import Foundation
import Testing
@testable import TwinTV

@Suite("博主亲和度与双平台推荐算法优化测试")
struct CreatorRecommendationTests {

    @Test("InterestProfile.creatorAffinities 综合跨天复看与完播率，高于单日秒关点击")
    func creatorAffinityRanksLoyaltyAndCompletionAboveClickAways() {
        let now: Double = 1_800_000_000
        let events: [WatchEvent] = [
            // 博主 A：连续 3 天各看完 92%（保留 mid）
            WatchEvent(platform: .bilibili, id: "BV1a", author: "硬核科普UP", authorID: "10086", time: now - 1 * 86_400, watched: 0.92),
            WatchEvent(platform: .bilibili, id: "BV2a", author: "硬核科普UP", authorID: "10086", time: now - 3 * 86_400, watched: 0.90),
            WatchEvent(platform: .bilibili, id: "BV3a", author: "硬核科普UP", authorID: "10086", time: now - 5 * 86_400, watched: 0.95),
            // 博主 B：同一天点开 4 次但全部 5% 秒关
            WatchEvent(platform: .bilibili, id: "BV1b", author: "标题党UP", authorID: "20001", time: now - 1000, watched: 0.05),
            WatchEvent(platform: .bilibili, id: "BV2b", author: "标题党UP", authorID: "20001", time: now - 2000, watched: 0.04),
            WatchEvent(platform: .bilibili, id: "BV3b", author: "标题党UP", authorID: "20001", time: now - 3000, watched: 0.06),
            WatchEvent(platform: .bilibili, id: "BV4b", author: "标题党UP", authorID: "20001", time: now - 4000, watched: 0.05),
        ]

        let profile = InterestProfile(events: events, halfLife: 14, now: now)
        #expect(profile.creatorAffinities.count == 2)
        let first = profile.creatorAffinities[0]
        let second = profile.creatorAffinities[1]
        #expect(first.name == "硬核科普UP")
        #expect(first.authorID == "10086")
        #expect(first.activeDays == 3)
        #expect(first.score > second.score * 3)
        #expect(second.name == "标题党UP")
        #expect((second.avgCompletion ?? 1) < 0.1)
    }

    @Test("BiliFeedRanker 支持双平台(B站/YouTube)重排：星标博主置顶、秒关博主降权、新作加权")
    func dualPlatformCreatorRerank() {
        let now: Double = 1_800_000_000
        let events: [WatchEvent] = [
            WatchEvent(platform: .youtube, id: "yt1", author: "Veritasium", authorID: "UC1", time: now - 2 * 86_400, watched: 0.95),
            WatchEvent(platform: .youtube, id: "yt2", author: "Veritasium", authorID: "UC1", time: now - 5 * 86_400, watched: 0.88),
            WatchEvent(platform: .youtube, id: "yt3", author: "ClickAwayCh", authorID: "UC2", time: now - 1 * 86_400, watched: 0.05),
            WatchEvent(platform: .youtube, id: "yt4", author: "ClickAwayCh", authorID: "UC2", time: now - 2 * 86_400, watched: 0.08),
        ]
        let profile = InterestProfile(events: events, halfLife: 14, now: now)
        let config = BiliFeedRanker.Config(smartRank: true, antiClickbait: true, durationPreference: .any)

        var clickAway = VideoCardItem(
            id: "c1", cover: nil, title: "Ordinary Video A", author: "ClickAwayCh",
            viewCount: "10K", danmakuCount: "", rightBottomBadge: "10:00",
            reason: "", promotionMark: nil, target: .youtube(id: "y1"))
        clickAway.authorName = "ClickAwayCh"
        clickAway.pubdate = Int(now - 20 * 86_400)

        var neutral = VideoCardItem(
            id: "c2", cover: nil, title: "Ordinary Video B", author: "NeutralCh",
            viewCount: "10K", danmakuCount: "", rightBottomBadge: "10:00",
            reason: "", promotionMark: nil, target: .youtube(id: "y2"))
        neutral.authorName = "NeutralCh"
        neutral.pubdate = Int(now - 20 * 86_400)

        var starred = VideoCardItem(
            id: "c3", cover: nil, title: "New Starred Episode", author: "3Blue1Brown",
            viewCount: "10K", danmakuCount: "", rightBottomBadge: "15:00",
            reason: "", promotionMark: nil, target: .youtube(id: "y3"))
        starred.authorName = "3Blue1Brown"
        starred.pubdate = Int(now - 2 * 86_400)

        let reranked = BiliFeedRanker.rerank(
            [clickAway, neutral, starred],
            profile: profile,
            config: config,
            boostedAuthors: ["3Blue1Brown"],
            now: now)
        #expect(reranked.first?.authorName == "3Blue1Brown")

        // 校验常看高完播博主 7 天内新作得分高于同博主旧作
        var favFresh = VideoCardItem(
            id: "f1", cover: nil, title: "Physics Explained", author: "Veritasium",
            viewCount: "1M", danmakuCount: "", rightBottomBadge: "18:00",
            reason: "", promotionMark: nil, target: .youtube(id: "y4"))
        favFresh.authorName = "Veritasium"
        favFresh.pubdate = Int(now - 2 * 86_400)

        var favOld = favFresh
        favOld.id = "f2"
        favOld.pubdate = Int(now - 40 * 86_400)

        let freshScore = BiliFeedRanker.score(favFresh, originalIndex: 5, totalCount: 10, profile: profile, config: config, now: now)
        let oldScore = BiliFeedRanker.score(favOld, originalIndex: 5, totalCount: 10, profile: profile, config: config, now: now)
        #expect(freshScore > oldScore + 0.3)
    }

    @Test("CreatorPreferenceStore 按平台隔离存储星标优先博主")
    func creatorPreferenceStorePerPlatformIsolation() throws {
        let suiteName = "twintv.test.creatorpref.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = CreatorPreferenceStore(defaults: defaults, keyPrefix: "test.boost.")
        #expect(store.toggleBoost("影视飓风", platform: .bilibili))
        #expect(store.toggleBoost("MKBHD", platform: .youtube))
        #expect(store.isBoosted("影视飓风", platform: .bilibili))
        #expect(!store.isBoosted("影视飓风", platform: .youtube))
        #expect(store.isBoosted("MKBHD", platform: .youtube))

        // 清空 B 站不影响 YouTube
        store.clear(.bilibili)
        #expect(store.boostedAuthors(.bilibili).isEmpty)
        #expect(store.isBoosted("MKBHD", platform: .youtube))

        // 再次 toggle 取消星标
        #expect(!store.toggleBoost("MKBHD", platform: .youtube))
        #expect(!store.isBoosted("MKBHD", platform: .youtube))
    }

    @Test("观看时长与复看次数加权影响兴趣画像与统一推荐排序")
    func watchDurationAndCountWeighting() {
        let now: Double = 1_760_000_000
        let events: [WatchEvent] = [
            // 深度观看 + 复看 3 次（每次 1200 秒）
            WatchEvent(
                platform: .bilibili, id: "BVdeep", category: "科技", author: "深度UP", authorID: "101",
                time: now - 3600, watched: 0.9, watchSeconds: 1200, durationSeconds: 1300, watchCount: 3),
            // 短促观看 1 次（20 秒）
            WatchEvent(
                platform: .bilibili, id: "BVshort", category: "科技", author: "短促UP", authorID: "102",
                time: now - 3600, watched: 0.9, watchSeconds: 20, durationSeconds: 22, watchCount: 1),
        ]
        let profile = InterestProfile(events: events, halfLife: 14, now: now, watchTimeWeight: 1.5, watchCountWeight: 1.5)
        #expect(profile.total == 4)
        #expect(profile.totalWatchSeconds == 1220)
        #expect(profile.creatorAffinities.first?.name == "深度UP")
        #expect(profile.creatorAffinities.first?.watchCount == 3)
        #expect(profile.creatorAffinities.first?.totalWatchSeconds == 1200)

        let stats = WatchStats.summarize(events: events, now: now)
        #expect(stats.totalWatchCount == 4)
        #expect(stats.totalWatchSeconds == 1220)
        #expect(stats.watchTimeText == "20 分钟")

        var deepCard = VideoCardItem(
            id: "v1", cover: nil, title: "新视频", author: "深度UP", viewCount: "1万",
            danmakuCount: "", rightBottomBadge: "15:00", reason: "", promotionMark: nil,
            target: .video(bvid: "BVnew1"))
        deepCard.authorName = "深度UP"
        deepCard.durationSeconds = 900
        var shortCard = VideoCardItem(
            id: "v2", cover: nil, title: "新视频", author: "短促UP", viewCount: "1万",
            danmakuCount: "", rightBottomBadge: "00:30", reason: "", promotionMark: nil,
            target: .video(bvid: "BVnew2"))
        shortCard.authorName = "短促UP"
        shortCard.durationSeconds = 30

        let cfg = UnifiedFeedRanker.Config(smartRank: true, antiClickbait: true, durationPreference: .any, watchTimeWeight: 1.5, watchCountWeight: 1.5)
        let sDeep = UnifiedFeedRanker.score(deepCard, originalIndex: 1, totalCount: 2, profile: profile, config: cfg, now: now)
        let sShort = UnifiedFeedRanker.score(shortCard, originalIndex: 0, totalCount: 2, profile: profile, config: cfg, now: now)
        #expect(sDeep > sShort)
    }

    @Test("字幕样式规则与 YouTube 排行榜分区配置有效")
    func subtitleRulesAndYouTubeCharts() {
        let rules = FontSettings.avTextStyleRules()
        #expect(!rules.isEmpty)
        #expect(FontSettings.SubtitleColorPreset.allCases.count == 4)
        for category in YouTubeSectionView.ChartCategory.allCases {
            #expect(!category.queries("zh").isEmpty)
            #expect(!category.queries("en").isEmpty)
        }
    }
}
