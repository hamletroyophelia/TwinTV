import Foundation

// 直播，移植自 wiliwili `home_live_result.h`、`get_live_recommend` 与 `get_live_room_play_info`。

/// 对应 `LiveVideoResult`：一个直播间卡片。
/// 推荐流用 `roomid`；关注列表（GetWebList / GetUnLiveList）用 `room_id`，封面和分区字段也不一样。
struct LiveRoom: Decodable, Sendable, Hashable {
    var roomID = 0
    var uid: UInt64 = 0
    var title = ""
    var uname = ""
    var online = 0
    var cover = ""
    var areaName = ""
    var watchedText = ""
    var following = false
    /// 0 未开播，1 直播中，2 轮播。推荐流不带这个字段，按正在直播。
    var liveStatus = 1
    var face = ""

    enum CodingKeys: String, CodingKey {
        case roomid, room_id, id, uid, title, uname, online
        case cover, room_cover, user_cover, cover_from_user, system_cover, keyframe, face
        case area_name, area_name_v2, area_v2_name, area_v2_parent_name
        case watched_show, live_status
    }
    enum ShowKeys: String, CodingKey { case text_large }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        roomID = c.int(.roomid)
        if roomID == 0 { roomID = c.int(.room_id) }
        if roomID == 0 { roomID = c.int(.id) }
        uid = c.uint64(.uid)
        title = c.string(.title)
        uname = c.string(.uname)
        online = c.int(.online)
        face = c.string(.face)
        cover = c.string(.cover)
        if cover.isEmpty { cover = c.string(.room_cover) }
        if cover.isEmpty { cover = c.string(.user_cover) }
        if cover.isEmpty { cover = c.string(.cover_from_user) }
        if cover.isEmpty { cover = c.string(.system_cover) }
        if cover.isEmpty { cover = c.string(.keyframe) }
        if cover.isEmpty { cover = face }
        areaName = c.string(.area_v2_name)
        if areaName.isEmpty { areaName = c.string(.area_name_v2) }
        if areaName.isEmpty { areaName = c.string(.area_name) }
        if areaName.isEmpty { areaName = c.string(.area_v2_parent_name) }
        if let w = try? c.nestedContainer(keyedBy: ShowKeys.self, forKey: .watched_show) {
            watchedText = w.string(.text_large)
        }
        // 缺字段才当正在直播。写了 0 或 null 就是未开播，不能和“没这个键”混成一个 0。
        liveStatus = c.contains(.live_status) ? c.int(.live_status) : 1
    }
}

/// 关注列表的一页。`rooms` 与 `list` 两种字段名都见过，空的那个让位。
struct LiveFollowPage: Decodable, Sendable {
    var rooms: [LiveRoom]
    var count: Int
    var liveCount: Int
    /// 服务端返回的原始条数（用于按 `liveStatus` 过滤后仍准确判断是否还有下一页）。
    var rawCount: Int
    var totalPage: Int

    init(rooms: [LiveRoom] = [], count: Int = 0, liveCount: Int = 0, rawCount: Int? = nil, totalPage: Int = 0) {
        self.rooms = rooms
        self.count = count
        self.liveCount = liveCount
        self.rawCount = rawCount ?? rooms.count
        self.totalPage = totalPage
    }

    enum CodingKeys: String, CodingKey { case rooms, list, count, live_count, totalPage }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var rooms: [LiveRoom] = c.list(.rooms)
        if rooms.isEmpty { rooms = c.list(.list) }
        self.rooms = rooms.map { var room = $0; room.following = true; return room }
        count = c.int(.count)
        liveCount = c.int(.live_count)
        rawCount = self.rooms.count
        totalPage = c.int(.totalPage)
    }
}

/// 关注页先翻完正在直播，再翻未开播。短页（不足 `pageSize`）就换到下一侧。
struct FollowedLiveLists: Sendable {
    static let pageSize = 20

    var live: [LiveRoom] = []
    var offline: [LiveRoom] = []
    var phase: Phase = .live(page: 1)
    var liveTotal = 0
    var offlineTotal = 0

