import Foundation

// 视频详情与播放地址，移植自 wiliwili `api/bilibili/result/video_detail_result.h`。
// 与上游的差别：DASH 流多解析了 `codecs`、`frame_rate`、`segment_base`，DASH 转 HLS 需要它们。

/// 对应 `VideoDetailPage`：一个分 P。
struct VideoPage: Decodable, Sendable, Hashable, Identifiable {
    var cid: UInt64 = 0
    var page = 0
    var duration = 0
    var part = ""

    var id: UInt64 { cid }

    init(local item: DownloadItem, index: Int) {
        cid = item.cid
        page = item.sequence ?? index
        part = item.part.isEmpty ? item.title : item.part
    }

    enum CodingKeys: String, CodingKey { case cid, page, duration, part }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cid = c.uint64(.cid)
        page = c.int(.page)
        duration = c.int(.duration)
        part = c.string(.part)
    }
}

/// 对应 `VideoDetailStat`。
struct VideoStat: Decodable, Sendable, Hashable {
    var view = 0, danmaku = 0, favorite = 0, coin = 0, share = 0, like = 0, reply = 0

    init() {}

    enum CodingKeys: String, CodingKey { case view, danmaku, favorite, coin, share, like, reply }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        view = c.int(.view)
        danmaku = c.int(.danmaku)
        favorite = c.int(.favorite)
        coin = c.int(.coin)
        share = c.int(.share)
        like = c.int(.like)
        reply = c.int(.reply)
    }
}

/// 对应 `VideoDetailResult`：稿件详情（`/x/web-interface/view`）。
struct VideoDetail: Decodable, Sendable, Hashable {
    var bvid = ""
    var aid: UInt64 = 0
    var cid: UInt64 = 0
    var title = ""
    var desc = ""
    var pic = ""
    var pubdate = 0
    var duration = 0
    var owner = UserSimple()
    var stat = VideoStat()
    var pages: [VideoPage] = []
    var tname = ""
    init(local item: DownloadItem, series: [DownloadItem]) {
        bvid = item.bvid
        cid = item.cid
        title = item.title
        pic = item.cover
        owner.name = item.author
        pages = series.enumerated().map { VideoPage(local: $0.element, index: $0.offset + 1) }
    }

    /// 所属的合集（没有时为 nil）。
    var ugcSeason: UgcSeason?

    enum CodingKeys: String, CodingKey {
        case bvid, aid, cid, title, desc, pic, pubdate, duration, owner, stat, pages, tname, ugc_season
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bvid = c.string(.bvid)
        aid = c.uint64(.aid)
        cid = c.uint64(.cid)
        title = c.string(.title)
        desc = c.string(.desc)
        pic = c.string(.pic)
        pubdate = c.int(.pubdate)
        duration = c.int(.duration)
        owner = c.value(.owner, default: UserSimple())
        stat = c.value(.stat, default: VideoStat())
        pages = c.list(.pages)
        tname = c.string(.tname)
        if let season = try? c.decode(UgcSeason.self, forKey: .ugc_season), !season.episodes.isEmpty { ugcSeason = season }
    }
}

/// 合集（`ugc_season`）：UP 主把多个稿件编成的一个系列，分若干小节。
struct UgcSeason: Decodable, Sendable, Hashable {
    struct Episode: Decodable, Sendable, Hashable, Identifiable {
        var bvid = ""
        var title = ""
        var cover = ""
        var duration = 0
        var id: String { bvid }

