import Foundation
import Observation

/// 播放页的数据，对应 wiliwili `VideoDetail` presenter（`presenter/video_detail.cpp`）中稿件相关的部分：
/// 取详情与相关推荐、切换分 P、起播。播放控制交给 `PlayerModel`。
@MainActor
@Observable
final class VideoDetailModel {
    let bvid: String
    let player: PlayerModel

    private(set) var detail: VideoDetail?
    private(set) var card = UserCard()
    private(set) var tags: [String] = []
    private(set) var related: [VideoCardItem] = []
    private(set) var currentPage: VideoPage?
    /// 评论按稿件 aid 请求，详情返回后创建。
    private(set) var comments: CommentsModel?
    private(set) var error: String?
    private(set) var relation = VideoRelation()
    private var updatingRelation = false
    private var identity = AccountModel.shared.scope
    private var active: Bool { !closed && AccountModel.shared.scope == identity }
    /// 底部提示（操作结果）。
    let toasts = TwinToastState()
    /// 当前视频是否已播放完毕（显示统一的播完结束页与倒计时）。
    private(set) var ended = false
    /// 用户已经从结束页返回。再次展开时不再重新倒计时。
    var autoplayHeld = false

    /// 打开另一个视频（自动播放推荐时使用），由播放页设置。
    var openVideo: ((String) -> Void)?
    /// 打开任意平台卡片（跨平台播放清单下一项时使用），由播放页设置。
    var openCard: ((VideoCardItem) -> Void)?

    private let startTime: Double?
    private let initialPart: Int?
    let downloadCID: UInt64?

    init(bvid: String, startTime: Double? = nil, initialPart: Int? = nil, downloadCID: UInt64? = nil,
         downloads: DownloadManager? = nil) {
        player = PlayerModel(downloads: downloads)
        self.downloadCID = downloadCID
        self.startTime = startTime
        self.initialPart = initialPart
        self.bvid = bvid
        player.onEnded = { [weak self] in self?.handleEnded() }
    }

    func replay() {
        autoplayHeld = false
        ended = false
        player.seek(to: 0)
        player.player.play()
    }

    /// 播完后的“下一个”候选：优先播放清单下一项 → 下一分 P → 合集下一集 → 相关推荐（仅在允许推荐兜底时）。
    func nextCandidate(strategy: PlayStrategy = .current) -> (item: PlaybackNextItem, action: () -> Void)? {
        if let queued = PlayQueueStore.shared.nextAfter(kind: .bilibiliVideo(bvid: bvid)) {
            let item = PlaybackNextItem(
                id: queued.id, title: queued.title, subtitle: "播放清单 · 下一首（\(queued.platformLabel)）",
                coverURL: queued.cover, accent: queued.isYouTube ? TwinTheme.youtube : TwinTheme.bilibili)
            return (item, { [weak self] in
                self?.ended = false
                PlayQueueStore.shared.markPlaying(kind: queued.kind)
                self?.openCard?(queued.cardItem)
            })
        }
        if PlayQueueStore.shared.waitingForNext(.bilibiliVideo(bvid: bvid)) { return nil }
        if let pages = detail?.pages, let current = currentPage,
            let i = pages.firstIndex(of: current), i + 1 < pages.count
        {
            let nextPage = pages[i + 1]
            let item = PlaybackNextItem(
                id: "p-\(nextPage.cid)", title: "P\(nextPage.page) \(nextPage.part)", subtitle: "下一分 P",
                coverURL: detail.flatMap { BiliImage.url($0.pic, BiliImage.horizontalExt) }, accent: TwinTheme.bilibili)
            return (item, { [weak self] in self?.select(page: nextPage) })
        }
        if let episode = detail?.ugcSeason?.next(after: bvid) {
            let item = PlaybackNextItem(
                id: "ugc-\(episode.bvid)", title: episode.title, subtitle: "合集 · 下一集",
                coverURL: BiliImage.url(episode.cover, BiliImage.horizontalExt), accent: TwinTheme.bilibili)
            return (item, { [weak self] in
                self?.ended = false
                self?.openVideo?(episode.bvid)
            })
        }
        if strategy.allowsRecommendFallback, let first = related.first, case .video(let next) = first.target {
            let item = PlaybackNextItem(
                id: "rel-\(next)", title: first.title, subtitle: "相关推荐 · 下一个",
                coverURL: first.cover, accent: TwinTheme.bilibili)
            return (item, { [weak self] in
                self?.ended = false
                self?.openVideo?(next)
            })
        }
        return nil
    }