    enum Phase: Equatable, Sendable {
        case live(page: Int)
        case offline(page: Int)
        case done
    }

    mutating func reset() { self = FollowedLiveLists() }

    /// 并入一页。正在直播的第一页换掉旧列表，避免刷新时两套房间叠在一起。
    mutating func take(_ page: LiveFollowPage) {
        switch phase {
        case .done:
            return
        case .live(let n):
            if n == 1 {
                live = []
                offline = []
                liveTotal = 0
                offlineTotal = 0
            }
            appendUnique(page.rooms, liveSide: true)
            if page.liveCount > 0 {
                liveTotal = page.liveCount
            } else if page.count > 0 {
                liveTotal = page.count
            }
            phase = page.rooms.count < Self.pageSize ? .offline(page: 1) : .live(page: n + 1)
        case .offline(let n):
            appendUnique(page.rooms, liveSide: false)
            if page.count > 0 { offlineTotal = page.count }
            let hasMore = page.totalPage > 0 ? n < page.totalPage : page.rawCount >= Self.pageSize
            phase = hasMore ? .offline(page: n + 1) : .done
        }
    }

    private mutating func appendUnique(_ rooms: [LiveRoom], liveSide: Bool) {
        var seen = Set((liveSide ? live : offline).map(\.roomID))
        for var room in rooms where room.roomID > 0 && seen.insert(room.roomID).inserted {
            room.following = true
            if liveSide { live.append(room) } else { offline.append(room) }
        }
    }
}

/// 对应 `LiveResultWrapper`：按 card_type 取出“我关注的主播”与推荐卡片。
struct LiveFeed: Decodable, Sendable {
    var rooms: [LiveRoom] = []
    var following: [LiveRoom] = []
    var hasMore = false

    enum CodingKeys: String, CodingKey { case card_list, has_more, room_list, recommend_room_list }
    struct RoomGroup: Decodable { let list: [LiveRoom]? }
    struct Card: Decodable {
        var rooms: [LiveRoom] = []
        var isFollowing = false
        enum CodingKeys: String, CodingKey { case card_type, card_data }
        enum DataKeys: String, CodingKey { case second_card_v1, small_card_v1, my_idol_v1 }
        enum ListKeys: String, CodingKey { case list }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let type = c.string(.card_type)
            guard let d = try? c.nestedContainer(keyedBy: DataKeys.self, forKey: .card_data) else { return }
            switch type {
            case "second_card_v1": if let r = try? d.decode(LiveRoom.self, forKey: .second_card_v1) { rooms = [r] }
            case "small_card_v1": if let r = try? d.decode(LiveRoom.self, forKey: .small_card_v1) { rooms = [r] }
            case "my_idol_v1":
                if let l = try? d.nestedContainer(keyedBy: ListKeys.self, forKey: .my_idol_v1) {
                    rooms = l.list(.list)
                    isFollowing = true
                }
            default: break
            }
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if c.contains(.room_list) || c.contains(.recommend_room_list) {
            let sections: [RoomGroup] = c.list(.room_list)
            let recommended: [LiveRoom] = c.list(.recommend_room_list)
            var seen: Set<Int> = []
            rooms = (recommended + sections.flatMap { $0.list ?? [] })
                .filter { $0.roomID > 0 && $0.liveStatus > 0 && seen.insert($0.roomID).inserted }
            return
        }
        let cards: [Card] = c.list(.card_list)
        for card in cards {
            if card.isFollowing {
                following += card.rooms.map { var r = $0; r.following = true; return r }
            } else {
                rooms += card.rooms
            }
        }
        hasMore = c.bool(.has_more)
    }
}

