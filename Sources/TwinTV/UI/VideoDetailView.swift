import SwiftUI

/// 播放页，布局照 wiliwili `resources/xml/activity/player_activity.xml`：
/// 左侧是播放器，下面是标题、UP 主、点赞/投币/收藏/分享和简介；右侧是标签页（评论、分集、推荐）。
struct VideoDetailView: View {
    @State private var uploadOrder: BiliAPI.SpaceOrder = .pubdate
    @Environment(\.openUpSpace) private var openUpSpace
    @Environment(\.openCard) private var openCard
    @AppStorage(AppSettings.Key.playerStrategy) private var strategyRaw = PlayStrategy.recommend.rawValue
    @State private var model: VideoDetailModel
    @State private var conclusion: VideoConclusion?
    let onOpenVideo: (String) -> Void
    /// 返回和 Esc：收成小窗，播放继续。
    let onMinimize: () -> Void
    /// 小窗关闭：停止播放。结束页的返回收成小窗。
    let onClose: () -> Void
    var isMiniPlayer = false
    var isPoppedOut = false
    var onToggleMiniPlayer: (() -> Void)? = nil
    var onPopOutStateChange: ((Bool) -> Void)? = nil
    var onMiniDragChanged: (CGSize) -> Void = { _ in }
    var onMiniDragEnded: (CGSize) -> Void = { _ in }
    var initialMusicMode = false

    // 与 wiliwili 一致，默认显示第一个标签（评论）。
    @State private var tab: SideTab = .comment
    @AppStorage(DanmakuSettings.Key.on) private var danmakuOn = true
    @State private var showCoin = false
    @State private var showDownloadChoice = false
    @State private var showMusicMode = false
    @ObservedObject private var menuState = PlaybackMenuState.shared
    @State private var showFavorites = false
    @Environment(\.openSettings) private var openSettings

    enum SideTab: Hashable, CaseIterable {
        case comment, pages, season, related, uploads, queue

        var title: String {
            switch self {
            case .season: "合集"
            case .comment: tr("wiliwili/player/comment")
            case .pages: tr("wiliwili/player/p")
            case .related: tr("wiliwili/player/related")
            case .uploads: tr("wiliwili/player/uploaded")
            case .queue: "清单"
            }
        }
    }

    /// UP 主的其他投稿（对应 wiliwili 播放页的“投稿”），切到这个标签时才请求。
    @State private var uploads: FeedPresenter?

    init(
        bvid: String, startTime: Double? = nil, initialPart: Int? = nil, downloadCID: UInt64? = nil,
        isMiniPlayer: Bool = false, isPoppedOut: Bool = false,
        initialMusicMode: Bool = false,
        onToggleMiniPlayer: (() -> Void)? = nil,
        onPopOutStateChange: ((Bool) -> Void)? = nil,
        onMiniDragChanged: @escaping (CGSize) -> Void = { _ in },
        onMiniDragEnded: @escaping (CGSize) -> Void = { _ in },
        onOpenVideo: @escaping (String) -> Void,
        onMinimize: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        _model = State(initialValue: VideoDetailModel(bvid: bvid, startTime: startTime, initialPart: initialPart, downloadCID: downloadCID))
        if downloadCID != nil { _tab = State(initialValue: .pages) }
        _showMusicMode = State(initialValue: initialMusicMode)
        self.isMiniPlayer = isMiniPlayer
        self.isPoppedOut = isPoppedOut
        self.initialMusicMode = initialMusicMode
        self.onToggleMiniPlayer = onToggleMiniPlayer
        self.onPopOutStateChange = onPopOutStateChange
        self.onMiniDragChanged = onMiniDragChanged
        self.onMiniDragEnded = onMiniDragEnded
        self.onOpenVideo = onOpenVideo
        self.onMinimize = onMinimize
        self.onClose = onClose
    }

