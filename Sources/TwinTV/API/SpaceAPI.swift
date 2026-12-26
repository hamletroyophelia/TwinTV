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
    var banner = ""

    init() {}

    enum Outer: String, CodingKey { case card, following, archive_count, follower, like_num, space }
    enum Card: String, CodingKey { case mid, name, face, sign, fans, attention, level_info, Official, vip }
    enum Level: String, CodingKey { case current_level }
    enum Official: String, CodingKey { case title }
    enum Vip: String, CodingKey { case vipStatus, status }
    enum SpacePhoto: String, CodingKey { case l_img, s_img }

    init(from decoder: Decoder) throws {
        let o = try decoder.container(keyedBy: Outer.self)
        following = o.bool(.following)
        archiveCount = o.int(.archive_count)
        likeCount = o.int(.like_num)
        fans = o.int(.follower)
        if let sp = try? o.nestedContainer(keyedBy: SpacePhoto.self, forKey: .space) {
            let large = sp.string(.l_img).trimmingCharacters(in: .whitespacesAndNewlines)
            let small = sp.string(.s_img).trimmingCharacters(in: .whitespacesAndNewlines)
            let raw = large.isEmpty ? small : large
            if raw.hasPrefix("//") {
                banner = "https:" + raw
            } else if raw.hasPrefix("http://") {
                banner = "https://" + raw.dropFirst("http://".count)
            } else {
                banner = raw
            }
        }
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

/// UP 主投稿，支持时间线和播放量排行两种公开响应。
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

    init(video: DynamicVideo) {
        bvid = video.bvid
        title = video.title
        cover = video.pic
        duration = video.duration
        play = video.stat.view
        danmaku = video.stat.danmaku
        ctime = video.pubdate
        author = video.owner.name
    }

    enum CodingKeys: String, CodingKey {
        case param, bvid, title, cover, duration, play, danmaku, ctime, author
        case aid, pic, video_review, length, created
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        aid = c.contains(.aid) ? String(c.uint64(.aid)) : c.string(.param)
        bvid = c.string(.bvid)
        title = c.string(.title)
        cover = c.contains(.pic) ? c.string(.pic) : c.string(.cover)
        duration = c.int(.duration)
        if duration == 0 {
            let parts = c.string(.length).split(separator: ":").compactMap { Int($0) }
            if parts.count <= 3, parts.allSatisfy({ (0...9999).contains($0) }) {
                duration = parts.reduce(0) { $0 * 60 + $1 }
            }
        }
        play = c.int(.play)
        danmaku = c.contains(.video_review) ? c.int(.video_review) : c.int(.danmaku)
        ctime = c.contains(.created) ? c.int(.created) : c.int(.ctime)
        author = c.string(.author)
    }
}

struct SpaceArchivePage: Decodable, Sendable {
    var items: [SpaceArchive] = []
    var hasNext = false
    init(items: [SpaceArchive], hasNext: Bool) {
        self.items = items
        self.hasNext = hasNext
    }
    enum CodingKeys: String, CodingKey { case item, has_next, page, list }
    enum ListKeys: String, CodingKey { case vlist }
    enum PageKeys: String, CodingKey { case pn, ps, count }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if c.contains(.list) {
            let list = try c.nestedContainer(keyedBy: ListKeys.self, forKey: .list)
            items = list.list(.vlist)
            let page = try c.nestedContainer(keyedBy: PageKeys.self, forKey: .page)
            hasNext = !items.isEmpty && Double(page.int(.pn)) * Double(page.int(.ps)) < Double(page.int(.count))
        } else {
            items = c.list(.item)
            hasNext = c.bool(.has_next)
        }
    }
}

/// UP 主的播单（统一封装 B 站「合集」seasons 与「视频列表」series）。
struct SpacePlaylist: Identifiable, Sendable, Hashable {
    enum Kind: String, Sendable, Hashable {
        case season, series
        var badgeTitle: String { self == .season ? "合集" : "视频列表" }
    }

    let kind: Kind
    let playlistID: UInt64
    let mid: UInt64
    var title: String
    var cover: String
    var total: Int
    var description: String
    var mtime: Int

    var id: String { "\(kind.rawValue)-\(playlistID)" }
}

/// `/x/polymer/web-space/seasons_series_list` 的一页结果。
struct SpacePlaylistPage: Decodable, Sendable {
    var items: [SpacePlaylist] = []
    var total = 0
    var pageNum = 1
    var pageSize = 20
    var hasNext: Bool { !items.isEmpty && pageNum * pageSize < total }

    enum Outer: String, CodingKey { case items_lists }
    enum Lists: String, CodingKey { case page, seasons_list, series_list }
    enum Page: String, CodingKey { case page_num, page_size, total }

