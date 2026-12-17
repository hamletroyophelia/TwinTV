import Foundation

// 番剧 / 影视的“索引”（分类筛选），对应 B 站网页的番剧索引页。
// 筛选项与排序项都由接口下发（/pgc/season/index/condition），不同类型各不相同，所以界面按返回的内容动态生成。

/// 索引的内容类型（接口的 season_type）。
enum PGCIndexKind: Int, CaseIterable, Hashable, Sendable {
    case bangumi = 1, guochuang = 4, movie = 2, tv = 5, documentary = 3, variety = 7

    var title: String {
        switch self {
        case .bangumi: "番剧"
        case .guochuang: "国创"
        case .movie: "电影"
        case .tv: "电视剧"
        case .documentary: "纪录片"
        case .variety: "综艺"
        }
    }

    /// 首页“追番”下的类型与“影视”下的类型。
    static let anime: [PGCIndexKind] = [.bangumi, .guochuang]
    static let cinema: [PGCIndexKind] = [.movie, .tv, .documentary, .variety]
}

/// 一组筛选项（例如“风格”）与它的可选值。
struct PGCIndexFilter: Decodable, Sendable, Hashable, Identifiable {
    struct Value: Decodable, Sendable, Hashable {
        var keyword = ""
        var name = ""
        enum CodingKeys: String, CodingKey { case keyword, name }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            keyword = c.string(.keyword)
            name = c.string(.name)
        }
    }

    /// 请求参数名（style_id、area、year……）。
    var field = ""
    var name = ""
    var values: [Value] = []
    var id: String { field }

    enum CodingKeys: String, CodingKey { case field, name, values }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        field = c.string(.field)
        name = c.string(.name)
        values = c.list(.values)
    }
}

/// 一个排序项（追番人数、最高评分……）。
struct PGCIndexOrder: Decodable, Sendable, Hashable {
    var field = ""
    var name = ""
    enum CodingKeys: String, CodingKey { case field, name }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        field = c.string(.field)
        name = c.string(.name)
    }
}

struct PGCIndexCondition: Decodable, Sendable {
    var filters: [PGCIndexFilter] = []
    var orders: [PGCIndexOrder] = []
    enum CodingKeys: String, CodingKey { case filter, order }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        filters = c.list(.filter)
        orders = c.list(.order)
    }
}

/// 索引结果里的一部作品。
struct PGCIndexItem: Decodable, Sendable, Hashable {
    var seasonID: UInt64 = 0
    var title = ""
    var subTitle = ""
    /// 竖版海报。
    var cover = ""
    /// 第一集的横版封面（网格里优先用它，和别的卡片比例一致）。
    var episodeCover = ""
    var badge = ""
    /// “全12话”“更新至第8话”。
    var indexShow = ""
    /// 当前排序对应的数据（“1770.2万追番”“9.7分”）。
    var order = ""
    var score = ""

    enum CodingKeys: String, CodingKey { case season_id, title, subTitle, cover, first_ep, badge, index_show, order, score }
    enum EpisodeKeys: String, CodingKey { case cover }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seasonID = c.uint64(.season_id)
        title = c.string(.title)
        subTitle = c.string(.subTitle)
        cover = c.string(.cover)
        badge = c.string(.badge)
        indexShow = c.string(.index_show)
        order = c.string(.order)
        score = c.string(.score)
        if let ep = try? c.nestedContainer(keyedBy: EpisodeKeys.self, forKey: .first_ep) { episodeCover = ep.string(.cover) }
    }
}

struct PGCIndexPage: Decodable, Sendable {
    var list: [PGCIndexItem] = []
    var hasNext = false
    var total = 0
    enum CodingKeys: String, CodingKey { case list, has_next, total }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        list = c.list(.list)
        hasNext = c.bool(.has_next)
        total = c.int(.total)
    }
}

extension BiliAPI {
    static let pgcIndexCondition = apiBase + "/pgc/season/index/condition"
    static let pgcIndexResult = apiBase + "/pgc/season/index/result"

    /// 某个类型可用的筛选项与排序项。
    static func getPGCIndexCondition(_ kind: PGCIndexKind) async throws -> PGCIndexCondition {
        try await BiliHTTP.shared.getResult(pgcIndexCondition, [("season_type", String(kind.rawValue)), ("type", "1")])
    }

    /// 索引结果。`selection`：筛选项参数名 → 选中的 keyword（没选的不传，接口按“全部”处理）。
    static func getPGCIndex(
        _ kind: PGCIndexKind, order: String, selection: [String: String], page: Int, pageSize: Int = 30
    ) async throws -> PGCIndexPage {
        var parameters: [(String, String)] = [
            ("season_type", String(kind.rawValue)), ("st", String(kind.rawValue)), ("type", "1"),
            ("page", String(page)), ("pagesize", String(pageSize)), ("order", order), ("sort", "0"),
        ]
        for (field, keyword) in selection.sorted(by: { $0.key < $1.key }) where keyword != "-1" && !keyword.isEmpty {
            parameters.append((field, keyword))
        }
        return try await BiliHTTP.shared.getResult(pgcIndexResult, parameters)
    }
}

extension VideoCardItem {
    init(pgcIndex p: PGCIndexItem, index: Int) {
        let cover = p.episodeCover.isEmpty ? p.cover : p.episodeCover
        self.init(
            id: "idx-\(index)-\(p.seasonID)", cover: BiliImage.url(cover, BiliImage.horizontalExt), title: p.title,
            author: [p.order, p.subTitle].filter { !$0.isEmpty }.joined(separator: " · "), viewCount: "",
            danmakuCount: "", rightBottomBadge: p.indexShow, reason: p.badge, promotionMark: nil,
            target: .season(id: p.seasonID))
    }
}

extension FeedPresenter {
    /// 按筛选条件翻页的索引列表。明确的列表，不套推荐流的内容过滤。
    static func pgcIndex(_ kind: PGCIndexKind, order: String, selection: [String: String]) -> FeedPresenter {
        FeedPresenter(unfiltered: true) { page, _ in
            let result = try await BiliAPI.getPGCIndex(kind, order: order, selection: selection, page: page)
            let items = result.list.enumerated().map { VideoCardItem(pgcIndex: $0.element, index: page * 1000 + $0.offset) }
            return FeedPage(items: items, noMore: !result.hasNext || result.list.isEmpty)
        }
    }
}
