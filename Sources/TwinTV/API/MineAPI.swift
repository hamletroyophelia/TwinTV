import Foundation

// “我的”页面：历史记录、稍后再看、收藏夹、追番追剧。
// 移植自 wiliwili `source/api/mine_api.cpp` 与 `mine_*_result.h`。

/// 对应 `HistoryVideoResult`。
struct HistoryItem: Decodable, Sendable, Hashable {
    var title = ""
    var showTitle = ""
    var authorName = ""
    var cover = ""
    var badge = ""
    var bvid = ""
    var business = ""
    var viewAt = 0
    var duration = 0
    /// -1 表示看完了。
    var progress = 0
    var liveStatus = 0
    var kid: UInt64 = 0

    enum CodingKeys: String, CodingKey {
        case title, show_title, author_name, cover, covers, badge, history, view_at, duration, progress, live_status, kid
    }
    enum HistoryKeys: String, CodingKey { case bvid, business, oid }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = c.string(.title)
        showTitle = c.string(.show_title)
        authorName = c.string(.author_name)
        cover = c.string(.cover)
        if cover.isEmpty, let covers: [String] = try? c.decodeIfPresent([String].self, forKey: .covers) {
            cover = covers.first ?? ""
        }
        badge = c.string(.badge)
        viewAt = c.int(.view_at)
        duration = c.int(.duration)
        progress = c.int(.progress)
        liveStatus = c.int(.live_status)
        kid = c.uint64(.kid)
        if let h = try? c.nestedContainer(keyedBy: HistoryKeys.self, forKey: .history) {
            bvid = h.string(.bvid)
            business = h.string(.business)
        }
    }
}

/// 对应 `HistoryVideoListCursor`：历史记录按游标翻页。
struct HistoryCursor: Decodable, Sendable, Equatable {
    var max = 0
    var viewAt = 0
    var business = ""
    var ps = 20

    init() {}

    enum CodingKeys: String, CodingKey { case max, view_at, business, ps }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        max = c.int(.max)
        viewAt = c.int(.view_at)
        business = c.string(.business)
        ps = c.int(.ps, default: 20)
    }
}

struct HistoryPage: Decodable, Sendable {
    var cursor = HistoryCursor()
    var list: [HistoryItem] = []

    enum CodingKeys: String, CodingKey { case cursor, list }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cursor = c.value(.cursor, default: HistoryCursor())
        list = c.list(.list)
    }
}

/// 对应 `WatchLaterItem` 与 `WatchLaterListWrapper`。
struct WatchLaterList: Decodable, Sendable {
    struct Item: Decodable, Sendable, Hashable {
        var bvid = ""
        var title = ""
        var pic = ""
        var duration = 0
        var owner = UserSimple()
        var stat = VideoSimpleStat()
        var progress = 0

        enum CodingKeys: String, CodingKey { case bvid, title, pic, duration, owner, stat, progress }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            bvid = c.string(.bvid)
            title = c.string(.title)
            pic = c.string(.pic)
            duration = c.int(.duration)
            owner = c.value(.owner, default: UserSimple())
            stat = c.value(.stat, default: VideoSimpleStat())
            progress = c.int(.progress)
        }
    }

    var count = 0
    var list: [Item] = []

    enum CodingKeys: String, CodingKey { case count, list }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        count = c.int(.count)
        list = c.list(.list)
    }
}

/// 对应 `CollectionResult`：一个收藏夹（或订阅的合集）。
struct FavoriteFolder: Decodable, Sendable, Hashable, Identifiable {
    var id: UInt64 = 0
    var title = ""
    var cover = ""
    var mediaCount = 0
    /// 11：收藏夹，21：合集。
    var type = 11

    enum CodingKeys: String, CodingKey { case id, title, cover, media_count, type }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.uint64(.id)
        title = c.string(.title)
        cover = c.string(.cover)
        mediaCount = c.int(.media_count)
        type = c.int(.type, default: 11)
    }
}

struct FavoriteFolderList: Decodable, Sendable {
    var list: [FavoriteFolder] = []
    var hasMore = false

    enum CodingKeys: String, CodingKey { case list, has_more }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        list = c.list(.list)
        hasMore = c.bool(.has_more)
    }
}

/// 对应 `CollectionVideoResult` 与 `CollectionVideoListResultWrapper`：收藏夹里的视频。
struct FavoriteVideoList: Decodable, Sendable {
    struct Item: Decodable, Sendable, Hashable {
        var bvid = ""
        var title = ""
        var cover = ""
        var duration = 0
        var pubtime = 0
        var upper = UserSimple()
        var play = 0
        var danmaku = 0
        /// 1 表示视频已失效。
        var attr = 0

