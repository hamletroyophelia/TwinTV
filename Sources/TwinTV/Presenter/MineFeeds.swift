import Foundation

// “我的”页面各列表的 presenter，移植自 wiliwili `presenter/mine_history.cpp`、`mine_later.cpp`、
// `mine_collection.cpp`、`mine_bangumi.cpp`。都复用 `FeedPresenter` 的分页、去重与错误处理。

/// 历史记录的游标在两次请求之间保留；刷新（第 1 页）时清零。只在 FeedPresenter 串行的请求里访问。
private actor HistoryCursorBox {
    var cursor = HistoryCursor()
    func reset() { cursor = HistoryCursor() }
    func update(_ c: HistoryCursor) { cursor = c }
}

extension FeedPresenter {
    /// 历史记录：按 (max, view_at, business) 游标翻页，返回空列表即到底。
    static func history() -> FeedPresenter {
        let box = HistoryCursorBox()
        return FeedPresenter(unfiltered: true) { page, _ in
            if page == 1 { await box.reset() }
            let result = try await BiliAPI.getHistory(cursor: await box.cursor)
            await box.update(result.cursor)
            let items = result.list.enumerated().map { VideoCardItem(history: $0.element, index: page * 1000 + $0.offset) }
            return FeedPage(items: items, noMore: result.list.isEmpty)
        }
    }

    /// 稍后再看：接口一次返回全部。
    static func watchLater() -> FeedPresenter {
        FeedPresenter(unfiltered: true) { _, _ in
            let result = try await BiliAPI.getWatchLater()
            let items = result.list.enumerated().map { VideoCardItem(later: $0.element, index: $0.offset) }
            return FeedPage(items: items, noMore: true)
        }
    }

    /// 收藏夹里的视频，每页 20 条。
    static func favoriteVideos(folder: FavoriteFolder) -> FeedPresenter {
        FeedPresenter(unfiltered: true) { page, _ in
            let type = folder.type == 21 ? 2 : 1
            let result = try await BiliAPI.getFavoriteVideos(id: folder.id, index: page, type: type)
            let items = result.medias.enumerated().map { VideoCardItem(favorite: $0.element, index: page * 1000 + $0.offset) }
            return FeedPage(items: items, noMore: !result.hasMore)
        }
    }

    /// 追番（type 1）/ 追剧（type 2），每页 24 条。
    static func myBangumi(type: Int) -> FeedPresenter {
        FeedPresenter { page, _ in
            let cookieMid = UInt64(await BiliHTTP.shared.cookies.userID)
            let resolvedMid = await AccountModel.shared.user?.mid ?? cookieMid
            guard let mid = resolvedMid, mid > 0 else {
                throw BiliError(message: tr("wiliwili/home/common/no_login"), code: -101)
            }
            let result = try await BiliAPI.getMyBangumi(mid: mid, type: type, pn: page)
            let items = result.list.enumerated().map { VideoCardItem(bangumi: $0.element, index: page * 1000 + $0.offset) }
            return FeedPage(items: items, noMore: page * 24 >= result.total)
        }
    }
}

extension VideoCardItem {
    /// 历史记录卡片：右下角显示观看进度（看完显示“已看完”），作者行显示观看时间。
    init(history h: HistoryItem, index: Int) {
        let progress = h.progress < 0 ? "已看完" : "\(TwinFormat.sec2Time(h.progress))/\(TwinFormat.sec2Time(h.duration))"
        self.init(
            id: "his-\(index)-\(h.bvid)\(h.kid)", cover: BiliImage.url(h.cover, BiliImage.horizontalExt),
            title: h.title, author: "\(h.authorName)·\(TwinFormat.sec2date(h.viewAt))", viewCount: "",
            danmakuCount: "", rightBottomBadge: h.duration > 0 ? progress : h.badge, reason: h.badge,
            promotionMark: nil, target: h.business == "archive" && !h.bvid.isEmpty ? .video(bvid: h.bvid) : .none)
    }

    init(later l: WatchLaterList.Item, index: Int) {
        self.init(
            id: "later-\(index)-\(l.bvid)", cover: BiliImage.url(l.pic, BiliImage.horizontalExt), title: l.title,
            author: l.owner.name, viewCount: TwinFormat.num2w(l.stat.view), danmakuCount: TwinFormat.num2w(l.stat.danmaku),
            rightBottomBadge: TwinFormat.sec2Time(l.duration), reason: "", promotionMark: nil,
            target: .video(bvid: l.bvid))
    }

    init(favorite f: FavoriteVideoList.Item, index: Int) {
        self.init(
            id: "fav-\(index)-\(f.bvid)", cover: BiliImage.url(f.cover, BiliImage.horizontalExt), title: f.title,
            author: "\(f.upper.name)·\(TwinFormat.sec2date(f.pubtime))", viewCount: TwinFormat.num2w(f.play),
            danmakuCount: TwinFormat.num2w(f.danmaku), rightBottomBadge: TwinFormat.sec2Time(f.duration),
            reason: f.attr != 0 ? "已失效" : "", promotionMark: nil, target: f.attr != 0 ? .none : .video(bvid: f.bvid))
    }

    init(bangumi b: BangumiFollowItem, index: Int) {
        self.init(
            id: "bgm-\(index)-\(b.seasonID)", cover: BiliImage.url(b.cover, BiliImage.horizontalExt), title: b.title,
            author: b.progress.isEmpty ? "尚未观看" : b.progress, viewCount: "", danmakuCount: "",
            rightBottomBadge: b.newEp, reason: b.badge, promotionMark: nil, target: .season(id: b.seasonID))
    }
}
