import AppKit
import SwiftUI

/// 双平台分组导航。折叠侧栏只改变内容宽度，保留各页位置与播放会话。
struct MainView: View {
    /// 侧栏栏目：哔哩哔哩、YouTube 与独立的双平台音乐空间。
    enum Section: String, Hashable, CaseIterable {
        case home, dynamic, mine, ytHome, ytSubscriptions, ytLibrary, music

        var isYouTube: Bool { [.ytHome, .ytSubscriptions, .ytLibrary].contains(self) }
        var isMusic: Bool { self == .music }

        func isEnabled(bilibili: Bool, youtube: Bool) -> Bool {
            if isMusic { return bilibili || youtube }
            return isYouTube ? youtube : bilibili
        }

        func enabledDestination(bilibili: Bool, youtube: Bool) -> Self {
            if isEnabled(bilibili: bilibili, youtube: youtube) { return self }
            return youtube ? .ytHome : .home
        }

        var fallback: String {
            switch self {
            case .home: "house"
            case .dynamic: "sparkles.rectangle.stack"
            case .mine: "person"
            case .ytHome: "play.rectangle"
            case .ytSubscriptions: "rectangle.stack.badge.play"
            case .ytLibrary: "clock.arrow.circlepath"
            case .music: "music.note"
            }
        }

        var title: String {
            switch self {
            case .home, .ytHome: "首页"
            case .dynamic: "动态"
            case .mine: "我的"
            case .ytSubscriptions: "订阅"
            case .ytLibrary: "媒体库"
            case .music: "音乐"
            }
        }

        /// 选中色：哔哩哔哩用 B 站粉，YouTube 用 YouTube 红，一眼区分两个来源。
        var accent: Color { isYouTube ? TwinTheme.youtube : TwinTheme.bilibili }
    }

    enum NavigationDestination: Equatable {
        case section(Section)
        case queue
        case downloads
    }

    static func resolveNavigation(_ raw: String, bilibiliOn: Bool, youtubeOn: Bool) -> NavigationDestination? {
        switch raw {
        case "home": return bilibiliOn ? .section(.home) : nil
        case "dynamic": return bilibiliOn ? .section(.dynamic) : nil
        case "mine": return bilibiliOn ? .section(.mine) : nil
        case "youtube", "ytHome": return youtubeOn ? .section(.ytHome) : nil
        case "ytSubscriptions": return youtubeOn ? .section(.ytSubscriptions) : nil
        case "ytLibrary": return youtubeOn ? .section(.ytLibrary) : nil
        case "music": return (bilibiliOn || youtubeOn) ? .section(.music) : nil
        case "queue": return .queue
        case "downloads": return bilibiliOn ? .downloads : nil
        default: return nil
        }
    }

    @Binding var incomingURL: URL?
    var waitingForAccounts: Set<RecPlatform> = []

    /// A cold launch via twintv:// must not start a guest playback just before
    /// credentials are loaded. The other platform may still be awaiting approval.
    static func readyLink(_ url: URL?, waitingFor accounts: Set<RecPlatform>) -> URL? {
        guard let url, let match = LinkRouter.parse(url) else { return nil }
        let platform: RecPlatform
        if case .youtube = match.target { platform = .youtube } else { platform = .bilibili }
        return accounts.contains(platform) ? nil : url
    }
    @Environment(\.openSettings) private var openSettings
    @State private var section: Section = Section(
        rawValue: UserDefaults.standard.string(forKey: GeneralSettings.launchSectionKey) ?? "") ?? .home
    /// 打开过的栏目保持存活：切回去时内容、滚动位置都还在，不重新请求。
    @State private var visited: Set<Section> = []
    @AppStorage(SidebarLayout.collapsedKey) private var sidebarCollapsed = false
    @State private var disabledPlatform: String?
    /// 正在播放的视频。全屏页盖住窗口；返回后收成角落里的小窗，播放不中断。
    @State private var playing: String?
    @State private var playingYouTube: String?
    @State private var startTime: Double?
    @State private var initialPart: Int?
    @State private var downloadCID: UInt64?
    @State private var playbackRevision = 0
    @State private var miniPlayer = false
    /// 是否已弹出为应用外独立悬浮窗（`FloatingMiniWindow`），弹出时隐藏主窗口内小窗但保持播放模型存活。
    @State private var miniPoppedOut = false
    /// 相对右下角边距的偏移。拖动中的增量在 `miniDrag`，松手后吸到最近的角。
    @State private var miniOffset = CGSize.zero
    @State private var miniDrag = CGSize.zero
    @State private var miniContainer = CGSize.zero
    @State private var startInMusicMode = false
    @State private var searching = false
    @State private var searchSeed = ""
    @State private var homeTab: HomeTabView.Tab = .recommend
    @State private var mineTab: MineTabView.Tab = .history
    @State private var showCommandPalette = false
    @State private var showOpenLink = false
    @State private var shortLink: VideoCardItem?
    @State private var showDownloads = false
    @State private var showQueue = false
    /// 正在查看的一组图片（评论里点图片打开），盖在所有页面之上。
    @State private var viewingImages: ImageViewerState?
    @State private var downloads = DownloadManager.shared
    @State private var playQueue = PlayQueueStore.shared
    @State private var playingSeason: (id: UInt64, epID: UInt64?)?
    @State private var playingLive: (id: Int, title: String)?
    /// 正在查看的 UP 主空间。全屏播放页盖在它上面；从空间里点视频会盖住它，返回后又回到这里。
    @State private var upSpace: UInt64?
    /// 正在查看的 YouTube 频道主页（与 UP 主空间对称）。
    @State private var ytChannel: YouTubeChannelRoute?
    @AppStorage(GeneralSettings.bilibiliEnabledKey) private var bilibiliOn = true
    @AppStorage(GeneralSettings.youtubeEnabledKey) private var youtubeOn = true
    @AppStorage(GeneralSettings.glassTintKey) private var glassTintOn = true

