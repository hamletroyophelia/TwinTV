import Foundation

// 番剧 / 影视（PGC），移植自 wiliwili `home_pgc_season_result.h` 与 `get_season_detail` / `get_season_url`。

/// 对应 `SeasonEpisodeResult`：一集。
struct SeasonEpisode: Decodable, Sendable, Hashable, Identifiable {
    var id: UInt64 = 0  // ep_id
    var aid: UInt64 = 0
    var cid: UInt64 = 0
    var bvid = ""
    var title = ""
    var longTitle = ""
    var cover = ""
    var badge = ""
    /// 秒（接口给的是毫秒）。
    var duration = 0

    init(local item: DownloadItem) {
        id = item.epID ?? 0
        cid = item.cid
        bvid = item.bvid
        title = item.part.isEmpty ? item.title : item.part
        cover = item.cover
    }

    enum CodingKeys: String, CodingKey { case id, ep_id, aid, cid, bvid, title, long_title, cover, badge, duration }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.uint64(.id) != 0 ? c.uint64(.id) : c.uint64(.ep_id)
        aid = c.uint64(.aid)
        cid = c.uint64(.cid)
        bvid = c.string(.bvid)
        title = c.string(.title)
        longTitle = c.string(.long_title)
        cover = c.string(.cover)
        badge = c.string(.badge)
        duration = c.int(.duration) / 1000
    }

    /// 例如“第3话 标题”；电影等标题不是数字时直接显示标题。
    var displayTitle: String {
        let head = Int(title) != nil ? "第\(title)话" : title
        return longTitle.isEmpty ? head : "\(head) \(longTitle)"
    }
}

/// 对应 `SeasonResultWrapper`。
struct Season: Decodable, Sendable {
    var seasonID: UInt64 = 0
    var title = ""
    var cover = ""
    var evaluate = ""
    var score = 0.0
    var episodes: [SeasonEpisode] = []
    /// 正片之外的分区（PV、花絮等）。
    var sections: [(title: String, episodes: [SeasonEpisode])] = []
    var views = 0
    var danmakus = 0
    var favorites = 0
    var typeName = ""
    var newEpDesc = ""

    enum CodingKeys: String, CodingKey {
        case season_id, season_title, title, cover, evaluate, rating, episodes, section, stat, type_name, new_ep
    }
    init(local item: DownloadItem, series: [DownloadItem]) {
        seasonID = item.seasonID ?? 0
        title = item.title
        cover = item.cover
        episodes = series.filter(\.isEpisode).map(SeasonEpisode.init(local:))
    }

    enum RatingKeys: String, CodingKey { case score }
    enum StatKeys: String, CodingKey { case views, danmakus, favorites }
    enum NewEpKeys: String, CodingKey { case desc }
    struct Section: Decodable { var title = ""; var episodes: [SeasonEpisode] = []
        enum CodingKeys: String, CodingKey { case title, episodes }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = c.string(.title)
            episodes = c.list(.episodes)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seasonID = c.uint64(.season_id)
        title = c.string(.season_title).isEmpty ? c.string(.title) : c.string(.season_title)
        cover = c.string(.cover)
        evaluate = c.string(.evaluate)
        episodes = c.list(.episodes)
        typeName = c.string(.type_name)
        if let r = try? c.nestedContainer(keyedBy: RatingKeys.self, forKey: .rating) {
            score = (try? r.decodeIfPresent(Double.self, forKey: .score)) ?? 0
        }
        if let s = try? c.nestedContainer(keyedBy: StatKeys.self, forKey: .stat) {
            views = s.int(.views)
            danmakus = s.int(.danmakus)
            favorites = s.int(.favorites)
        }
        if let n = try? c.nestedContainer(keyedBy: NewEpKeys.self, forKey: .new_ep) { newEpDesc = n.string(.desc) }
        let secs: [Section] = c.list(.section)
        sections = secs.filter { !$0.episodes.isEmpty }.map { ($0.title, $0.episodes) }
    }
}

extension BiliAPI {
    static let seasonDetail = apiBase + "/pgc/view/pc/season"
    static let seasonURL2 = apiBase + "/pgc/player/web/v2/playurl"

    /// 番剧详情，对应上游 `get_season_detail(seasonID, epID)`：有 epID 时按集查询。
    static func getSeason(seasonID: UInt64, epID: UInt64 = 0) async throws -> Season {
        try await BiliHTTP.shared.getResult(
            seasonDetail, epID == 0 ? [("season_id", String(seasonID))] : [("ep_id", String(epID))])
    }

    /// 番剧播放地址，对应上游 `get_season_url(cid, qn)`，参数与上游一致；数据在 result.video_info。
    static func getSeasonURL(cid: UInt64, qn: Int = 127) async throws -> PlayURL {
        struct Wrapper: Decodable, Sendable { var video_info: PlayURL }
        let w: Wrapper = try await BiliHTTP.shared.getResult(
            seasonURL2,
            [
                ("cid", String(cid)), ("qn", String(qn)), ("gaia_source", ""), ("from_client", "PC_APP"),
                ("is_main_page", "false"), ("need_fragment", "false"), ("isGaiaAvoided", "false"),
                ("voice_balance", "1"), ("drm_tech_type", "3"), ("fourk", "1"), ("fnval", fnval), ("fnver", "0"),
            ])
        return w.video_info
    }
}
