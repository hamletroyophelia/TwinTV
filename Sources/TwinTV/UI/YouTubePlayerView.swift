import SwiftUI
import WebKit

/// YouTube 官方嵌入式播放器；只加载 youtube.com/embed 页面，不在 App 内提取或解密媒体流。
struct YouTubePlayerView: View {
    let videoID: String
    var startTime: Double? = nil
    var isMiniPlayer = false
    var isPoppedOut = false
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
    @Environment(\.openURL) private var openURL
    @State private var library = YouTubeLibrary.shared
    @State private var account = YouTubeAccount.shared
    @State private var countdown = 0
    /// 从结束页返回后，再次展开不再重新倒计时。
    @State private var autoplayHeld = false
    @Environment(\.openCard) private var openCard
    @Environment(\.openYouTubeChannel) private var openYouTubeChannel
    @AppStorage(AppSettings.Key.playerStrategy) private var strategyRaw = PlayStrategy.recommend.rawValue
    // 直播聊天
    @State private var chat = YouTubeLiveChatModel()

    /// 与 B 站播放页一致的侧栏：评论 / 相关推荐 / 频道视频 / 播放清单。
    enum Tab: String, CaseIterable, Hashable {
        case chat, comments, channel, queue
        var title: String {
            switch self {
            case .chat: "聊天"
            case .comments: "评论"
            case .channel: "频道视频"
            case .queue: "清单"
            }
        }
    }