    private var overlayOpen: Bool {
        searching || showCommandPalette || showOpenLink || showDownloads || showQueue
            || (playing != nil && !miniPlayer) || playingSeason != nil || playingLive != nil
            || (playingYouTube != nil && !miniPlayer) || upSpace != nil || ytChannel != nil
    }

    /// 真正盖住播放页的浮层才暂停空格等单键。收成小窗后，下面的搜索和空间页要暂停；全屏播放页自己处理。
    private var shortcutBlockingOverlayOpen: Bool {
        showCommandPalette || showOpenLink || ShellLogic.blocksShortcuts(shellSnapshot())
    }

    /// 当前栏目所属平台被关掉时，切到另一个平台的首页。
    private func ensureSectionEnabled() {
        playQueue.configure(bilibili: bilibiliOn, youtube: youtubeOn)
        section = section.enabledDestination(bilibili: bilibiliOn, youtube: youtubeOn)
    }

    /// Release only the affected platform's overlays. The other player and saved lists survive.
    private func closePlatform(_ platform: RecPlatform) {
        if platform == .bilibili {
            shortLink = nil
            upSpace = nil
            viewingImages = nil
            if !bilibiliOn { showDownloads = false }
            if playing != nil || playingLive != nil || playingSeason != nil {
                setMiniPlayer(false)
                playing = nil
                playingSeason = nil
                playingLive = nil
            }
        } else {
            ytChannel = nil
            if playingYouTube != nil {
                setMiniPlayer(false)
                playingYouTube = nil
            }
        }
        if playQueue.loadingPlatform == platform { playQueue.stopFilling() }
    }

    private static var titleBarHeight: CGFloat {
        NSWindow.frameRect(forContentRect: .zero, styleMask: .titled).height
    }

