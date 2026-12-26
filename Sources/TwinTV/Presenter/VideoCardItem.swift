import Foundation

/// 网格里一张视频卡片要显示的内容，对应 wiliwili `RecyclingGridItemVideoCard::setCard` 的参数。
///
/// 上游 `setCard(pic, title, username, pubdate, view, danmaku, duration, extra)`：
/// 底部左侧是播放数与弹幕数，右侧是时长；标题下方有推荐理由时显示黄色标签，
/// 否则显示“UP 主·发布时间”。广告网页没有播放数据，右下角显示广告标记文字。
struct VideoCardItem: Identifiable, Hashable, Sendable {
    enum Target: Hashable, Sendable {
        case video(bvid: String)
        /// 番剧 / 影视（PGC），按 season_id 打开；从下载列表打开时可指定具体集数 epID。
        case season(id: UInt64, epID: UInt64? = nil)
        /// 直播间。
        case live(roomID: Int)
        /// YouTube 视频。
        case youtube(id: String)
        case web(URL)
        case none

        /// 可复制分享的标准网页链接。
        var shareURL: String? {
            switch self {
            case .video(let bvid) where !bvid.isEmpty:
                "https://www.bilibili.com/video/\(bvid)"
            case .season(let id, let epID):
                epID.map { "https://www.bilibili.com/bangumi/play/ep\($0)" }
                    ?? "https://www.bilibili.com/bangumi/play/ss\(id)"
            case .live(let roomID) where roomID > 0:
                "https://live.bilibili.com/\(roomID)"
            case .youtube(let id) where !id.isEmpty:
                "https://youtu.be/\(id)"
            case .web(let url):
                url.absoluteString
            default:
                nil
            }
        }
    }

    /// 网格里唯一；推荐混排时会重新编号。
    var id: String
    let cover: URL?
    let title: String
    let author: String
    let viewCount: String
    let danmakuCount: String
    let rightBottomBadge: String
    /// 推荐理由（例如“百万播放”“已关注”），对应上游的 extra。
    var reason: String
    /// 推广视频的推广图标，对应上游 `setExtraInfo`。
    let promotionMark: URL?
    let target: Target
    /// 广告卡片（广告网页或推广视频）；“去除广告”打开时网格不显示它们。
    var isAd = false
    /// Link-only overrides. Queue entries and ordinary taps do not inherit them.
    var startTime: Double? = nil
    var initialPart: Int? = nil
    /// 精确定位下载的分 P 或剧集，避免依赖在线详情。
    var downloadCID: UInt64? = nil
    /// 时长（秒）与 UP 主 / 频道名：内容过滤与本地算法重排用（FeedFilter / BiliFeedRanker）。
    var durationSeconds: Int? = nil
    var authorName = ""
    var channelID = ""
    var ownerID: UInt64 = 0
    var viewCountRaw: Int? = nil
    var danmakuCountRaw: Int? = nil
    var pubdate: Int? = nil
    /// 点赞 / 投币 / 收藏。接口没给时为 nil，重排就不拿它们加权。
    var likeCount: Int? = nil
    var coinCount: Int? = nil
    var favoriteCount: Int? = nil
}

extension VideoCardItem {
    /// 首页推荐卡片，规则与上游 `DataSourceRecommendVideoList::cellForRow` 一致。
    init(recommend r: RecommendVideo, index: Int) {
        let business = r.business
        if business.isAd, let card = business.archive {
            // 推广视频
            self.init(
                id: "ad-\(index)-\(card.bvid)", cover: BiliImage.url(card.pic, BiliImage.horizontalExt),
                title: business.title, author: Self.author(card.owner.name, card.pubdate),
                viewCount: TwinFormat.num2w(card.stat.view), danmakuCount: TwinFormat.num2w(card.stat.danmaku),
                rightBottomBadge: TwinFormat.sec2Time(card.duration), reason: "",
                promotionMark: URL(string: business.mark.imgURL), target: .video(bvid: card.bvid), isAd: true)
        } else if r.isAd {
            // 广告网页
            self.init(
                id: "ad-\(index)-\(business.url)", cover: BiliImage.url(business.pic, BiliImage.horizontalExt),
                title: business.title, author: business.adverName, viewCount: "", danmakuCount: "",
                rightBottomBadge: business.mark.text, reason: "", promotionMark: nil,
                target: URL(string: business.url).map { .web($0) } ?? .none, isAd: true)
        } else {
            self.init(
                id: "\(index)-\(r.bvid)", cover: BiliImage.url(r.pic, BiliImage.horizontalExt), title: r.title,
                author: Self.author(r.owner.name, r.pubdate), viewCount: TwinFormat.num2w(r.stat.view),
                danmakuCount: TwinFormat.num2w(r.stat.danmaku), rightBottomBadge: TwinFormat.sec2Time(r.duration),
                reason: r.reason.content, promotionMark: nil, target: .video(bvid: r.bvid))
            durationSeconds = r.duration
            authorName = r.owner.name
            ownerID = r.owner.mid
            viewCountRaw = r.stat.view
            danmakuCountRaw = r.stat.danmaku
            pubdate = r.pubdate
            likeCount = r.stat.like
            coinCount = r.stat.coin
            favoriteCount = r.stat.favorite
        }
    }

    /// 综合热门卡片。
    init(hots r: HotsAllVideo, index: Int) {
        self.init(
            id: "\(index)-\(r.bvid)", cover: BiliImage.url(r.pic, BiliImage.horizontalExt), title: r.title,
            author: Self.author(r.owner.name, r.pubdate), viewCount: TwinFormat.num2w(r.stat.view),
            danmakuCount: TwinFormat.num2w(r.stat.danmaku), rightBottomBadge: TwinFormat.sec2Time(r.duration),
            reason: r.reason.content, promotionMark: nil, target: .video(bvid: r.bvid))
        durationSeconds = r.duration
        authorName = r.owner.name
        ownerID = r.owner.mid
        viewCountRaw = r.stat.view
        danmakuCountRaw = r.stat.danmaku
        pubdate = r.pubdate
        likeCount = r.stat.like
        coinCount = r.stat.coin
        favoriteCount = r.stat.favorite
    }

    /// “mm:ss” / “h:mm:ss” → 秒。
    static func seconds(_ text: String) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var seconds = 0
        for part in parts {
            guard let value = Int(part.trimmingCharacters(in: .whitespaces)),
                  value >= 0, seconds <= (Int.max - value) / 60 else { return nil }
            seconds = seconds * 60 + value
        }
        return seconds
    }

    /// 上游：有发布时间时显示“用户名·相对时间”。
    private static func author(_ name: String, _ pubdate: Int) -> String {
        pubdate > 0 ? "\(name)·\(TwinFormat.sec2date(pubdate))" : name
    }
}
