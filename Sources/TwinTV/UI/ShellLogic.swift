import Foundation

/// 主窗口浮层的进出规则。搜索、下载、清单、空间页和播放页叠在一起时，只让最上面一层响应返回。
enum ShellLogic {
    struct Snapshot: Equatable {
        var searching = false
        var queue = false
        var downloads = false
        var season = false
        var live = false
        var upSpace = false
        var channel = false
        var images = false
        var hasVideo = false
        var mini = false

        /// 盖住整个窗口的播放页（小窗不算）。
        var fullPlayer: Bool { season || live || (hasVideo && !mini) }
    }

    /// 从顶到底，和主窗口浮层的叠放顺序一致。
    enum Layer: Equatable {
        case images, live, season, video, channel, up, queue, downloads, search
    }

    enum Command: Equatable {
        /// 侧栏栏目或 ⌘1–⌘7。
        case section
        case search
        case queue
        case downloads
        /// 打开 UP 主页或 YouTube 频道。调用方再写入具体的人。
        case profile
    }

    /// 换片的原因。点开的卡片展开播放页；播完后的下一项留在当前的小窗或播放页。
    enum Handoff: Equatable {
        case chosen
        case continued
    }

    struct PlaybackHandoff: Equatable {
        /// 关掉下载和播放清单。搜索和空间页留着，返回还能回去。
        var clearPanels: Bool
        /// 从小窗展开成播放页。
        var expand: Bool
    }

    static func playbackHandoff(_ handoff: Handoff) -> PlaybackHandoff {
        switch handoff {
        case .chosen: PlaybackHandoff(clearPanels: true, expand: true)
        case .continued: PlaybackHandoff(clearPanels: false, expand: false)
        }
    }

    /// 结束页是否倒计时。用户已经返回过，或没有下一项，就停在重播和下一集按钮上。
    static func endScreenCountsDown(autoAdvances: Bool, hasNext: Bool, held: Bool) -> Bool {
        autoAdvances && hasNext && !held
    }

    static func front(_ state: Snapshot) -> Layer? {
        if state.images { return .images }
        if state.live { return .live }
        if state.season { return .season }
        if state.hasVideo && !state.mini { return .video }
        if state.channel { return .channel }
        if state.upSpace { return .up }
        if state.queue { return .queue }
        if state.downloads { return .downloads }
        if state.searching { return .search }
        return nil
    }

    /// 全屏播放页自己处理快捷键。盖在它上面的图片查看器才拦住。小窗下面的搜索、空间页要拦住，避免空格被页面吃掉。
    static func blocksShortcuts(_ state: Snapshot) -> Bool {
        if state.images { return true }
        if state.fullPlayer { return false }
        return state.searching || state.queue || state.downloads || state.upSpace || state.channel
    }

    static func reduce(_ state: Snapshot, _ command: Command) -> Snapshot {
        var next = state
        switch command {
        case .section:
            next.searching = false
            next.queue = false
            next.downloads = false
            next.season = false
            next.live = false
            next.upSpace = false
            next.channel = false
            next.images = false
            tuck(&next)
        case .search:
            next.queue = false
            next.downloads = false
            next.season = false
            next.live = false
            next.upSpace = false
            next.channel = false
            next.images = false
            next.searching = true
            tuck(&next)
        case .queue:
            if isFront(state, .queue) {
                closeBrowserPanels(&next)
            } else {
                next.searching = false
                next.downloads = false
                next.season = false
                next.live = false
                next.upSpace = false
                next.channel = false
                next.images = false
                next.queue = true
                tuck(&next)
            }
        case .downloads:
            if isFront(state, .downloads) {
                closeBrowserPanels(&next)
            } else {
                next.searching = false
                next.queue = false
                next.season = false
                next.live = false
                next.upSpace = false
                next.channel = false
                next.images = false
                next.downloads = true
                tuck(&next)
            }
        case .profile:
            next.queue = false
            next.downloads = false
            next.season = false
            next.live = false
            next.images = false
            next.upSpace = false
            next.channel = false
            tuck(&next)
        }
        return next
    }

    /// Esc 只去掉最上面一层。全屏视频收成小窗；搜索、下载、清单互相盖住时一起收掉，避免关掉一层又露出另一层。
    static func dismiss(_ state: Snapshot) -> Snapshot {
        guard let layer = front(state) else { return state }
        var next = state
        switch layer {
        case .images: next.images = false
        case .live: next.live = false
        case .season: next.season = false
        case .video: tuck(&next)
        case .channel: next.channel = false
        case .up: next.upSpace = false
        case .queue, .downloads, .search: closeBrowserPanels(&next)
        }
        return next
    }

    private static func tuck(_ state: inout Snapshot) {
        if state.hasVideo && !state.mini { state.mini = true }
    }

    private static func closeBrowserPanels(_ state: inout Snapshot) {
        state.searching = false
        state.queue = false
        state.downloads = false
    }

    private static func isFront(_ state: Snapshot, _ layer: Layer) -> Bool {
        front(state) == layer
    }
}
