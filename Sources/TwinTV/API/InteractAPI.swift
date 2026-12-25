import Foundation

// 点赞、投币、收藏、关注与观看进度上报，移植自 wiliwili `source/api/video_detail_api.cpp`
// 的 be_agree、add_coin、add_resource、follow_up、report_history 与 get_video_relation。都需要登录（csrf）。

/// 对应 `VideoRelation`：当前账号与稿件的关系。
struct VideoRelation: Decodable, Sendable {
    var attention = false
    var favorite = false
    var like = false
    var coin = 0

    init() {}

    enum CodingKeys: String, CodingKey { case attention, favorite, like, coin }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        attention = c.bool(.attention)
        favorite = c.bool(.favorite)
        like = c.bool(.like)
        coin = c.int(.coin)
    }
}

/// 收藏夹及当前稿件是否在其中（`fav_state`）。
struct FolderWithState: Decodable, Sendable, Identifiable, Hashable {
    var id: UInt64 = 0
    var title = ""
    var mediaCount = 0
    var favState = false

    enum CodingKeys: String, CodingKey { case id, title, media_count, fav_state }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.uint64(.id)
        title = c.string(.title)
        mediaCount = c.int(.media_count)
        favState = c.bool(.fav_state)
    }
}

extension BiliAPI {
    static let likeWeb = apiBase + "/x/web-interface/archive/like"
    static let coinWeb = apiBase + "/x/web-interface/coin/add"
    static let collectionVideoListSave = apiBase + "/x/v3/fav/resource/deal"
    static let collectionListAll = apiBase + "/x/v3/fav/folder/created/list-all"
    static let follow = apiBase + "/x/relation/modify"
    static let progressReport = apiBase + "/x/v2/history/report"
    static let videoRelation = apiBase + "/x/web-interface/archive/relation"

    private static func csrf() async throws -> String {
        let csrf = await BiliHTTP.shared.cookies.csrf
        guard !csrf.isEmpty else { throw BiliError(message: tr("wiliwili/home/common/no_login"), code: -101) }
        return csrf
    }

    static func getVideoRelation(bvid: String) async throws -> VideoRelation {
        try await BiliHTTP.shared.getResult(videoRelation, [("bvid", bvid)])
    }

    /// 点赞 / 取消点赞，对应上游 `be_agree`。
    static func like(aid: UInt64, _ isLike: Bool) async throws {
        try await BiliHTTP.shared.postForm(
            likeWeb, [("aid", String(aid)), ("like", isLike ? "1" : "2"), ("csrf", try await csrf())])
    }

    /// 投币，对应上游 `add_coin`：multiply 为 1 或 2，可同时点赞。
    static func coin(aid: UInt64, count: Int, alsoLike: Bool) async throws {
        try await BiliHTTP.shared.postForm(
            coinWeb,
            [("aid", String(aid)), ("select_like", alsoLike ? "1" : "0"), ("multiply", String(count)),
             ("csrf", try await csrf())])
    }

    /// 收藏夹列表（带当前稿件是否已收藏）。
    static func getFoldersWithState(aid: UInt64) async throws -> [FolderWithState] {
        struct W: Decodable, Sendable {
            var list: [FolderWithState] = []
            enum CodingKeys: String, CodingKey { case list }
            init(from decoder: Decoder) throws { list = (try decoder.container(keyedBy: CodingKeys.self)).list(.list) }
        }
        let mid = await BiliHTTP.shared.cookies.userID
        guard !mid.isEmpty, mid != "0" else { throw BiliError(message: tr("wiliwili/home/common/no_login"), code: -101) }
        let w: W = try await BiliHTTP.shared.getResult(
            collectionListAll, [("up_mid", mid), ("type", "2"), ("rid", String(aid))])
        return w.list
    }

    /// 修改收藏，对应上游 `add_resource(rid, type=2, add_ids, del_ids)`。
    static func setFavorites(aid: UInt64, add: [UInt64], remove: [UInt64]) async throws {
        try await BiliHTTP.shared.postForm(
            collectionVideoListSave,
            [("rid", String(aid)), ("type", "2"), ("add_media_ids", add.map(String.init).joined(separator: ",")),
             ("del_media_ids", remove.map(String.init).joined(separator: ",")), ("csrf", try await csrf())])
    }

    /// 关注 / 取消关注，对应上游 `follow_up`。
    static func follow(mid: UInt64, _ follow: Bool) async throws {
        try await BiliHTTP.shared.postForm(
            Self.follow, [("fid", String(mid)), ("act", follow ? "1" : "2"), ("csrf", try await csrf())])
    }

    /// 上报观看进度，对应上游 `report_history`。type 3 为视频，4 为番剧（带 sid、epid）。
    /// 上游 dt 填 9（显示为智能音箱）；这里是 Mac，填 2（电脑）。
    static func reportProgress(
        aid: UInt64, cid: UInt64, progress: Int, duration: Int, type: Int, sid: UInt64 = 0, epid: UInt64 = 0
    ) async throws {
        let cookies = BiliHTTP.shared.cookies
        let mid = await cookies.userID
        var form: [(String, String)] = [
            ("mid", mid), ("csrf", try await csrf()), ("aid", String(aid)), ("cid", String(cid)),
            ("progress", String(progress)), ("duration", String(duration)), ("type", String(type)), ("dt", "2"),
        ]
        if type == 4 {
            if sid != 0 { form.append(("sid", String(sid))) }
            if epid != 0 { form.append(("epid", String(epid))) }
        }
        try await BiliHTTP.shared.postForm(progressReport, form)
    }
}
