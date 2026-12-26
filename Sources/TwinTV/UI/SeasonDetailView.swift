import SwiftUI

/// 番剧 / 影视的播放数据，对应 wiliwili `VideoDetail` presenter 的番剧部分（`requestSeasonInfo`、`changeEpisode`）。
@MainActor
@Observable
final class SeasonDetailModel {
    private(set) var seasonID: UInt64
    /// 指定首次选中的集（例如从下载列表点某一集进入）；为空或找不到时选第一集。
    let initialEpID: UInt64?
    let startTime: Double?
    let downloadCID: UInt64?
    let player: PlayerModel
    private(set) var season: Season?
    private(set) var current: SeasonEpisode?
    private(set) var comments: CommentsModel?
    private(set) var error: String?
    private(set) var ended = false
    var openCard: ((VideoCardItem) -> Void)?

    init(seasonID: UInt64, initialEpID: UInt64? = nil, startTime: Double? = nil, downloadCID: UInt64? = nil,
         downloads: DownloadManager? = nil) {
        player = PlayerModel(downloads: downloads)
        self.downloadCID = downloadCID
        self.seasonID = seasonID
        self.initialEpID = initialEpID
        self.startTime = startTime
        player.onEnded = { [weak self] in self?.handleEnded() }
    }

    func replay() {
        ended = false
        player.seek(to: 0)
        player.player.play()
    }

    func nextCandidate() -> (item: PlaybackNextItem, action: () -> Void)? {
        if let ep = current,
            let queued = PlayQueueStore.shared.nextAfter(kind: .bilibiliSeason(seasonID: seasonID, epID: ep.id))
                ?? PlayQueueStore.shared.nextAfter(kind: .bilibiliSeason(seasonID: seasonID, epID: nil))
        {
            let item = PlaybackNextItem(
                id: queued.id, title: queued.title, subtitle: "播放清单 · 下一首（\(queued.platformLabel)）",
                coverURL: queued.cover, accent: queued.isYouTube ? TwinTheme.youtube : TwinTheme.bilibili)
            return (item, { [weak self] in
                self?.ended = false
                PlayQueueStore.shared.markPlaying(kind: queued.kind)
                self?.openCard?(queued.cardItem)
            })
        }
        if let season, let ep = current, let i = season.episodes.firstIndex(of: ep), i + 1 < season.episodes.count {
            let nextEp = season.episodes[i + 1]
            let cover = nextEp.cover.isEmpty ? season.cover : nextEp.cover
            let item = PlaybackNextItem(
                id: "ep-\(nextEp.id)", title: nextEp.displayTitle, subtitle: "下一集",
                coverURL: BiliImage.url(cover, BiliImage.horizontalExt), accent: TwinTheme.bilibili)
            return (item, { [weak self] in self?.select(nextEp) })
        }
        return nil
    }

    private func handleEnded() {
        if PlayStrategy.current == .loop {
            replay()
            return
        }
        ended = true
    }

    private var closed = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    nonisolated static func initialEpisode(in season: Season, epID: UInt64?) -> SeasonEpisode? {
        if let epID {
            if let hit = season.episodes.first(where: { $0.id == epID }) { return hit }
            for section in season.sections {
                if let hit = section.episodes.first(where: { $0.id == epID }) { return hit }
            }
        }
        return season.episodes.first ?? season.sections.first?.episodes.first
    }

