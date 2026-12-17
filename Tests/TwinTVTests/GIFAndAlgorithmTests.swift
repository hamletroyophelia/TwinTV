import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import TwinTV

@Suite("GIF Maker & Bilibili Algorithm Tests")
struct GIFAndAlgorithmTests {
    private func makeSolidImage(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else {
            throw GIFEncoder.EncodeError.destinationCreationFailed
        }
        ctx.setFillColor(red: r, green: g, blue: b, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let img = ctx.makeImage() else {
            throw GIFEncoder.EncodeError.destinationCreationFailed
        }
        return img
    }

    @Test("GIFEncoder produces valid multi-frame scaled GIF89a file")
    func gifEncoderValidOutput() throws {
        let frames = try [
            makeSolidImage(width: 800, height: 450, r: 0.9, g: 0.2, b: 0.3),
            makeSolidImage(width: 800, height: 450, r: 0.2, g: 0.8, b: 0.3),
            makeSolidImage(width: 800, height: 450, r: 0.2, g: 0.3, b: 0.9),
            makeSolidImage(width: 800, height: 450, r: 0.9, g: 0.8, b: 0.1),
        ]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("twintv-test-\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: url) }

        let result = try GIFEncoder.encode(frames: frames, frameDelay: 1.0 / 12.0, maxWidth: 480, to: url)
        #expect(result.frameCount == 4)
        #expect(result.width == 480)
        #expect(result.height == 270)
        #expect(result.fileSize > 100)

        let data = try Data(contentsOf: url)
        let header = String(data: data.prefix(6), encoding: .ascii)
        #expect(header == "GIF89a" || header == "GIF87a")

        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 4)
    }

    @Test("GIFEncoder rejects empty frame list")
    func gifEncoderEmptyFrames() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("twintv-empty-\(UUID().uuidString).gif")
        #expect(throws: GIFEncoder.EncodeError.noFrames) {
            _ = try GIFEncoder.encode(frames: [], frameDelay: 0.1, to: url)
        }
    }

    @Test("GIFEncoder formats byte sizes cleanly")
    func gifFormatFileSize() {
        #expect(GIFEncoder.formatFileSize(512) == "512 B")
        #expect(GIFEncoder.formatFileSize(4096) == "4 KB")
        #expect(GIFEncoder.formatFileSize(2_621_440) == "2.5 MB")
    }

    private func makeCard(
        id: String,
        title: String,
        author: String = "普通UP",
        duration: Int = 300,
        views: Int = 50_000,
        danmaku: Int = 200,
        pubdate: Int = 1_700_000_000,
        reason: String = "",
        target: VideoCardItem.Target? = nil,
        isAd: Bool = false,
        like: Int? = nil,
        coin: Int? = nil,
        favorite: Int? = nil
    ) -> VideoCardItem {
        VideoCardItem(
            id: id,
            cover: nil,
            title: title,
            author: author,
            viewCount: TwinFormat.num2w(views),
            danmakuCount: TwinFormat.num2w(danmaku),
            rightBottomBadge: TwinFormat.sec2Time(duration),
            reason: reason,
            promotionMark: nil,
            target: target ?? .video(bvid: id),
            isAd: isAd,
            durationSeconds: duration,
            authorName: author,
            viewCountRaw: views,
            danmakuCountRaw: danmaku,
            pubdate: pubdate,
            likeCount: like,
            coinCount: coin,
            favoriteCount: favorite)
    }

    @Test("BiliFeedRanker boosts interest match and demotes clickbait")
    func rankerInterestAndClickbait() {
        let now: TimeInterval = 1_700_100_000
        var profile = InterestProfile()
        profile.categories = [InterestProfile.Entry(name: "数码", count: 8)]
        profile.authors = [InterestProfile.Entry(name: "影视飓风", count: 6)]
        profile.tags = [InterestProfile.Entry(name: "Swift", count: 5), InterestProfile.Entry(name: "Mac", count: 4)]
        profile.total = 10

        let clickbait = makeCard(
            id: "BV1clickbait",
            title: "震惊！千万别买！不看后悔！！",
            author: "营销号",
            duration: 25,
            views: 100_000,
            danmaku: 10,
            pubdate: Int(now - 30 * 86_400))
        let favorite = makeCard(
            id: "BV1favorite",
            title: "用 Swift 在 Mac 上做原生视频播放器",
            author: "影视飓风",
            duration: 720,
            views: 120_000,
            danmaku: 1_500,
            pubdate: Int(now - 86_400),
            reason: "点赞飙升")

        let ranked = BiliFeedRanker.rerank(
            [clickbait, favorite],
            profile: profile,
            config: .init(smartRank: true, antiClickbait: true, durationPreference: .any),
            now: now)
        #expect(ranked.map(\.id) == ["BV1favorite", "BV1clickbait"])
    }

    @Test("BiliFeedRanker respects long duration preference")
    func rankerLongDurationPreference() {
        let now: TimeInterval = 1_700_100_000
        let shortClip = makeCard(id: "BV1short", title: "日常随手拍", duration: 40, pubdate: Int(now - 86_400))
        let deepDive = makeCard(id: "BV1long", title: "操作系统内核深度解析", duration: 1500, pubdate: Int(now - 86_400))

        let ranked = BiliFeedRanker.rerank(
            [shortClip, deepDive],
            profile: InterestProfile(),
            config: .init(smartRank: true, antiClickbait: true, durationPreference: .long),
            now: now)
        #expect(ranked.first?.id == "BV1long")
    }

    @Test("BiliFeedRanker preserves non-video slots and respects disabled flag")
    func rankerPreservesNonVideoAndDisabled() {
        let now: TimeInterval = 1_700_100_000
        let ad = makeCard(id: "ad-0", title: "推广", target: .video(bvid: "BV1ad"), isAd: true)
        let clickbait = makeCard(id: "BV1bad", title: "震惊！速看！千万别错过！！", duration: 20)
        let quality = makeCard(id: "BV1good", title: "高质量纪录片解析", duration: 900, views: 80_000, danmaku: 1_200, reason: "百万播放")

        let reranked = BiliFeedRanker.rerank(
            [ad, clickbait, quality],
            profile: InterestProfile(),
            config: .init(smartRank: true, antiClickbait: true, durationPreference: .any),
            now: now)
        #expect(reranked.map(\.id) == ["ad-0", "BV1good", "BV1bad"])

        let unchanged = BiliFeedRanker.rerank(
            [ad, clickbait, quality],
            profile: InterestProfile(),
            config: .init(smartRank: false, antiClickbait: true, durationPreference: .long),
            now: now)
        #expect(unchanged.map(\.id) == ["ad-0", "BV1bad", "BV1good"])
    }

    @Test("同播放量下，高投币和高收藏排在低互动前面")
    func rankerPrefersCoinsAndFavorites() {
        let now: TimeInterval = 1_700_100_000
        let quiet = makeCard(
            id: "BV1quiet", title: "普通视频", views: 100_000, danmaku: 200,
            pubdate: Int(now - 86_400), like: 1_000, coin: 10, favorite: 20)
        let engaged = makeCard(
            id: "BV1engaged", title: "普通视频", views: 100_000, danmaku: 200,
            pubdate: Int(now - 86_400), like: 8_000, coin: 2_000, favorite: 4_000)
        let ranked = BiliFeedRanker.rerank(
            [quiet, engaged],
            profile: InterestProfile(),
            config: .init(smartRank: true, antiClickbait: true, durationPreference: .any),
            now: now)
        #expect(ranked.map(\.id) == ["BV1engaged", "BV1quiet"])
    }

    @Test("高权重关键词压过出现次数更多但权重更低的关键词")
    func rankerUsesKeywordWeight() {
        let now: TimeInterval = 1_700_100_000
        var profile = InterestProfile()
        profile.total = 6
        profile.tags = [
            InterestProfile.Entry(name: "Swift", count: 2, score: 12),
            InterestProfile.Entry(name: "日常", count: 30, score: 1),
        ]
        let config = BiliFeedRanker.Config(smartRank: true, antiClickbait: true, durationPreference: .any)
        let daily = makeCard(id: "BV1daily", title: "日常随手拍", pubdate: Int(now - 86_400))
        let swift = makeCard(id: "BV1swift", title: "Swift 并发详解", pubdate: Int(now - 86_400))
        let strong = BiliFeedRanker.score(
            swift, originalIndex: 0, totalCount: 2, profile: profile, config: config, now: now)
        let weak = BiliFeedRanker.score(
            daily, originalIndex: 0, totalCount: 2, profile: profile, config: config, now: now)
        #expect(strong > weak)
    }

    @Test("收藏过的观看权重大于点赞，点赞大于只看过；旧日志没有这些字段也能解码")
    func watchInteractionWeightAndLegacyDecode() throws {
        let now: TimeInterval = 1_700_100_000
        let plain = WatchEvent(platform: .bilibili, id: "BV1plain", time: now, watched: 1)
        var liked = plain
        liked.id = "BV1liked"
        liked.liked = true
        var saved = plain
        saved.id = "BV1saved"
        saved.favorited = true
        #expect(saved.weight(now: now, halfLife: nil) > liked.weight(now: now, halfLife: nil))
        #expect(liked.weight(now: now, halfLife: nil) > plain.weight(now: now, halfLife: nil))

        let json = """
        [{"platform":"bilibili","id":"BV1","category":"数码","author":"影视飓风","authorID":"1","tags":["Swift"],"time":10,"watched":0.5}]
        """
        let events = try JSONDecoder().decode([WatchEvent].self, from: Data(json.utf8))
        #expect(events.count == 1)
        #expect(events[0].liked == nil)
        #expect(events[0].coined == nil)
        #expect(events[0].favorited == nil)
        #expect(events[0].tags == ["Swift"])
    }
}