        enum CodingKeys: String, CodingKey { case bvid, title, arc }
        enum ArcKeys: String, CodingKey { case pic, duration }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            bvid = c.string(.bvid)
            title = c.string(.title)
            if let arc = try? c.nestedContainer(keyedBy: ArcKeys.self, forKey: .arc) {
                cover = arc.string(.pic)
                duration = arc.int(.duration)
            }
        }
    }

    struct Section: Decodable, Sendable, Hashable {
        var title = ""
        var episodes: [Episode] = []
        enum CodingKeys: String, CodingKey { case title, episodes }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = c.string(.title)
            episodes = c.list(.episodes)
        }
    }

    var id: UInt64 = 0
    var title = ""
    var sections: [Section] = []

    /// 全部视频，按小节顺序。
    var episodes: [Episode] { sections.flatMap(\.episodes).filter { !$0.bvid.isEmpty } }

    /// 合集里排在 `bvid` 后面的那一集；`bvid` 是最后一集或不在合集里时为 nil。
    func next(after bvid: String) -> Episode? {
        let all = episodes
        guard let i = all.firstIndex(where: { $0.bvid == bvid }), i + 1 < all.count else { return nil }
        return all[i + 1]
    }

    enum CodingKeys: String, CodingKey { case id, title, sections }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.uint64(.id)
        title = c.string(.title)
        sections = c.list(.sections)
    }
}

/// UP 主名片（`view/detail` 里的 Card），对应 `UserDetailResultWrapper` 中用到的部分。
struct UserCard: Decodable, Sendable, Hashable {
    var mid: UInt64 = 0
    var name = ""
    var face = ""
    var sign = ""
    var fans = 0
    var follower = 0
    var following = false

    init() {}

    enum Outer: String, CodingKey { case card, follower, following }
    enum Inner: String, CodingKey { case mid, name, face, sign, fans }
    init(from decoder: Decoder) throws {
        let o = try decoder.container(keyedBy: Outer.self)
        follower = o.int(.follower)
        following = o.bool(.following)
        if let c = try? o.nestedContainer(keyedBy: Inner.self, forKey: .card) {
            mid = c.uint64(.mid)
            name = c.string(.name)
            face = c.string(.face)
            sign = c.string(.sign)
            fans = c.int(.fans)
        }
    }
}

/// 对应 `VideoDetailAllResult`（`/x/web-interface/view/detail`）：详情、UP 主名片、相关推荐。
struct VideoDetailAll: Decodable, Sendable {
    var view: VideoDetail
    var card = UserCard()
    var related: [VideoDetail] = []
    /// 稿件标签（`Tags[].tag_name`）。
    var tags: [String] = []

    struct Tag: Decodable { var tag_name: String? }
    enum CodingKeys: String, CodingKey { case View, Card, Related, Tags }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        view = try c.decode(VideoDetail.self, forKey: .View)
        card = c.value(.Card, default: UserCard())
        related = c.list(.Related)
        tags = (c.list(.Tags) as [Tag]).compactMap(\.tag_name).filter { !$0.isEmpty }
    }
}

/// DASH 的一路流，对应 `DashMedia`，另加 HLS 需要的字段。
struct DashStream: Decodable, Sendable, Hashable {
    /// 清晰度或音质 ID（如 80 = 1080P，30280 = 192K）；同一 ID 可能有多种编码。
    var id = 0
    var baseURL = ""
    var backupURL: [String] = []
    var bandwidth = 0
    var codecs = ""
    var width = 0
    var height = 0
    var frameRate = ""
    /// 7 = AVC，12 = HEVC，13 = AV1。
    var codecid = 0
    /// 初始化段与 SIDX 索引在文件里的字节范围（闭区间）。
    var initialization: ClosedRange<Int>?
    var indexRange: ClosedRange<Int>?

