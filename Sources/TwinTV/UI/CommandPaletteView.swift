import AppKit
import SwiftUI

/// 全局 `⌘K` 命令面板：受 Velvet / Wax 启发的悬浮液态玻璃快速启动器。
/// 支持 ↑/↓/Return/Esc 键盘导航、全栏目直达、输入关键词一键跳转搜索、直接打开视频链接，以及播放与外观快捷操作。
struct CommandPaletteView: View {
    enum Action {
        case section(MainView.Section)
        case home(HomeTabView.Tab)
        case mine(MineTabView.Tab)
        case queue
        case downloads
        case openLink
        case settings
        case search(String)
        case openDirect(VideoCardItem)
        case playbackNotification(Notification.Name)
        case appearance(Int)
    }

    struct CommandItem: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let icon: String
        let category: String
        let shortcut: String?
        let accent: Color?
        let keywords: [String]
        let action: Action
    }

    let accent: Color
    let bilibiliOn: Bool
    let youtubeOn: Bool
    let onExecute: (Action) -> Void
    let onClose: () -> Void

    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var hoveredID: String?
    @State private var didExecute = false
    @FocusState private var fieldFocused: Bool
    @ObservedObject private var playbackState = PlaybackMenuState.shared
    @AppStorage(GeneralSettings.appearanceKey) private var appearance = 0

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredItems: [CommandItem] {
        var result: [CommandItem] = []

        if !trimmedQuery.isEmpty, let match = LinkRouter.parse(trimmedQuery) {
            result.append(CommandItem(
                id: "direct-link",
                title: "直接打开：\(match.label)",
                subtitle: "识别为支持的视频链接",
                icon: "play.circle.fill",
                category: "直达",
                shortcut: "↵",
                accent: accent,
                keywords: [],
                action: .openDirect(match.cardItem)))
        }

        let catalog = baseCommands
        if trimmedQuery.isEmpty {
            result.append(contentsOf: catalog)
        } else {
            let needle = trimmedQuery.lowercased()
            let matched = catalog.filter { item in
                item.title.lowercased().contains(needle)
                    || item.subtitle.lowercased().contains(needle)
                    || item.category.lowercased().contains(needle)
                    || item.keywords.contains { $0.lowercased().contains(needle) }
            }
            result.append(contentsOf: matched)
            result.append(CommandItem(
                id: "quick-search-\(trimmedQuery)",
                title: "搜索「\(trimmedQuery)」",
                subtitle: "跳转到跨平台搜索页",
                icon: "magnifyingglass",
                category: "搜索",
                shortcut: "↵",
                accent: accent,
                keywords: [],
                action: .search(trimmedQuery)))
        }
        return result
    }

    private var baseCommands: [CommandItem] {
        var list: [CommandItem] = []

        if bilibiliOn {
            list.append(CommandItem(
                id: "nav-home", title: "首页", subtitle: "哔哩哔哩 · 推荐与首页",
                icon: "house.fill", category: "导航", shortcut: "⌘1", accent: TwinTheme.bilibili,
                keywords: ["home", "bili", "bilibili", "推荐", "首页"], action: .home(.recommend)))
            list.append(CommandItem(
                id: "nav-hots", title: "热门", subtitle: "哔哩哔哩 · 综合热门与排行榜",
                icon: "flame.fill", category: "导航", shortcut: nil, accent: TwinTheme.bilibili,
                keywords: ["hots", "trending", "rank", "热门", "排行", "热榜"], action: .home(.hots)))
            list.append(CommandItem(
                id: "nav-dynamic", title: "动态", subtitle: "哔哩哔哩 · 关注 UP 主更新",
                icon: "wind", category: "导航", shortcut: "⌘2", accent: TwinTheme.bilibili,
                keywords: ["dynamic", "feed", "动态", "关注"], action: .section(.dynamic)))
            list.append(CommandItem(
                id: "nav-history", title: "历史", subtitle: "哔哩哔哩 · 我的历史记录",
                icon: "clock.arrow.circlepath", category: "导航", shortcut: "⌘3", accent: TwinTheme.bilibili,
                keywords: ["history", "mine", "历史", "观看记录", "我的"], action: .mine(.history)))
            list.append(CommandItem(
                id: "nav-collection", title: "收藏", subtitle: "哔哩哔哩 · 我的收藏夹",
                icon: "star.fill", category: "导航", shortcut: nil, accent: TwinTheme.bilibili,
                keywords: ["collection", "favorite", "star", "收藏", "收藏夹"], action: .mine(.collection)))
            list.append(CommandItem(
                id: "nav-later", title: "稍后再看", subtitle: "哔哩哔哩 · 待看列表",
                icon: "bookmark.fill", category: "导航", shortcut: nil, accent: TwinTheme.bilibili,
                keywords: ["later", "watch later", "稍后再看", "待看"], action: .mine(.later)))
        }

        if youtubeOn {
            list.append(CommandItem(
                id: "nav-yt-home", title: "YouTube 首页", subtitle: "YouTube · 推荐内容",
                icon: "play.rectangle.fill", category: "导航", shortcut: "⌘4", accent: TwinTheme.youtube,
                keywords: ["youtube", "yt", "油管", "首页"], action: .section(.ytHome)))
            list.append(CommandItem(
                id: "nav-yt-subs", title: "YouTube 订阅", subtitle: "YouTube · 已订阅频道",
                icon: "rectangle.stack.badge.play.fill", category: "导航", shortcut: "⌘5", accent: TwinTheme.youtube,
                keywords: ["youtube", "yt", "subscriptions", "订阅"], action: .section(.ytSubscriptions)))
            list.append(CommandItem(
                id: "nav-yt-lib", title: "YouTube 媒体库", subtitle: "YouTube · 观看历史与收藏",
                icon: "books.vertical.fill", category: "导航", shortcut: "⌘6", accent: TwinTheme.youtube,
                keywords: ["youtube", "yt", "library", "媒体库"], action: .section(.ytLibrary)))
        }

        if bilibiliOn || youtubeOn {
            list.append(CommandItem(
                id: "nav-music", title: "音乐", subtitle: "双平台音乐空间与同步歌词",
                icon: "music.note", category: "导航", shortcut: "⌘7", accent: TwinTheme.bilibili,
                keywords: ["music", "audio", "lyrics", "音乐", "歌词"], action: .section(.music)))
        }

        list.append(CommandItem(
            id: "nav-queue", title: "播放清单", subtitle: "查看与管理待播队列",
            icon: "list.bullet.rectangle.portrait", category: "工具", shortcut: "⌘L", accent: accent,
            keywords: ["queue", "playlist", "播放清单", "队列"], action: .queue))

        if bilibiliOn {
            list.append(CommandItem(
                id: "nav-downloads", title: "下载列表", subtitle: "离线缓存与下载任务",
                icon: "arrow.down.circle", category: "工具", shortcut: "⌘J", accent: TwinTheme.bilibili,
                keywords: ["downloads", "cache", "下载", "缓存"], action: .downloads))
        }

        list.append(CommandItem(
            id: "nav-open-link", title: "打开视频链接…", subtitle: "粘贴 B 站 / YouTube 链接或 BV 号",
            icon: "link", category: "工具", shortcut: "⌘O", accent: accent,
            keywords: ["link", "url", "bv", "打开链接"], action: .openLink))

        list.append(CommandItem(
            id: "nav-settings", title: "设置", subtitle: "通用、账号、画质、弹幕与快捷键",
            icon: "gearshape.fill", category: "工具", shortcut: "⌘,", accent: nil,
            keywords: ["settings", "preferences", "config", "设置", "偏好"], action: .settings))

        if playbackState.hasActivePlayer {
            list.append(CommandItem(
                id: "play-toggle", title: "播放 / 暂停", subtitle: "切换当前播放器状态",
                icon: "playpause.fill", category: "播放", shortcut: ShortcutCommand.playPause.shortcut?.display, accent: accent,
                keywords: ["play", "pause", "播放", "暂停"], action: .playbackNotification(.twinTogglePlay)))
            list.append(CommandItem(
                id: "play-fullscreen", title: "切换全屏", subtitle: "进入或退出独立全屏窗口",
                icon: "arrow.up.left.and.arrow.down.right", category: "播放", shortcut: ShortcutCommand.fullScreen.shortcut?.display, accent: accent,
                keywords: ["fullscreen", "全屏"], action: .playbackNotification(.twinToggleFullScreen)))
            list.append(CommandItem(
                id: "play-pip", title: "切换画中画", subtitle: "在桌面悬浮画中画窗口",
                icon: "pip.enter", category: "播放", shortcut: ShortcutCommand.pictureInPicture.shortcut?.display, accent: accent,
                keywords: ["pip", "画中画"], action: .playbackNotification(.twinTogglePictureInPicture)))
            if playbackState.supportsMusic {
                list.append(CommandItem(
                    id: "play-music-mode", title: "音乐模式 / 同步歌词", subtitle: "切换沉浸式音乐与歌词视图",
                    icon: "music.mic", category: "播放", shortcut: "⌘⇧M", accent: accent,
                    keywords: ["music mode", "lyrics", "音乐模式", "歌词"], action: .playbackNotification(.twinToggleMusicMode)))
            }
            if playbackState.supportsMini {
                list.append(CommandItem(
                    id: "play-mini", title: "应用内小窗 / 恢复", subtitle: "收起或展开角落悬浮小窗",
                    icon: "rectangle.inset.bottomright.filled", category: "播放", shortcut: "⌘⇧I", accent: accent,
                    keywords: ["mini", "miniplayer", "小窗"], action: .playbackNotification(.twinToggleMiniPlayer)))
            }
        }

        let themes: [(id: String, value: Int, title: String, icon: String, keywords: [String])] = [
            ("theme-system", 0, "外观：跟随系统", "circle.lefthalf.filled", ["theme", "system", "auto", "外观", "主题", "系统"]),
            ("theme-light", 1, "外观：浅色", "sun.max.fill", ["theme", "light", "外观", "主题", "浅色", "亮色"]),
            ("theme-dark", 2, "外观：深色", "moon.fill", ["theme", "dark", "外观", "主题", "深色", "暗色"]),
            ("theme-night", TwinThemeMode.nightSetting, "外观：暗夜（纯黑）", "moon.stars.fill", ["theme", "night", "oled", "外观", "主题", "暗夜", "纯黑"]),
        ]
        for theme in themes {
            let current = appearance == theme.value
            list.append(CommandItem(
                id: theme.id,
                title: theme.title,
                subtitle: current ? "当前已启用" : "立即切换界面主题外观",
                icon: theme.icon,
                category: "主题",
                shortcut: current ? "✓" : nil,
                accent: current ? accent : nil,
                keywords: theme.keywords,
                action: .appearance(theme.value)))
        }

        return list
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.32)
                .ignoresSafeArea()
                .onTapGesture { onClose() }

            paletteCard
                .padding(.top, 88)
                .padding(.horizontal, TwinSpacing.xl)
                .transition(
                    .opacity
                        .combined(with: .scale(scale: 0.96, anchor: .top))
                        .combined(with: .offset(y: -10)))
        }
        .onAppear {
            selectedIndex = 0
            didExecute = false
        }
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            fieldFocused = true
        }
        .onDisappear {
            fieldFocused = false
            PlaybackMenuState.shared.clearTypingIfNoTextResponder()
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) {
            moveSelection(-1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            moveSelection(1)
            return .handled
        }
        .onKeyPress(.return) {
            executeSelected()
            return .handled
        }
        .onKeyPress(.escape) {
            onClose()
            return .handled
        }
    }

    private var paletteCard: some View {
        let items = filteredItems
        let shape = RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous)
        return VStack(spacing: 0) {
            searchBar
            Divider().opacity(0.45)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            commandRow(item, selected: index == selectedIndex)
                                .id(item.id)
                                .onTapGesture {
                                    execute(item.action)
                                }
                                .onHover { inside in
                                    if inside {
                                        hoveredID = item.id
                                        selectedIndex = index
                                    } else if hoveredID == item.id {
                                        hoveredID = nil
                                    }
                                }
                        }
                    }
                    .padding(TwinSpacing.s)
                }
                .frame(maxHeight: 340)
                .onChange(of: selectedIndex) { _, next in
                    guard items.indices.contains(next) else { return }
                    withAnimation(TwinMotion.osdReveal) {
                        proxy.scrollTo(items[next].id, anchor: .center)
                    }
                }
            }
            Divider().opacity(0.45)
            footerBar
        }
        .frame(maxWidth: 560)
        .background {
            TwinVibrancyView(material: .hudWindow, blendingMode: .withinWindow)
                .clipShape(shape)
        }
        .twinSpecularGlass(in: shape, accent: accent, hovered: true)
        .twinShadow(.overlay)
    }

    private var searchBar: some View {
        HStack(spacing: TwinSpacing.sPlus) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: TwinFont.Size.title, weight: .semibold))
                .foregroundStyle(accent)
            TextField("搜索命令、页面，或输入关键词回车搜索…", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: TwinFont.Size.large, weight: .medium))
                .focused($fieldFocused)
                .onSubmit { executeSelected() }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: TwinFont.Size.lead))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            keycap("ESC")
        }
        .padding(.horizontal, TwinSpacing.l)
        .padding(.vertical, TwinSpacing.mPlus)
    }

    private func commandRow(_ item: CommandItem, selected: Bool) -> some View {
        let rowAccent = item.accent ?? accent
        return HStack(spacing: TwinSpacing.m) {
            Image(systemName: item.icon)
                .font(.system(size: TwinFont.Size.lead, weight: .semibold))
                .foregroundStyle(selected ? Color.white : rowAccent)
                .frame(width: 28, height: 28)
                .background(
                    selected ? rowAccent : rowAccent.opacity(0.14),
                    in: RoundedRectangle(cornerRadius: TwinRadius.control, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: TwinFont.Size.cardTitle, weight: .semibold))
                    .foregroundStyle(selected ? TwinTheme.textStrong : .primary)
                    .lineLimit(1)
                Text(item.subtitle)
                    .font(TwinFont.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(item.category)
                .font(.system(size: TwinFont.Size.tiny, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .twinCapsule(.neutral)
            if let shortcut = item.shortcut {
                keycap(shortcut)
            }
        }
        .padding(.horizontal, TwinSpacing.sPlus)
        .padding(.vertical, TwinSpacing.s)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous)
                    .fill(rowAccent.opacity(0.16))
                    .overlay(
                        RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous)
                            .strokeBorder(rowAccent.opacity(0.32), lineWidth: 0.75))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous))
    }

    private var footerBar: some View {
        HStack(spacing: TwinSpacing.m) {
            HStack(spacing: TwinSpacing.xs) {
                keycap("↑↓")
                Text("选择")
            }
            HStack(spacing: TwinSpacing.xs) {
                keycap("↵")
                Text("执行")
            }
            HStack(spacing: TwinSpacing.xs) {
                keycap("Esc")
                Text("关闭")
            }
            Spacer()
            Text("TwinTV 命令面板")
                .font(.system(size: TwinFont.Size.tiny, weight: .medium))
                .foregroundStyle(.tertiary)
        }
        .font(TwinFont.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, TwinSpacing.l)
        .padding(.vertical, TwinSpacing.s)
    }

    private func keycap(_ text: String) -> some View {
        Text(text)
            .font(.system(size: TwinFont.Size.tiny, weight: .semibold, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                TwinTheme.fillStrong,
                in: RoundedRectangle(cornerRadius: TwinRadius.badge, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TwinRadius.badge, style: .continuous)
                    .strokeBorder(TwinTheme.hairline, lineWidth: 0.5))
    }

    private func moveSelection(_ delta: Int) {
        let count = filteredItems.count
        guard count > 0 else { return }
        selectedIndex = (selectedIndex + delta + count) % count
    }

    private func executeSelected() {
        let items = filteredItems
        guard items.indices.contains(selectedIndex) else { return }
        execute(items[selectedIndex].action)
    }

    private func execute(_ action: Action) {
        guard !didExecute else { return }
        didExecute = true
        onClose()
        onExecute(action)
    }
}
