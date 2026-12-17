import Foundation

// 首页数据结构，移植自 wiliwili `api/bilibili/result/home_result.h`、`user_result.h`、`home_hots_all_result.h`。

/// 对应 `UserSimpleResult`。
struct UserSimple: Decodable, Sendable, Hashable {
    var mid: UInt64 = 0
    var name = ""
    var face = ""

    init() {}

    enum CodingKeys: String, CodingKey { case mid, name, face }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mid = c.uint64(.mid)
        name = c.string(.name)
        face = c.string(.face)
    }
}

/// 对应 `VideoSimpleStateResult`：播放、弹幕，以及推荐流里经常一起下发的点赞 / 投币 / 收藏。
struct VideoSimpleStat: Decodable, Sendable, Hashable {
    var view = 0
    var danmaku = 0
    var like = 0
    var coin = 0
    var favorite = 0

    init() {}

    enum CodingKeys: String, CodingKey { case view, danmaku, like, coin, favorite }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        view = c.int(.view)
        danmaku = c.int(.danmaku)
        like = c.int(.like)
        coin = c.int(.coin)
        favorite = c.int(.favorite)
    }
}

/// 对应 `RecommendReasonResult`；reason_type 3 为点赞多，1 为已关注。
struct RecommendReason: Decodable, Sendable, Hashable {
    var content = ""
    var reasonType = 0

    init() {}

    enum CodingKeys: String, CodingKey { case content, reason_type }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        content = c.string(.content)
        reasonType = c.int(.reason_type)
    }
}

/// 对应 `BusinessVideoResult`：推广视频的稿件信息。
struct BusinessVideo: Decodable, Sendable, Hashable {
    var aid: UInt64 = 0
    var bvid = ""
    var cid: UInt64 = 0
    var pic = ""
    var title = ""
    var duration = 0
    var pubdate = 0
    var owner = UserSimple()
    var stat = VideoSimpleStat()

    enum CodingKeys: String, CodingKey { case aid, bvid, cid, pic, title, duration, pubdate, owner, stat }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        aid = c.uint64(.aid)
        bvid = c.string(.bvid)
        cid = c.uint64(.cid)
        pic = c.string(.pic)
        title = c.string(.title)
        duration = c.int(.duration)
        pubdate = c.int(.pubdate)
        owner = c.value(.owner, default: UserSimple())
        stat = c.value(.stat, default: VideoSimpleStat())
    }
}

/// 对应 `BusinessMark`：广告标记，可以是“广告”二字或推广图标。
struct BusinessMark: Decodable, Sendable, Hashable {
    var text = ""
    var imgURL = ""
    var imgWidth = 0
    var imgHeight = 0

    init() {}

    enum CodingKeys: String, CodingKey { case text, img_url, img_width, img_height }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = c.string(.text)
        imgURL = c.string(.img_url)
        imgWidth = c.int(.img_width)
        imgHeight = c.int(.img_height)
    }
}

/// 对应 `BusinessInfo`：推荐流里的广告。有 archive 时是推广视频（`is_ad_video`），否则是广告网页。
struct BusinessInfo: Decodable, Sendable, Hashable {
    var title = ""
    var url = ""
    var pic = ""
    var adverName = ""
    var mark = BusinessMark()
    var isAd = false
    var archive: BusinessVideo?

    var isAdVideo: Bool { archive != nil }

    init() {}

    enum CodingKeys: String, CodingKey { case title, url, pic, adver_name, business_mark, is_ad, archive }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = c.string(.title)
        url = c.string(.url)
        pic = c.string(.pic)
        adverName = c.string(.adver_name)
        mark = c.value(.business_mark, default: BusinessMark())
        isAd = c.bool(.is_ad)
        archive = try? c.decodeIfPresent(BusinessVideo.self, forKey: .archive)
    }
}

/// 对应 `RecommendVideoResult`：首页推荐的一张卡片。
struct RecommendVideo: Decodable, Sendable, Hashable {
    var id: UInt64 = 0
    var bvid = ""
    var cid: UInt64 = 0
    var pic = ""
    var title = ""
    var duration = 0
    var pubdate = 0
    var owner = UserSimple()
    var stat = VideoSimpleStat()
    var isFollowed = false
    var reason = RecommendReason()
    var business = BusinessInfo()
    /// 卡片类型：`av` 普通稿件，`ad` 广告（广告网页与推广视频都是 ad）。上游没有解析这个字段。
    var goto = ""

    /// 是否为广告：`goto == "ad"` 或 `business_info.is_ad`。
    /// 实测（2026-11）首页推荐每 120 条约有 8 条，两个标记总是同时出现；任一成立即视为广告。
    var isAd: Bool { goto == "ad" || business.isAd }

    enum CodingKeys: String, CodingKey {
        case id, bvid, cid, pic, title, duration, pubdate, owner, stat, is_followed, rcmd_reason, business_info, goto
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        goto = c.string(.goto)
        id = c.uint64(.id)
        bvid = c.string(.bvid)
        cid = c.uint64(.cid)
        pic = c.string(.pic)
        title = c.string(.title)
        duration = c.int(.duration)
        pubdate = c.int(.pubdate)
        owner = c.value(.owner, default: UserSimple())
        stat = c.value(.stat, default: VideoSimpleStat())
        isFollowed = c.bool(.is_followed)
        reason = c.value(.rcmd_reason, default: RecommendReason())
        business = c.value(.business_info, default: BusinessInfo())
    }
}

/// 对应 `RecommendVideoListResultWrapper`；`requestIndex` 是上游手动加上的请求页号。
struct RecommendVideoList: Decodable, Sendable {
    var item: [RecommendVideo] = []
    var requestIndex = 0

    enum CodingKeys: String, CodingKey { case item }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        item = c.list(.item)
    }
}

/// 对应 `HotsAllVideoResult`：综合热门的一张卡片。
struct HotsAllVideo: Decodable, Sendable, Hashable {
    var aid: UInt64 = 0
    var bvid = ""
    var cid: UInt64 = 0
    var pic = ""
    var title = ""
    var duration = 0
    var pubdate = 0
    var owner = UserSimple()
    var stat = VideoSimpleStat()
    var reason = RecommendReason()

    enum CodingKeys: String, CodingKey { case aid, bvid, cid, pic, title, duration, pubdate, owner, stat, rcmd_reason }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        aid = c.uint64(.aid)
        bvid = c.string(.bvid)
        cid = c.uint64(.cid)
        pic = c.string(.pic)
        title = c.string(.title)
        duration = c.int(.duration)
        pubdate = c.int(.pubdate)
        owner = c.value(.owner, default: UserSimple())
        stat = c.value(.stat, default: VideoSimpleStat())
        reason = c.value(.rcmd_reason, default: RecommendReason())
    }
}

/// 对应 `HotsAllVideoListResultWrapper`。
struct HotsAllVideoList: Decodable, Sendable {
    var list: [HotsAllVideo] = []
    var noMore = false

    enum CodingKeys: String, CodingKey { case list, no_more }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        list = c.list(.list)
        noMore = c.bool(.no_more)
    }
}