    enum CodingKeys: String, CodingKey {
        case id, base_url, baseUrl, backup_url, backupUrl, bandwidth, codecs, width, height, frame_rate, frameRate,
            codecid, segment_base, SegmentBase
    }
    enum SegmentKeys: String, CodingKey { case initialization, index_range, Initialization, indexRange }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.int(.id)
        baseURL = c.string(.base_url).isEmpty ? c.string(.baseUrl) : c.string(.base_url)
        backupURL = c.value(.backup_url, default: c.value(.backupUrl, default: [String]()))
        bandwidth = c.int(.bandwidth)
        codecs = c.string(.codecs)
        width = c.int(.width)
        height = c.int(.height)
        frameRate = c.string(.frame_rate).isEmpty ? c.string(.frameRate) : c.string(.frame_rate)
        codecid = c.int(.codecid)
        let seg = (try? c.nestedContainer(keyedBy: SegmentKeys.self, forKey: .segment_base))
            ?? (try? c.nestedContainer(keyedBy: SegmentKeys.self, forKey: .SegmentBase))
        if let seg {
            let initText = seg.string(.initialization).isEmpty ? seg.string(.Initialization) : seg.string(.initialization)
            let indexText = seg.string(.index_range).isEmpty ? seg.string(.indexRange) : seg.string(.index_range)
            initialization = Self.parseRange(initText)
            indexRange = Self.parseRange(indexText)
        }
    }

    /// "938-5261" → 938...5261
    static func parseRange(_ text: String) -> ClosedRange<Int>? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, parts[0] <= parts[1] else { return nil }
        return parts[0]...parts[1]
    }

    /// 主地址与备用地址，按顺序尝试。
    var allURLs: [String] { [baseURL] + backupURL }
}

/// 对应 `Dash`。
struct DashInfo: Decodable, Sendable {
    var duration = 0
    var video: [DashStream] = []
    var audio: [DashStream] = []
    var dolby: [DashStream] = []
    var flac: DashStream?

    enum CodingKeys: String, CodingKey { case duration, video, audio, dolby, flac }
    enum DolbyKeys: String, CodingKey { case audio }
    enum FlacKeys: String, CodingKey { case audio }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        duration = c.int(.duration)
        video = c.list(.video)
        audio = c.list(.audio)
        if let d = try? c.nestedContainer(keyedBy: DolbyKeys.self, forKey: .dolby) {
            dolby = d.list(.audio)
        }
        if let f = try? c.nestedContainer(keyedBy: FlacKeys.self, forKey: .flac) {
            flac = try? f.decodeIfPresent(DashStream.self, forKey: .audio)
        }
    }
}

/// 片头片尾，对应 `ClipInfo`。
struct ClipInfo: Decodable, Sendable, Hashable {
    var start = 0
    var end = 0
    var clipType = ""

    enum CodingKeys: String, CodingKey { case start, end, clipType }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = c.int(.start)
        end = c.int(.end)
        clipType = c.string(.clipType)
    }
}

/// 对应 `VideoUrlResult`：播放地址（`/x/player/wbi/playurl`）。
struct PlayURL: Decodable, Sendable {
    var quality = 0
    var timelength = 0
    var acceptQuality: [Int] = []
    var acceptDescription: [String] = []
    var dash: DashInfo?
    /// 只有 FLV/MP4 整段地址（老视频）时才有。
    var durl: [DurlSegment] = []
    var clipInfoList: [ClipInfo] = []
    /// 番剧 / 影视：流带版权保护（DRM）。
    var isDRM = false
    /// 番剧 / 影视：当前账号只能看试看片段。
    var isPreview = false

    struct DurlSegment: Decodable, Sendable {
        var url = ""
        var backupURL: [String] = []
        var length = 0

        enum CodingKeys: String, CodingKey { case url, backup_url, length }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            url = c.string(.url)
            backupURL = c.value(.backup_url, default: [String]())
            length = c.int(.length)
        }
    }

    enum CodingKeys: String, CodingKey {
        case quality, timelength, accept_quality, accept_description, dash, durl, clip_info_list, is_drm, is_preview
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        quality = c.int(.quality)
        timelength = c.int(.timelength)
        acceptQuality = c.value(.accept_quality, default: [Int]())
        acceptDescription = c.value(.accept_description, default: [String]())
        dash = try? c.decodeIfPresent(DashInfo.self, forKey: .dash)
        durl = c.list(.durl)
        clipInfoList = c.list(.clip_info_list)
        isDRM = c.bool(.is_drm)
        isPreview = c.int(.is_preview) != 0
    }

    /// 清晰度 ID → 名称（例如 80 → "1080P 高清"）。
    func qualityName(_ id: Int) -> String {
        if let i = acceptQuality.firstIndex(of: id), i < acceptDescription.count { return acceptDescription[i] }
        return String(id)
    }
}