    var body: some View {
        Group {
            if isMiniPlayer {
                miniPlayerBody
            } else {
                PlayerPageScaffold(onClose: onMinimize, showsBackButton: false) {
                    playerArea(onBack: onMinimize)
                    if model.downloadCID == nil {
                        DanmakuComposer(danmakuOn: $danmakuOn, sending: model.player.sendingDanmaku) {
                            await model.player.sendDanmaku($0)
                        }
                    }
                    info
                } side: {
                    sidePanel
                }
            }
        }
        .onAppear {
            model.openVideo = onOpenVideo
            model.openCard = { openCard($0, handoff: .continued) }
            model.load()
            if isPoppedOut && isMiniPlayer { popOut() }
        }
        .onChange(of: model.player.switchError) { _, message in
            if let message { model.toasts.show(message, kind: .error) }
        }
        .onChange(of: miniContinuation) { _, candidate in
            if candidate != nil { continueInMini() }
        }
        .onChange(of: isMiniPlayer) { _, mini in
            if mini, model.ended { model.autoplayHeld = true }
        }
        .onDisappear { model.close() }
        // Anime4K“只对动画启用”：按分区判断。
        // AI 视频总结：有就显示，没有就不占位置。
        .task(id: "\(model.detail?.bvid ?? "")|\(model.detail?.cid ?? 0)") {
            conclusion = nil
            guard model.downloadCID == nil, let d = model.detail, d.owner.mid != 0 else { return }
            conclusion = await BiliAPI.getConclusion(bvid: d.bvid, cid: d.cid, upMid: d.owner.mid)
        }
        .onChange(of: model.detail?.tname, initial: true) { _, tname in
            PlayerContentInfo.isAnime = PlayerContentInfo.isAnimeCategory(tname ?? "")
        }
        .sheet(isPresented: $showCoin) {
            CoinSheet(left: model.coinsLeft) { count, like in model.addCoin(count, alsoLike: like) }
        }
        .sheet(isPresented: $showFavorites) {
            if let aid = model.detail?.aid {
                FavoriteSheet(aid: aid) { add, remove in model.saveFavorites(add: add, remove: remove) }
            }
        }
        .twinToast(model.toasts)
        .onReceive(NotificationCenter.default.publisher(for: .twinAddBookmark)) { _ in
            guard PlaybackCenter.shared.isOwner(model.player) else { return }
            model.toasts.show(BookmarkStore.shared.mark(key: bookmarkKey, title: model.detail?.title ?? model.bvid,
                                                      time: model.player.currentTime))
        }
        .onReceive(NotificationCenter.default.publisher(for: .twinToggleMusicMode)) { _ in
            guard PlaybackCenter.shared.isOwner(model.player) else { return }
            if isMiniPlayer { onToggleMiniPlayer?() }
            showMusicMode.toggle()
        }
        .overlay {
            if showMusicMode {
                let candidate = model.nextCandidate(strategy: PlayStrategy(rawValue: strategyRaw) ?? .recommend)
                let p = model.player.player
                MusicModeView(
                    title: model.detail?.title ?? "",
                    artist: model.detail?.owner.name ?? "",
                    coverURL: model.detail.flatMap { BiliImage.url($0.pic, BiliImage.horizontalExt) },
                    accent: TwinTheme.bilibili,
                    platformLabel: "哔哩哔哩",
                    isPlaying: PlaybackControlsModel.shouldPause(status: p.timeControlStatus, rate: p.rate),
                    currentTime: model.player.currentTime,
                    duration: model.player.duration,
                    volume: Double(p.volume),
                    isMuted: p.isMuted,
                    subtitleTracks: model.player.subtitleTracks,
                    audioOnly: model.player.supportsAudioOnly ? model.player.audioOnly : nil,
                    onTogglePlay: { model.player.togglePlay() },
                    onSeek: { model.player.seek(to: $0) },
                    onPrev: nil,
                    onNext: candidate?.action,
                    onSetVolume: {
                        p.volume = Float($0)
                        if $0 > 0, p.isMuted { p.isMuted = false }
                    },
                    onToggleMute: { p.isMuted.toggle() },
                    onToggleAudioOnly: { model.player.setAudioOnly($0) },
                    onClose: { showMusicMode = false }
                )
                .id("\(model.bvid)-\(model.currentPage?.cid ?? 0)")
                .transition(.opacity)
            }
        }
        .animation(TwinMotion.quick, value: showMusicMode)
    }