/// 直播流地址，对应 `LiveRoomPlayInfo.playurl_info.playurl.stream`。
struct LivePlayInfo: Decodable, Sendable {
    struct Stream: Decodable, Sendable {
        var protocolName = ""
        var formats: [Format] = []
        enum CodingKeys: String, CodingKey { case protocol_name, format }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            protocolName = c.string(.protocol_name)
            formats = c.list(.format)
        }
    }
    struct Format: Decodable, Sendable {
        var name = ""
        var codecs: [Codec] = []
        enum CodingKeys: String, CodingKey { case format_name, codec }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = c.string(.format_name)
            codecs = c.list(.codec)
        }
    }
    struct Codec: Decodable, Sendable {
        var name = ""
        var currentQn = 0
        var acceptQn: [Int] = []
        var baseURL = ""
        var hosts: [(host: String, extra: String)] = []
        enum CodingKeys: String, CodingKey { case codec_name, current_qn, accept_qn, base_url, url_info }
        struct URLInfo: Decodable { var host: String; var extra: String }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = c.string(.codec_name)
            currentQn = c.int(.current_qn)
            acceptQn = c.value(.accept_qn, default: [Int]())
            baseURL = c.string(.base_url)
            let infos: [URLInfo] = c.list(.url_info)
            hosts = infos.map { ($0.host, $0.extra) }
        }
        /// 只保留官方节点（去掉 PCDN），见 `CDNPolicy`。
        var urls: [URL] { CDNPolicy.liveURLs(hosts.compactMap { URL(string: $0.host + baseURL + $0.extra) }) }
    }

    var liveStatus = 0
    var streams: [Stream] = []
    var qnNames: [Int: String] = [:]

    enum CodingKeys: String, CodingKey { case live_status, playurl_info }
    enum InfoKeys: String, CodingKey { case playurl }
    enum PlayKeys: String, CodingKey { case stream, g_qn_desc }
    struct QnDesc: Decodable { var qn: Int; var desc: String }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        liveStatus = c.int(.live_status)
        if let info = try? c.nestedContainer(keyedBy: InfoKeys.self, forKey: .playurl_info),
            let play = try? info.nestedContainer(keyedBy: PlayKeys.self, forKey: .playurl)
        {
            streams = play.list(.stream)
            let descs: [QnDesc] = play.list(.g_qn_desc)
            for d in descs { qnNames[d.qn] = d.desc }
        }
    }

    /// 选 AVPlayer 能直接播放的流：HLS 优先 fMP4，其次 TS；编码优先 HEVC（硬解、码率低），其次 AVC。FLV 不选。
    /// 全部可用的 HLS 流，按兼容性排序：fMP4 优先于 TS，AVC 优先于 HEVC（AV1 直播 AVPlayer 不一定支持，放最后）。
    func hlsCandidates() -> [Codec] {
        let hls = streams.filter { $0.protocolName == "http_hls" }.flatMap(\.formats)
        var out: [Codec] = []
        for format in ["fmp4", "ts"] {
            let codecs = hls.filter { $0.name == format }.flatMap(\.codecs).filter { !$0.urls.isEmpty }
            for name in ["avc", "hevc"] { out += codecs.filter { $0.name == name } }
        }
        return out
    }

    func bestHLS() -> Codec? {
        let hls = streams.filter { $0.protocolName == "http_hls" }.flatMap(\.formats)
        for format in ["fmp4", "ts"] {
            let codecs = hls.filter { $0.name == format }.flatMap(\.codecs)
            // 只选去掉 PCDN 后仍有官方线路的流。
            let usable = codecs.filter { !$0.urls.isEmpty }
            if let c = usable.first(where: { $0.name == "hevc" }) ?? usable.first(where: { $0.name == "avc" }) { return c }
        }
        return nil
    }
}

extension BiliAPI {
    static let liveBase = "https://api.live.bilibili.com"
    static let liveFeed = liveBase + "/xlive/web-interface/v1/index/getList"
    static let roomPlayInfo = liveBase + "/xlive/web-room/v2/index/getRoomPlayInfo"
    /// 我关注的、正在直播（含轮播）。Cookie，未登录为 -101。
    static let followedLiveList = liveBase + "/xlive/web-ucenter/v1/xfetter/GetWebList"
    /// 我关注的全部主播（含未开播，`live_status == 0`）。原 `GetUnLiveList` 已 404 下线。
    static let followedOfflineList = liveBase + "/xlive/web-ucenter/user/following"