    private struct RawEntry: Decodable {
        var meta: RawMeta?
        var archives: [RawPreviewArchive]?
    }
    private struct RawPreviewArchive: Decodable {
        var pic = ""
        enum CodingKeys: String, CodingKey { case pic }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            pic = c.string(.pic)
        }
    }
    private struct RawMeta: Decodable {
        var season_id: UInt64 = 0
        var series_id: UInt64 = 0
        var mid: UInt64 = 0
        var name = ""
        var title = ""
        var cover = ""
        var description = ""
        var total = 0
        var ptime = 0
        var mtime = 0

        enum CodingKeys: String, CodingKey {
            case season_id, series_id, mid, name, title, cover, description, total, ptime, mtime
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            season_id = c.uint64(.season_id)
            series_id = c.uint64(.series_id)
            mid = c.uint64(.mid)
            name = c.string(.name)
            title = c.string(.title)
            cover = c.string(.cover)
            description = c.string(.description)
            total = c.int(.total)
            ptime = c.int(.ptime)
            mtime = c.int(.mtime)
        }
    }

    init(from decoder: Decoder) throws {
        let o = try decoder.container(keyedBy: Outer.self)
        guard let lists = try? o.nestedContainer(keyedBy: Lists.self, forKey: .items_lists) else { return }
        if let p = try? lists.nestedContainer(keyedBy: Page.self, forKey: .page) {
            pageNum = max(1, p.int(.page_num))
            pageSize = max(1, p.int(.page_size))
            total = p.int(.total)
        }
        let seasons: [RawEntry] = lists.list(.seasons_list)
        let series: [RawEntry] = lists.list(.series_list)
        var parsed: [SpacePlaylist] = []
        for entry in seasons {
            guard let m = entry.meta, m.season_id != 0 else { continue }
            let cleanTitle: String = {
                if !m.title.isEmpty { return m.title }
                if m.name.hasPrefix("合集·") { return String(m.name.dropFirst("合集·".count)) }
                return m.name
            }()
            let cover = m.cover.isEmpty ? (entry.archives?.first?.pic ?? "") : m.cover
            parsed.append(SpacePlaylist(
                kind: .season,
                playlistID: m.season_id,
                mid: m.mid,
                title: cleanTitle,
                cover: cover,
                total: m.total,
                description: m.description,
                mtime: m.ptime > 0 ? m.ptime : m.mtime
            ))
        }
        for entry in series {
            guard let m = entry.meta, m.series_id != 0 else { continue }
            let cover = m.cover.isEmpty ? (entry.archives?.first?.pic ?? "") : m.cover
            parsed.append(SpacePlaylist(
                kind: .series,
                playlistID: m.series_id,
                mid: m.mid,
                title: m.title.isEmpty ? m.name : m.title,
                cover: cover,
                total: m.total,
                description: m.description,
                mtime: m.mtime > 0 ? m.mtime : m.ptime
            ))
        }
        items = parsed
    }
}

/// 播单内的一条投稿（兼容 `seasons_archives_list` 与 `series/archives`）。
struct SpacePlaylistArchive: Decodable, Sendable, Hashable {
    var aid: UInt64 = 0
    var bvid = ""
    var title = ""
    var pic = ""
    var duration = 0
    var pubdate = 0
    var ctime = 0
    var view = 0
    var danmaku = 0

    enum CodingKeys: String, CodingKey { case aid, bvid, title, pic, duration, pubdate, ctime, stat }
    enum StatKeys: String, CodingKey { case view, danmaku }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        aid = c.uint64(.aid)
        bvid = c.string(.bvid)
        title = c.string(.title)
        pic = c.string(.pic)
        duration = c.int(.duration)
        pubdate = c.int(.pubdate)
        ctime = c.int(.ctime)
        if let s = try? c.nestedContainer(keyedBy: StatKeys.self, forKey: .stat) {
            view = s.int(.view)
            danmaku = s.int(.danmaku)
        }
    }
}

/// 播单内视频列表分页结果（兼容 `seasons_archives_list` 的 `page_num`/`page_size` 与 `series/archives` 的 `num`/`size`）。
struct SpacePlaylistArchivePage: Decodable, Sendable {
    var items: [SpacePlaylistArchive] = []
    var total = 0
    var pageNum = 1
    var pageSize = 30
    var hasNext: Bool { !items.isEmpty && pageNum * pageSize < total }

    enum CodingKeys: String, CodingKey { case archives, page }
    enum PageKeys: String, CodingKey { case page_num, page_size, num, size, total }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = c.list(.archives)
        if let p = try? c.nestedContainer(keyedBy: PageKeys.self, forKey: .page) {
            let num = p.int(.page_num)
            pageNum = max(1, num > 0 ? num : p.int(.num))
            let size = p.int(.page_size)
            pageSize = max(1, size > 0 ? size : p.int(.size))
            total = p.int(.total)
        }
    }
}

extension BiliAPI {
    static let userCard = apiBase + "/x/web-interface/card"
    static let spaceArchiveSearch = apiBase + "/x/space/wbi/arc/search"
    static let spaceSeasonsSeriesList = apiBase + "/x/polymer/web-space/seasons_series_list"
    static let spaceSeasonArchives = apiBase + "/x/polymer/web-space/seasons_archives_list"
    static let spaceSeriesArchives = apiBase + "/x/series/archives"

