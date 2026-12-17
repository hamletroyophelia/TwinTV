import Foundation

/// B 站接口，移植自 wiliwili `BilibiliClient`（`api/bilibili.h`、`api/bilibili/api.h` 与 `source/api/*.cpp`）。
///
/// 上游是“参数 + 成功回调 + 失败回调”，这里改成 async throws；参数、默认值与注释保持一致。
enum BiliAPI {
    static let apiBase = "https://api.bilibili.com"

    static let nav = apiBase + "/x/web-interface/nav"
    static let recommend = apiBase + "/x/web-interface/wbi/index/top/feed/rcmd"
    static let hotsAll = apiBase + "/x/web-interface/popular"
    static let detail = apiBase + "/x/web-interface/view"
    static let detailAll = apiBase + "/x/web-interface/view/detail"
    static let playUrl2 = apiBase + "/x/player/wbi/playurl"

    /// 请求的 DASH 能力位，对应上游 `BilibiliClient::FNVAL`（4048 = DASH + HDR + 4K + 杜比 + 8K + AV1）。
    static let fnval = "4048"

    enum FeedVersion: String, Sendable {
        /// 首页
        case v1 = "V1"
        /// 精选
        case clientSelected = "CLIENT_SELECTED"
    }

    /// 主页 推荐。
    /// - Parameters:
    ///   - index: 页号，从 1 开始（手动刷新后重新计数）
    ///   - num: 每页数量（手动刷新 30，自动加载 15，初始加载 10，精选 10）
    ///   - freshType: 刷新类型（手动刷新 3，自动加载 4，初始加载 0）
    ///   - xNum: 一行几个视频（固定为 3，只在首页存在）
    ///   - yNum: 一列几个视频（默认 4，只在首页存在）
    static func getRecommend(
        index: Int = 1, num: Int = 24, freshType: Int = 4, feedVersion: FeedVersion = .v1,
        xNum: Int = 3, yNum: Int = 4
    ) async throws -> RecommendVideoList {
        var parameters: [(String, String)] = [
            ("fresh_idx", String(index)),
            ("ps", String(num)),
            ("feed_version", feedVersion.rawValue),
            ("fresh_type", String(freshType)),
            ("plat", "1"),
        ]
        if feedVersion == .v1 {
            parameters += [("x_num", String(xNum)), ("y_num", String(yNum))]
        }
        var result: RecommendVideoList = try await BiliHTTP.shared.getResultWithWbi(recommend, parameters)
        result.requestIndex = index
        return result
    }

    /// 主页 热门 热门综合。返回列表与是否已没有更多。
    static func getHotsAll(index: Int = 1, num: Int = 40) async throws -> HotsAllVideoList {
        try await BiliHTTP.shared.getResultWithWbi(
            hotsAll,
            [("pn", String(index)), ("ps", String(num)), ("web_location", "bilibili-electron")])
    }

    /// 视频详情，对应上游 `get_video_detail(bvid)`。
    static func getVideoDetail(bvid: String) async throws -> VideoDetail {
        try await BiliHTTP.shared.getResult(detail, [("bvid", bvid)])
    }

    /// 视频详情 + UP 主名片 + 相关推荐，对应上游 `get_video_detail_all`。
    static func getVideoDetailAll(bvid: String) async throws -> VideoDetailAll {
        try await BiliHTTP.shared.getResult(detailAll, [("bvid", bvid)])
    }

    /// 播放地址，对应上游 `get_video_url(bvid, cid, qn)`，附带 `try_look=1` 以与网页端保持一致的最高清晰度策略。
    static func getVideoURL(bvid: String, cid: UInt64, qn: Int = 127) async throws -> PlayURL {
        try await BiliHTTP.shared.getResultWithWbi(
            playUrl2,
            [
                ("bvid", bvid), ("cid", String(cid)), ("gaia_source", "view-card"), ("from_client", "BROWSER"),
                ("is_main_page", "false"), ("need_fragment", "false"), ("isGaiaAvoided", "true"),
                ("voice_balance", "1"), ("web_location", "1315873"), ("qn", String(qn)), ("fourk", "1"),
                ("fnval", fnval), ("fnver", "0"), ("try_look", "1"),
            ])
    }
}