        enum CodingKeys: String, CodingKey { case bvid, title, cover, duration, pubtime, upper, cnt_info, attr }
        enum CountKeys: String, CodingKey { case play, danmaku }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            bvid = c.string(.bvid)
            title = c.string(.title)
            cover = c.string(.cover)
            duration = c.int(.duration)
            pubtime = c.int(.pubtime)
            upper = c.value(.upper, default: UserSimple())
            attr = c.int(.attr)
            if let n = try? c.nestedContainer(keyedBy: CountKeys.self, forKey: .cnt_info) {
                play = n.int(.play)
                danmaku = n.int(.danmaku)
            }
        }
    }

    var medias: [Item] = []
    var hasMore = false

    enum CodingKeys: String, CodingKey { case medias, has_more }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        medias = c.list(.medias)
        hasMore = c.bool(.has_more)
    }
}

/// 追番 / 追剧的一部作品（`/x/space/bangumi/follow/list`）。
struct BangumiFollowItem: Decodable, Sendable, Hashable {
    var seasonID: UInt64 = 0
    var title = ""
    var cover = ""
    var badge = ""
    var progress = ""
    var newEp = ""
    var seasonTypeName = ""

    enum CodingKeys: String, CodingKey { case season_id, title, cover, badge, progress, new_ep, season_type_name }
    enum EpKeys: String, CodingKey { case index_show }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seasonID = c.uint64(.season_id)
        title = c.string(.title)
        cover = c.string(.cover)
        badge = c.string(.badge)
        progress = c.string(.progress)
        seasonTypeName = c.string(.season_type_name)
        if let ep = try? c.nestedContainer(keyedBy: EpKeys.self, forKey: .new_ep) { newEp = ep.string(.index_show) }
    }
}

struct BangumiFollowList: Decodable, Sendable {
    var list: [BangumiFollowItem] = []
    var total = 0

    enum CodingKeys: String, CodingKey { case list, total }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        list = c.list(.list)
        total = c.int(.total)
    }
}

extension BiliAPI {
    static let historyVideo = apiBase + "/x/web-interface/history/cursor"
    static let watchLater = apiBase + "/x/v2/history/toview/web"
    static let watchLaterAdd = apiBase + "/x/v2/history/toview/add"
    static let collectionList = apiBase + "/x/v3/fav/folder/created/list"
    static let userUGCSeason = apiBase + "/x/v3/fav/folder/collected/list"
    static let collectionVideoList = apiBase + "/x/v3/fav/resource/list"
    static let userUGCSeasonVideoList = apiBase + "/x/space/fav/season/list"
    static let userBangumiCollection = apiBase + "/x/space/bangumi/follow/list"

    /// 历史记录，对应上游 `get_my_history(cursor)`。
    static func getHistory(cursor: HistoryCursor) async throws -> HistoryPage {
        try await BiliHTTP.shared.getResult(
            historyVideo,
            [("max", String(cursor.max)), ("view_at", String(cursor.viewAt)), ("business", cursor.business),
             ("ps", String(cursor.ps))])
    }

    /// 稍后再看，对应上游 `getWatchLater`。
    static func getWatchLater() async throws -> WatchLaterList {
        try await BiliHTTP.shared.getResult(watchLater)
    }

    /// 将 B 站稿件加入「稍后再看」。
    static func addToWatchLater(bvid: String) async throws {
        let csrf = await BiliHTTP.shared.cookies.csrf
        guard !csrf.isEmpty else { throw BiliError(message: tr("wiliwili/home/common/no_login"), code: -101) }
        try await BiliHTTP.shared.postForm(watchLaterAdd, [("bvid", bvid), ("csrf", csrf)])
    }

    /// 收藏夹列表，对应上游 `get_my_collection_list(mid, index, num, type)`；type 1 为自建收藏夹，2 为订阅的合集。
    static func getFavoriteFolders(mid: UInt64, index: Int, num: Int = 20, type: Int = 1) async throws
        -> FavoriteFolderList
    {
        try await BiliHTTP.shared.getResult(
            type == 1 ? collectionList : userUGCSeason,
            [("platform", type == 1 ? "pc" : "web"), ("up_mid", String(mid)), ("ps", String(num)),
             ("pn", String(index))])
    }

    /// 收藏夹内的视频，对应上游 `get_collection_video_list(id, index, num, type)`。
    static func getFavoriteVideos(id: UInt64, index: Int, num: Int = 20, type: Int = 1) async throws
        -> FavoriteVideoList
    {
        try await BiliHTTP.shared.getResult(
            type == 1 ? collectionVideoList : userUGCSeasonVideoList,
            [(type == 1 ? "media_id" : "season_id", String(id)), ("ps", String(num)), ("pn", String(index)),
             ("platform", "web")])
    }

    /// 追番（type 1）/ 追剧（type 2），对应上游 `get_my_bangumi(mid, type, pn, ps)`。
    static func getMyBangumi(mid: UInt64, type: Int, pn: Int, ps: Int = 24) async throws -> BangumiFollowList {
        try await BiliHTTP.shared.getResult(
            userBangumiCollection,
            [("vmid", String(mid)), ("ps", String(ps)), ("pn", String(pn)), ("type", String(type)),
             ("platform", "web"), ("follow_status", "0")])
    }
}