    /// 媒体键“下一首”：按与播完相同的优先级切换。
    func playNext() {
        nextCandidate(strategy: .recommend)?.action()
    }

    private func handleEnded() {
        if PlayStrategy.current == .loop {
            replay()
            return
        }
        ended = true
    }

    /// 页面关闭后为 true：之后返回的详情不再起播（避免关掉的页面在后台出声）。
    private var closed = false
    private var loadTask: Task<Void, Never>?
    private var relationTask: Task<Void, Never>?

    func load() {
        loadTask?.cancel()
        relationTask?.cancel()
        closed = false
        identity = AccountModel.shared.scope
        error = nil
        if let downloadCID {
            let series = player.downloads.localSeries(cid: downloadCID)
            guard let file = series.first(where: { $0.cid == downloadCID && $0.bvid == bvid && !$0.isEpisode }) else {
                error = "下载文件已移动或损坏，请返回下载页重新下载。"
                return
            }
            let local = VideoDetail(local: file, series: series)
            detail = local
            if let page = local.pages.first(where: { $0.cid == downloadCID }) { select(page: page, startTime: startTime) }
            return
        }
        if AccountModel.shared.isLoggedIn {
            let bvid = bvid
            // 点赞/投币/收藏状态与详情并行请求，不阻塞视频起播。
            relationTask = Task {
                guard let rel = try? await BiliAPI.getVideoRelation(bvid: bvid), active, !updatingRelation, !Task.isCancelled else { return }
                relation = rel
            }
        }
        loadTask = Task {
            do {
                let all = try await BiliAPI.getVideoDetailAll(bvid: bvid)
                guard active, !Task.isCancelled else { return }
                detail = all.view
                comments = CommentsModel(oid: all.view.aid)
                card = all.card
                tags = all.tags
                if SponsorBlock.enabled {
                    let aid = all.view.aid
                    Task { [weak model = self] in
                        guard let page = try? await BiliAPI.getComments(oid: aid, next: 0, mode: 3),
                              let model, !model.closed
                        else { return }
                        model.player.updateAirdropComments(page.topReplies + page.replies)
                    }
                }
                InterestStore.shared.record(
                    WatchEvent(
                        platform: .bilibili, id: bvid, category: all.view.tname, author: all.view.owner.name,
                        authorID: String(all.view.owner.mid), tags: Array(all.tags.prefix(8)),
                        durationSeconds: all.view.duration > 0 ? Double(all.view.duration) : nil), scope: identity)
                related = all.related.enumerated().map { VideoCardItem(related: $0.element, index: $0.offset) }
                if let first = all.view.pages.first(where: { $0.page == initialPart }) ?? all.view.pages.first {
                    select(page: first, startTime: startTime)
                } else if all.view.cid != 0 {
                    player.load(bvid: bvid, cid: all.view.cid, startTime: startTime)
                } else {
                    self.error = "视频暂时不可用，请稍后重试。"
                }
            } catch is CancellationError {
                return
            } catch {
                guard !closed else { return }
                self.error = error.twinUserMessage
            }
        }
    }

    func select(page: VideoPage, startTime: Double? = nil) {
        guard active, page != currentPage else { return }
        autoplayHeld = false
        ended = false
        player.stop()
        currentPage = page
        player.nowPlayingTitle = detail?.title ?? ""
        player.coverURL = detail.flatMap { BiliImage.url($0.pic, BiliImage.horizontalExt) }
        player.nowPlayingArtist = detail?.owner.name ?? ""
        player.onNext = { [weak self] in self?.playNext() }
        if downloadCID != nil {
            player.nowPlayingTitle = page.part
            player.load(.video(bvid: bvid, cid: page.cid), startTime: startTime, localOnly: true)
            return
        }
        let aid = detail?.aid ?? 0, cid = page.cid
        let watchedID = bvid
        let totalDuration = Double(page.duration > 0 ? page.duration : (detail?.duration ?? 0))
        player.watchTracker = { [identity] fraction in
            InterestStore.shared.updateProgress(
                .bilibili,
                id: watchedID,
                fraction: fraction,
                watchedSeconds: totalDuration > 0 ? fraction * totalDuration : nil,
                durationSeconds: totalDuration > 0 ? totalDuration : nil, scope: identity)
        }
        player.progressReporter = { progress, duration in
            try? await BiliAPI.reportProgress(aid: aid, cid: cid, progress: progress, duration: duration, type: 3)
        }
        player.load(bvid: bvid, cid: page.cid, startTime: startTime)
    }

