import SwiftUI
import WebKit

/// YouTube 官方嵌入式播放器；只加载 youtube.com/embed 页面，不在 App 内提取或解密媒体流。
struct YouTubePlayerView: View {
    let videoID: String
    var isMiniPlayer = false
    var initialMusicMode = false
    var onToggleMiniPlayer: (() -> Void)? = nil
    var onPopOutStateChange: ((Bool) -> Void)? = nil
    var onMiniDragChanged: (CGSize) -> Void = { _ in }
    var onMiniDragEnded: (CGSize) -> Void = { _ in }
    let onOpenVideo: (String) -> Void
    /// 返回和 Esc：收成小窗，播放继续。
    let onMinimize: () -> Void
    /// 小窗关闭：停止播放。结束页的返回收成小窗。
    let onClose: () -> Void
    /// 统一数据模型：集中管理详情、评论、频道视频、点赞/订阅与任务取消。
    @State private var model = YouTubePlayerModel()
    /// 官方嵌入播放器的控制器（IFrame Player API）。
    @State private var player = YouTubePlayerController()
    /// 全屏时的独立窗口（播放器网页视图移过去继续播放）。
    @State private var fullScreenWindow: YouTubeFullScreenWindow?
    @State private var tab: Tab = .comments
    @State private var toasts = TwinToastState()
    @State private var showMusicMode = false
    /// 从结束页返回后，再次展开不再重新倒计时。
    @State private var autoplayHeld = false
    @Environment(\.openCard) private var openCard
    @Environment(\.openYouTubeChannel) private var openYouTubeChannel
    @AppStorage(AppSettings.Key.playerStrategy) private var strategyRaw = PlayStrategy.recommend.rawValue
    // 直播聊天
    @State private var chat = YouTubeLiveChatModel()

    /// 与 B 站播放页一致的侧栏：评论 / 相关推荐 / 频道视频 / 播放清单。
    enum Tab: String, CaseIterable, Hashable {
        case chat, comments, related, channel, queue
        var title: String {
            switch self {
            case .chat: "聊天"
            case .comments: "评论"
            case .related: "相关推荐"
            case .channel: "频道视频"
            case .queue: "清单"
            }
        }
    }