    private var miniContinuation: String? {
        guard isMiniPlayer, model.ended, !model.autoplayHeld, PlayStrategy.current.autoAdvances else { return nil }
        return model.nextCandidate(strategy: PlayStrategy.current)?.item.id
    }

    private func popOut() {
        onPopOutStateChange?(true)
        FloatingMiniWindow.shared.showBilibili(
            player: model.player.player, title: model.detail?.title ?? "哔哩哔哩",
            onDockBack: { onPopOutStateChange?(false) }, onClose: onClose)
    }

    private var miniPlayerBody: some View {
        MiniPlayerChrome(
            accent: TwinTheme.bilibili,
            progress: {
                MiniPlayerMetrics.playbackFraction(
                    current: model.player.currentTime, duration: model.player.duration)
            },
            onTogglePlay: { model.player.togglePlay() },
            onPopOut: popOut,
            onExpand: { onToggleMiniPlayer?() },
            onClose: onClose,
            onDragChanged: onMiniDragChanged,
            onDragEnded: onMiniDragEnded
        ) {
            playerArea(onBack: nil)
        }
    }

    /// 小窗里播完：有下一项就直接接着播，不把结束页铺进 360×202。
    private func continueInMini() {
        guard isMiniPlayer, model.ended, !model.autoplayHeld, PlayStrategy.current.autoAdvances else { return }
        model.nextCandidate(strategy: PlayStrategy.current)?.action()
    }

    private func playerArea(onBack: (() -> Void)?) -> some View {
        PlayerCard(fillsColumn: !isMiniPlayer) {
            PlayerView(
                player: model.player.player, danmaku: model.player.danmaku,
                danmakuVersion: model.player.danmakuVersion,
                danmakuOn: $danmakuOn,
                title: model.detail?.title ?? "正在加载视频",
                status: playbackStatus,
                onClose: onBack,
                onOpenSettings: { openSettings() },
                onShowPlaylist: {
                    tab = model.downloadCID != nil || (model.detail?.pages.count ?? 0) > 1 ? .pages : .related
                },
                onOverlay: nil,
                stream: model.player,
                showsChrome: !isMiniPlayer)
            switch model.player.status {
            case .loading:
                ProgressView().controlSize(.large).tint(.white)
            case .failed(let message):
                VStack(spacing: TwinSpacing.s) {
                    Text(message).foregroundStyle(.white)
                    if let page = model.currentPage {
                        Button("重试") { model.player.load(.video(bvid: model.bvid, cid: page.cid), localOnly: model.downloadCID != nil) }
                    }
                }
            default:
                EmptyView()
            }
            if model.ended, !isMiniPlayer {
                let candidate = model.nextCandidate(strategy: PlayStrategy(rawValue: strategyRaw) ?? .recommend)
                PlaybackEndOverlay(
                    next: candidate?.item,
                    accent: TwinTheme.bilibili,
                    onClose: onMinimize,
                    holdsAutoplay: model.autoplayHeld,
                    onReplay: { model.replay() },
                    onPlayNext: { candidate?.action() })
            }
        }
    }

    private var bookmarkKey: String { BookmarkStore.videoKey(bvid: model.bvid, page: model.currentPage) }
    private var bookmarkList: some View {
        VideoBookmarksSection(
            videoKey: bookmarkKey, videoTitle: model.detail?.title ?? model.bvid,
            currentTime: { model.player.currentTime }, onSeek: { model.player.seek(to: $0) },
            onNotice: { model.toasts.show($0) })
    }