    func close() {
        closed = true
        loadTask?.cancel()
        loadTask = nil
        relationTask?.cancel()
        relationTask = nil
        comments?.cancelAll()
        currentPage = nil
        player.stop()
    }

    // MARK: - 互动（需要登录），先改界面、失败再改回，对应上游 PlayerActivity 的点赞/投币/收藏/关注

    private func requireLogin() -> Bool {
        guard active, downloadCID == nil else { return false }
        if updatingRelation { toasts.show("正在提交，请稍候"); return false }
        if AccountModel.shared.isLoggedIn { return true }
        toasts.show("请先在“我的”页面扫码登录")
        return false
    }

    func toggleLike() {
        guard requireLogin(), let aid = detail?.aid else { return }
        updatingRelation = true
        let target = !relation.like
        relation.like = target
        detail?.stat.like += target ? 1 : -1
        let watchedID = bvid
        Task {
            defer { updatingRelation = false }
            guard active else { return }
            do {
                try await BiliAPI.like(aid: aid, target)
                InterestStore.shared.markInteraction(.bilibili, id: watchedID, liked: target, scope: identity)
            } catch {
                relation.like = !target
                detail?.stat.like -= target ? 1 : -1
                toasts.show(error: error)
            }
        }
    }

    /// 可投的硬币数：原创 2 枚、转载 1 枚，减去已投的（上游 getCoinTolerate）。
    var coinsLeft: Int { max(0, 2 - relation.coin) }

    func addCoin(_ count: Int, alsoLike: Bool) {
        guard requireLogin(), let aid = detail?.aid else { return }
        guard (1...2).contains(count), count <= coinsLeft else { return }
        updatingRelation = true
        Task {
            defer { updatingRelation = false }
            guard active else { return }
            do {
                try await BiliAPI.coin(aid: aid, count: count, alsoLike: alsoLike)
                relation.coin += count
                detail?.stat.coin += count
                if alsoLike && !relation.like {
                    relation.like = true
                    detail?.stat.like += 1
                }
                InterestStore.shared.markInteraction(
                    .bilibili, id: bvid, liked: alsoLike ? true : nil, coined: true, scope: identity)
                toasts.show("投币成功", kind: .success)
            } catch {
                toasts.show(error: error)
            }
        }
    }

    func toggleFollow() {
        guard requireLogin(), let mid = detail?.owner.mid else { return }
        updatingRelation = true
        let target = !relation.attention
        relation.attention = target
        Task {
            defer { updatingRelation = false }
            guard active else { return }
            do { try await BiliAPI.follow(mid: mid, target) } catch {
                relation.attention = !target
                toasts.show(error: error)
            }
        }
    }

    func saveFavorites(add: [UInt64], remove: [UInt64]) {
        guard requireLogin(), let aid = detail?.aid, !(add.isEmpty && remove.isEmpty) else { return }
        updatingRelation = true
        Task {
            defer { updatingRelation = false }
            guard active else { return }
            do {
                try await BiliAPI.setFavorites(aid: aid, add: add, remove: remove)
                guard active else { return }
                let wasFav = relation.favorite
                if let updated = try? await BiliAPI.getVideoRelation(bvid: bvid) {
                    relation = updated
                } else if !add.isEmpty {
                    relation.favorite = true
                }
                if relation.favorite != wasFav { detail?.stat.favorite += relation.favorite ? 1 : -1 }
                InterestStore.shared.markInteraction(.bilibili, id: bvid, favorited: relation.favorite, scope: identity)
                toasts.show("已更新收藏", kind: .success)
            } catch {
                toasts.show(error: error)
            }
        }
    }
}

extension VideoCardItem {
    /// 播放页右侧的相关推荐卡片，对应上游 `video_card_related.xml`。
    init(related r: VideoDetail, index: Int) {
        self.init(
            id: "rel-\(index)-\(r.bvid)", cover: BiliImage.url(r.pic, BiliImage.horizontalExt), title: r.title,
            author: r.owner.name, viewCount: TwinFormat.num2w(r.stat.view),
            danmakuCount: TwinFormat.num2w(r.stat.danmaku), rightBottomBadge: TwinFormat.sec2Time(r.duration),
            reason: "", promotionMark: nil, target: .video(bvid: r.bvid))
        durationSeconds = r.duration
        authorName = r.owner.name
        viewCountRaw = r.stat.view
        danmakuCountRaw = r.stat.danmaku
        pubdate = r.pubdate
        likeCount = r.stat.like
        coinCount = r.stat.coin
        favoriteCount = r.stat.favorite
    }
}