    /// Web 首页一次返回推荐和分区列表，不能把页码当作翻页游标反复加载。
    static func getLiveRecommend() async throws -> LiveFeed {
        var feed: LiveFeed = try await BiliHTTP.shared.getResult(
            liveFeed, [("platform", "web")], headers: BiliHTTP.browserHeaders(referer: "https://live.bilibili.com/"))
        if await BiliHTTP.shared.cookies.hasLoginInfo,
           let followed = try? await getFollowedLive(page: 1) {
            feed.following = followed.rooms
            let ids = Set(followed.rooms.map(\.roomID))
            feed.rooms.removeAll { ids.contains($0.roomID) }
        }
        return feed
    }

    /// 关注列表里正在直播的一页。顺序保持接口原样。
    static func getFollowedLive(page: Int, pageSize: Int = FollowedLiveLists.pageSize) async throws -> LiveFollowPage {
        try await BiliHTTP.shared.getResult(
            followedLiveList, [("page", String(page)), ("page_size", String(pageSize)), ("hit_ab", "true")])
    }

    /// 关注列表里暂未开播的一页（通过 `/xlive/web-ucenter/user/following` 过滤 `liveStatus == 0`）。
    static func getFollowedOffline(page: Int, pageSize: Int = FollowedLiveLists.pageSize) async throws -> LiveFollowPage {
        var result: LiveFollowPage = try await BiliHTTP.shared.getResult(
            followedOfflineList,
            [("page", String(page)), ("page_size", String(pageSize)), ("ignoreRecord", "1"), ("hit_ab", "true")])
        result.rooms = result.rooms.filter { $0.liveStatus == 0 }
        result.count = max(0, result.count - result.liveCount)
        return result
    }

    /// 直播间播放信息，对应上游 `get_live_room_play_info`。
    static func getRoomPlayInfo(roomID: Int, qn: Int = 10000) async throws -> LivePlayInfo {
        try await BiliHTTP.shared.getResult(
            roomPlayInfo,
            [("room_id", String(roomID)), ("no_playurl", "0"), ("mask", "1"), ("qn", String(qn)),
             ("platform", "web"), ("protocol", "0,1"), ("format", "0,1,2"), ("codec", "0,1,2"), ("dolby", "5"),
             ("panorama", "1")])
    }
}

extension VideoCardItem {
    init(live r: LiveRoom, index: Int) {
        self.init(
            id: "live-\(index)-\(r.roomID)", cover: BiliImage.url(r.cover, BiliImage.horizontalExt), title: r.title,
            author: r.uname, viewCount: r.watchedText.isEmpty ? TwinFormat.num2w(r.online) : r.watchedText,
            danmakuCount: "", rightBottomBadge: r.areaName, reason: r.following ? "已关注" : "", promotionMark: nil,
            target: .live(roomID: r.roomID))
    }

    /// 关注页的一张卡片。同一房间翻页时 id 不变；状态写在推荐理由上。
    init(followed r: LiveRoom) {
        let reason: String
        switch r.liveStatus {
        case 1: reason = "直播中"
        case 2: reason = "轮播"
        default: reason = "未开播"
        }
        let viewers: String
        if !r.watchedText.isEmpty {
            viewers = r.watchedText
        } else if r.online > 0 {
            viewers = TwinFormat.num2w(r.online)
        } else {
            viewers = ""
        }
        self.init(
            id: "follow-\(r.roomID)", cover: BiliImage.url(r.cover, BiliImage.horizontalExt),
            title: r.title.isEmpty ? r.uname : r.title, author: r.uname, viewCount: viewers, danmakuCount: "",
            rightBottomBadge: r.areaName, reason: reason, promotionMark: nil, target: .live(roomID: r.roomID))
        authorName = r.uname
    }
}

extension BiliAPI {
    /// 直播一级分区（与网页端 / 客户端的分区入口一致）。
    enum LiveArea: Int, CaseIterable, Hashable, Sendable {
        case recommend = 0, online = 2, mobile = 3, single = 6, entertainment = 1, radio = 5, virtual = 9,
            life = 10, knowledge = 11, match = 13, chat = 14

