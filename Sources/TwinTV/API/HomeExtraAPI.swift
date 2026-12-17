import Foundation

// 首页其余栏目：热门的“每周必看 / 入站必刷 / 排行榜”，以及“追番 / 影视”。
// 移植自 wiliwili `source/api/home_api.cpp` 与 `home_hots_*_result.h`、`home_pgc_result.h`。

/// 每周必看的一期，对应 `HotsWeeklyResult`。
struct WeeklyIssue: Decodable, Sendable, Hashable, Identifiable {
    var number = 0
    var subject = ""
    var name = ""

    var id: Int { number }

    enum CodingKeys: String, CodingKey { case number, subject, name }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        number = c.int(.number)
        subject = c.string(.subject)
        name = c.string(.name)
    }
}

/// `{ list: [...] }` 外层，内部元素与综合热门的视频结构相同。
struct VideoListWrapper: Decodable, Sendable {
    var list: [HotsAllVideo] = []
    enum CodingKeys: String, CodingKey { case list }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        list = c.list(.list)
    }
}

/// PGC 首页的一张卡片，对应 `PGCItemResult`。
struct PGCItem: Decodable, Sendable, Hashable {
    var seasonID: UInt64 = 0
    var title = ""
    var desc = ""
    var cover = ""
    var badge = ""
    var bottomRightBadge = ""

    enum CodingKeys: String, CodingKey { case season_id, title, desc, cover, badge, bottom_right_badge }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seasonID = c.uint64(.season_id)
        title = c.string(.title)
        desc = c.string(.desc)
        cover = c.string(.cover)
        badge = c.string(.badge)
        bottomRightBadge = c.string(.bottom_right_badge)
    }
}

/// 对应 `PGCModuleResult` 与 `PGCResultWrapper`。
struct PGCPage: Decodable, Sendable {
    struct Module: Decodable, Sendable {
        var title = ""
        var items: [PGCItem] = []
        enum CodingKeys: String, CodingKey { case title, items }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = c.string(.title)
            items = c.list(.items)
        }
    }

    var hasNext = false
    var nextCursor = ""
    var modules: [Module] = []

    enum CodingKeys: String, CodingKey { case has_next, next_cursor, modules }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hasNext = c.bool(.has_next)
        nextCursor = c.string(.next_cursor)
        modules = c.list(.modules)
    }
}

extension BiliAPI {
    static let hotsWeeklyList = apiBase + "/x/web-interface/popular/series/list"
    static let hotsWeekly = apiBase + "/x/web-interface/popular/series/one"
    static let hotsHistory = apiBase + "/x/web-interface/popular/precious"
    static let hotsRank = apiBase + "/x/web-interface/ranking/v2"
    static let bangumiTab = apiBase + "/pgc/page/pc/bangumi/tab"
    static let cinemaTab = apiBase + "/pgc/page/pc/cinema/tab"

    static func getHotsWeeklyList() async throws -> [WeeklyIssue] {
        struct W: Decodable, Sendable { var list: [WeeklyIssue] }
        let w: W = try await BiliHTTP.shared.getResult(hotsWeeklyList, [("web_location", "bilibili-electron")])
        return w.list
    }

    static func getHotsWeekly(number: Int) async throws -> [HotsAllVideo] {
        let w: VideoListWrapper = try await BiliHTTP.shared.getResultWithWbi(
            hotsWeekly, [("number", String(number)), ("web_location", "bilibili-electron")])
        return w.list
    }

    static func getHotsHistory() async throws -> [HotsAllVideo] {
        let w: VideoListWrapper = try await BiliHTTP.shared.getResultWithWbi(
            hotsHistory, [("web_location", "bilibili-electron")])
        return w.list
    }

    /// 排行榜，对应上游 `get_hots_rank(rid, type)`；rid 0 为全站。
    static func getHotsRank(rid: Int, type: String = "all") async throws -> [HotsAllVideo] {
        let w: VideoListWrapper = try await BiliHTTP.shared.getResultWithWbi(
            hotsRank, [("rid", String(rid)), ("type", type), ("web_location", "bilibili-electron")])
        return w.list
    }

    /// 首页 追番 / 影视，对应上游 `get_bangumi` / `get_cinema`；按 cursor 翻页。
    static func getPGCHome(cinema: Bool, refresh: Bool, cursor: String) async throws -> PGCPage {
        try await BiliHTTP.shared.getResult(
            cinema ? cinemaTab : bangumiTab, [("is_refresh", refresh ? "1" : "0"), ("cursor", cursor)])
    }
}

/// 排行榜分区（与 B 站网页排行榜一致）。
enum RankZone: Int, CaseIterable, Hashable {
    case all = 0, anime = 1, music = 3, dance = 129, game = 4, knowledge = 36, tech = 188, sports = 234,
        car = 223, life = 160, food = 211, animal = 217, kichiku = 119, fashion = 155, ent = 5, cinephile = 181

    var title: String {
        switch self {
        case .all: "全站"
        case .anime: "动画"
        case .music: "音乐"
        case .dance: "舞蹈"
        case .game: "游戏"
        case .knowledge: "知识"
        case .tech: "科技"
        case .sports: "运动"
        case .car: "汽车"
        case .life: "生活"
        case .food: "美食"
        case .animal: "动物圈"
        case .kichiku: "鬼畜"
        case .fashion: "时尚"
        case .ent: "娱乐"
        case .cinephile: "影视"
        }
    }
}

private actor CursorBox {
    var cursor = ""
    func set(_ c: String) { cursor = c }
}

extension FeedPresenter {
    /// 一次返回全部的列表（排行榜、入站必刷、每周必看的一期）。
    static func oneShot(_ fetch: @escaping @Sendable () async throws -> [HotsAllVideo]) -> FeedPresenter {
        FeedPresenter { _, _ in
            let list = try await fetch()
            return FeedPage(items: list.enumerated().map { VideoCardItem(hots: $0.element, index: $0.offset) }, noMore: true)
        }
    }

    /// 首页 追番 / 影视：各模块的卡片按顺序铺进网格。
    static func pgcHome(cinema: Bool) -> FeedPresenter {
        let box = CursorBox()
        return FeedPresenter { page, _ in
            if page == 1 { await box.set("") }
            let result = try await BiliAPI.getPGCHome(cinema: cinema, refresh: page == 1, cursor: await box.cursor)
            await box.set(result.nextCursor)
            var items: [VideoCardItem] = []
            for (m, module) in result.modules.enumerated() {
                for (i, item) in module.items.enumerated() where item.seasonID != 0 {
                    items.append(VideoCardItem(pgc: item, module: module.title, index: page * 10000 + m * 100 + i))
                }
            }
            return FeedPage(items: items, noMore: !result.hasNext)
        }
    }
}

extension VideoCardItem {
    init(pgc p: PGCItem, module: String, index: Int) {
        self.init(
            id: "pgc-\(index)-\(p.seasonID)", cover: BiliImage.url(p.cover, BiliImage.horizontalExt), title: p.title,
            author: p.desc.isEmpty ? module : p.desc, viewCount: "", danmakuCount: "", rightBottomBadge: p.bottomRightBadge,
            reason: p.badge, promotionMark: nil, target: .season(id: p.seasonID))
    }
}