    var body: some View {
        shellWithPlayerOverlays
            .safeAreaInset(edge: .top, spacing: 0) {
                if let shortLink {
                    ShortLinkStatus(item: shortLink, onCancel: { self.shortLink = nil }) { match in
                        guard self.shortLink?.id == shortLink.id else { return }
                        open(match.cardItem)
                    }
                    .id(shortLink.id)
                }
            }
            // 没有单独指定字体的文字（错误提示、空状态等）用正文字号，这样也跟随“文字大小”设置。
            .font(TwinFont.body)
            // SwiftUI's content minimum excludes the hidden title bar. Target an outer 900 × 580 window.
            .frame(minWidth: 900, minHeight: max(540, 580 - Self.titleBarHeight))
            .onReceive(NotificationCenter.default.publisher(for: .twinNavigate)) { note in
                guard let raw = note.object as? String,
                    let dest = Self.resolveNavigation(raw, bilibiliOn: bilibiliOn, youtubeOn: youtubeOn)
                else { return }
                switch dest {
                case .section(let target): goToSection(target)
                case .queue: perform(.queue)
                case .downloads: perform(.downloads)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .twinOpenSearch)) { _ in
                presentSearch()
            }
            .onReceive(NotificationCenter.default.publisher(for: .twinOpenCommandPalette)) { _ in
                if !showCommandPalette { NSApp.keyWindow?.makeFirstResponder(nil) }
                showCommandPalette.toggle()
            }
            .onExitCommand { dismissFront() }
            .background {
                if overlayOpen && !showCommandPalette && !showOpenLink && viewingImages == nil {
                    Button("返回上一层", action: dismissFront)
                        .keyboardShortcut(.cancelAction)
                        .frame(width: 0, height: 0).clipped().opacity(0).accessibilityHidden(true)
                }
            }
            .alert("此平台已关闭", isPresented: Binding(
                get: { disabledPlatform != nil }, set: { if !$0 { disabledPlatform = nil } })) {
                Button("打开设置") { openSettings() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("在设置中启用\(disabledPlatform ?? "对应平台")后，再打开这条内容。")
            }
            .onReceive(NotificationCenter.default.publisher(for: .twinOpenURLPrompt)) { _ in
                showOpenLink = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .twinToggleMiniPlayer)) { _ in
                toggleMiniPlayer()
            }
            .task(id: Self.readyLink(incomingURL, waitingFor: waitingForAccounts)) {
                guard !Task.isCancelled,
                      let url = Self.readyLink(incomingURL, waitingFor: waitingForAccounts) else { return }
                incomingURL = nil
                if let match = LinkRouter.parse(url) { open(match.cardItem) }
            }
            .sheet(isPresented: $showOpenLink) {
                OpenLinkSheet(onOpen: { match in
                    showOpenLink = false
                    open(match.cardItem)
                }, onCancel: { showOpenLink = false })
            }
            .onAppear {
                ensureSectionEnabled()
                PlaybackMenuState.shared.overlayBlockingShortcuts = shortcutBlockingOverlayOpen
            }
            .onChange(of: shortcutBlockingOverlayOpen) { _, blocking in
                PlaybackMenuState.shared.overlayBlockingShortcuts = blocking
                if !blocking {
                    PlaybackMenuState.shared.clearTypingIfNoTextResponder()
                }
            }
            .onChange(of: bilibiliOn) { _, enabled in
                if !enabled { closePlatform(.bilibili) }
                ensureSectionEnabled()
            }
            .onChange(of: youtubeOn) { _, enabled in
                if !enabled { closePlatform(.youtube) }
                ensureSectionEnabled()
            }
            .onReceive(NotificationCenter.default.publisher(for: .twinClearYouTubeLocalData)) { _ in
                YouTubePlayerController.current?.stop()
                closePlatform(.youtube)
                if searching { searching = false }
            }
            .onChange(of: AccountModel.shared.scope) { _, _ in closePlatform(.bilibili) }
            .onChange(of: YouTubeAccount.shared.scope) { _, _ in closePlatform(.youtube) }
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .allowsHitTesting(false)
                        .onChange(of: proxy.size, initial: true) { _, size in
                            guard size != miniContainer else { return }
                            miniContainer = size
                            guard miniPlayer, size.width > 0, size.height > 0 else { return }
                            let clamped = MiniPlayerMetrics.clampedOffset(in: size, offset: miniOffset)
                            if clamped != miniOffset { miniOffset = clamped }
                        }
                }
            }
    }

    private var shellBase: some View {
        // 内容铺满窗口，侧栏是浮在左侧的玻璃面板；内容区左边让出侧栏宽度。
        ZStack(alignment: .leading) {
            TwinTheme.background.ignoresSafeArea()
            content
                .padding(.leading, SidebarLayout.width(collapsed: sidebarCollapsed, scale: TwinTextScale.current) + TwinSpacing.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            sidebar.accessibilityHidden(overlayOpen)
        }
        .animation(TwinMotion.quick, value: sidebarCollapsed)
        .ignoresSafeArea()
        // 搜索、播放页等浮层打开时，下面被盖住的页面不进入辅助功能树（否则 VoiceOver 会读到、按到被盖住的卡片）。
        .accessibilityElement(children: .contain)
        .accessibilityHidden(overlayOpen)
        .disabled(overlayOpen)
        .overlay {
            if searching {
                SearchView(onSelect: open, onClose: { searching = false },
                           preferYouTube: section.isYouTube, initialQuery: searchSeed)
                    .id(searchSeed)
                    .twinBrowserLayer(active: ShellLogic.front(shellSnapshot()) == .search)
                    .transition(.opacity)
            }
        }
        .animation(TwinMotion.quick, value: searching)
        .overlay {
            if showDownloads {
                DownloadsView(onSelect: open, onClose: { showDownloads = false })
                    .twinBrowserLayer(active: ShellLogic.front(shellSnapshot()) == .downloads)
                    .transition(.twinPage)
            }
        }
        .animation(TwinMotion.page, value: showDownloads)
        .overlay {
            if showQueue {
                PlayQueueView(onSelect: open, onClose: { showQueue = false })
                    .twinBrowserLayer(active: ShellLogic.front(shellSnapshot()) == .queue)
                    .transition(.twinPage)
            }
        }
        .animation(TwinMotion.page, value: showQueue)
        .overlay {
            if let mid = upSpace {
                UpSpaceView(
                    mid: mid,
                    onSelect: { open($0) },
                    onClose: { upSpace = nil }
                )
                .id(mid)
                .twinBrowserLayer(active: ShellLogic.front(shellSnapshot()) == .up)
                .transition(.twinPage)
            }
        }
        .animation(TwinMotion.page, value: upSpace)
        .overlay {
            if let channel = ytChannel {
                YouTubeChannelView(
                    route: channel,
                    onSelect: { open($0) },
                    onClose: { ytChannel = nil }
                )
                .id(channel.id)
                .twinBrowserLayer(active: ShellLogic.front(shellSnapshot()) == .channel)
                .transition(.twinPage)
            }
        }
        .animation(TwinMotion.page, value: ytChannel?.id)
    }

    private var shellWithPlayerOverlays: some View {
        shellBase
            .overlay {
                if let bvid = playing {
                    MiniPlayerOverlayLayout(active: miniPlayer, offset: miniVisualOffset) {
                        VideoDetailView(
                            bvid: bvid, startTime: startTime, initialPart: initialPart, downloadCID: downloadCID,
                            isMiniPlayer: miniPlayer, isPoppedOut: miniPoppedOut,
                            initialMusicMode: startInMusicMode,
                            onToggleMiniPlayer: toggleMiniPlayer,
                            onPopOutStateChange: { popped in
                                miniPoppedOut = popped
                                if !popped { setMiniPlayer(false) }
                            },
                            onMiniDragChanged: { miniDrag = $0 },
                            onMiniDragEnded: miniDragEnded,
                            onOpenVideo: {
                                // 分 P、合集、相关推荐的连播：小窗继续小窗，播放页继续播放页。
                                miniDrag = .zero
                                startInMusicMode = false
                                startTime = nil
                                initialPart = nil
                                downloadCID = nil
                                playing = $0
                            },
                            onMinimize: tuckPlayingIntoMini,
                            onClose: {
                                FloatingMiniWindow.shared.dismiss()
                                miniPoppedOut = false
                                setMiniPlayer(false)
                                miniOffset = .zero
                                miniDrag = .zero
                                playing = nil
                            }
                        )
                        .id("\(bvid)-\(playbackRevision)")
                        .opacity(miniPoppedOut ? 0 : 1)
                        .allowsHitTesting(!miniPoppedOut)
                        .accessibilityHidden(miniPoppedOut)
                    }
                    .animation(nil, value: miniPlayer)
                    .transition(.twinPage)
                }
            }
            .animation(TwinMotion.page, value: playing)
            .overlay {
                if let videoID = playingYouTube {
                    MiniPlayerOverlayLayout(active: miniPlayer, offset: miniVisualOffset, accessoryHeight: MiniPlayerMetrics.youtubeBar) {
                        YouTubePlayerView(
                            videoID: videoID, startTime: startTime,
                            isMiniPlayer: miniPlayer, isPoppedOut: miniPoppedOut,
                            onToggleMiniPlayer: toggleMiniPlayer,
                            onPopOutStateChange: { popped in
                                miniPoppedOut = popped
                                if !popped { setMiniPlayer(false) }
                            },
                            onMiniDragChanged: { miniDrag = $0 },
                            onMiniDragEnded: miniDragEnded,
                            onOpenVideo: {
                                miniDrag = .zero
                                startInMusicMode = false
                                startTime = nil
                                initialPart = nil
                                downloadCID = nil
                                playingYouTube = $0
                            },
                            onMinimize: tuckPlayingIntoMini,
                            onClose: {
                                FloatingMiniWindow.shared.dismiss()
                                miniPoppedOut = false
                                setMiniPlayer(false)
                                miniOffset = .zero
                                miniDrag = .zero
                                playingYouTube = nil
                            }
                        )
                        .id("\(videoID)-\(playbackRevision)")
                        .opacity(miniPoppedOut ? 0 : 1)
                        .allowsHitTesting(!miniPoppedOut)
                        .accessibilityHidden(miniPoppedOut)
                    }
                    .animation(nil, value: miniPlayer)
                    .transition(.twinPage)
                }
            }
            .animation(TwinMotion.page, value: playingYouTube)
            .overlay {
                if let season = playingSeason {
                    SeasonDetailView(seasonID: season.id, initialEpID: season.epID, startTime: startTime, downloadCID: downloadCID, onClose: { playingSeason = nil })
                        .id("\(season.id)-\(season.epID ?? 0)-\(playbackRevision)")
                        .transition(.twinPage)
                }
            }
            .animation(TwinMotion.page, value: playingSeason?.id)
            .overlay {
                if let live = playingLive {
                    LivePlayerView(roomID: live.id, title: live.title, onClose: { playingLive = nil })
                        .id(live.id)
                        .transition(.twinPage)
                }
            }
            .animation(TwinMotion.page, value: playingLive?.id)
            .environment(\.openUpSpace, OpenUpSpaceAction { showUpSpace($0) })
            .environment(\.openYouTubeChannel, OpenYouTubeChannelAction { showChannel($0) })
            .environment(\.openImages, OpenImagesAction { urls, index in viewingImages = ImageViewerState(urls: urls, index: index) })
            .environment(\.miniPlayerRefreshLift, miniPlayerRefreshLift)
            .overlay {
                if let images = viewingImages {
                    ImageViewer(state: images) { viewingImages = nil }
                        .transition(.opacity)
                }
            }
            .animation(TwinMotion.fade, value: viewingImages != nil)
            .disabled(showCommandPalette)
            .accessibilityHidden(showCommandPalette)
            .overlay {
                if showCommandPalette {
                    CommandPaletteView(
                        accent: section.accent,
                        bilibiliOn: bilibiliOn,
                        youtubeOn: youtubeOn,
                        onExecute: executePaletteAction,
                        onClose: { showCommandPalette = false })
                        .transition(.opacity)
                }
            }
            .animation(TwinMotion.osdReveal, value: showCommandPalette)
            .environment(\.openCard, OpenCardAction { item, handoff in
                // 从直播页打开别的内容：先关掉当前直播，避免两路声音叠在一起。
                if case .live = item.target {} else { playingLive = nil }
                open(item, handoff: handoff)
            })
    }

    private var miniVisualOffset: CGSize {
        let raw = CGSize(width: miniOffset.width + miniDrag.width, height: miniOffset.height + miniDrag.height)
        guard miniContainer.width > 0, miniContainer.height > 0 else { return raw }
        return MiniPlayerMetrics.clampedOffset(in: miniContainer, offset: raw)
    }

    /// 当应用内小窗停靠在右下角时，让底层页面的浮动刷新按钮自动上移避让，随时可点。
    private var miniPlayerRefreshLift: CGFloat {
        guard miniPlayer, !miniPoppedOut, playing != nil || playingYouTube != nil else { return 0 }
        guard MiniPlayerMetrics.obscuresBottomTrailing(in: miniContainer, offset: miniVisualOffset) else { return 0 }
        return MiniPlayerMetrics.height + MiniPlayerMetrics.margin
    }

    private func shellSnapshot() -> ShellLogic.Snapshot {
        ShellLogic.Snapshot(
            searching: searching,
            queue: showQueue,
            downloads: showDownloads,
            season: playingSeason != nil,
            live: playingLive != nil,
            upSpace: upSpace != nil,
            channel: ytChannel != nil,
            images: viewingImages != nil,
            hasVideo: playing != nil || playingYouTube != nil,
            mini: miniPlayer)
    }

    /// 按浮层规则改状态。已经在小窗里的视频不会被展开。
    private func perform(_ command: ShellLogic.Command) {
        shortLink = nil
        apply(ShellLogic.reduce(shellSnapshot(), command))
    }

    private func apply(_ next: ShellLogic.Snapshot) {
        searching = next.searching
        showQueue = next.queue
        showDownloads = next.downloads
        if !next.season { playingSeason = nil }
        if !next.live { playingLive = nil }
        if !next.upSpace { upSpace = nil }
        if !next.channel { ytChannel = nil }
        if !next.images { viewingImages = nil }
        if next.mini, !miniPlayer { tuckPlayingIntoMini() }
    }

    private func presentSearch() {
        guard bilibiliOn || youtubeOn else { return }
        searchSeed = ""
        perform(.search)
    }

    private func goToSection(_ target: Section) {
        perform(.section)
        withAnimation(TwinMotion.quick) { section = target }
    }

    /// 空间页留在播放页下面。全屏视频会先收成小窗，浮在空间页上；从空间里再点视频会盖住空间页，返回后又回到这里。
    private func showUpSpace(_ mid: UInt64) {
        perform(.profile)
        upSpace = mid
    }

    private func showChannel(_ route: YouTubeChannelRoute) {
        perform(.profile)
        ytChannel = route
    }

    /// Esc 只关最上面一层。评论框正在输入时先留给输入框退出焦点。
    private func dismissFront() {
        if showCommandPalette {
            showCommandPalette = false
            return
        }
        if showOpenLink { return }
        if shortLink != nil { shortLink = nil; return }
        let current = shellSnapshot()
        guard let layer = ShellLogic.front(current) else { return }
        if PlaybackMenuState.shared.typing, layer == .video || layer == .season || layer == .live { return }
        apply(ShellLogic.dismiss(current))
    }

    private func executePaletteAction(_ action: CommandPaletteView.Action) {
        switch action {
        case .home(let requested):
            homeTab = requested
            goToSection(.home)
        case .mine(let requested):
            mineTab = requested
            goToSection(.mine)
        case .section(let target):
            goToSection(target)
        case .queue:
            perform(.queue)
        case .downloads:
            perform(.downloads)
        case .openLink:
            showOpenLink = true
        case .settings:
            openSettings()
        case .search(let query):
            searchSeed = query
            perform(.search)
        case .openDirect(let item):
            open(item)
        case .playbackNotification(let name):
            Task { @MainActor in
                await Task.yield()
                PlaybackMenuState.shared.clearTypingIfNoTextResponder()
                NotificationCenter.default.post(name: name, object: nil)
            }
        case .appearance(let value):
            UserDefaults.standard.set(value, forKey: GeneralSettings.appearanceKey)
            TwinThemeMode.apply(setting: value)
        }
    }

    /// 返回、Esc、切栏目、打开搜索 / 下载 / 清单：收成小窗。已经是小窗时不再展开。
    /// 不带动画：动画会把播放页的宽高从整窗收到 360×202，左右栏按这个中间尺寸重算，比例就乱了。
    /// 全屏是另一扇窗口，原来的页面不会走这条缩放。
    private func tuckPlayingIntoMini() {
        guard playing != nil || playingYouTube != nil, !miniPlayer else { return }
        let clamped = MiniPlayerMetrics.clampedOffset(in: miniContainer, offset: miniOffset)
        miniOffset = clamped
        miniDrag = .zero
        setMiniPlayer(true)
    }

    /// 小窗上的展开，以及 ⌘⇧I。全屏页收成小窗，小窗恢复成播放页。
    private func toggleMiniPlayer() {
        guard playing != nil || playingYouTube != nil else { return }
        if miniPlayer {
            miniDrag = .zero
            setMiniPlayer(false)
        } else {
            tuckPlayingIntoMini()
        }
    }

    private func setMiniPlayer(_ mini: Bool) {
        if !mini, miniPoppedOut {
            FloatingMiniWindow.shared.dismiss()
            miniPoppedOut = false
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { miniPlayer = mini }
    }

    private func miniDragEnded(_ translation: CGSize) {
        let proposed = CGSize(
            width: miniOffset.width + translation.width,
            height: miniOffset.height + translation.height)
        withAnimation(TwinMotion.quick) {
            miniOffset = (miniContainer.width > 0 && miniContainer.height > 0)
                ? MiniPlayerMetrics.snappedOffset(in: miniContainer, offset: proposed)
                : proposed
            miniDrag = .zero
        }
    }

    private var sidebar: some View {
        TwinSidebar(
            selection: section, collapsed: $sidebarCollapsed, bilibili: bilibiliOn, youtube: youtubeOn,
            glassTint: glassTintOn, queueCount: playQueue.items.count, downloadCount: downloads.activeCount,
            select: goToSection, commands: { showCommandPalette = true }, queue: { perform(.queue) },
            downloads: { perform(.downloads) }, settings: { openSettings() })
    }

    /// 栏目内容。打开过的栏目都留在视图树里（只显示当前的）：切换不重建、不重新请求，滚动位置也保留；
    /// 没打开过的不创建。隐藏的栏目整体 disabled，它们的 ⌘R 等快捷键不会响应。
    private var content: some View {
        ZStack {
            // Filter before the first body evaluation. onAppear alone is too late
            // for an old launch preference pointing to a now-disabled platform.
            ForEach(Section.allCases.filter {
                ($0 == section || visited.contains($0)) && $0.isEnabled(bilibili: bilibiliOn, youtube: youtubeOn)
            }, id: \.self) { item in
                let current = item == section
                page(item)
                    .opacity(current ? 1 : 0)
                    .offset(y: current || TwinMotion.reduced ? 0 : 6)
                    .allowsHitTesting(current)
                    .disabled(!current)
                    .accessibilityElement(children: .contain)
                    .accessibilityHidden(!current || overlayOpen)
                    .environment(\.twinAmbientActive, current && !overlayOpen)
                    .zIndex(current ? 1 : 0)
            }
        }
        .animation(TwinMotion.quick, value: section)
        .onAppear { visited.insert(section) }
        .onChange(of: section) { _, new in visited.insert(new) }
        // 关掉的平台不再保留它的页面。
        .onChange(of: bilibiliOn) { _, on in if !on { visited = visited.filter { $0.isYouTube || $0.isMusic } } }
        .onChange(of: youtubeOn) { _, on in if !on { visited = visited.filter { !$0.isYouTube } } }
    }

    @ViewBuilder
    private func page(_ item: Section) -> some View {
        switch item {
        case .home:
            HomeTabView(tab: $homeTab, onSelect: open, onSearch: presentSearch)
                .id(AccountModel.shared.sessionVersion)
        case .dynamic:
            DynamicTabView(onSelect: open)
                .id(AccountModel.shared.sessionVersion)
        case .mine:
            MineTabView(onSelect: open, tab: $mineTab)
        case .ytHome:
            YouTubeSectionView(page: .home, onSelect: open).id(YouTubeAccount.shared.scope)
        case .ytSubscriptions:
            YouTubeSectionView(page: .subscriptions, onSelect: open).id(YouTubeAccount.shared.scope)
        case .ytLibrary:
            YouTubeSectionView(page: .library, onSelect: open).id(YouTubeAccount.shared.scope)
        case .music:
            MusicTabView(onPlayMusic: { open($0, musicMode: true) })
        }
    }

    /// 打开卡片：视频、番剧、直播进各自的播放页；跨平台切换时关闭前一个播放浮层。
    private func open(_ item: VideoCardItem) {
        open(item, musicMode: false)
    }

    private func open(_ item: VideoCardItem, musicMode: Bool) {
        open(item, musicMode: musicMode, handoff: .chosen)
    }

    /// `handoff` 为连播时，小窗继续小窗，搜索、下载和播放清单也留着。
    private func open(_ item: VideoCardItem, musicMode: Bool = false, handoff: ShellLogic.Handoff) {
        shortLink = nil
        if case .web(let url) = item.target, BiliShortLink.canonical(url) != nil {
            guard bilibiliOn else { disabledPlatform = "哔哩哔哩"; return }
            shortLink = item
            return
        }
        switch item.target {
        case .youtube where !youtubeOn: disabledPlatform = "YouTube"; return
        case .video, .live, .season:
            if !bilibiliOn { disabledPlatform = "哔哩哔哩"; return }
        default: break
        }
        let effect = ShellLogic.playbackHandoff(handoff)
        switch item.target {
        case .video, .youtube, .season:
            startTime = item.startTime
            initialPart = item.initialPart
            if startTime != nil || initialPart != nil || downloadCID != item.downloadCID { playbackRevision += 1 }
            downloadCID = item.downloadCID
        default: break
        }
        switch item.target {
        case .web(let url):
            if YouTubePlayerController.canOpenLink(url) { NSWorkspace.shared.open(url) }
        case .video(let bvid):
            if effect.clearPanels {
                showQueue = false
                showDownloads = false
            }
            if effect.expand { setMiniPlayer(false) }
            miniDrag = .zero
            startInMusicMode = musicMode
            playingSeason = nil
            playingLive = nil
            playingYouTube = nil
            playQueue.markPlaying(kind: .bilibiliVideo(bvid: bvid))
            playing = bvid
        case .season(let id, let epID):
            if effect.clearPanels {
                showQueue = false
                showDownloads = false
            }
            setMiniPlayer(false)
            miniOffset = .zero
            miniDrag = .zero
            startInMusicMode = false
            playing = nil
            playingLive = nil
            playingYouTube = nil
            playQueue.markPlaying(kind: .bilibiliSeason(seasonID: id, epID: epID))
            playingSeason = (id, epID)
        case .live(let roomID):
            if effect.clearPanels {
                showQueue = false
                showDownloads = false
            }
            setMiniPlayer(false)
            miniOffset = .zero
            miniDrag = .zero
            startInMusicMode = false
            playing = nil
            playingSeason = nil
            playingYouTube = nil
            playingLive = (roomID, item.title)
        case .youtube(let id):
            if effect.clearPanels {
                showQueue = false
                showDownloads = false
            }
            if effect.expand { setMiniPlayer(false) }
            miniDrag = .zero
            startInMusicMode = false
            playing = nil
            playingSeason = nil
            playingLive = nil
            playQueue.markPlaying(kind: .youtube(id: id))
            playingYouTube = id
        case .none:
            break
        }
    }

}


private struct ShortLinkStatus: View {
    let item: VideoCardItem
    let onCancel: () -> Void
    let onResolved: (LinkRouter.Match) -> Void
    @State private var attempt = 0
    @State private var failure: String?

    var body: some View {
        HStack(spacing: TwinSpacing.m) {
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle")
                Button("重试") { self.failure = nil; attempt += 1 }
            } else {
                ProgressView().controlSize(.small)
                Text("正在解析哔哩哔哩短链接…")
            }
            Button("取消", action: onCancel)
        }
        .font(TwinFont.body)
        .frame(maxWidth: .infinity)
        .padding(TwinSpacing.m)
        .background(.regularMaterial)
        .task(id: attempt) {
            guard case .web(let url) = item.target else { return }
            do {
                var match = try await BiliShortLink.resolve(url)
                try Task.checkCancellation()
                if case .video = match.target { match.part = item.initialPart ?? match.part }
                if case .live = match.target {} else { match.startTime = item.startTime ?? match.startTime }
                onResolved(match)
            } catch {
                guard !Task.isCancelled else { return }
                failure = (error as? URLError)?.code == .unsupportedURL
                    ? "短链接已失效或不指向支持的视频，请粘贴完整链接。" : error.twinUserMessage
            }
        }
    }
}

