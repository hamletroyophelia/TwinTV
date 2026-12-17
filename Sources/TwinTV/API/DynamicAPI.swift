import Foundation

// 动态，移植自 wiliwili `source/api/dynamic_api.cpp`、`get_user_videos2` 与 `dynamic_video.h`。

/// 对应 `DynamicVideoResult`：一条视频动态（作者字段可能叫 owner 或 author）。
struct DynamicVideo: Decodable, Sendable, Hashable {
    var bvid = ""
    var pic = ""
    var title = ""
    var duration = 0
    var pubdate = 0
    var owner = UserSimple()
    var stat = VideoSimpleStat()

    enum CodingKeys: String, CodingKey { case bvid, pic, title, duration, pubdate, owner, author, stat }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bvid = c.string(.bvid)
        pic = c.string(.pic)
        title = c.string(.title)
        duration = c.int(.duration)
        pubdate = c.int(.pubdate)
        owner = (try? c.decodeIfPresent(UserSimple.self, forKey: .owner)) ?? c.value(.author, default: UserSimple())
        stat = c.value(.stat, default: VideoSimpleStat())
    }
}

/// 对应 `DynamicListResultWrapper<DynamicVideoListResult>`。
struct DynamicVideoPage: Decodable, Sendable {
    var items: [DynamicVideo] = []
    var hasMore = false
    var offset = ""

    enum CodingKeys: String, CodingKey { case items, has_more, offset }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = c.list(.items)
        hasMore = c.bool(.has_more)
        offset = c.string(.offset)
    }
}

/// 对应 `DynamicUpResult`：最近有动态的关注 UP 主。
struct DynamicUp: Decodable, Sendable, Hashable, Identifiable {
    var mid: UInt64 = 0
    var uname = ""
    var face = ""
    var hasUpdate = false

    var id: UInt64 { mid }

    enum CodingKeys: String, CodingKey { case mid, uname, face, has_update }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mid = c.uint64(.mid)
        uname = c.string(.uname)
        face = c.string(.face)
        hasUpdate = c.bool(.has_update)
    }
}

extension BiliAPI {
    static let dynamicVideo = apiBase + "/x/polymer/web-dynamic/desktop/v1/feed/video"
    static let dynamicUpListV2 = apiBase + "/x/polymer/web-dynamic/v1/uplist"
    static let userDynamicVideo = apiBase + "/x/space/arc/list"

    /// 全部关注的视频动态，对应上游 `dynamic_video(page, offset)`。
    static func getDynamicVideo(page: Int, offset: String) async throws -> DynamicVideoPage {
        try await BiliHTTP.shared.getResult(dynamicVideo, [("page", String(page)), ("offset", offset)])
    }

    /// 有更新的关注 UP 主，对应上游 `dynamic_up_list`。
    static func getDynamicUpList() async throws -> [DynamicUp] {
        struct W: Decodable, Sendable {
            var items: [DynamicUp] = []
            enum CodingKeys: String, CodingKey { case items }
            init(from decoder: Decoder) throws { items = (try decoder.container(keyedBy: CodingKeys.self)).list(.items) }
        }
        let w: W = try await BiliHTTP.shared.getResult(dynamicUpListV2)
        return w.items
    }

    /// 某个 UP 主的投稿，对应上游 `get_user_videos2(mid, pn, ps)`。
    static func getUserVideos(mid: UInt64, pn: Int, ps: Int = 30) async throws -> [DynamicVideo] {
        struct W: Decodable, Sendable {
            var archives: [DynamicVideo] = []
            enum CodingKeys: String, CodingKey { case archives }
            init(from decoder: Decoder) throws { archives = (try decoder.container(keyedBy: CodingKeys.self)).list(.archives) }
        }
        let w: W = try await BiliHTTP.shared.getResult(
            userDynamicVideo, [("mid", String(mid)), ("ps", String(ps)), ("pn", String(pn))])
        return w.archives
    }
}

private actor OffsetBox {
    var offset = ""
    func set(_ o: String) { offset = o }
}

extension VideoCardItem {
    init(dynamic d: DynamicVideo, index: Int) {
        self.init(
            id: "dyn-\(index)-\(d.bvid)", cover: BiliImage.url(d.pic, BiliImage.horizontalExt), title: d.title,
            author: d.pubdate > 0 ? "\(d.owner.name)·\(TwinFormat.sec2date(d.pubdate))" : d.owner.name,
            viewCount: TwinFormat.num2w(d.stat.view), danmakuCount: TwinFormat.num2w(d.stat.danmaku),
            rightBottomBadge: TwinFormat.sec2Time(d.duration), reason: "", promotionMark: nil,
            target: .video(bvid: d.bvid))
    }
}

extension FeedPresenter {
    /// 全部关注的视频动态：按 offset 翻页，对应上游 `DynamicVideoRequest`。
    static func dynamicAll() -> FeedPresenter {
        let box = OffsetBox()
        return FeedPresenter(unfiltered: true) { page, _ in
            if page == 1 { await box.set("") }
            let result = try await BiliAPI.getDynamicVideo(page: page, offset: await box.offset)
            await box.set(result.offset)
            return FeedPage(
                items: result.items.enumerated().map { VideoCardItem(dynamic: $0.element, index: page * 1000 + $0.offset) },
                noMore: !result.hasMore)
        }
    }

    /// 单个 UP 主的投稿。
    static func userVideos(mid: UInt64) -> FeedPresenter {
        FeedPresenter(unfiltered: true) { page, _ in
            let list = try await BiliAPI.getUserVideos(mid: mid, pn: page)
            return FeedPage(
                items: list.enumerated().map { VideoCardItem(dynamic: $0.element, index: page * 1000 + $0.offset) },
                noMore: list.isEmpty)
        }
    }
}