    @ViewBuilder
    private var info: some View {
        if model.downloadCID != nil, let page = model.currentPage {
            LocalFileInfo(cid: page.cid)
            bookmarkList.playerInfoCard()
        } else if let d = model.detail {
            PlayerTitle(text: d.title)
            // 统计信息放进自动换行的布局：窗口变窄时换行而不是把整列撑宽。
            PlayerMetaRow(items: [
                .init(icon: "lucide-play", text: TwinFormat.num2w(d.stat.view)),
                .init(icon: "lucide-message-square-text", text: TwinFormat.num2w(d.stat.danmaku)),
                .init(icon: "lucide-calendar", text: TwinFormat.sec2date(d.pubdate)),
                .init(icon: "lucide-hash", text: d.bvid),
            ])

            // 宽度够时 UP 主与操作按钮同一行，不够时上下排列。
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center) {
                    author(d)
                    Spacer(minLength: 16)
                    actions(d.stat)
                }
                VStack(alignment: .leading, spacing: TwinSpacing.m) {
                    author(d)
                    actions(d.stat)
                }
            }

            descriptionCard(d)
            if let conclusion { conclusionCard(conclusion) }
            statTiles(d.stat)
            if !model.related.isEmpty { relatedGrid }
        } else if let error = model.error {
            TwinEmptyState(systemImage: "exclamationmark.triangle", message: error, actionTitle: "重试") { model.load() }
        }
    }

    /// 简介卡片：分区、发布时间、清晰度胶囊、简介（长简介可展开）、标签。
    private func descriptionCard(_ d: VideoDetail) -> some View {
        VStack(alignment: .leading, spacing: TwinSpacing.sPlus) {
            HStack(spacing: TwinSpacing.s) {
                Label("简介", systemImage: "text.alignleft").font(TwinFont.sectionTitle)
                if !d.tname.isEmpty {
                    Text(d.tname)
                        .font(.system(size: TwinFont.Size.caption, weight: .medium))
                        .foregroundStyle(TwinTheme.bilibiliText)
                        .padding(.horizontal, TwinSpacing.s).frame(height: 20)
                        .twinCapsule(.tinted(TwinTheme.bilibili))
                }
                Spacer(minLength: 8)
                if !playbackStatus.isEmpty {
                    QualityBadges(status: playbackStatus, onDark: false)
                }
            }
            if !d.desc.isEmpty && d.desc != "-" {
                RichDescription(text: d.desc, onSeek: { [player = model.player] in player.seek(to: $0) })
                    .id(d.bvid)
            } else {
                Text("UP 主没有写简介").font(TwinFont.body).foregroundStyle(.tertiary)
            }
            if !model.player.seekExtras.chapters.isEmpty {
                chapterList(model.player.seekExtras.chapters)
            }
            bookmarkList
            if !model.tags.isEmpty {
                PlayerTagFlow(tags: model.tags)
            }
        }
        .playerInfoCard()
    }

    /// AI 视频总结（B 站官方）：摘要 + 提纲，时间点可点击跳转。
    private func conclusionCard(_ c: VideoConclusion) -> some View {
        VStack(alignment: .leading, spacing: TwinSpacing.sPlus) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").foregroundStyle(TwinTheme.bilibiliText)
                Text("AI 视频总结").font(TwinFont.sectionTitle)
                Text("由哔哩哔哩 AI 生成").font(TwinFont.caption).foregroundStyle(.tertiary)
            }
            if !c.summary.isEmpty {
                Text(c.summary).font(.system(size: TwinFont.Size.cardTitle)).lineSpacing(4).foregroundStyle(TwinTheme.textStrong)
                    .textSelection(.enabled)
            }
            ForEach(c.outline, id: \.self) { section in
                VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                    Button { model.player.seek(to: section.timestamp) } label: {
                        HStack(spacing: 6) {
                            Text(TwinFormat.sec2Time(Int(section.timestamp)))
                                .font(.system(size: TwinFont.Size.small, weight: .medium, design: .monospaced))
                                .foregroundStyle(RichDescription.linkColor)
                            Text(section.title).font(.system(size: TwinFont.Size.body, weight: .semibold))
                        }
                    }
                    .buttonStyle(.twinPress)
                    ForEach(section.parts, id: \.self) { part in
                        Button { model.player.seek(to: part.timestamp) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(TwinFormat.sec2Time(Int(part.timestamp)))
                                    .font(.system(size: TwinFont.Size.meta, design: .monospaced))
                                    .foregroundStyle(RichDescription.linkColor.opacity(0.85))
                                Text(part.content).font(.system(size: TwinFont.Size.small)).foregroundStyle(TwinTheme.textSoft)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.twinPress)
                        .padding(.leading, TwinSpacing.mPlus)
                    }
                }
            }
        }
        .playerInfoCard()
    }

    /// 视频分段：点击跳到该段。
    private func chapterList(_ chapters: [PlayerPage.Chapter]) -> some View {
        VStack(alignment: .leading, spacing: TwinSpacing.xs) {
            Label("分段", systemImage: "list.bullet.rectangle").font(.system(size: TwinFont.Size.small, weight: .semibold))
            ForEach(Array(chapters.enumerated()), id: \.offset) { _, c in
                Button {
                    model.player.seek(to: c.from)
                } label: {
                    HStack(spacing: TwinSpacing.s) {
                        Text(TwinFormat.sec2Time(Int(c.from)))
                            .font(.system(size: TwinFont.Size.small, weight: .medium, design: .monospaced))
                            .foregroundStyle(RichDescription.linkColor)
                        Text(c.title).font(.system(size: TwinFont.Size.small)).foregroundStyle(TwinTheme.textSoft).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.twinPress)
            }
        }
        .padding(.top, 2)
    }

    /// 数据卡片：播放、弹幕、评论、点赞、投币、收藏、分享。
    private func statTiles(_ stat: VideoStat) -> some View {
        PlayerStatGrid(items: [
            .init(icon: "lucide-play", title: "播放", value: TwinFormat.num2w(stat.view)),
            .init(icon: "lucide-message-square-text", title: "弹幕", value: TwinFormat.num2w(stat.danmaku)),
            .init(icon: "lucide-message-circle", title: "评论", value: TwinFormat.num2w(stat.reply)),
            .init(icon: "lucide-thumbs-up", title: "点赞", value: TwinFormat.num2w(stat.like)),
            .init(icon: "lucide-coins", title: "投币", value: TwinFormat.num2w(stat.coin)),
            .init(icon: "lucide-star", title: "收藏", value: TwinFormat.num2w(stat.favorite)),
            .init(icon: "lucide-share-2", title: "分享", value: TwinFormat.num2w(stat.share)),
        ])
    }

    /// 相关推荐网格：占满左栏剩余空间（侧栏“推荐”标签保留列表形式）。
    private var relatedGrid: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.sPlus) {
            Label("相关推荐", systemImage: "square.grid.2x2").font(TwinFont.sectionTitle)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: TwinSpacing.mPlus, alignment: .top)], spacing: TwinSpacing.l) {
                ForEach(model.related.prefix(12)) { item in
                    Button {
                        if case .video(let bvid) = item.target { onOpenVideo(bvid) }
                    } label: {
                        VideoCardView(item: item)
                    }
                    .buttonStyle(.twinPress)
                }
            }
        }
        .padding(.top, TwinSpacing.xs)
    }

    private func author(_ d: VideoDetail) -> some View {
        CreatorRow(
            avatar: BiliImage.url(d.owner.face, BiliImage.faceExt), name: d.owner.name,
            subtitle: "\(TwinFormat.num2w(model.card.follower)) 粉丝",
            following: model.relation.attention,
            onOpen: { openUpSpace(d.owner.mid) },
            onToggleFollow: { model.toggleFollow() })
    }

    /// 点赞、投币、收藏、分享：圆形图标按钮（Lucide），激活时填粉色。写操作需要登录。
    private func actions(_ stat: VideoStat) -> some View {
        HStack(spacing: TwinSpacing.mPlus) {
            PlayerActionButton(
                icon: "lucide-thumbs-up", fallback: "hand.thumbsup", label: TwinFormat.num2w(stat.like),
                active: model.relation.like
            ) { model.toggleLike() }
            .help("点赞（Q）").keyboardShortcut(plainKey("q"))
            PlayerActionButton(
                icon: "lucide-coins", fallback: "bitcoinsign.circle", label: TwinFormat.num2w(stat.coin),
                active: model.relation.coin > 0
            ) {
                if model.coinsLeft > 0 { showCoin = true } else { model.toasts.show(tr("wiliwili/player/coin/run_out")) }
            }
            .help("投币（W）").keyboardShortcut(plainKey("w"))
            PlayerActionButton(
                icon: "lucide-star", fallback: "star", label: TwinFormat.num2w(stat.favorite),
                active: model.relation.favorite
            ) {
                if AccountModel.shared.isLoggedIn { showFavorites = true } else { model.toasts.show("请先在“我的”页面扫码登录") }
            }
            .help("收藏（E）").keyboardShortcut(plainKey("e"))
            PlayerActionButton(icon: "lucide-share-2", fallback: "square.and.arrow.up", label: tr("wiliwili/player/share")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("https://www.bilibili.com/video/\(model.bvid)", forType: .string)
                model.toasts.show(tr("wiliwili/player/clipboard"))
            }
            .help(tr("wiliwili/player/clipboard"))
            PlayerActionButton(
                icon: "lucide-music", fallback: "music.note", label: "听歌",
                active: showMusicMode
            ) { showMusicMode = true }
            .help("音乐模式与同步双语歌词（⌘⇧M）")
            if let onToggleMiniPlayer {
                PlayerActionButton(
                    icon: "lucide-picture-in-picture-2", fallback: "pip.enter", label: "小窗"
                ) { onToggleMiniPlayer() }
                .help("收起为应用内小窗，继续浏览找视频（⌘⇧I）")
            }
            downloadButton
        }
        .confirmationDialog("下载这个视频", isPresented: $showDownloadChoice) {
            Button("当前分 P") { download(all: false) }
            Button("全部 \(model.detail?.pages.count ?? 0) 个分 P") { download(all: true) }
        }
    }

    /// 不带修饰键的快捷键；在输入框里打字时不绑定。
    private func plainKey(_ key: Character) -> KeyboardShortcut? {
        menuState.suppressesPlainShortcuts ? nil : KeyboardShortcut(KeyEquivalent(key), modifiers: [])
    }

    /// 下载（离线缓存）：未下载 → 点一下加入下载；下载中显示百分比；完成后是填色的对勾，点击在访达中显示。
    @ViewBuilder
    private var downloadButton: some View {
        let downloads = DownloadManager.shared
        let current = model.currentPage.flatMap { downloads.item(bvid: model.bvid, cid: $0.cid) }
        let label: String = switch current?.state {
        case .done: "已下载"
        case .downloading: "\(Int((current?.progress ?? 0) * 100))%"
        case .merging: "合并中"
        case .queued: "排队中"
        case .failed: "重试"
        case .paused: "继续"
        case nil: "下载"
        }
        PlayerActionButton(
            icon: current?.state == .done ? "lucide-check" : "lucide-download",
            fallback: current?.state == .done ? "checkmark" : "arrow.down.to.line", label: label,
            active: current?.state == .done
        ) {
            if let current {
                switch current.state {
                case .done: downloads.reveal(current.id)
                case .failed, .paused: downloads.resume(current.id)
                default: model.toasts.show("正在下载，可在侧栏“下载”里查看")
                }
            } else if (model.detail?.pages.count ?? 0) > 1 {
                showDownloadChoice = true
            } else {
                download(all: false)
            }
        }
        .help(current?.state == .done ? "已下载：在访达中显示" : "下载到本机（离线观看）")
    }

    private func download(all: Bool) {
        guard let detail = model.detail else { return }
        let pages = all ? detail.pages : (model.currentPage.map { [$0] } ?? [])
        for page in pages {
            DownloadManager.shared.enqueue(
                bvid: model.bvid, cid: page.cid, title: detail.title, part: detail.pages.count > 1 ? page.part : "",
                author: detail.owner.name, cover: detail.pic, sequence: page.page)
        }
        model.toasts.show(pages.count > 1 ? "已加入下载：\(pages.count) 个分 P" : "已加入下载")
    }

    private var sidePanel: some View {
        VStack(spacing: 0) {
            SidePanelTabs(tabs: visibleTabs, selection: $tab, title: \.title)
            switch tab {
            case .comment:
                if let comments = model.comments {
                    CommentsView(model: comments)
                } else if let error = model.error {
                    TwinEmptyState(message: error, actionTitle: "重试") { model.load() }
                } else {
                    TwinSkeletonList()
                }
            case .pages:
                pageList
            case .season:
                seasonList
            case .related:
                relatedList
            case .uploads:
                uploadList
            case .queue:
                let current = model.detail.map {
                    PlayQueueItem(
                        kind: .bilibiliVideo(bvid: model.bvid), title: $0.title, author: $0.owner.name,
                        coverURL: BiliImage.url($0.pic, BiliImage.horizontalExt)?.absoluteString ?? "",
                        durationText: TwinFormat.sec2Time($0.duration))
                }
                PlayQueuePanel(currentItem: current) { openCard($0) }
            }
        }
    }

    private var visibleTabs: [SideTab] {
        if model.downloadCID != nil { return [.pages, .queue] }
        var tabs: [SideTab] = [.comment]
        if (model.detail?.pages.count ?? 0) > 1 { tabs.append(.pages) }
        if model.detail?.ugcSeason != nil { tabs.append(.season) }
        return tabs + [.related, .uploads, .queue]
    }

    /// 合集：按小节列出全部视频，当前这集高亮并自动滚到可见；点击切到那一集。
    private var seasonList: some View {
        let season = model.detail?.ugcSeason
        let total = season?.episodes.count ?? 0
        let position = (season?.episodes.firstIndex { $0.bvid == model.bvid }).map { $0 + 1 } ?? 0
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: TwinSpacing.xs) {
                    HStack {
                        Text(season?.title ?? "").font(TwinFont.sectionTitle).lineLimit(1)
                        Spacer()
                        Text("\(position) / \(total)").font(TwinFont.stat).foregroundStyle(TwinTheme.fontGrey)
                    }
                    .padding(.horizontal, TwinSpacing.xs).padding(.bottom, TwinSpacing.xs)
                    ForEach(season?.sections ?? [], id: \.self) { section in
                        if (season?.sections.count ?? 0) > 1, !section.title.isEmpty {
                            Text(section.title).font(TwinFont.meta).foregroundStyle(.secondary)
                                .padding(.horizontal, TwinSpacing.xs).padding(.top, TwinSpacing.s)
                        }
                        ForEach(section.episodes.filter { !$0.bvid.isEmpty }) { episode in
                            SelectableRow(title: episode.title, selected: episode.bvid == model.bvid) {
                                Text(TwinFormat.sec2Time(episode.duration)).font(TwinFont.stat).foregroundStyle(TwinTheme.fontGrey)
                            } action: {
                                if episode.bvid != model.bvid { onOpenVideo(episode.bvid) }
                            }
                            .id(episode.bvid)
                        }
                    }
                }
                .padding(TwinSpacing.m)
            }
            .onAppear { proxy.scrollTo(model.bvid, anchor: .center) }
        }
    }

    private var uploadList: some View {
        VStack(spacing: 0) {
            HStack(spacing: TwinSpacing.s) {
                TwinFilterMenu(
                    systemImage: "arrow.up.arrow.down", options: BiliAPI.SpaceOrder.allCases,
                    selection: $uploadOrder, title: \.title)
                Spacer()
                Button { openUpSpace(model.detail?.owner.mid ?? 0) } label: {
                    Label("进入空间", systemImage: "person.crop.circle")
                        .font(TwinFont.label)
                        .foregroundStyle(TwinTheme.bilibiliText)
                }
                .buttonStyle(.twinPress)
            }
            .padding(.horizontal, TwinSpacing.m)
            .padding(.top, TwinSpacing.sPlus)
            ScrollView {
                LazyVStack(spacing: TwinSpacing.m) {
                    if let uploads {
                        ForEach(uploads.items) { item in
                            Button {
                                if case .video(let bvid) = item.target, bvid != model.bvid { onOpenVideo(bvid) }
                            } label: {
                                RelatedCardView(item: item)
                            }
                            .buttonStyle(.twinPress)
                            .onAppear { uploads.loadMoreIfNeeded(currentItem: item) }
                        }
                    }
                }
                .padding(TwinSpacing.m)
            }
        }
        .task(id: "\(model.detail?.owner.mid ?? 0)|\(uploadOrder.rawValue)") {
            guard let mid = model.detail?.owner.mid, mid != 0 else { return }
            let feed = FeedPresenter.space(mid: mid, order: uploadOrder)
            uploads = feed
            feed.loadIfNeeded()
        }
    }

    private var playbackStatus: String {
        var parts: [String] = []
        if let page = model.currentPage, (model.detail?.pages.count ?? 0) > 1 { parts.append("P\(page.page)") }
        if !model.player.qualityName.isEmpty { parts.append(model.player.qualityName) }
        if !model.player.codecName.isEmpty { parts.append(model.player.codecName) }
        if model.player.activeAudio != .standard { parts.append(model.player.activeAudio.title) }
        return parts.joined(separator: " · ")
    }

    private var pageList: some View {
        ScrollView {
            LazyVStack(spacing: TwinSpacing.xs) {
                ForEach(model.detail?.pages ?? []) { page in
                    SelectableRow(title: "P\(page.page)  \(page.part)", selected: page == model.currentPage) {
                        Text(TwinFormat.sec2Time(page.duration)).font(TwinFont.stat).foregroundStyle(TwinTheme.fontGrey)
                    } action: {
                        model.select(page: page)
                    }
                }
            }
            .padding(TwinSpacing.m)
        }
    }

    private var relatedList: some View {
        ScrollView {
            LazyVStack(spacing: TwinSpacing.m) {
                ForEach(model.related) { item in
                    Button {
                        if case .video(let bvid) = item.target { onOpenVideo(bvid) }
                    } label: {
                        RelatedCardView(item: item)
                    }
                    .buttonStyle(.twinPress)
                }
            }
            .padding(TwinSpacing.m)
        }
    }
}

