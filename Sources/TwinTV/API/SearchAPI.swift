import Foundation

// 搜索，移植自 wiliwili `source/api/search_api.cpp` 与 `search_result.h`。

/// 对应 `VideoItemSearchResult`：一条搜索结果（视频或番剧/影视）。
struct SearchItem: Decodable, Sendable, Hashable {
    var type = ""
    var bvid = ""
    var mid: UInt64 = 0
    var seasonID: UInt64 = 0
    /// 带 `<em class="keyword">` 高亮标记，显示前去掉。
    var title = ""
    var author = ""
    var cover = ""
    var play = 0
    var danmaku = 0
    var like = 0
    var favorites = 0
    var pubdate = 0
    /// 视频为 "mm:ss"，番剧为空。
    var duration = ""
    var indexShow = ""
    var seasonTypeName = ""
    var styles = ""
    var score = 0.0
    var isAd = false

    enum CodingKeys: String, CodingKey {
        case type, bvid, mid, season_id, title, author, pic, cover, play, video_review, danmaku, like, favorites, favorite,
            pubdate, duration, index_show, season_type_name, styles, media_score, is_ad
    }
    enum ScoreKeys: String, CodingKey { case score }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.string(.type)
        bvid = c.string(.bvid)
        mid = c.uint64(.mid)
        seasonID = c.uint64(.season_id)
        title = c.string(.title)
        author = c.string(.author)
        cover = c.string(.pic).isEmpty ? c.string(.cover) : c.string(.pic)
        play = c.int(.play)
        danmaku = c.int(.video_review) != 0 ? c.int(.video_review) : c.int(.danmaku)
        like = c.int(.like)
        favorites = c.int(.favorites)
        if favorites == 0 { favorites = c.int(.favorite) }
        pubdate = c.int(.pubdate)
        duration = c.string(.duration)
        indexShow = c.string(.index_show)
        seasonTypeName = c.string(.season_type_name)
        styles = c.string(.styles)
        isAd = c.bool(.is_ad)
        if let s = try? c.nestedContainer(keyedBy: ScoreKeys.self, forKey: .media_score) {
            score = (try? s.decodeIfPresent(Double.self, forKey: .score)) ?? 0
        }
    }

    /// 去掉标题里的 HTML 高亮标记与转义。
    var plainTitle: String {
        title.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    /// "mm:ss" 或 "h:mm:ss" → 统一成 wiliwili 的 sec2Time 格式。
    var durationText: String {
        guard let seconds = VideoCardItem.seconds(duration) else { return duration }
        return TwinFormat.sec2Time(seconds)
    }
}

/// 对应 `SearchResult`。
struct SearchPage: Decodable, Sendable {
    var page = 0
    var numPages = 0
    var result: [SearchItem] = []

    enum CodingKeys: String, CodingKey { case page, numPages, result }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        page = c.int(.page)
        numPages = c.int(.numPages)
        result = c.list(.result)
    }
}

/// 热搜词，对应 `SearchHotsResult`。
struct SearchHot: Decodable, Sendable, Hashable {
    var keyword = ""
    var showName = ""
    var icon = ""

    enum CodingKeys: String, CodingKey { case keyword, show_name, icon }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyword = c.string(.keyword)
        showName = c.string(.show_name)
        icon = c.string(.icon)
    }
}

/// 搜索到的 UP 主（`search_type=bili_user`）。
struct SearchUser: Decodable, Sendable, Hashable, Identifiable {
    var mid: UInt64 = 0
    var uname = ""
    var usign = ""
    var upic = ""
    var fans = 0
    var videos = 0
    var level = 0
    var isLive = false
    var roomID = 0
    var verifyDesc = ""

    var id: UInt64 { mid }

    /// 去掉可能出现的 HTML 高亮标记。
    var plainName: String {
        uname.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    enum CodingKeys: String, CodingKey {
        case mid, uname, usign, upic, fans, videos, level, is_live, room_id, official_verify
    }
    enum VerifyKeys: String, CodingKey { case desc }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mid = c.uint64(.mid)
        uname = c.string(.uname)
        usign = c.string(.usign)
        upic = c.string(.upic)
        fans = c.int(.fans)
        videos = c.int(.videos)
        level = c.int(.level)
        isLive = c.int(.is_live) != 0
        roomID = c.int(.room_id)
        if let v = try? c.nestedContainer(keyedBy: VerifyKeys.self, forKey: .official_verify) {
            verifyDesc = v.string(.desc)
        }
    }
}

/// UP 主搜索分页结果。
struct SearchUserPage: Decodable, Sendable {
    var page = 0
    var numPages = 0
    var result: [SearchUser] = []

    enum CodingKeys: String, CodingKey { case page, numPages, result }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        page = c.int(.page)
        numPages = c.int(.numPages)
        result = c.list(.result)
    }
}

extension BiliAPI {
    static let search = apiBase + "/x/web-interface/wbi/search/type"
    static let searchHots = apiBase + "/x/web-interface/search/square"

    /// 搜索排序，对应 wiliwili 搜索页的排序选项。
    enum SearchOrder: String, CaseIterable, Sendable {
        case totalrank, click, pubdate, dm, stow