    var body: some View {
        ZStack {
            if isMiniPlayer { miniPlayerBody } else { page }
        }
        .task(id: videoID) {
            loadVideo()
            if isPoppedOut && isMiniPlayer && !player.borrowed { popOut() }
        }
        .onChange(of: isMiniPlayer) { _, mini in
            player.onPopOut = { popOut() }
            if mini { player.fullScreen = false }
            player.checkVisibility()
            updateChat()
        }
        .onReceive(NotificationCenter.default.publisher(for: .twinAddBookmark)) { _ in
            guard PlaybackCenter.shared.isOwner(player), !player.isLive else { return }
            guard player.ready, player.errorCode == nil else { showToast("播放器尚未就绪"); return }
            showToast(BookmarkStore.shared.mark(key: "yt:\(videoID)", title: model.info?.title ?? videoID, time: player.time))
        }
        .onChange(of: library.revision) { model.syncLocalLists(library) }
        .onChange(of: account.scope) { _, _ in
            // Never associate a video that was already playing with a newly signed-in user.
            player.stop()
            chat.stop()
            onClose()
        }
        .onChange(of: player.state) { _, state in if state == 1 { autoplayHeld = false } }
        .task(id: autoplayKey) { await continuePlayback() }
        .onChange(of: player.fullScreen) { _, on in
            player.beginTransfer()
            if on {
                guard fullScreenWindow == nil,
                      let screen = (NSApp.keyWindow ?? NSApp.mainWindow)?.screen ?? NSScreen.main else { return }
                fullScreenWindow = YouTubeFullScreenWindow(content: AnyView(surface), screen: screen)
            } else {
                fullScreenWindow?.close()
                fullScreenWindow = nil
                (NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
            }
            player.checkVisibility()
            updateChat()
        }
        .onChange(of: tab) { _, t in
            if t == .channel, model.channelVideos.isEmpty { model.loadMoreChannel() }
            updateChat()
        }
        .onDisappear {
            model.cancelAll()
            if player.borrowed { FloatingMiniWindow.shared.dismiss() }
            fullScreenWindow?.close()
            fullScreenWindow = nil
            player.stop()
            chat.stop()
        }
    }

    private var autoplayKey: String {
        let queue = PlayQueueStore.shared
        return "\(videoID)-\(player.state)-\(strategyRaw)-\(queue.nextAfter(kind: .youtube(id: videoID))?.id ?? "")-\(autoplayHeld)"
    }

    private func continuePlayback() async {
        countdown = 0
        guard player.state == 0, !player.isLive, !autoplayHeld else { return }
        let strategy = PlayStrategy(rawValue: strategyRaw) ?? .recommend
        if strategy == .loop {
            player.seek(to: 0)
            player.play()
            return
        }
        guard strategy.autoAdvances, let next = nextCandidate() else { return }
        if !isMiniPlayer, !player.fullScreen {
            for remaining in (1...5).reversed() {
                countdown = remaining
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        guard !Task.isCancelled, player.state == 0, !autoplayHeld else { return }
        countdown = 0
        next.action()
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
        return nil
    }

    @ViewBuilder private var surface: some View {
        if YouTubeEmbedView.isValid(videoID) {
            YouTubeEmbedView(controller: player).frame(minWidth: 200, minHeight: 200)
        } else {
            Text("无效的 YouTube 视频编号").foregroundStyle(.white)
        }
    }

    @ViewBuilder private var inlineSurface: some View {
        if player.fullScreen {
            Button("退出全屏") { player.fullScreen = false }.buttonStyle(.bordered)
        } else { surface }
    }

    private var miniPlayerBody: some View {
        VStack(spacing: 0) {
            HStack(spacing: TwinSpacing.s) {
                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                Text(model.info?.title ?? "YouTube").font(TwinFont.label).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                        .onChanged { onMiniDragChanged($0.translation) }
                        .onEnded { onMiniDragEnded($0.translation) })
                Button { popOut() } label: { Image(systemName: "pip.enter") }.twinIconLabel("弹出独立小窗")
                Button { onToggleMiniPlayer?() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .twinIconLabel("展开播放页")
                Button(action: onClose) { Image(systemName: "xmark") }.twinIconLabel("关闭播放")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, TwinSpacing.m)
            .frame(height: MiniPlayerMetrics.youtubeBar)
            .background(.regularMaterial)
            inlineSurface.frame(width: MiniPlayerMetrics.width, height: MiniPlayerMetrics.height)
        }
        .twinShadow(.card)
    }

    private func popOut() {
        guard !player.borrowed else { FloatingMiniWindow.shared.dockBack(); return }
        player.fullScreen = false
        player.beginTransfer()
        if !isMiniPlayer { onMinimize() }
        onPopOutStateChange?(true)
        FloatingMiniWindow.shared.showYouTube(
            controller: player, title: model.info?.title ?? "YouTube",
            onDockBack: { onPopOutStateChange?(false); player.checkVisibility() }, onClose: onClose)
    }

    private var toolbar: some View {
        HStack(spacing: TwinSpacing.s) {
            TwinBackButton(action: onMinimize)
            Label("YouTube", systemImage: "play.rectangle.fill").font(TwinFont.sectionTitle)
                .foregroundStyle(TwinTheme.youtubeText)
            Spacer()
            Link("在 YouTube 打开", destination: URL(string: "https://www.youtube.com/watch?v=\(videoID)")!)
                .font(TwinFont.label)
            TwinIconButton(systemImage: "pip.enter", help: "收起为小窗", action: onMinimize)
            TwinIconButton(systemImage: "arrow.up.left.and.arrow.down.right", help: "全屏播放") {
                player.fullScreen.toggle()
            }
            TwinIconButton(systemImage: "xmark", help: "关闭播放", action: onClose)
        }
        .padding(.leading, 76)
        .padding(.horizontal, TwinSpacing.m)
        .padding(.top, TwinSpacing.s)
    }

    private var page: some View {
        VStack(spacing: 0) {
            toolbar
            PlayerPageScaffold(onClose: onMinimize, showsBackButton: false) {
                Color.black.aspectRatio(16 / 9, contentMode: .fit)
                    .overlay { inlineSurface }
                    .onScrollVisibilityChange(threshold: 0.5) { _ in player.checkVisibility() }
                belowVideo
                if let message = toasts.current {
                    Label(message.text, systemImage: message.systemImage ?? "info.circle")
                        .font(TwinFont.small).foregroundStyle(.secondary).lineLimit(2)
                        .accessibilityElement(children: .combine)
                }
                if let info = model.info { details(info) }
                else if let error = model.infoError {
                    HStack {
                        Text(error).font(TwinFont.body).foregroundStyle(.secondary)
                        Button("重试资料") { loadVideo() }
                    }.playerInfoCard()
                } else { TwinSkeletonDetail() }
            } side: {
                SidePanelTabs(tabs: tabs, selection: $tab, title: \.title)
                switch tab {
                case .chat:
                    if let error = chat.error {
                        Text(error).font(TwinFont.small).foregroundStyle(.secondary)
                        Button("重新连接") { updateChat() }
                    }
                    LiveChatPanel(messages: chat.messages, accent: TwinTheme.youtube,
                                  emptyText: chat.ended ? "直播聊天已结束" : "暂无直播消息", showsHeader: false)
                case .comments:
                    if account.dataAvailable {
                        commentsList
                    } else {
                        YouTubeAccessNotice(message: "查看评论需要连接 YouTube Data API。", path: "watch?v=\(videoID)")
                    }
                case .channel:
                    if let info = model.info, info.channelID.isEmpty {
                        YouTubeAccessNotice(message: "此视频未提供公开频道 ID。", path: "watch?v=\(videoID)", offersSetup: false)
                    } else {
                        videoList(model.channelVideos, onAppearLast: { model.loadMoreChannel() }, error: model.channelError)
                    }
                case .queue:
                    let current = PlayQueueItem(kind: .youtube(id: videoID), title: model.info?.title ?? "YouTube · \(videoID)",
                                                author: model.info?.channel ?? "",
                                                coverURL: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg")
                    PlayQueuePanel(currentItem: current) { openCard($0) }
                }
            }
        }
        .background(TwinTheme.background)
    }

    @ViewBuilder private var belowVideo: some View {
        if let error = player.errorCode {
            HStack(spacing: TwinSpacing.s) {
                Text(Self.errorText(error)).font(TwinFont.small).foregroundStyle(.secondary)
                Spacer()
                Button("重试播放") { player.reload() }
                Link("在 YouTube 打开", destination: URL(string: "https://www.youtube.com/watch?v=\(videoID)")!)
            }
        } else if player.blocked {
            Text("请点击播放器中的播放按钮开始观看。").font(TwinFont.small).foregroundStyle(.secondary)
        } else if countdown > 0, let next = nextCandidate() {
            HStack {
                Text("\(countdown) 秒后播放「\(next.item.title)」").font(TwinFont.label).lineLimit(1)
                Spacer()
                Button("取消") { autoplayHeld = true }
                Button("立即播放", action: next.action)
            }
        }
    }

    static func errorText(_ code: Int) -> String {
        switch code {
        case 2: "视频编号无效。"
        case 100: "视频已删除，或仅允许特定账号观看。"
        case 101, 150: "发布者未允许嵌入播放。"
        case 153: "YouTube 无法确认嵌入来源，请检查网络或隐私设置。"
        default: "播放器加载失败，请检查网络后重试。"
        }
    }

    private func loadVideo() {
        player.openExternalLink = { [openURL] url in openURL(url) }
        player.onPopOut = { popOut() }
        player.onNotice = { showToast($0) }
        player.onNext = { nextCandidate()?.action() }
        chat.stop()
        player.load(videoID, start: startTime)
        let scope = account.scope
        model.load(videoID: videoID) { fetched in
            guard scope == account.scope else { return }
            player.nowPlayingTitle = fetched.title
            player.nowPlayingArtist = fetched.channel
            player.isLive = fetched.isLive
            player.syncNowPlaying()
            library.remember(id: videoID, title: fetched.title, channel: fetched.channel, channelID: fetched.channelID)
            if !fetched.channel.isEmpty {
                InterestStore.shared.record(
                    WatchEvent(platform: .youtube, id: videoID, author: fetched.channel, authorID: fetched.channelID), scope: scope)
            }
            if fetched.liveChatToken != nil { tab = .chat }
            else if tab == .chat { tab = .comments }
            else if tab == .comments, !account.dataAvailable, !fetched.channelID.isEmpty { tab = .channel }
            if tab == .channel, model.channelVideos.isEmpty { model.loadMoreChannel() }
            updateChat()
        }
    }

    private func updateChat() {
        guard !isMiniPlayer, !player.fullScreen, tab == .chat, let chatToken = model.info?.liveChatToken else {
            chat.stop()
            return
        }
        chat.start(chatToken)
    }

    private var tabs: [Tab] {
        model.info?.liveChatToken != nil ? [.chat, .channel, .queue] : [.comments, .channel, .queue]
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
                Text(account.dataAvailable ? "没有写简介" : "完整简介可在 YouTube 查看。").font(TwinFont.body).foregroundStyle(.tertiary)
            }
            if !info.chapters.isEmpty { chapterList(info.chapters) }
            if !info.isLive {
                VideoBookmarksSection(
                    videoKey: "yt:\(videoID)",
                    videoTitle: info.title,
                    accent: TwinTheme.youtube,
                    currentTime: { player.time },
                    onSeek: { player.seek(to: $0); player.play() },
                    onNotice: { showToast($0) }
                )
            }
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
            followLabel: "本机关注", followingLabel: "已关注",
            onOpen: info.channelID.isEmpty ? nil : {
                openYouTubeChannel(
                    YouTubeChannelRoute(
                        id: info.channelID, name: info.channel, avatar: info.channelAvatar,
                        subscribers: info.subscribers))
            },
            onToggleFollow: info.channelID.isEmpty ? nil : { toggleSubscribe() })
    }

    private func actions(_ info: YouTubeWatchInfo) -> some View {
        let inQueue = PlayQueueStore.shared.contains(id: PlayQueueItem.canonicalID(for: .youtube(id: videoID)))
        let later = library.contains(videoID, in: .later)
        return HStack(spacing: TwinSpacing.m) {
            PlayerActionButton(icon: "lucide-star", fallback: "star", label: model.isLiked ? "已收藏" : "收藏",
                               active: model.isLiked, accent: TwinTheme.youtube) { toggleLike() }
                .help("本机收藏")
            PlayerActionButton(icon: "lucide-clock", fallback: "clock", label: later ? "已加入" : "稍后看",
                               active: later, accent: TwinTheme.youtube) {
                library.set(videoID, in: .later, enabled: !later)
                showToast(later ? "已移出本机稍后观看" : "已加入本机稍后观看")
            }
            .help("本机稍后观看")
            PlayerActionButton(icon: "lucide-share-2", fallback: "square.and.arrow.up", label: "分享", accent: TwinTheme.youtube) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("https://youtu.be/\(videoID)", forType: .string)
                showToast("已复制视频链接")
            }
            .help("复制视频链接")
            PlayerActionButton(icon: "lucide-list-plus", fallback: "text.badge.plus", label: inQueue ? "已在清单" : "加入清单",
                               active: inQueue, accent: TwinTheme.youtube) { toggleQueue(info) }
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

/// Poll only while the chat pane is visible. Do not shorten YouTube's minimum interval.
@MainActor @Observable
final class YouTubeLiveChatModel {
    typealias Loader = @Sendable (String) async throws -> YouTubeLiveChatBatch
    private(set) var messages: [LiveDanmakuMessage] = []
    private(set) var ended = false
    private(set) var error: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var active: String?
    private let load: Loader

    init(load: @escaping Loader = { try await YouTubeAPI.liveChat(continuation: $0) }) { self.load = load }
    static func interval(_ ms: Int) -> Double { max(2, Double(ms) / 1000) }

    func start(_ token: String) {
        if active == token, task != nil, error == nil { return }
        stop()
        active = token
        let loader = load
        task = Task { [weak self] in
            var cursor: String? = token
            while let current = cursor, !Task.isCancelled {
                do {
                    let batch = try await loader(current)
                    guard !Task.isCancelled, let self else { return }
                    messages.append(contentsOf: batch.messages.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                    if messages.count > 300 { messages.removeFirst(messages.count - 300) }
                    cursor = batch.next
                    guard cursor != nil else { ended = true; return }
                    try await Task.sleep(for: .seconds(Self.interval(batch.timeoutMs)))
                } catch {
                    guard !Task.isCancelled, !error.isCancellation else { return }
                    self?.error = (error as? BiliError)?.message ?? "直播聊天连接已中断。"
                    return
                }
            }
        }
    }
    func stop() {
        task?.cancel()
        task = nil
        messages = []
        active = nil
        error = nil
        ended = false
    }
}