/// 相关推荐的横排卡片，对应 wiliwili `video_card_related.xml`：左封面，右标题与 UP 主、播放数。
struct RelatedCardView: View {
    let item: VideoCardItem
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: TwinSpacing.sPlus) {
            TwinTheme.placeholder
                .frame(width: 150, height: 84)
                .overlay {
                    RemoteImage(url: item.cover, width: 150)
                }
                .overlay(alignment: .bottomTrailing) {
                    Text(item.rightBottomBadge)
                        .font(.system(size: TwinFont.Size.tiny, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, TwinSpacing.xs)
                        .background(TwinTheme.scrim, in: RoundedRectangle(cornerRadius: TwinRadius.badge))
                        .padding(TwinSpacing.xs)
                }
                .clipShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title)
                    .font(TwinFont.cardTitle)
                    .lineLimit(2)
                    .foregroundStyle(hovering ? TwinTheme.bilibiliText : .primary)
                Spacer(minLength: 0)
                Text(item.author).font(TwinFont.caption).foregroundStyle(TwinTheme.fontGrey).lineLimit(1)
                Text("\(item.viewCount) 播放 · \(item.danmakuCount) 弹幕")
                    .font(TwinFont.caption).foregroundStyle(TwinTheme.fontGrey)
            }
            .frame(height: 84)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}