    func load() {
        loadTask?.cancel()
        closed = false
        error = nil
        if let downloadCID {
            let series = player.downloads.localSeries(cid: downloadCID)
            guard let file = series.first(where: { $0.cid == downloadCID && $0.seasonID == seasonID && $0.isEpisode }) else {
                error = "下载文件已移动或损坏，请返回下载页重新下载。"
                return
            }
            let local = Season(local: file, series: series)
            season = local
            if let ep = local.episodes.first(where: { $0.cid == downloadCID }) { select(ep, startTime: startTime) }
            return
        }
        loadTask = Task {
            do {
                let byEpisode = seasonID == 0
                let s = try await BiliAPI.getSeason(seasonID: seasonID, epID: byEpisode ? initialEpID ?? 0 : 0)
                guard !closed, !Task.isCancelled else { return }
                guard let first = Self.initialEpisode(in: s, epID: initialEpID) else {
                    self.error = "目前没有可播放的剧集。"
                    return
                }
                if byEpisode {
                    guard first.id == initialEpID, s.seasonID > 0 else {
                        error = "找不到这个分集，请检查链接或从番剧页重新选集。"
                        return
                    }
                    seasonID = s.seasonID
                }
                season = s
                select(first, startTime: startTime)
            } catch {
                guard !closed, !error.isCancellation, !Task.isCancelled else { return }
                self.error = error.twinUserMessage
            }
        }
    }

    func select(_ ep: SeasonEpisode, startTime: Double? = nil) {
        guard !closed, ep != current else { return }
        ended = false
        player.stop()
        current = ep
        comments?.cancelAll()
        comments = downloadCID == nil ? CommentsModel(oid: ep.aid) : nil
        player.nowPlayingTitle = [season?.title, ep.displayTitle].compactMap { $0 }.joined(separator: " · ")
        player.nowPlayingArtist = "番剧"
        player.onNext = { [weak self] in self?.nextCandidate()?.action() }
        if downloadCID != nil {
            player.load(.episode(epID: ep.id, cid: ep.cid, bvid: ep.bvid), startTime: startTime, localOnly: true)
            return
        }
        let sid = seasonID
        player.progressReporter = { progress, duration in
            try? await BiliAPI.reportProgress(
                aid: ep.aid, cid: ep.cid, progress: progress, duration: duration, type: 4, sid: sid, epid: ep.id)
        }
        player.load(.episode(epID: ep.id, cid: ep.cid, bvid: ep.bvid), startTime: startTime)
    }

    func close() {
        closed = true
        loadTask?.cancel()
        current = nil
        comments?.cancelAll()
        player.stop()
    }
}

