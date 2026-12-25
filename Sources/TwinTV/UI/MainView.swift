import AppKit
import SwiftUI

/// 主窗口，布局照 wiliwili `resources/xml/activity/main.xml`：
/// 左侧竖向标签栏（首页、动态、我的，选中时换成粉色的 activate 图标），底部是消息与设置两个圆形按钮。
struct MainView: View {
    /// 侧栏栏目：哔哩哔哩、YouTube 与独立的双平台音乐空间。
    enum Section: String, Hashable, CaseIterable {
        case home, dynamic, mine, ytHome, ytSubscriptions, ytLibrary, music

        var isYouTube: Bool { [.ytHome, .ytSubscriptions, .ytLibrary].contains(self) }
        var isMusic: Bool { self == .music }

        var icon: String {
            switch self {
            case .home: "ico-home"
            case .dynamic: "ico-dynamic"
            case .mine: "ico-mine"
            default: ""
            }
        }

        var fallback: String {
            switch self {
            case .home: "house"
            case .dynamic: "wind"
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

    @Environment(\.openSettings) private var openSettings
    @State private var section: Section = Section(
        rawValue: UserDefaults.standard.string(forKey: GeneralSettings.launchSectionKey) ?? "") ?? .home
    /// 打开过的栏目保持存活：切回去时内容、滚动位置都还在，不重新请求。
    @State private var visited: Set<Section> = []
    @Namespace private var sidebarPill
    @State private var hoveredItem: Section?
    @State private var sidebarHovered = false
    /// 正在播放的视频。全屏页盖住窗口；返回后收成角落里的小窗，播放不中断。
    @State private var playing: String?
    @State private var playingYouTube: String?
    @State private var miniPlayer = false
    /// 是否已弹出为应用外独立悬浮窗（`FloatingMiniWindow`），弹出时隐藏主窗口内小窗但保持播放模型存活。
    @State private var miniPoppedOut = false
    /// 相对右下角边距的偏移。拖动中的增量在 `miniDrag`，松手后吸到最近的角。
    @State private var miniOffset = CGSize.zero
    @State private var miniDrag = CGSize.zero
    @State private var miniContainer = CGSize.zero
    @State private var startInMusicMode = false
    @State private var searching = false
    @State private var showCommandPalette = false
    @State private var showOpenLink = false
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
        if section.isMusic { return }
        if section.isYouTube, !youtubeOn { section = .home }
        if !section.isYouTube, !bilibiliOn { section = .ytHome }
    }

    var body: some View {
        shellWithPlayerOverlays
            // 没有单独指定字体的文字（错误提示、空状态等）用正文字号，这样也跟随“文字大小”设置。
            .font(TwinFont.body)
            .frame(minWidth: 900, minHeight: 580)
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
                showCommandPalette.toggle()
            }
            .onExitCommand { dismissFront() }
            .onReceive(NotificationCenter.default.publisher(for: .twinOpenURLPrompt)) { _ in
                showOpenLink = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .twinToggleMiniPlayer)) { _ in
                toggleMiniPlayer()
            }
            .onOpenURL { url in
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
            .onChange(of: bilibiliOn) { ensureSectionEnabled() }
            .onChange(of: youtubeOn) { ensureSectionEnabled() }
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
                .padding(.leading, Self.sidebarWidth + TwinSpacing.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            sidebar
        }
        .ignoresSafeArea()
        // 搜索、播放页等浮层打开时，下面被盖住的页面不进入辅助功能树（否则 VoiceOver 会读到、按到被盖住的卡片）。
        .accessibilityHidden(overlayOpen)
        .overlay {
            if searching {
                SearchView(onSelect: open, onClose: { searching = false })
                    .transition(.opacity)
            }
        }
        .animation(TwinMotion.quick, value: searching)
        .overlay {
            if showDownloads {
                DownloadsView(onSelect: open, onClose: { showDownloads = false })
                    .transition(.twinPage)
            }
        }
        .animation(TwinMotion.page, value: showDownloads)
        .overlay {
            if showQueue {
                PlayQueueView(onSelect: open, onClose: { showQueue = false })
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
                            bvid: bvid,
                            isMiniPlayer: miniPlayer,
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
                        .id(bvid)
                        .opacity(miniPoppedOut ? 0 : 1)
                        .allowsHitTesting(!miniPoppedOut)
                    }
                    .animation(nil, value: miniPlayer)
                    .transition(.twinPage)
                }
            }
            .animation(TwinMotion.page, value: playing)
            .overlay {
                if let videoID = playingYouTube {
                    MiniPlayerOverlayLayout(active: miniPlayer, offset: miniVisualOffset) {
                        YouTubePlayerView(
                            videoID: videoID,
                            isMiniPlayer: miniPlayer,
                            initialMusicMode: startInMusicMode,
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
                        .id(videoID)
                        .opacity(miniPoppedOut ? 0 : 1)
                        .allowsHitTesting(!miniPoppedOut)
                    }
                    .animation(nil, value: miniPlayer)
                    .transition(.twinPage)
                }
            }
            .animation(TwinMotion.page, value: playingYouTube)
            .overlay {
                if let season = playingSeason {
                    SeasonDetailView(seasonID: season.id, initialEpID: season.epID, onClose: { playingSeason = nil })
                        .id("\(season.id)-\(season.epID ?? 0)")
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
        let current = shellSnapshot()
        guard let layer = ShellLogic.front(current) else { return }
        if PlaybackMenuState.shared.typing, layer == .video || layer == .season || layer == .live { return }
        apply(ShellLogic.dismiss(current))
    }

    private func executePaletteAction(_ action: CommandPaletteView.Action) {
        switch action {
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
            recordSearchHistory(query)
            presentSearch()
        case .openDirect(let item):
            open(item)
        case .playbackNotification(let name):
            NotificationCenter.default.post(name: name, object: nil)
        case .appearance(let value):
            UserDefaults.standard.set(value, forKey: GeneralSettings.appearanceKey)
            TwinThemeMode.apply(setting: value)
        }
    }

    private func recordSearchHistory(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let key = "searchHistory"
        let existing = (UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([String].self, from: $0) }) ?? []
        var updated = existing.filter { $0 != trimmed }
        updated.insert(trimmed, at: 0)
        if let encoded = try? JSONEncoder().encode(Array(updated.prefix(20))) {
            UserDefaults.standard.set(encoded, forKey: key)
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

    static let sidebarWidth: CGFloat = 68

    /// 浮动玻璃侧栏：wiliwili 的首页/动态/我的三个图标，加上 YouTube；底部消息与设置。
    /// 选中项是粉色图标加淡粉色圆角底，与标签栏的选中样式一致。
    private var sidebar: some View {
        VStack(spacing: 6) {
            if bilibiliOn { sidebarGroup(.bilibili, items: [.home, .dynamic, .mine]) }
            if youtubeOn { sidebarGroup(.youtube, items: [.ytHome, .ytSubscriptions, .ytLibrary]) }
            if bilibiliOn || youtubeOn { sidebarItem(.music) }
            Spacer()
            Button {
                showCommandPalette = true
            } label: {
                Image(systemName: "command")
                    .font(.system(size: TwinFont.Size.title, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
                    .twinHoverPill(accent: section.accent, active: showCommandPalette)
                    .contentShape(Circle())
            }
            .buttonStyle(.twinPress)
            .twinIconLabel("命令面板（⌘K）")
            Button {
                perform(.queue)
            } label: {
                Image(systemName: playQueue.items.isEmpty ? "list.bullet.rectangle.portrait" : "list.bullet.rectangle.portrait.fill")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(playQueue.items.isEmpty ? .secondary : TwinTheme.text(for: section.accent))
                    .frame(width: 40, height: 40)
                    .overlay(alignment: .topTrailing) {
                        if !playQueue.items.isEmpty {
                            Text("\(min(playQueue.items.count, 99))")
                                .font(.system(size: TwinFont.Size.micro, weight: .bold)).foregroundStyle(.white)
                                .frame(minWidth: 14, minHeight: 14)
                                .background(section.accent, in: Circle())
                                .offset(x: -2, y: 4)
                        }
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.twinPress)
            .twinIconLabel(playQueue.items.isEmpty ? "播放清单" : "播放清单（\(playQueue.items.count) 个视频）")
            if bilibiliOn {
                Button {
                    perform(.downloads)
                } label: {
                    Image(systemName: downloads.activeCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(downloads.activeCount > 0 ? TwinTheme.bilibiliText : .secondary)
                        .symbolEffect(.pulse, isActive: downloads.activeCount > 0)
                        .frame(width: 40, height: 40)
                        .overlay(alignment: .topTrailing) {
                            if downloads.activeCount > 0 {
                                Text("\(downloads.activeCount)")
                                    .font(.system(size: TwinFont.Size.micro, weight: .bold)).foregroundStyle(.white)
                                    .frame(minWidth: 14, minHeight: 14)
                                    .background(TwinTheme.bilibili, in: Circle())
                                    .offset(x: -2, y: 4)
                            }
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(.twinPress)
                .twinIconLabel(downloads.activeCount > 0 ? "下载（\(downloads.activeCount) 个进行中）" : "下载")
            }
            railButton("ico-setting", fallback: "gearshape", help: "设置（⌘,）：哔哩哔哩与 YouTube") { openSettings() }
        }
        .padding(.top, TwinSpacing.s)
        .padding(.bottom, TwinSpacing.mPlus)
        .frame(width: Self.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background {
            TwinVibrancyView(material: .sidebar, blendingMode: .behindWindow)
                .clipShape(RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous))
        }
        .twinSpecularGlass(
            in: RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous),
            accent: glassTintOn ? section.accent : nil,
            hovered: sidebarHovered)
        .onHover { sidebarHovered = $0 }
        .animation(TwinMotion.osdReveal, value: sidebarHovered)
        .animation(TwinMotion.standard, value: section.isYouTube)
        // 侧栏整体从红绿灯下方开始：之前面板顶到窗口边，红绿灯压在玻璃的圆角上。
        .padding(.top, TwinSpacing.titleBar)
        .padding(.bottom, TwinSpacing.inset)
        .padding(.leading, TwinSpacing.inset)
    }

    enum Platform {
        case bilibili, youtube
        var color: Color { self == .bilibili ? TwinTheme.bilibili : TwinTheme.youtube }
        var name: String { self == .bilibili ? "哔哩哔哩" : "YouTube" }
    }

    /// 侧栏的一组：顶部是平台图标（小电视 / 播放键，当前平台为实心），下面是该平台的栏目。
    private func sidebarGroup(_ platform: Platform, items: [Section]) -> some View {
        let active = items.contains(section)
        return VStack(spacing: TwinSpacing.xs) {
            platformMark(platform, active: active)
                .padding(.bottom, 2)
            ForEach(items, id: \.self) { sidebarItem($0) }
        }
        .padding(.vertical, TwinSpacing.s)
        .frame(width: 60)
        // 不再给整组铺淡色底：选中项已有品牌色底，平台图标也会变成实心，两层粉色叠在一起显得重。
        .animation(TwinMotion.quick, value: active)
    }

    private func platformMark(_ platform: Platform, active: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: TwinRadius.small, style: .continuous)
                .fill(active ? platform.color : platform.color.opacity(0.18))
            // 两个平台都用小电视：哔哩哔哩粉色、YouTube 红色（与应用图标一致）。
            ZStack {
                RoundedRectangle(cornerRadius: TwinRadius.badge, style: .continuous)
                    .stroke(active ? Color.white : platform.color, lineWidth: 1.8)
                    .frame(width: 18, height: 13)
                    .offset(y: 2)
                if platform == .bilibili {
                    HStack(spacing: 5) {
                        Capsule().frame(width: 1.8, height: 3.5)
                        Capsule().frame(width: 1.8, height: 3.5)
                    }
                    .offset(y: 3)
                } else {
                    Image(systemName: "play.fill").font(.system(size: 6.5, weight: .black)).offset(x: 0.5, y: 2)
                }
                HStack(spacing: 8) {  // token-lint:allow 图标内部的图形尺寸，不跟间距令牌走
                    Capsule().frame(width: 1.8, height: 5).rotationEffect(.degrees(-35))
                    Capsule().frame(width: 1.8, height: 5).rotationEffect(.degrees(35))
                }
                .offset(y: -6.5)
            }
            .foregroundStyle(active ? Color.white : platform.color)
        }
        .frame(width: 30, height: 22)
        .help(platform.name)
        .accessibilityLabel(platform.name)
    }

    private func sidebarItem(_ item: Section) -> some View {
        let selected = item == section
        return Button {
            goToSection(item)
        } label: {
            VStack(spacing: 3) {
                if item.isYouTube || item.isMusic {
                    Image(systemName: selected && !item.isMusic ? item.fallback + ".fill" : item.fallback)
                        .font(.system(size: 18, weight: .medium))
                        .frame(height: 24)
                } else {
                    TwinIcon(name: selected ? item.icon + "-activate" : item.icon, fallback: item.fallback, size: 24)
                }
                Text(item.title).font(.system(size: TwinFont.Size.caption, weight: .medium))
            }
            .foregroundStyle(selected ? TwinTheme.text(for: item.accent) : hoveredItem == item ? TwinTheme.textStrong : .secondary)
            .frame(width: 52, height: 48)
            .background {
                if selected {
                    // 选中底在同一平台的栏目之间滑动。
                    RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous).fill(item.accent.opacity(0.14))
                        .matchedGeometryEffect(id: item.isYouTube ? "yt" : "bili", in: sidebarPill)
                } else if hoveredItem == item {
                    RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous).fill(TwinTheme.fillStrong)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: TwinRadius.card))
        }
        .buttonStyle(.twinPress)
        .onHover { inside in
            if inside { hoveredItem = item } else if hoveredItem == item { hoveredItem = nil }
        }
        .animation(TwinMotion.hover, value: hoveredItem)
        .help((item.isYouTube ? "YouTube · " : "哔哩哔哩 · ") + item.title)
    }

    private func railButton(_ icon: String, fallback: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            TwinIcon(name: icon, fallback: fallback, size: 26)
                .foregroundStyle(.secondary)
                .frame(width: 40, height: 40)
                .contentShape(Circle())
        }
        .buttonStyle(.twinPress)
        .twinIconLabel(help)
    }

    /// 栏目内容。打开过的栏目都留在视图树里（只显示当前的）：切换不重建、不重新请求，滚动位置也保留；
    /// 没打开过的不创建。隐藏的栏目整体 disabled，它们的 ⌘R 等快捷键不会响应。
    private var content: some View {
        ZStack {
            ForEach(Section.allCases.filter { visited.contains($0) || $0 == section }, id: \.self) { item in
                let current = item == section
                page(item)
                    .opacity(current ? 1 : 0)
                    .offset(y: current || TwinMotion.reduced ? 0 : 6)
                    .allowsHitTesting(current)
                    .disabled(!current)
                    .accessibilityHidden(!current)
                    .zIndex(current ? 1 : 0)
            }
        }
        .animation(TwinMotion.quick, value: section)
        .onAppear { visited.insert(section) }
        .onChange(of: section) { _, new in visited.insert(new) }
        // 关掉的平台不再保留它的页面。
        .onChange(of: bilibiliOn) { _, on in if !on { visited = visited.filter(\.isYouTube) } }
        .onChange(of: youtubeOn) { _, on in if !on { visited = visited.filter { !$0.isYouTube } } }
    }

    @ViewBuilder
    private func page(_ item: Section) -> some View {
        switch item {
        case .home:
            HomeTabView(onSelect: open, onSearch: presentSearch)
        case .dynamic:
            DynamicTabView(onSelect: open)
        case .mine:
            MineTabView(onSelect: open)
        case .ytHome:
            YouTubeSectionView(page: .home, onSelect: open)
        case .ytSubscriptions:
            YouTubeSectionView(page: .subscriptions, onSelect: open)
        case .ytLibrary:
            YouTubeSectionView(page: .library, onSelect: open)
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
        let effect = ShellLogic.playbackHandoff(handoff)
        switch item.target {
        case .web(let url):
            NSWorkspace.shared.open(url)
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
            startInMusicMode = musicMode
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


/// 打开链接弹层（⌘O）：支持粘贴 B 站 / YouTube 网页链接、BV 号、番剧 ss 号或 `twintv://` 协议；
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
            Text("支持哔哩哔哩（视频 / 番剧 ss / 直播 / BV 号）、YouTube 链接与 twintv:// 协议。")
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