    var body: some View {
        Group {
            if isMiniPlayer {
                miniPlayerBody
            } else {
                page
            }
        }
            .onAppear {
                if initialMusicMode { showMusicMode = true }
            }
            .onChange(of: isMiniPlayer) { _, mini in
                if mini {
                    player.fullScreen = false
                    if player.state == 0 { autoplayHeld = true }
                }
            }
            .onChange(of: player.state) { _, state in
                if state == 1 { autoplayHeld = false }
                if state == 0 { continueInMini() }
            }
            .onChange(of: videoID) { _, _ in autoplayHeld = false }
            .onChange(of: player.fullScreen) { _, on in
                if on {
                    guard fullScreenWindow == nil,
                        let screen = (NSApp.keyWindow ?? NSApp.mainWindow)?.screen ?? NSScreen.main
                    else { return }
                    fullScreenWindow = YouTubeFullScreenWindow(content: AnyView(surface(fullScreen: true)), screen: screen)
                } else {
                    fullScreenWindow?.close()
                    fullScreenWindow = nil
                    (NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
                }
            }
            .onChange(of: model.info?.title) { _, _ in fullScreenWindow?.update(AnyView(surface(fullScreen: true))) }
            .onDisappear {
                model.cancelAll()
                player.fullScreen = false
                fullScreenWindow?.close()
                fullScreenWindow = nil
                player.stop()
                chat.stop()
            }
    }

    private func nextCandidate() -> (item: PlaybackNextItem, action: () -> Void)? {
        if let queued = PlayQueueStore.shared.nextAfter(kind: .youtube(id: videoID)) {
            let item = PlaybackNextItem(
                id: queued.id, title: queued.title, subtitle: "播放清单 · 下一首（\(queued.platformLabel)）",
                coverURL: queued.cover, accent: queued.isYouTube ? TwinTheme.youtube : TwinTheme.bilibili)
            return (item, {
                PlayQueueStore.shared.markPlaying(kind: queued.kind)
                openCard(queued.cardItem, handoff: .continued)
            })
        }
        let strategy = PlayStrategy(rawValue: strategyRaw) ?? .recommend
        if strategy.allowsRecommendFallback, let next = model.info?.related.first(where: { !$0.isLive }) {
            let item = PlaybackNextItem(
                id: "yt-\(next.id)", title: next.title, subtitle: "相关推荐 · 下一个",
                coverURL: URL(string: next.thumbnail), accent: TwinTheme.youtube)
            return (item, { onOpenVideo(next.id) })
        }
        return nil
    }

    /// 小窗里播完：有下一项就直接接着播，不把结束页铺进小窗。
    private func continueInMini() {
        guard isMiniPlayer, player.state == 0, !player.isLive, model.info?.isLive != true else { return }
        let strategy = PlayStrategy(rawValue: strategyRaw) ?? .recommend
        guard strategy.autoAdvances else { return }
        nextCandidate()?.action()
    }

    @ViewBuilder
    private func surface(
        fullScreen: Bool, onBack: (() -> Void)? = nil, showsChrome: Bool = true, showsEndScreen: Bool = true, holdsAutoplay: Bool = false
    ) -> some View {
        if YouTubeEmbedView.isValid(videoID) {
            let candidate = nextCandidate()
            YouTubePlayerSurface(
                controller: player, title: model.info?.title ?? "", chapters: model.info?.chapters ?? [],
                mostReplayed: model.info?.mostReplayed ?? [], isLive: model.info?.isLive ?? false,
                nextItem: candidate?.item, onPlayNext: candidate?.action, onClose: onClose,
                onBack: onBack, inFullScreenWindow: fullScreen, showsChrome: showsChrome,
                showsEndScreen: showsEndScreen, holdsAutoplay: holdsAutoplay)
        } else {
            Text("无效的 YouTube 视频编号").foregroundStyle(.white)
        }
    }

    /// 全屏时播放页里的占位（画面已移到全屏窗口）。
    @ViewBuilder
    private var inlineSurface: some View {
        if player.fullScreen {
            ZStack {
                Color.black
                VStack(spacing: TwinSpacing.s) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 24))
                    Text("全屏播放中").font(.system(size: TwinFont.Size.small, weight: .medium))
                }
                .foregroundStyle(TwinTheme.playerTertiaryText)
            }
            .onTapGesture { player.fullScreen = false }
        } else {
            surface(
                fullScreen: false, onBack: isMiniPlayer ? nil : onMinimize,
                showsChrome: !isMiniPlayer, showsEndScreen: !isMiniPlayer, holdsAutoplay: autoplayHeld)
        }
    }

    private var miniPlayerBody: some View {
        MiniPlayerChrome(
            accent: TwinTheme.youtube,
            progress: {
                if player.isLive || model.info?.isLive == true { return nil }
                return MiniPlayerMetrics.playbackFraction(current: player.time, duration: player.duration)
            },
            onTogglePlay: { player.togglePlay() },
            onPopOut: {
                onPopOutStateChange?(true)
                FloatingMiniWindow.shared.showYouTube(
                    controller: player,
                    title: model.info?.title ?? "",
                    onDockBack: { onPopOutStateChange?(false) },
                    onClose: onClose)
            },
            onExpand: { onToggleMiniPlayer?() },
            onClose: onClose,
            onDragChanged: onMiniDragChanged,
            onDragEnded: onMiniDragEnded
        ) {
            inlineSurface
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var page: some View {
        PlayerPageScaffold(onClose: onMinimize, showsBackButton: false) {
            PlayerCard { inlineSurface }
            if let info = model.info {
                details(info)
            } else if let error = model.infoError {
                VStack(alignment: .leading, spacing: TwinSpacing.sPlus) {
                    Text(error).font(TwinFont.body).foregroundStyle(TwinTheme.fontGrey)
                    Button("重试") { loadVideo() }
                        .buttonStyle(.twinPress)
                        .font(.system(size: TwinFont.Size.small, weight: .semibold))
                        .foregroundStyle(TwinTheme.youtubeText)
                        .padding(.horizontal, TwinSpacing.m)
                        .frame(height: 28)
                        .twinCapsule(.tinted(TwinTheme.youtube))
                }
                .playerInfoCard()
            } else {
                TwinSkeletonDetail()
            }
        } side: {
            SidePanelTabs(tabs: tabs, selection: $tab, title: \.title)
            switch tab {
            case .chat:
                LiveChatPanel(
                    messages: chat.messages, accent: TwinTheme.youtube,
                    emptyText: chat.failed ? "聊天加载失败，稍后重试…" : "正在连接直播聊天…", showsHeader: false)
            case .comments: commentsList
            case .related: videoList(model.info?.related ?? [], onAppearLast: nil)
            case .channel: videoList(model.channelVideos, onAppearLast: { model.loadMoreChannel() }, error: model.channelError)
            case .queue:
                let current = model.info.map {
                    PlayQueueItem(
                        kind: .youtube(id: videoID), title: $0.title, author: $0.channel,
                        coverURL: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg")
                }
                PlayQueuePanel(currentItem: current) { openCard($0) }
            }
        }
        .twinToast(toasts)
        .onReceive(NotificationCenter.default.publisher(for: .twinToggleMusicMode)) { _ in
            showMusicMode.toggle()
        }
        .overlay {
            if showMusicMode {
                let candidate = nextCandidate()
                MusicModeView(
                    title: model.info?.title ?? "",
                    artist: model.info?.channel ?? "",
                    coverURL: URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"),
                    accent: TwinTheme.youtube,
                    platformLabel: "YouTube",
                    isPlaying: player.isPlaying,
                    currentTime: player.time,
                    duration: player.duration,
                    volume: player.volume / 100.0,
                    isMuted: player.muted,
                    subtitleTracks: [],
                    externalBilingualDoc: player.bilingualDocument,
                    audioOnly: nil,
                    onTogglePlay: { player.togglePlay() },
                    onSeek: { player.seek(to: $0) },
                    onPrev: nil,
                    onNext: candidate?.action,
                    onSetVolume: { player.setVolume($0 * 100.0) },
                    onToggleMute: { player.setMuted(!player.muted) },
                    onToggleAudioOnly: nil,
                    onClose: { showMusicMode = false }
                )
                .transition(.opacity)
            }
        }
        .animation(TwinMotion.quick, value: showMusicMode)
        .task(id: videoID) { loadVideo() }
        .onChange(of: tab) { _, t in if t == .channel, model.channelVideos.isEmpty { model.loadMoreChannel() } }
    }

    private func loadVideo() {
        player.onOpenVideo = onOpenVideo
        player.onNotice = { showToast($0) }
        chat.stop()
        if YouTubeEmbedView.isValid(videoID) {
            player.nowPlayingTitle = ""
            player.nowPlayingArtist = ""
            player.load(videoID)
        }
        model.load(videoID: videoID) { fetched in
            player.nowPlayingTitle = fetched.title
            player.nowPlayingArtist = fetched.channel
            player.syncNowPlaying()
            NowPlaying.onNext = { nextCandidate()?.action() }
            if !fetched.channel.isEmpty {
                InterestStore.shared.record(
                    WatchEvent(platform: .youtube, id: videoID, author: fetched.channel, authorID: fetched.channelID))
            }
            if let token = fetched.liveChatToken {
                tab = .chat
                chat.onMessage = { [player] in player.danmaku.push($0) }
                chat.start(token)
            } else if tab == .chat {
                tab = .comments
            }
        }
    }

    /// 直播（有聊天）时第一个分页是聊天，否则是评论。
    private var tabs: [Tab] {
        model.info?.liveChatToken != nil ? [.chat, .related, .channel, .queue] : [.comments, .related, .channel, .queue]
    }

    // MARK: 左栏

    @ViewBuilder
    private func details(_ info: YouTubeWatchInfo) -> some View {
        PlayerTitle(text: info.title, liveBadge: info.isLive, liveAccent: TwinTheme.youtube)
        PlayerMetaRow(items: [
            .init(icon: info.isLive ? "lucide-radio" : "lucide-eye", text: info.views),
            .init(icon: "lucide-calendar", text: info.date),
            .init(icon: "lucide-hash", text: videoID),
        ])
        // 宽度够时频道与操作按钮同一行，不够时上下排列（与 B 站播放页相同）。
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center) {
                creator(info)
                Spacer(minLength: 16)
                actions(info)
            }
            VStack(alignment: .leading, spacing: TwinSpacing.m) {
                creator(info)
                actions(info)
            }
        }
        VStack(alignment: .leading, spacing: TwinSpacing.sPlus) {
            Label("简介", systemImage: "text.alignleft").font(TwinFont.sectionTitle)
            if !info.description.isEmpty {
                RichDescription(text: info.description, accent: TwinTheme.youtube, onSeek: { player.seek(to: $0); player.play() })
            } else {
                Text("没有写简介").font(TwinFont.body).foregroundStyle(.tertiary)
            }
            if !info.chapters.isEmpty { chapterList(info.chapters) }
            VideoBookmarksSection(
                videoKey: "yt:\(videoID)",
                videoTitle: info.title,
                accent: TwinTheme.youtube,
                currentTime: { player.time },
                onSeek: { player.seek(to: $0); player.play() },
                onNotice: { showToast($0) }
            )
        }
        .playerInfoCard()
        statTiles(info)
    }

    /// 章节：与 B 站“分段”相同的列表，点击从该处播放（嵌入页通过 start 参数跳转）。
    private func chapterList(_ chapters: [YouTubeChapter]) -> some View {
        VStack(alignment: .leading, spacing: TwinSpacing.xs) {
            Label("章节", systemImage: "list.bullet.rectangle").font(.system(size: TwinFont.Size.small, weight: .semibold))
            ForEach(chapters, id: \.start) { c in
                Button {
                    player.seek(to: Double(c.start))
                    player.play()
                } label: {
                    HStack(spacing: TwinSpacing.s) {
                        Text(TwinFormat.sec2Time(c.start))
                            .font(.system(size: TwinFont.Size.small, weight: .medium, design: .monospaced))
                            .foregroundStyle(TwinTheme.youtubeText)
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

    private func creator(_ info: YouTubeWatchInfo) -> some View {
        CreatorRow(
            avatar: URL(string: info.channelAvatar), name: info.channel, subtitle: info.subscribers,
            accent: TwinTheme.youtube,
            following: info.channelID.isEmpty ? nil : model.isSubscribed,
            followLabel: "+ 订阅", followingLabel: "已订阅",
            onOpen: info.channelID.isEmpty ? nil : {
                openYouTubeChannel(
                    YouTubeChannelRoute(
                        id: info.channelID, name: info.channel, avatar: info.channelAvatar,
                        subscribers: info.subscribers))
            },
            onToggleFollow: info.channelID.isEmpty ? nil : { toggleSubscribe() })
    }

    /// 点赞（应用内直调接口）、评论、分享（复制链接）、加入播放清单；全部在应用内完成，不跳转浏览器。
    private func actions(_ info: YouTubeWatchInfo) -> some View {
        let inQueue = PlayQueueStore.shared.contains(id: PlayQueueItem.canonicalID(for: .youtube(id: videoID)))
        return HStack(spacing: TwinSpacing.mPlus) {
            PlayerActionButton(
                icon: "lucide-thumbs-up", fallback: "hand.thumbsup",
                label: info.likes.isEmpty ? (model.isLiked ? "已赞" : "点赞") : info.likes,
                active: model.isLiked, accent: TwinTheme.youtube
            ) { toggleLike() }
            .help(model.isLiked ? "取消点赞" : "点赞")
            PlayerActionButton(icon: "lucide-message-circle", fallback: "bubble.left", label: model.commentCount.isEmpty ? "评论" : model.commentCount,
                               accent: TwinTheme.youtube) { tab = .comments }
            PlayerActionButton(icon: "lucide-share-2", fallback: "square.and.arrow.up", label: "分享", accent: TwinTheme.youtube) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("https://youtu.be/\(videoID)", forType: .string)
                showToast("已复制视频链接")
            }
            .help("复制视频链接")
            PlayerActionButton(
                icon: "lucide-music", fallback: "music.note", label: "听歌",
                active: showMusicMode, accent: TwinTheme.youtube
            ) { showMusicMode = true }
            .help("音乐模式与同步双语歌词（⌘⇧M）")
            if let onToggleMiniPlayer {
                PlayerActionButton(
                    icon: "lucide-picture-in-picture-2", fallback: "pip.enter", label: "小窗",
                    accent: TwinTheme.youtube
                ) { onToggleMiniPlayer() }
                .help("收起为应用内小窗，继续浏览找视频（⌘⇧I）")
            }
            PlayerActionButton(
                icon: "lucide-list-plus", fallback: "text.badge.plus",
                label: inQueue ? "已在清单" : "加入清单",
                active: inQueue, accent: TwinTheme.youtube
            ) { toggleQueue(info) }
            .help(inQueue ? "从播放清单移除" : "加入播放清单")
        }
    }

    private func statTiles(_ info: YouTubeWatchInfo) -> some View {
        PlayerStatGrid(items: [
            .init(icon: info.isLive ? "lucide-radio" : "lucide-play", title: info.isLive ? "正在观看" : "播放", value: Self.compact(info.views)),
            .init(icon: "lucide-thumbs-up", title: "点赞", value: Self.compact(info.likes)),
            .init(icon: "lucide-message-square-text", title: "评论", value: Self.compact(model.commentCount)),
            .init(icon: "lucide-users", title: "订阅者", value: Self.compact(info.subscribers)),
            .init(icon: "lucide-calendar", title: "发布", value: info.date),
        ].filter { !$0.value.isEmpty }, accent: TwinTheme.youtube)
    }

    /// “1,234,567次观看” → “1,234,567”；去掉单位词，让数据卡片更整齐。
    private static func compact(_ text: String) -> String {
        text.replacingOccurrences(of: "次观看", with: "").replacingOccurrences(of: "位订阅者", with: "")
            .replacingOccurrences(of: " views", with: "").replacingOccurrences(of: " subscribers", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    private func toggleLike() {
        Task {
            if let result = await model.toggleLike() {
                toasts.show(result.message, kind: result.isError ? .error : .info)
            }
        }
    }

    private func toggleSubscribe() {
        Task {
            if let result = await model.toggleSubscribe() {
                toasts.show(result.message, kind: result.isError ? .error : .info)
            }
        }
    }

    private func toggleQueue(_ info: YouTubeWatchInfo) {
        let kind: PlayQueueItem.Kind = .youtube(id: videoID)
        if let existing = PlayQueueStore.shared.items.first(where: { $0.kind == kind }) {
            PlayQueueStore.shared.remove(id: existing.id)
            showToast("已从播放清单移除")
        } else {
            PlayQueueStore.shared.append(PlayQueueItem(
                kind: kind, title: info.title, author: info.channel,
                coverURL: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"))
            showToast("已加入播放清单")
        }
    }

    private func showToast(_ text: String) { toasts.show(text) }

    // MARK: 侧栏

    private var commentsList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: TwinSpacing.mPlus) {
                if !model.commentCount.isEmpty {
                    Text("评论 \(model.commentCount)").font(TwinFont.sectionTitle)
                }
                ForEach(model.comments) { c in
                    YouTubeCommentRow(comment: c, onSeek: { player.seek(to: $0); player.play() })
                        .onAppear { if c.id == model.comments.last?.id { model.loadMoreComments() } }
                }
                if model.loadingComments {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                } else if let error = model.commentsError {
                    VStack(spacing: TwinSpacing.s) {
                        Text(error).font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey)
                        Button("重试") { model.loadMoreComments() }.buttonStyle(.twinPress).foregroundStyle(TwinTheme.youtubeText)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, TwinSpacing.l)
                } else if model.comments.isEmpty {
                    Text(model.info == nil ? "" : !(model.info?.liveChatNotice ?? "").isEmpty ? model.info!.liveChatNotice
                        : (model.info?.commentsToken == nil ? "评论已关闭" : "还没有评论"))
                        .font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey)
                        .frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding(TwinSpacing.mPlus)
        }
    }

    private func videoList(_ videos: [YouTubeVideo], onAppearLast: (() -> Void)?, error: String? = nil) -> some View {
        ScrollView {
            LazyVStack(spacing: TwinSpacing.m) {
                ForEach(videos, id: \.id) { video in
                    Button { onOpenVideo(video.id) } label: { YouTubeRelatedCard(video: video) }
                        .buttonStyle(.twinPress)
                        .onAppear { if video.id == videos.last?.id { onAppearLast?() } }
                }
                if tab == .channel, model.loadingChannel {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                } else if let error {
                    VStack(spacing: TwinSpacing.s) {
                        Text(error).font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey)
                        if let onAppearLast {
                            Button("重试", action: onAppearLast).buttonStyle(.twinPress).foregroundStyle(TwinTheme.youtubeText)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, TwinSpacing.l)
                }
            }
            .padding(TwinSpacing.m)
        }
    }
}

/// 一条 YouTube 评论：头像、名字、时间、正文（时间点可点击跳转）、点赞与回复数。与 B 站评论行同样的排版。
private struct YouTubeCommentRow: View {
    let comment: YouTubeComment
    let onSeek: (Double) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: TwinSpacing.sPlus) {
            RemoteImage(url: URL(string: comment.avatar), width: 64)
                .background(TwinTheme.placeholder)
                .frame(width: 32, height: 32)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: TwinSpacing.xs) {
                HStack(spacing: 6) {
                    Text(comment.author).font(.system(size: TwinFont.Size.small, weight: .medium)).foregroundStyle(TwinTheme.fontGrey)
                        .lineLimit(1)
                    Text(comment.published).font(TwinFont.caption).foregroundStyle(.tertiary)
                }
                RichDescription(text: comment.text, accent: TwinTheme.youtube, collapsedLines: 6, onSeek: onSeek)
                HStack(spacing: TwinSpacing.mPlus) {
                    if !comment.likes.isEmpty {
                        Label(comment.likes, systemImage: "hand.thumbsup").labelStyle(.titleAndIcon)
                    }
                    if !comment.replies.isEmpty, comment.replies != "0" {
                        Label("\(comment.replies) 条回复", systemImage: "bubble.left")
                    }
                }
                .font(TwinFont.caption)
                .foregroundStyle(TwinTheme.fontGrey)
            }
            Spacer(minLength: 0)
        }
    }
}

/// WKWebView 只承载官方播放器页面；导航限制在 YouTube/Google 相关来源，避免嵌入页被跳转成任意网页。
private struct YouTubeRelatedCard: View {
    let video: YouTubeVideo

    var body: some View {
        HStack(alignment: .top, spacing: TwinSpacing.sPlus) {
            RemoteImage(url: URL(string: video.thumbnail), width: 150)
                .background(TwinTheme.placeholder)
            .frame(width: 150, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                Text(video.title).font(TwinFont.cardTitle).lineLimit(2)
                Spacer(minLength: 0)
                Text(video.channel).font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey).lineLimit(1)
                Text([video.views, video.published].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(TwinFont.meta).foregroundStyle(TwinTheme.fontGrey).lineLimit(1)
            }
            .frame(height: 84, alignment: .top)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// YouTube 直播聊天：按接口建议的间隔拉取；一批消息在这段间隔里逐条放出，避免每隔几秒一下子涌入一堆。
@MainActor
@Observable
final class YouTubeLiveChatModel {
    private(set) var messages: [LiveDanmakuMessage] = []
    private(set) var failed = false
    @ObservationIgnored private var task: Task<Void, Never>?
    /// 新到的一条消息（不含刚连上时补的历史消息）。播放页用它把聊天推成画面上的弹幕。
    @ObservationIgnored var onMessage: ((LiveDanmakuMessage) -> Void)?

    func start(_ token: String) {
        stop()
        task = Task { [weak self] in await self?.run(token) }
    }

    func stop() {
        task?.cancel()
        task = nil
        messages = []
        failed = false
    }

    private func run(_ first: String) async {
        var token: String? = first
        var initial = true
        while let current = token, !Task.isCancelled {
            guard let batch = try? await YouTubeAPI.liveChat(continuation: current) else {
                failed = true
                try? await Task.sleep(for: .seconds(5))
                continue
            }
            failed = false
            token = batch.next
            let wait = Double(min(max(batch.timeoutMs, 1000), 10000)) / 1000
            if initial || batch.messages.isEmpty {
                initial = false
                // 刚连上时的这一批是历史消息：只进聊天列表，不当弹幕飘（否则一打开就涌出几十条）。
                append(batch.messages.suffix(60))
                try? await Task.sleep(for: .seconds(wait))
                continue
            }
            let step = wait / Double(batch.messages.count)
            for m in batch.messages {
                guard !Task.isCancelled else { return }
                append([m])
                // 屏蔽词对聊天弹幕同样生效（和哔哩哔哩直播一致）。
                if !DanmakuFilter.cachedRules().blocks(m.text) { onMessage?(m) }
                try? await Task.sleep(for: .seconds(step))
            }
        }
    }

    private func append(_ new: some Collection<LiveDanmakuMessage>) {
        guard !new.isEmpty else { return }
        messages.append(contentsOf: new)
        if messages.count > 200 { messages.removeFirst(messages.count - 200) }
    }
}