        var title: String {
            switch self {
            case .recommend: "推荐"
            case .online: "网游"
            case .mobile: "手游"
            case .single: "单机"
            case .entertainment: "娱乐"
            case .radio: "电台"
            case .virtual: "虚拟主播"
            case .life: "生活"
            case .knowledge: "知识"
            case .match: "赛事"
            case .chat: "聊天室"
            }
        }
    }

    /// 直播间排序。
    enum LiveSort: String, CaseIterable, Hashable, Sendable {
        case online, liveTime = "live_time"
        var title: String { self == .online ? "人气最高" : "最新开播" }
    }

    static let liveAreaRooms = liveBase + "/room/v3/area/getRoomList"

    /// 某个一级分区的直播间。
    static func getAreaRooms(area: LiveArea, sort: LiveSort, page: Int) async throws -> [LiveRoom] {
        try await getAreaRooms(parentAreaID: area.rawValue, areaID: 0, sort: sort, page: page)
    }

    /// 指定一级 / 二级分区的直播间（二级分区如“英雄联盟”“魔兽世界”，即同一个游戏）。
    static func getAreaRooms(parentAreaID: Int, areaID: Int, sort: LiveSort, page: Int) async throws -> [LiveRoom] {
        struct W: Decodable, Sendable {
            var list: [LiveRoom] = []
            enum CodingKeys: String, CodingKey { case list }
            init(from decoder: Decoder) throws { list = (try decoder.container(keyedBy: CodingKeys.self)).list(.list) }
        }
        let w: W = try await BiliHTTP.shared.getResult(
            liveAreaRooms,
            [("parent_area_id", String(parentAreaID)), ("area_id", String(areaID)), ("sort_type", sort.rawValue),
             ("page", String(page)), ("page_size", "30"), ("platform", "web")])
        return w.list
    }
}

extension FeedPresenter {
    /// 分区直播间（推荐分区走首页推荐）。
    static func live(area: BiliAPI.LiveArea, sort: BiliAPI.LiveSort) -> FeedPresenter {
        guard area != .recommend else { return liveHome() }
        return FeedPresenter { page, _ in
            let rooms = try await BiliAPI.getAreaRooms(area: area, sort: sort, page: page)
            return FeedPage(
                items: rooms.enumerated().map { VideoCardItem(live: $0.element, index: page * 1000 + $0.offset) },
                noMore: rooms.isEmpty)
        }
    }

    /// 首页直播推荐：第一页仍把接口里的“我关注的”小卡片排在前面。
    /// 完整关注列表在直播页的「关注」，不从这里截。
    static func liveHome() -> FeedPresenter {
        FeedPresenter { page, _ in
            let feed = try await BiliAPI.getLiveRecommend()
            let rooms = feed.following + feed.rooms
            return FeedPage(
                items: rooms.enumerated().map { VideoCardItem(live: $0.element, index: page * 1000 + $0.offset) },
                noMore: !feed.hasMore || rooms.isEmpty)
        }
    }
}

/// 直播间资料（`/room/v1/Room/get_info`）：简介、分区、人气、关注数、开播时间、标签。
struct LiveRoomInfo: Decodable, Sendable {
    var uid: UInt64 = 0
    var title = ""
    var description = ""
    var areaName = ""
    var parentAreaName = ""
    var online = 0
    var attention = 0
    var liveTime = ""
    var tags: [String] = []
    var areaID = 0
    var parentAreaID = 0

    enum CodingKeys: String, CodingKey {
        case uid, title, description, area_name, parent_area_name, online, attention, live_time, tags, area_id, parent_area_id
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uid = c.uint64(.uid)
        title = c.string(.title)
        // 简介是 HTML 片段，去掉标签。
        description = c.string(.description)
            .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        areaName = c.string(.area_name)
        parentAreaName = c.string(.parent_area_name)
        online = c.int(.online)
        attention = c.int(.attention)
        liveTime = c.string(.live_time)
        areaID = c.int(.area_id)
        parentAreaID = c.int(.parent_area_id)
        tags = c.string(.tags).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

extension BiliAPI {
    static func getLiveRoomInfo(roomID: Int) async throws -> LiveRoomInfo {
        try await BiliHTTP.shared.getResult(liveBase + "/room/v1/Room/get_info", [("room_id", String(roomID))])
    }
}