        var title: String {
            switch self {
            case .totalrank: "综合排序"
            case .click: "最多播放"
            case .pubdate: "最新发布"
            case .dm: "最多弹幕"
            case .stow: "最多收藏"
            }
        }
    }

    /// 视频时长筛选，对应搜索接口的 duration 参数。
    enum SearchDuration: Int, CaseIterable, Sendable {
        case all = 0, under10, from10to30, from30to60, over60

        var title: String {
            switch self {
            case .all: "全部时长"
            case .under10: "10 分钟以下"
            case .from10to30: "10–30 分钟"
            case .from30to60: "30–60 分钟"
            case .over60: "60 分钟以上"
            }
        }
    }

    /// 搜索，对应上游 `search_video(key, search_type, index, order)`，参数与上游一致。
    /// search_type：video 视频，media_bangumi 番剧，media_ft 影视。
    static func search(
        keyword: String, type: String, page: Int, order: SearchOrder = .totalrank, duration: SearchDuration = .all
    ) async throws -> SearchPage
    {
        try await BiliHTTP.shared.getResultWithWbi(
            search,
            [
                ("__refresh__", "true"), ("_extra", ""), ("context", ""), ("page", String(page)),
                ("page_size", "20"), ("order", order.rawValue),
                ("duration", duration == .all ? "" : String(duration.rawValue)), ("from_source", ""),
                ("from_spmid", "333.337"), ("platform", "pc"), ("device", "mac"), ("highlight", "1"),
                ("single_column", "0"), ("keyword", keyword), ("category_id", ""), ("search_type", type),
                ("dynamic_offset", "0"),
            ])
    }

    /// UP 主搜索排序。
    enum SearchUserOrder: String, CaseIterable, Sendable {
        case defaultOrder = ""
        case fans = "fans"
        case level = "level"

        var title: String {
            switch self {
            case .defaultOrder: "默认排序"
            case .fans: "粉丝数"
            case .level: "用户等级"
            }
        }
    }

    /// 搜索 UP 主（`search_type=bili_user`）。
    static func searchUsers(
        keyword: String, page: Int, order: SearchUserOrder = .defaultOrder
    ) async throws -> SearchUserPage {
        try await BiliHTTP.shared.getResultWithWbi(
            search,
            [
                ("__refresh__", "true"), ("_extra", ""), ("context", ""), ("page", String(page)),
                ("page_size", "20"), ("order", order.rawValue), ("order_sort", "0"), ("user_type", "0"),
                ("from_source", ""), ("from_spmid", "333.337"), ("platform", "pc"), ("device", "mac"),
                ("highlight", "1"), ("single_column", "0"), ("keyword", keyword), ("category_id", ""),
                ("search_type", "bili_user"), ("dynamic_offset", "0"),
            ])
    }

    /// 热搜，对应上游 `get_search_hots(limit)`：取 data.trending.list。
    static func getSearchHots(limit: Int = 20) async throws -> [SearchHot] {
        struct Square: Decodable, Sendable {
            struct Trending: Decodable, Sendable { var list: [SearchHot] }
            var trending: Trending
        }
        let square: Square = try await BiliHTTP.shared.getResult(searchHots, [("limit", String(limit))])
        return square.trending.list
    }
}

extension VideoCardItem {
    init(search s: SearchItem, index: Int) {
        if s.seasonID != 0 && s.bvid.isEmpty {
            // 番剧 / 影视
            self.init(
                id: "s-\(index)-\(s.seasonID)", cover: BiliImage.url(s.cover, BiliImage.horizontalExt),
                title: s.plainTitle, author: [s.seasonTypeName, s.styles].filter { !$0.isEmpty }.joined(separator: " · "),
                viewCount: "", danmakuCount: "", rightBottomBadge: s.indexShow,
                reason: s.score > 0 ? String(format: "%.1f分", s.score) : "", promotionMark: nil,
                target: .season(id: s.seasonID), isAd: s.isAd)
        } else {
            self.init(
                id: "s-\(index)-\(s.bvid)", cover: BiliImage.url(s.cover, BiliImage.horizontalExt), title: s.plainTitle,
                author: s.pubdate > 0 ? "\(s.author)·\(TwinFormat.sec2date(s.pubdate))" : s.author,
                viewCount: TwinFormat.num2w(s.play), danmakuCount: TwinFormat.num2w(s.danmaku),
                rightBottomBadge: s.durationText, reason: "", promotionMark: nil, target: .video(bvid: s.bvid),
                isAd: s.isAd)
            durationSeconds = Self.seconds(s.durationText)
            authorName = s.author
            ownerID = s.mid
            viewCountRaw = s.play
            danmakuCountRaw = s.danmaku
            pubdate = s.pubdate
            likeCount = s.like
            favoriteCount = s.favorites
        }
    }
}

extension FeedPresenter {
    static func search(
        keyword: String, type: String, order: BiliAPI.SearchOrder, duration: BiliAPI.SearchDuration = .all
    ) -> FeedPresenter {
        FeedPresenter { page, _ in
            let result = try await BiliAPI.search(
                keyword: keyword, type: type, page: page, order: order, duration: duration)
            let items = result.result.enumerated().map { VideoCardItem(search: $0.element, index: page * 1000 + $0.offset) }
            return FeedPage(items: items, noMore: result.page >= result.numPages || result.result.isEmpty)
        }
    }
}