/// 打开链接弹层（⌘O）：支持粘贴 B 站 / YouTube 网页链接、BV 号、番剧 ss / ep 号或 `twintv://` 协议；
/// 打开时若剪贴板里已有可识别的视频链接会自动填入。
private struct OpenLinkSheet: View {
    let onOpen: (LinkRouter.Match) -> Void
    let onCancel: () -> Void
    @State private var input = ""
    @FocusState private var focused: Bool

    private var match: LinkRouter.Match? { LinkRouter.parse(input) }

    var body: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.mPlus) {
            Text("打开视频链接").font(TwinFont.pageTitle)
            Text("支持哔哩哔哩视频、直播、b23.tv 短链接、BV / ss / ep 编号，以及 YouTube 和 twintv:// 链接。")
                .font(TwinFont.meta)
                .foregroundStyle(TwinTheme.fontGrey)
            TextField("粘贴链接或 BV 号…", text: $input)
                .textFieldStyle(.plain)
                .font(TwinFont.body)
                .padding(.horizontal, TwinSpacing.m)
                .frame(height: 36)
                .background(TwinTheme.searchBackground, in: RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous))
                .focused($focused)
                .onSubmit {
                    if let match { onOpen(match) }
                }
            if let match {
                Label("已识别：\(match.label)", systemImage: "checkmark.circle.fill")
                    .font(TwinFont.meta)
                    .foregroundStyle(TwinTheme.bilibiliText)
            } else if !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Label("未能识别为支持的 B 站或 YouTube 视频链接", systemImage: "exclamationmark.circle")
                    .font(TwinFont.meta)
                    .foregroundStyle(TwinTheme.error)
            }
            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("打开") {
                    if let match { onOpen(match) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(match == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(TwinSpacing.xl)
        .frame(width: 460)
        .onAppear {
            focused = true
            if let clip = NSPasteboard.general.string(forType: .string), LinkRouter.parse(clip) != nil {
                input = clip.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }
}

extension View {
    /// Keep the feed and scroll position alive. macOS can still expose a covered
    /// overlay's text field and Back button when only accessibilityHidden is set.
    func twinBrowserLayer(active: Bool) -> some View {
        self
            .opacity(active ? 1 : 0)
            .allowsHitTesting(active)
            .disabled(!active)
            .accessibilityElement(children: .contain)
            .accessibilityHidden(!active)
    }
}
