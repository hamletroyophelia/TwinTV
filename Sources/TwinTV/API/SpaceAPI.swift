import Foundation

// UP 主空间，对应 wiliwili `get_user_info` / `get_user_relation` 与 `get_user_videos2`。
// 名片走 `/x/web-interface/card`（不需要 WBI）；投稿排序走 APP 接口 `/x/v2/space/archive/cursor`
// （APP 签名，支持 order=pubdate/click，按 aid 游标翻页）；在投稿里搜索走 `/x/space/arc/list` 的 keyword。

/// UP 主名片与统计。
struct SpaceProfile: Decodable, Sendable, Hashable {
    var mid: UInt64 = 0
    var name = ""
    var face = ""
    var sign = ""
    var level = 0
    var official = ""
    var isVip = false
    var fans = 0
    var attention = 0
    var archiveCount = 0
    var likeCount = 0
    var following = false

    init() {}

    enum Outer: String, CodingKey { case card, following, archive_count, follower, like_num }
    enum Card: String, CodingKey { case mid, name, face, sign, fans, attention, level_info, Official, vip }
    enum Level: String, CodingKey { case current_level }
    enum Official: String, CodingKey { case title }
    enum Vip: String, CodingKey { case vipStatus, status }

    init(from decoder: Decoder) throws {
        let o = try decoder.container(keyedBy: Outer.self)
        following = o.bool(.following)
        archiveCount = o.int(.archive_count)
        likeCount = o.int(.like_num)
        fans = o.int(.follower)
        if let c = try? o.nestedContainer(keyedBy: Card.self, forKey: .card) {
            mid = c.uint64(.mid)
            name = c.string(.name)
            face = c.string(.face)
            sign = c.string(.sign)
            if fans == 0 { fans = c.int(.fans) }
            attention = c.int(.attention)
            if let l = try? c.nestedContainer(keyedBy: Level.self, forKey: .level_info) { level = l.int(.current_level) }
            if let off = try? c.nestedContainer(keyedBy: Official.self, forKey: .Official) { official = off.string(.title) }
            if let v = try? c.nestedContainer(keyedBy: Vip.self, forKey: .vip) {
                isVip = v.int(.vipStatus) == 1 || v.int(.status) == 1
            }
        }
    }
}

/// APP 接口的一条投稿。
struct SpaceArchive: Decodable, Sendable, Hashable {
    var aid = ""
    var bvid = ""
    var title = ""
    var cover = ""
    var duration = 0
    var play = 0
    var danmaku = 0
    var ctime = 0
    var author = ""

    enum CodingKeys: String, CodingKey { case param, bvid, title, cover, duration, play, danmaku, ctime, author }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        aid = c.string(.param)
        bvid = c.string(.bvid)
        title = c.string(.title)
        cover = c.string(.cover)
        duration = c.int(.duration)
        play = c.int(.play)
        danmaku = c.int(.danmaku)
        ctime = c.int(.ctime)
        author = c.string(.author)
    }
}

struct SpaceArchivePage: Decodable, Sendable {
    var items: [SpaceArchive] = []
    var hasNext = false
    enum CodingKeys: String, CodingKey { case item, has_next }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = c.list(.item)
        hasNext = c.bool(.has_next)
    }
}

extension BiliAPI {
    static let userCard = apiBase + "/x/web-interface/card"
    static let spaceArchiveCursor = "https://app.bilibili.com/x/v2/space/archive/cursor"

    /// 投稿排序。
    enum SpaceOrder: String, CaseIterable, Sendable, Hashable {
        case pubdate, click
        var title: String { self == .pubdate ? "最新发布" : "最多播放" }
    }

    static func getSpaceProfile(mid: UInt64) async throws -> SpaceProfile {
        try await BiliHTTP.shared.getResult(userCard, [("mid", String(mid)), ("photo", "false")])
    }

    /// 按排序取投稿；`aid` 为上一页最后一条的 aid（第一页为空）。
    static func getSpaceArchives(mid: UInt64, order: SpaceOrder, aid: String, ps: Int = 30) async throws
        -> SpaceArchivePage
    {
        var params = [("vmid", String(mid)), ("order", order.rawValue), ("ps", String(ps))]
        if !aid.isEmpty { params.append(("aid", aid)) }
        return try await BiliHTTP.shared.getResult(spaceArchiveCursor, BiliHTTP.signParameters(params))
    }

    /// 在某个 UP 主的投稿里按关键词搜索。
    static func searchUserVideos(mid: UInt64, keyword: String, pn: Int, ps: Int = 30) async throws -> [DynamicVideo] {
        struct W: Decodable, Sendable {
            var archives: [DynamicVideo] = []
            enum CodingKeys: String, CodingKey { case archives }
            init(from decoder: Decoder) throws { archives = (try decoder.container(keyedBy: CodingKeys.self)).list(.archives) }
        }
        let w: W = try await BiliHTTP.shared.getResult(
            userDynamicVideo, [("mid", String(mid)), ("ps", String(ps)), ("pn", String(pn)), ("keyword", keyword)])
        return w.archives
    }
}

private actor AidCursor {
    var aid = ""
    func set(_ a: String) { aid = a }
}

extension VideoCardItem {
    init(space a: SpaceArchive, index: Int) {
        self.init(
            id: "space-\(index)-\(a.bvid)", cover: BiliImage.url(a.cover, BiliImage.horizontalExt), title: a.title,
            author: a.ctime > 0 ? TwinFormat.sec2date(a.ctime) : a.author,
            viewCount: TwinFormat.num2w(a.play), danmakuCount: TwinFormat.num2w(a.danmaku),
            rightBottomBadge: TwinFormat.sec2Time(a.duration), reason: "", promotionMark: nil,
            target: .video(bvid: a.bvid))
    }
}

extension FeedPresenter {
    /// UP 主投稿：有关键词时在投稿里搜索，否则按排序翻页。
    static func space(mid: UInt64, order: BiliAPI.SpaceOrder, keyword: String = "") -> FeedPresenter {
        if !keyword.isEmpty {
            return FeedPresenter(unfiltered: true) { page, _ in
                let list = try await BiliAPI.searchUserVideos(mid: mid, keyword: keyword, pn: page)
                return FeedPage(
                    items: list.enumerated().map { VideoCardItem(dynamic: $0.element, index: page * 1000 + $0.offset) },
                    noMore: list.isEmpty)
            }
        }
        let cursor = AidCursor()
        return FeedPresenter(unfiltered: true) { page, _ in
            if page == 1 { await cursor.set("") }
            let result = try await BiliAPI.getSpaceArchives(mid: mid, order: order, aid: await cursor.aid)
            let videos = result.items.filter { !$0.bvid.isEmpty }
            await cursor.set(result.items.last?.aid ?? "")
            return FeedPage(
                items: videos.enumerated().map { VideoCardItem(space: $0.element, index: page * 1000 + $0.offset) },
                noMore: !result.hasNext || result.items.isEmpty)
        }
    }
}