struct SeasonDetailView: View {
    @State private var model: SeasonDetailModel
    @State private var tab: Tab = .episodes
    @State private var downloads = DownloadManager.shared
    @State private var showDownloadChoice = false
    @State private var toasts = TwinToastState()
    @AppStorage(DanmakuSettings.Key.on) private var danmakuOn = true
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openCard) private var openCard
    let onClose: () -> Void

    enum Tab: Hashable, CaseIterable {
        case episodes, comment, queue
        var title: String {
            switch self {
            case .episodes: "选集"
            case .comment: tr("wiliwili/player/comment")
            case .queue: "清单"
            }
        }
    }

    init(seasonID: UInt64, initialEpID: UInt64? = nil, startTime: Double? = nil, downloadCID: UInt64? = nil, onClose: @escaping () -> Void) {
        _model = State(initialValue: SeasonDetailModel(seasonID: seasonID, initialEpID: initialEpID, startTime: startTime, downloadCID: downloadCID))
        self.onClose = onClose
    }

    var body: some View {
        PlayerPageScaffold(onClose: onClose, showsBackButton: false) {
            PlayerCard {
                PlayerView(
                    player: model.player.player, danmaku: model.player.danmaku,
                    danmakuVersion: model.player.danmakuVersion,
                    danmakuOn: $danmakuOn,
                    title: model.season?.title ?? "正在加载选集",
                    status: playbackStatus,
                    onClose: onClose,
                    onOpenSettings: { openSettings() },
                    onShowPlaylist: { tab = .episodes },
                    onOverlay: nil,
                    stream: model.player)
                switch model.player.status {
                case .loading: ProgressView().controlSize(.large).tint(.white)
                case .failed(let message):
                    VStack(spacing: TwinSpacing.s) {
                        Text(message).foregroundStyle(.white)
                        if let ep = model.current {
                            Button("重试") { model.player.load(.episode(epID: ep.id, cid: ep.cid, bvid: ep.bvid), localOnly: model.downloadCID != nil) }
                        }
                    }
                default: EmptyView()
                }
                if model.ended {
                    let candidate = model.nextCandidate()
                    PlaybackEndOverlay(
                        next: candidate?.item,
                        accent: TwinTheme.bilibili,
                        onClose: onClose,
                        onReplay: { model.replay() },
                        onPlayNext: { candidate?.action() })
                }
            }
            if model.downloadCID == nil {
                DanmakuComposer(danmakuOn: $danmakuOn, sending: model.player.sendingDanmaku) {
                    await model.player.sendDanmaku($0)
                }
            }
            info
            if let ep = model.current {
                VideoBookmarksSection(videoKey: "ep:\(ep.id)", videoTitle: ep.displayTitle,
                                      currentTime: { model.player.currentTime },
                                      onSeek: { model.player.seek(to: $0) },
                                      onNotice: { toasts.show($0) }).playerInfoCard()
            }
        } side: {
            SidePanelTabs(tabs: model.downloadCID == nil ? Tab.allCases : [.episodes, .queue], selection: $tab, title: \.title)
            switch tab {
            case .episodes: episodeList
            case .comment:
                if let comments = model.comments { CommentsView(model: comments).id(comments.oid) }
            case .queue:
                let current: PlayQueueItem? = if let s = model.season, let ep = model.current {
                    PlayQueueItem(
                        kind: .bilibiliSeason(seasonID: model.seasonID, epID: ep.id),
                        title: "\(s.title) · \(ep.displayTitle)", author: "番剧",
                        coverURL: BiliImage.url(ep.cover.isEmpty ? s.cover : ep.cover, BiliImage.horizontalExt)?.absoluteString ?? "")
                } else {
                    nil
                }
                PlayQueuePanel(currentItem: current) { openCard($0) }
            }
        }
        .onAppear {
            // 番剧 / 国创默认按动画处理（Anime4K“只对动画启用”）。
            PlayerContentInfo.isAnime = true
            model.openCard = { openCard($0, handoff: .continued) }
            model.load()
        }
        .onChange(of: model.player.switchError) { _, message in
            if let message { toasts.show(message, kind: .error) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .twinAddBookmark)) { _ in
            guard let ep = model.current, PlaybackCenter.shared.isOwner(model.player) else { return }
            toasts.show(BookmarkStore.shared.mark(key: "ep:\(ep.id)", title: ep.displayTitle, time: model.player.currentTime))
        }
        .onDisappear { model.close() }
        .twinToast(toasts)
    }

    @ViewBuilder
    private var info: some View {
        if model.downloadCID != nil, let current = model.current {
            LocalFileInfo(cid: current.cid)
        } else if let s = model.season {
            HStack(alignment: .firstTextBaseline) {
                Text(s.title).font(TwinFont.videoTitle)
                if s.score > 0 {
                    Text(String(format: "%.1f分", s.score)).font(.system(size: TwinFont.Size.large, weight: .semibold))
                        .foregroundStyle(TwinTheme.fontYellow1)
                }
                Spacer()
            }
            if let ep = model.current { Text(ep.displayTitle).font(.system(size: TwinFont.Size.lead)).foregroundStyle(.secondary) }
            FlowLayout(spacing: TwinSpacing.mPlus) {
                Label(TwinFormat.num2w(s.views), systemImage: "play.rectangle")
                Label(TwinFormat.num2w(s.danmakus), systemImage: "text.bubble")
                Label(TwinFormat.num2w(s.favorites), systemImage: "heart")
                Text("共\(s.episodes.count)集")
                if !s.newEpDesc.isEmpty { Text(s.newEpDesc) }
                if !model.player.qualityName.isEmpty { Text("\(model.player.qualityName) · \(model.player.codecName)") }
            }
            .font(TwinFont.small).foregroundStyle(TwinTheme.fontGrey)
            HStack(spacing: TwinSpacing.sPlus) {
                downloadButton(s)
            }
            .confirmationDialog("下载《\(s.title)》", isPresented: $showDownloadChoice) {
                Button("当前这一集") { if let ep = model.current { download([ep], season: s) } }
                Button("全部 \(s.episodes.count) 集") { download(s.episodes, season: s) }
            } message: {
                Text("只能下载当前账号能看的集；受版权保护或仅试看的集会在下载列表里显示失败原因。")
            }
            Text(s.evaluate).font(TwinFont.body).foregroundStyle(.secondary).textSelection(.enabled)
        } else if let error = model.error {
            TwinEmptyState(systemImage: "exclamationmark.triangle", message: error, actionTitle: "重试") { model.load() }
        }
    }

    /// 下载当前集 / 全部：状态按当前这一集显示。
    private func downloadButton(_ season: Season) -> some View {
        let item = model.current.flatMap { downloads.item(cid: $0.cid) }
        let label: String = switch item?.state {
        case .done: "已下载"
        case .downloading: "下载中 \(Int((item?.progress ?? 0) * 100))%"
        case .merging: "合并中"
        case .queued: "排队中"
        case .paused: "继续下载"
        case .failed: "重试下载"
        case nil: "下载"
        }
        return Button {
            if let item {
                switch item.state {
                case .done: downloads.reveal(item.id)
                case .failed, .paused: downloads.resume(item.id)
                default: show("正在下载，可在侧栏“下载”里查看")
                }
            } else if season.episodes.count > 1 {
                showDownloadChoice = true
            } else if let ep = model.current {
                download([ep], season: season)
            }
        } label: {
            Label(label, systemImage: item?.state == .done ? "checkmark.circle.fill" : "arrow.down.circle")
                .font(TwinFont.label)
                .foregroundStyle(item?.state == .done ? TwinTheme.bilibiliText : .primary)
                .padding(.horizontal, TwinSpacing.m).frame(height: 28)
                .twinCapsule(.neutral)
                .contentShape(Capsule())
        }
        .buttonStyle(.twinPress)
        .help(item?.state == .done ? "已下载：在访达中显示" : "下载到本机（离线观看）")
    }

    private func download(_ episodes: [SeasonEpisode], season: Season) {
        for ep in episodes {
            downloads.enqueueEpisode(
                seasonID: model.seasonID, epID: ep.id, cid: ep.cid, bvid: ep.bvid, seasonTitle: season.title,
                episodeTitle: ep.displayTitle, cover: ep.cover.isEmpty ? season.cover : ep.cover,
                sequence: season.episodes.firstIndex(of: ep).map { $0 + 1 })
        }
        show(episodes.count > 1 ? "已加入下载：\(episodes.count) 集" : "已加入下载")
    }

    private func show(_ text: String) { toasts.show(text) }

    private var episodeList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: TwinSpacing.xs) {
                if let s = model.season {
                    ForEach(s.episodes) { episodeRow($0) }
                    ForEach(Array(s.sections.enumerated()), id: \.offset) { _, section in
                        Text(section.title).font(.system(size: TwinFont.Size.body, weight: .semibold)).padding(.top, TwinSpacing.m)
                        ForEach(section.episodes) { episodeRow($0) }
                    }
                }
            }
            .padding(TwinSpacing.m)
        }
    }

    private var playbackStatus: String {
        var parts: [String] = []
        if let current = model.current { parts.append(current.displayTitle) }
        if !model.player.qualityName.isEmpty { parts.append(model.player.qualityName) }
        if !model.player.codecName.isEmpty { parts.append(model.player.codecName) }
        return parts.joined(separator: " · ")
    }

    private func episodeRow(_ ep: SeasonEpisode) -> some View {
        SelectableRow(title: ep.displayTitle, selected: ep == model.current) {
            if !ep.badge.isEmpty {
                Text(ep.badge).font(.system(size: TwinFont.Size.tiny, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(TwinTheme.bilibili, in: RoundedRectangle(cornerRadius: TwinRadius.badge))
            }
        } action: {
            model.select(ep)
        }
    }
}