    /// 投稿排序。
    enum SpaceOrder: String, CaseIterable, Sendable, Hashable {
        case pubdate, click
        var title: String { self == .pubdate ? "最新发布" : "最多播放" }
    }

    static let spaceProfileCacheTTL: TimeInterval = 90
    static let spacePlaylistCacheTTL: TimeInterval = 120

    /// 失效 UP 主空间名片与播单的只读元数据缓存。
    static func invalidateSpaceMetadataCache() async {
        await BiliHTTP.shared.invalidateCache(prefix: userCard)
        await BiliHTTP.shared.invalidateCache(prefix: spaceSeasonsSeriesList)
        await BiliHTTP.shared.invalidateCache(prefix: spaceSeasonArchives)
        await BiliHTTP.shared.invalidateCache(prefix: spaceSeriesArchives)
    }

    static func getSpaceProfile(mid: UInt64, bypassCache: Bool = false) async throws -> SpaceProfile {
        try await BiliHTTP.shared.getResult(
            userCard,
            [("mid", String(mid)), ("photo", "true")],
            cacheTTL: bypassCache ? nil : spaceProfileCacheTTL
        )
    }

    static func getSpaceArchives(mid: UInt64, order: SpaceOrder, page: Int = 1, ps: Int = 30) async throws
        -> SpaceArchivePage
    {
        if order == .pubdate {
            let entries = try await getUserVideos(mid: mid, pn: page, ps: ps)
            return SpaceArchivePage(items: entries.map(SpaceArchive.init(video:)), hasNext: entries.count == ps)
        }
        return try await BiliHTTP.shared.getResultWithWbi(
            spaceArchiveSearch, [("mid", String(mid)), ("order", order.rawValue), ("ps", String(ps)), ("pn", String(page))],
            headers: BiliHTTP.browserHeaders(referer: "https://space.bilibili.com/\(mid)"))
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

    /// UP 主的合集与视频列表（播单）。
    static func getSpacePlaylists(
        mid: UInt64,
        page: Int = 1,
        pageSize: Int = 20,
        bypassCache: Bool = false
    ) async throws -> SpacePlaylistPage {
        try await BiliHTTP.shared.getResult(
            spaceSeasonsSeriesList,
            [("mid", String(mid)), ("page_num", String(page)), ("page_size", String(pageSize))],
            cacheTTL: bypassCache ? nil : spacePlaylistCacheTTL
        )
    }

    /// 读取单个合集或视频列表内的投稿分页。
    static func getSpacePlaylistArchives(
        playlist: SpacePlaylist,
        page: Int = 1,
        pageSize: Int = 30,
        bypassCache: Bool = false
    ) async throws
        -> SpacePlaylistArchivePage
    {
        let ttl: TimeInterval? = bypassCache ? nil : spacePlaylistCacheTTL
        switch playlist.kind {
        case .season:
            return try await BiliHTTP.shared.getResult(
                spaceSeasonArchives,
                [
                    ("mid", String(playlist.mid)),
                    ("season_id", String(playlist.playlistID)),
                    ("sort_reverse", "false"),
                    ("page_num", String(page)),
                    ("page_size", String(pageSize)),
                ],
                cacheTTL: ttl
            )
        case .series:
            return try await BiliHTTP.shared.getResult(
                spaceSeriesArchives,
                [
                    ("mid", String(playlist.mid)),
                    ("series_id", String(playlist.playlistID)),
                    ("only_normal", "true"),
                    ("sort", "desc"),
                    ("pn", String(page)),
                    ("ps", String(pageSize)),
                ],
                cacheTTL: ttl
            )
        }
    }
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

    init(playlistArchive a: SpacePlaylistArchive, index: Int) {
        let ts = a.pubdate > 0 ? a.pubdate : a.ctime
        self.init(
            id: "playlist-\(index)-\(a.bvid)", cover: BiliImage.url(a.pic, BiliImage.horizontalExt), title: a.title,
            author: ts > 0 ? TwinFormat.sec2date(ts) : "",
            viewCount: TwinFormat.num2w(a.view), danmakuCount: TwinFormat.num2w(a.danmaku),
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
        return FeedPresenter(unfiltered: true) { page, _ in
            let result = try await BiliAPI.getSpaceArchives(mid: mid, order: order, page: page)
            let videos = result.items.filter { !$0.bvid.isEmpty }
            return FeedPage(
                items: videos.enumerated().map { VideoCardItem(space: $0.element, index: page * 1000 + $0.offset) },
                noMore: !result.hasNext || result.items.isEmpty)
        }
    }

    /// UP 主单个播单（合集 / 视频列表）内的投稿分页。
    static func spacePlaylist(_ playlist: SpacePlaylist) -> FeedPresenter {
        .playlist(.bilibili(playlist))
    }
}
