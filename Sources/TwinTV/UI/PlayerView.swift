import AVKit
import SwiftUI

/// 禁用 AVPlayerView 及其私有内部子视图的滚轮拖拽进度、双指横滑快进与内置第一响应者快捷键：
/// - 在 `NSWindow.sendEvent` 之前通过局部 `.scrollWheel` 监听直接截断落入 `PassivePlayerView` 区域的滚轮事件，
///   彻底阻止 AVKit 私有子视图与手势识别器偷偷拖拽播放进度；
/// - 未绑定自定义滚轮动作时，窗口内直接交给外层 `enclosingScrollView` 顺畅滚动页面，全屏时静默吞掉；
/// - 绑定了自定义滚轮动作时，交给 `onScrollWheel`（`PlayerChromeAutoHider`）统一处理。
final class PassivePlayerView: AVPlayerView {
    /// true 表示处在无外层 ScrollView 的独立全屏窗口中。
    var isFullScreenHost = false
    /// 自定义滚轮动作的转发目标（由 `PlayerChromeAutoHider` 处理）。
    var onScrollWheel: ((NSEvent) -> Void)?

    private struct WeakBox { weak var view: PassivePlayerView? }
    private static var activeViews: [WeakBox] = []
    private static var scrollMonitor: Any?

    override var acceptsFirstResponder: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // 关闭系统视频帧分析（实况文本 / 视觉查找 / 主体抠图），避免 macOS 后台反复唤醒 mediaanalysisd 吃满 CPU。
        allowsVideoFrameAnalysis = false
        disableInternalClickRecognizers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        allowsVideoFrameAnalysis = false
        disableInternalClickRecognizers()
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        disableInternalClickRecognizers()
    }

    override func layout() {
        super.layout()
        disableInternalClickRecognizers()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            disableInternalClickRecognizers()
            Self.register(self)
        } else {
            Self.unregister(self)
        }
    }

    /// 禁用 AVPlayerView 私有内部容器视图（如 macOS 27+ 的 `AVDesktopPlayerViewContentView`）上的
    /// `NSClickGestureRecognizer`（其 `delaysPrimaryMouseButtonEvents = YES` 会吞掉 `contentOverlayView`
    /// 内浮动暂停按钮与单击画面的点击事件）。遍历时跳过 `contentOverlayView` 及其子树，保留我们自己的控件手势。
    func disableInternalClickRecognizers() {
        let overlay = contentOverlayView
        func walk(_ view: NSView) {
            if view === overlay { return }
            for recognizer in view.gestureRecognizers where recognizer is NSClickGestureRecognizer {
                if recognizer.isEnabled { recognizer.isEnabled = false }
                if recognizer.delaysPrimaryMouseButtonEvents { recognizer.delaysPrimaryMouseButtonEvents = false }
                if recognizer.delaysSecondaryMouseButtonEvents { recognizer.delaysSecondaryMouseButtonEvents = false }
            }
            for subview in view.subviews {
                walk(subview)
            }
        }
        walk(self)
    }

    deinit {
        // 清理已释放的弱引用，必要时卸载监听。
        MainActor.assumeIsolated {
            Self.pruneAndUpdateMonitor()
        }
    }

    private static func register(_ view: PassivePlayerView) {
        activeViews.removeAll { $0.view == nil || $0.view === view }
        activeViews.append(WeakBox(view: view))
        if scrollMonitor == nil {
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                let consumed = MainActor.assumeIsolated {
                    Self.interceptScroll(event) == nil
                }
                return consumed ? nil : event
            }
        }
    }

    private static func unregister(_ view: PassivePlayerView) {
        activeViews.removeAll { $0.view == nil || $0.view === view }
        pruneAndUpdateMonitor()
    }

    private static func pruneAndUpdateMonitor() {
        activeViews.removeAll { $0.view == nil }
        if activeViews.isEmpty, let monitor = scrollMonitor {
            NSEvent.removeMonitor(monitor)
            scrollMonitor = nil
        }
    }

    /// 返回 `nil` 表示已消费该滚轮事件（不再交给 AVPlayerView 及其私有子视图）。
    static func interceptScroll(_ event: NSEvent) -> NSEvent? {
        guard let eventWindow = event.window else { return event }
        for box in activeViews.reversed() {
            guard let view = box.view, !view.isHiddenOrHasHiddenAncestor, view.window === eventWindow else { continue }
            let local = view.convert(event.locationInWindow, from: nil)
            guard view.bounds.contains(local) else { continue }
            return view.handleInterceptedScroll(event)
        }
        return event
    }

    /// 供监听器和单元测试直接调用：消费落在本播放器区域内的滚轮事件。
    @discardableResult
    func handleInterceptedScroll(_ event: NSEvent) -> NSEvent? {
        let hasCustomScroll =
            PlayerPreferences.action(for: .scrollUp) != .none
            || PlayerPreferences.action(for: .scrollDown) != .none
        if hasCustomScroll, let onScrollWheel {
            onScrollWheel(event)
            return nil
        }
        if !isFullScreenHost {
            if let scrollView = enclosingScrollView {
                scrollView.scrollWheel(with: event)
            } else {
                superview?.scrollWheel(with: event)
            }
        }
        return nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let type = NSApp.currentEvent?.type,
            type == .scrollWheel || type == .swipe || type == .beginGesture || type == .endGesture
        {
            guard let local = superview.map({ convert(point, from: $0) }), bounds.contains(local) else {
                return nil
            }
            let hasCustomScroll =
                PlayerPreferences.action(for: .scrollUp) != .none
                || PlayerPreferences.action(for: .scrollDown) != .none
            if type == .scrollWheel {
                return (hasCustomScroll || isFullScreenHost) ? self : nil
            }
            return isFullScreenHost ? self : nil
        }
        return super.hitTest(point)
    }

    override func scrollWheel(with event: NSEvent) {
        _ = handleInterceptedScroll(event)
    }

    override func swipe(with event: NSEvent) {
        if !isFullScreenHost {
            nextResponder?.swipe(with: event)
        }
    }
}

/// 系统播放器视图（AVPlayerView）。用 AppKit 而不是 SwiftUI 的 VideoPlayer：
/// 需要在视频层上组合自定义控制栏、弹幕、画中画与全屏，这些 VideoPlayer 都不提供。
/// 播放器的外层容器：尺寸只由 SwiftUI 决定，AVPlayerView 按 autoresizing 铺满容器。
/// 浮层（控制条、标题、弹幕）的约束只在 AVPlayerView 内部求解，再怎么冲突也不能把播放器撑大或挤偏。
final class PlayerContainerView: NSView {
    let playerView = PassivePlayerView()

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let type = NSApp.currentEvent?.type,
            type == .scrollWheel || type == .swipe
        {
            let hasCustomScroll =
                PlayerPreferences.action(for: .scrollUp) != .none
                || PlayerPreferences.action(for: .scrollDown) != .none
            if type == .scrollWheel, !hasCustomScroll {
                return nil
            }
        }
        return super.hitTest(point)
    }
    /// 画中画用的播放图层的宿主：放在播放器后面，跟随容器尺寸，保证画中画进出时的动画落点与画面一致。
    let pictureInPictureHost = PictureInPictureHostView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        pictureInPictureHost.frame = bounds
        pictureInPictureHost.autoresizingMask = [.width, .height]
        addSubview(pictureInPictureHost)
        playerView.frame = bounds
        playerView.autoresizingMask = [.width, .height]
        playerView.translatesAutoresizingMaskIntoConstraints = true
        addSubview(playerView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    /// 每次布局都把播放器与画中画宿主钉在容器的边界上。只靠 autoresizing 时，经过画中画、全屏、隐藏应用等过程后，
    /// 播放器可能停在旧尺寸，画面偏到一角、控制条超出卡片。
    override func layout() {
        super.layout()
        pinChildren()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        pinChildren()
    }

    private func pinChildren() {
        if playerView.frame != bounds { playerView.frame = bounds }
        if pictureInPictureHost.frame != bounds { pictureInPictureHost.frame = bounds }
    }

    /// 重新显示（例如画中画结束）时也校正一次。
    override func viewDidUnhide() {
        super.viewDidUnhide()
        pinChildren()
    }
}

struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    let danmaku: [DanmakuItem]
    let danmakuVersion: Int
    @Binding var danmakuOn: Bool
    var title = ""
    var status = ""
    var onClose: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onShowPlaylist: (() -> Void)?
    /// 创建后把弹幕层交给调用方（直播用它逐条追加弹幕）。
    var onOverlay: ((DanmakuOverlayView) -> Void)?
    /// 点播的清晰度 / 音质菜单数据（直播不传）。
    var stream: PlayerModel?
    /// 直播：控制条换成“回到最新”。
    var onGoLive: (() -> Void)?
    var liveQualityMenu: AnyView?
    /// 小窗模式下不挂载整套大控制条与顶栏（小窗自带 `MiniPlayerChrome`），避免内部 Auto Layout 约束在 360×202 里撑偏视频画面导致左侧黑边。
    var showsChrome = true
    /// 只用于在设置改变时触发 updateNSView，重新应用 HDR 亮度与画面比例。
    @AppStorage(PlayerPreferences.hdrDisplayKey) private var hdrDisplay = "auto"
    @AppStorage(PlayerPreferences.videoGravityKey) private var videoGravity = PlayerPreferences.VideoGravityMode.aspect.rawValue
    @AppStorage(PlayerPreferences.videoMirrorKey) private var videoMirror = false
    @AppStorage(PlayerPreferences.videoRotationKey) private var videoRotation = 0

    @MainActor
    final class Coordinator {
        let overlay = DanmakuOverlayView(frame: .zero)
        let controls = PlaybackControlsModel()
        var version = -1
        var toolbarHost: NSHostingView<PlayerControlsView>?
        var topHost: NSHostingView<PlayerTopBar>?
        var networkHost: NSHostingView<PlayerNetworkBadge>?
        var topLeadingHost: NSHostingView<PlayerTopLeadingControls>?
        var utilityHost: NSHostingView<PlayerUtilityBar>?
        let autoHider = PlayerChromeAutoHider(frame: .zero)
        let barLayout = FloatingBarLayout()
        /// 标题区最大宽度，随播放器宽度变化。
        var maxTitleWidth: CGFloat = 300
        /// 浮层控件的缩放（随播放器宽度缩小，不放大）。
        let chromeScale = ChromeScale()
        var title = ""
        var status = ""
        let enhancer = EnhancedVideoView(frame: .zero)
        let hdrView = HDRVideoView(frame: .zero)
        let anime4kView = Anime4KView(frame: .zero)
        var pictureInPictureController: AVPictureInPictureController?
        var pictureInPictureLayer: AVPlayerLayer?
        fileprivate var pictureInPictureDelegate: PictureInPictureDelegate?
        private var pendingPictureInPictureStart = false
        private var fullScreenKeyMonitor: Any?
        fileprivate var fullScreenPresenter: PlayerFullScreenWindow?
        var danmakuItems: [DanmakuItem] = []

        weak var playerView: AVPlayerView?
        weak var pictureInPictureHost: PictureInPictureHostView?
        weak var sourcePlayer: AVPlayer?
        private var commandObservers: [NSObjectProtocol] = []
        /// 由 makeNSView 设置：菜单栏“全屏”时调用（需要 SwiftUI 侧的绑定与标题）。
        var toggleFullScreenAction: (() -> Void)?
        weak var stream: PlayerModel? {
            didSet { wireDanmakuActions() }
        }

        /// 弹幕右键菜单的动作：提示走控制条上方的提示；点赞交给播放器模型（直播没有 stream，也就没有点赞）。
        private func wireDanmakuActions() {
            wireDanmakuActions(on: overlay)
            if let fs = fullScreenPresenter?.fullScreenOverlay { wireDanmakuActions(on: fs) }
        }

        func wireDanmakuActions(on target: DanmakuOverlayView) {
            target.onNotice = { [weak self] in self?.controls.showNotice($0) }
            guard stream != nil else {
                target.onLike = nil
                return
            }
            target.onLike = { [weak self] item in
                Task { @MainActor in
                    guard let self, let stream = self.stream else { return }
                    self.controls.showNotice(await stream.likeDanmaku(item) ?? "已点赞弹幕")
                }
            }
        }
        var liveQualityMenu: AnyView?
        var onGoLive: (() -> Void)?
        var onCloseAction: (() -> Void)?
        var onOpenSettingsAction: (() -> Void)?
        var onShowPlaylistAction: (() -> Void)?
        var lastStreamID: ObjectIdentifier?
        var lastHasClose = false
        var lastHasOpenSettings = false
        var lastHasShowPlaylist = false
        var lastHasGoLive = false
        var lastHasLiveQualityMenu = false
        var lastDanmakuOn = false

        /// 订阅菜单栏的播放命令；只有当前播放中的播放器（PlaybackCenter 的拥有者所在窗口为主窗口）响应。
        /// 低电量 / 发热让画质增强（AI 增强或 Anime4K）自动暂停或恢复时，在控制条上方说一声。
        /// 只有用户确实开着其中一项时才提示。
        private func announceEnhancementState() {
            let d = UserDefaults.standard
            let enabled = d.bool(forKey: EnhanceSettings.superResolutionKey) || d.bool(forKey: EnhanceSettings.interpolationKey)
                || Anime4K.mode != .off
            guard enabled else { return }
            let reason = RenderGovernor.enhancementPauseReason
            if let changed = enhancementNotice.update(reason ?? "") {
                controls.showNotice(changed.isEmpty ? "画质增强已恢复" : changed)
            }
        }

        private var enhancementNotice = StatusLatch()

        func observeCommands() {
            let center = NotificationCenter.default
            commandObservers.append(center.addObserver(forName: RenderGovernor.changed, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.announceEnhancementState() }
            })
            // 打开播放器时如果已经处于暂停状态，也说明一次（不然看起来像设置失效）。
            if RenderGovernor.enhancementPauseReason != nil { announceEnhancementState() } else { _ = enhancementNotice.update("") }
            // 只把 Double 参数（快进秒数）带进主线程，不跨隔离域传递 Notification。
            func on(_ name: Notification.Name, _ action: @escaping @MainActor (Double?) -> Void) {
                commandObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                    let value = note.object as? Double
                    MainActor.assumeIsolated { action(value) }
                })
            }
            on(.twinTogglePlay) { [weak self] _ in self?.respondsToCommands == true ? self?.controls.togglePlayback() : () }
            on(.twinToggleFullScreen) { [weak self] _ in
                if self?.respondsToCommands == true { self?.toggleFullScreenAction?() }
            }
            on(.twinScreenshot) { [weak self] _ in
                if self?.respondsToCommands == true { self?.controls.takeScreenshot() }
            }
            on(.twinToggleGIF) { [weak self] _ in
                if self?.respondsToCommands == true { self?.controls.toggleQuickGIF() }
            }
            on(.twinTogglePictureInPicture) { [weak self] _ in
                // Only the active PiP owner can return from a non-key window.
                // Starting a new session still requires a focused player.
                guard let self, self.controls.pictureInPictureActive || self.respondsToCommands else { return }
                self.togglePictureInPicture()
            }
            on(.twinSeekBy) { [weak self] delta in
                if self?.respondsToCommands == true, let delta { self?.controls.skip(delta) }
            }
            on(.twinABLoopMark) { [weak self] _ in
                if self?.respondsToCommands == true { self?.controls.toggleABLoopMark() }
            }
            on(.twinStepFrame) { [weak self] delta in
                if self?.respondsToCommands == true, let delta { self?.controls.stepFrame(by: delta >= 0 ? 1 : -1) }
            }
        }

        func stopObservingCommands() {
            commandObservers.forEach(NotificationCenter.default.removeObserver)
            commandObservers = []
        }

        private var respondsToCommands: Bool {
            guard let view = playerView, view.window != nil, sourcePlayer?.currentItem != nil else { return false }
            return fullScreenPresenter != nil || view.window?.isKeyWindow == true
        }

        /// 画中画：按需创建专用的 AVPlayerLayer 与控制器（平时不创建，避免同一画面合成两次）。
        /// 进入画中画时主窗口保持原样，用户可以继续浏览；画中画关闭后释放这一层。
        func togglePictureInPicture() {
            if controls.pictureInPictureActive || pictureInPictureController?.isPictureInPictureActive == true {
                returnFromPictureInPicture()
                return
            }
            if pendingPictureInPictureStart {
                tearDownPictureInPicture()
                return
            }
            if fullScreenPresenter != nil { leaveFullScreen() }
            guard preparePictureInPicture() else {
                controls.showNotice("当前系统不支持画中画")
                return
            }
            startPictureInPictureWhenReady()
        }

        func returnFromPictureInPicture() {
            if let controller = pictureInPictureController, controller.isPictureInPictureActive {
                controller.stopPictureInPicture()
            } else if controls.pictureInPictureActive {
                // A stale placeholder must never start a second PiP session.
                didStopPictureInPicture()
            }
        }

        private func preparePictureInPicture() -> Bool {
            if pictureInPictureController != nil { return true }
            guard AVPictureInPictureController.isPictureInPictureSupported(), let host = pictureInPictureHost,
                let player = sourcePlayer
            else { return false }
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspect
            host.playerLayer = layer
            guard let controller = AVPictureInPictureController(playerLayer: layer) else {
                layer.removeFromSuperlayer()
                return false
            }
            let delegate = PictureInPictureDelegate(coordinator: self)
            controller.delegate = delegate
            pictureInPictureLayer = layer
            pictureInPictureController = controller
            pictureInPictureDelegate = delegate
            return true
        }

        func tearDownPictureInPicture() {
            pendingPictureInPictureStart = false
            pictureInPictureController?.delegate = nil
            if pictureInPictureController?.isPictureInPictureActive == true {
                pictureInPictureController?.stopPictureInPicture()
            }
            playerView?.isHidden = false
            pictureInPictureHost?.showPlaceholder(false)
            pictureInPictureController = nil
            pictureInPictureDelegate = nil
            pictureInPictureLayer?.removeFromSuperlayer()
            pictureInPictureLayer = nil
            pictureInPictureHost?.playerLayer = nil
            if controls.pictureInPictureActive { controls.setPictureInPicture(active: false, available: true) }
            unhideAfterPictureInPicture()
        }

        private func startPictureInPictureWhenReady() {
            guard let controller = pictureInPictureController else { return }
            if controller.isPictureInPicturePossible {
                pendingPictureInPictureStart = false
                controller.startPictureInPicture()
                return
            }
            pendingPictureInPictureStart = true
            controls.showNotice("正在准备画中画")
            Task { @MainActor [weak self, weak controller] in
                for _ in 0..<24 {
                    guard let self, let controller, controller === self.pictureInPictureController,
                          self.pendingPictureInPictureStart else { return }
                    if controller.isPictureInPicturePossible {
                        self.pendingPictureInPictureStart = false
                        controller.startPictureInPicture()
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                guard let self, let controller, controller === self.pictureInPictureController,
                      self.pendingPictureInPictureStart else { return }
                self.tearDownPictureInPicture()
                self.controls.showNotice("当前画面暂不支持画中画")
            }
        }

        func toggleFullScreen(
            player: AVPlayer,
            danmakuOn: Binding<Bool>,
            title: String,
            status: String,
            onOpenSettings: (() -> Void)?,
            onShowPlaylist: (() -> Void)?
        ) {
            if controls.fullScreenActive {
                leaveFullScreen()
            } else {
                enterFullScreen(
                    player: player,
                    danmakuOn: danmakuOn,
                    title: title,
                    status: status,
                    onOpenSettings: onOpenSettings,
                    onShowPlaylist: onShowPlaylist)
            }
        }

        func leaveFullScreen() {
            guard controls.fullScreenActive else { return }
            if let fullScreenKeyMonitor {
                NSEvent.removeMonitor(fullScreenKeyMonitor)
                self.fullScreenKeyMonitor = nil
            }
            overlay.mirror = nil
            fullScreenPresenter?.close()
            fullScreenPresenter = nil
            playerView?.player = sourcePlayer
            playerView?.window?.makeKeyAndOrderFront(nil)
            controls.setFullScreen(false)
        }

        private func enterFullScreen(
            player: AVPlayer,
            danmakuOn: Binding<Bool>,
            title: String,
            status: String,
            onOpenSettings: (() -> Void)?,
            onShowPlaylist: (() -> Void)?
        ) {
            let presenter = PlayerFullScreenWindow(
                player: player,
                screen: playerView?.window?.screen ?? NSScreen.main ?? NSScreen.screens[0],
                danmaku: danmakuItems,
                danmakuOn: danmakuOn,
                title: title,
                status: status,
                controls: controls,
                onClose: { [weak self] in self?.leaveFullScreen() },
                onOpenSettings: onOpenSettings,
                onShowPlaylist: onShowPlaylist,
                onPictureInPicture: { [weak self] in self?.togglePictureInPicture() },
                stream: stream,
                onGoLive: onGoLive,
                liveQualityMenu: liveQualityMenu)
            overlay.mirror = presenter.fullScreenOverlay
            wireDanmakuActions(on: presenter.fullScreenOverlay)
            presenter.onMouseAction = { [weak self] in self?.perform($0) }
            fullScreenPresenter = presenter
            presenter.show()
            fullScreenKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return event }
                Task { @MainActor in self?.leaveFullScreen() }
                return nil
            }
            controls.setFullScreen(true)
        }

        /// 执行鼠标操作绑定的动作。
        func perform(_ action: PlayerPreferences.MouseAction) {
            switch action {
            case .none: break
            case .playPause: controls.togglePlayback()
            case .fullScreen: toggleFullScreenAction?()
            case .seekForward: controls.skip(PlayerPreferences.seekStep)
            case .seekBackward: controls.skip(-PlayerPreferences.seekStep)
            case .volumeUp: controls.adjustVolume(by: PlayerPreferences.volumeStep)
            case .volumeDown: controls.adjustVolume(by: -PlayerPreferences.volumeStep)
            case .toggleDanmaku:
                let d = UserDefaults.standard
                d.set(!d.bool(forKey: DanmakuSettings.Key.on), forKey: DanmakuSettings.Key.on)
            case .pictureInPicture: togglePictureInPicture()
            case .screenshot: controls.takeScreenshot()
            case .toggleMute: controls.toggleMute()
            case .holdSpeed: break  // 只用于“长按画面”，由 PlayerChromeAutoHider 处理按下与松开。
            }
        }

        /// 画中画开始后隐藏整个应用（只留系统画中画小窗）；结束时恢复。
        private var hidAppForPictureInPicture = false

        func didStartPictureInPicture() {
            pendingPictureInPictureStart = false
            controls.setPictureInPicture(active: true, available: true)
            // 画中画期间收起主播放器的画面（显示“画中画播放中”占位），回来时小窗只落在画中画图层上，
            // 不会和主播放器同时出现两份画面。
            playerView?.isHidden = true
            pictureInPictureHost?.showPlaceholder(true)
            if PlayerPreferences.pipHidesApp, !NSApp.isHidden {
                hidAppForPictureInPicture = true
                NSApp.hide(nil)
            }
        }

        func didStopPictureInPicture() {
            controls.setPictureInPicture(active: false, available: true)
            pictureInPictureHost?.showPlaceholder(false)
            // 回位动画已经结束：恢复主播放器（与画中画图层画面相同、位置相同，切换无感）。
            if let view = playerView, let container = view.superview { view.frame = container.bounds }
            playerView?.isHidden = false
            unhideAfterPictureInPicture()
            // 画中画专用的播放图层在回位动画结束后再移除，避免和播放器自己的画面切换时闪一下。
            let oldController = pictureInPictureController
            Task { @MainActor [weak self, weak oldController] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, let oldController, oldController === self.pictureInPictureController,
                      !self.pendingPictureInPictureStart, !oldController.isPictureInPictureActive else { return }
                self.tearDownPictureInPicture()
            }
        }

        func unhideAfterPictureInPicture() {
            guard hidAppForPictureInPicture else { return }
            hidAppForPictureInPicture = false
            PictureInPictureRestore.bringAppToFront(window: playerView?.window)
        }

        func didFailToStartPictureInPicture() {
            pendingPictureInPictureStart = false
            playerView?.isHidden = false
            pictureInPictureHost?.showPlaceholder(false)
            controls.setPictureInPicture(active: false, available: true)
            controls.showNotice("画中画启动失败")
            tearDownPictureInPicture()
        }

        /// 画中画窗口上的“返回”按钮：把主窗口带回前台。
        func restoreFromPictureInPicture() {
            hidAppForPictureInPicture = false
            PictureInPictureRestore.bringAppToFront(window: playerView?.window)
            // 回位动画以画中画图层的位置为终点：先按当前布局校正一次，并收起占位文字。
            pictureInPictureHost?.superview?.layoutSubtreeIfNeeded()
            pictureInPictureHost?.syncLayerFrame()
            pictureInPictureHost?.showPlaceholder(false)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// 播放器总是用父视图给的尺寸（16:9 由 PlayerCard 决定），不使用内部控件算出来的固有尺寸，
    /// 否则标题很长时播放器会比所在的栏还宽，把侧栏挤出窗口。
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PlayerContainerView, context: Context) -> CGSize? {
        let width = proposal.width ?? 640
        return CGSize(width: width, height: proposal.height ?? width * 9 / 16)
    }

    func makeNSView(context: Context) -> PlayerContainerView {
        let container = PlayerContainerView()
        let view = container.playerView
        view.player = player
        context.coordinator.playerView = view
        context.coordinator.pictureInPictureHost = container.pictureInPictureHost
        container.pictureInPictureHost.onReturn = { [weak coordinator = context.coordinator] in
            coordinator?.returnFromPictureInPicture()
        }
        context.coordinator.sourcePlayer = player
        context.coordinator.controls.attach(player, live: onGoLive != nil)
        context.coordinator.danmakuItems = danmaku
        context.coordinator.stream = stream
        context.coordinator.onGoLive = onGoLive
        context.coordinator.onCloseAction = onClose
        context.coordinator.onOpenSettingsAction = onOpenSettings
        context.coordinator.onShowPlaylistAction = onShowPlaylist
        context.coordinator.liveQualityMenu = liveQualityMenu
        context.coordinator.lastStreamID = stream.map(ObjectIdentifier.init)
        context.coordinator.lastHasClose = onClose != nil
        context.coordinator.lastHasOpenSettings = onOpenSettings != nil
        context.coordinator.lastHasShowPlaylist = onShowPlaylist != nil
        context.coordinator.lastHasGoLive = onGoLive != nil
        context.coordinator.lastHasLiveQualityMenu = liveQualityMenu != nil
        context.coordinator.lastDanmakuOn = danmakuOn
        context.coordinator.controls.snapshotTitle = title
        context.coordinator.controls.danmakuLayerProvider = { [weak coordinator = context.coordinator] in
            guard let overlay = coordinator?.overlay, !overlay.isHidden else { return nil }
            return overlay.layer
        }
        if let overlayHost = view.contentOverlayView {
            // 自绘 HDR 层最底下，其上是 AI 增强层，再上是弹幕。
            let hdrView = context.coordinator.hdrView
            hdrView.frame = overlayHost.bounds
            hdrView.autoresizingMask = [.width, .height]
            overlayHost.addSubview(hdrView)
            hdrView.attach(player: player)
            // Anime4K 层（与自绘 HDR 互斥：HDR 画面不处理）。
            let anime4kView = context.coordinator.anime4kView
            anime4kView.frame = overlayHost.bounds
            anime4kView.autoresizingMask = [.width, .height]
            overlayHost.addSubview(anime4kView)
            anime4kView.onRunningChange = { [weak coordinator = context.coordinator] running in
                coordinator?.enhancer.anime4kActive = running
            }
            anime4kView.attach(player: player)
            // 仅音频时的封面层（与画面同层，弹幕之下）。
            if let stream {
                let artwork = PassthroughHostingView(rootView: AudioOnlyArtwork(stream: stream))
                artwork.frame = overlayHost.bounds
                artwork.autoresizingMask = [.width, .height]
                overlayHost.addSubview(artwork)
            }
            // AI 增强层（画面之上、弹幕之下）。
            let enhancer = context.coordinator.enhancer
            enhancer.frame = overlayHost.bounds
            enhancer.autoresizingMask = [.width, .height]
            overlayHost.addSubview(enhancer)
            enhancer.attach(player: player)
            let overlay = context.coordinator.overlay
            overlay.frame = overlayHost.bounds
            overlay.autoresizingMask = [.width, .height]
            overlay.player = player
            overlayHost.addSubview(overlay)
            onOverlay?(overlay)

            if showsChrome {
                let topLeadingHost = NSHostingView(
                    rootView: topLeadingControls(coordinator: context.coordinator))
                topLeadingHost.translatesAutoresizingMaskIntoConstraints = false
                overlayHost.addSubview(topLeadingHost)
                NSLayoutConstraint.activate([
                    topLeadingHost.topAnchor.constraint(equalTo: overlayHost.topAnchor, constant: 14),
                    topLeadingHost.leadingAnchor.constraint(equalTo: overlayHost.leadingAnchor, constant: 14),
                ])
                context.coordinator.topLeadingHost = topLeadingHost

                let topHost = NSHostingView(rootView: topBar(coordinator: context.coordinator))
                topHost.translatesAutoresizingMaskIntoConstraints = false
                overlayHost.addSubview(topHost)
                // 标题居中；约束优先级低于 required，窄窗口下绝不反推撑偏 AVPlayerView 的视频层。
                let titleCenter = topHost.centerXAnchor.constraint(equalTo: overlayHost.centerXAnchor)
                titleCenter.priority = .defaultHigh
                let titleLeading = topHost.leadingAnchor.constraint(greaterThanOrEqualTo: topLeadingHost.trailingAnchor, constant: 10)
                titleLeading.priority = .init(740)
                let titleTrailing = topHost.trailingAnchor.constraint(lessThanOrEqualTo: overlayHost.trailingAnchor, constant: -18)
                titleTrailing.priority = .init(740)
                NSLayoutConstraint.activate([
                    titleCenter,
                    topHost.topAnchor.constraint(equalTo: overlayHost.topAnchor, constant: 14),
                    titleLeading,
                    titleTrailing,
                ])
                context.coordinator.topHost = topHost

                let networkHost = NSHostingView(
                    rootView: PlayerNetworkBadge(model: context.coordinator.controls, chromeScale: context.coordinator.chromeScale))
                networkHost.translatesAutoresizingMaskIntoConstraints = false
                overlayHost.addSubview(networkHost)
                let titleBeforeNetwork = topHost.trailingAnchor.constraint(
                    lessThanOrEqualTo: networkHost.leadingAnchor, constant: -8)
                titleBeforeNetwork.priority = .init(740)
                NSLayoutConstraint.activate([
                    networkHost.topAnchor.constraint(equalTo: overlayHost.topAnchor, constant: 14),
                    networkHost.trailingAnchor.constraint(equalTo: overlayHost.trailingAnchor, constant: -14),
                    titleBeforeNetwork,
                ])
                context.coordinator.networkHost = networkHost

                let toolbarHost = NSHostingView(
                    rootView: controlsView(for: view, coordinator: context.coordinator))
                toolbarHost.translatesAutoresizingMaskIntoConstraints = false
                toolbarHost.clipsToBounds = false
                toolbarHost.wantsLayer = true
                toolbarHost.layer?.masksToBounds = false
                overlayHost.addSubview(toolbarHost)
                context.coordinator.barLayout.install(bar: toolbarHost, in: overlayHost)
                let coordinator = context.coordinator
                context.coordinator.barLayout.onContainerResize = { [weak coordinator] size in
                    guard let coordinator else { return }
                    // 控件整体随播放器宽度缩小（不放大），控制条的首选宽度跟着缩。
                    let scale = ChromeScale.value(forPlayerWidth: size.width)
                    if abs(scale - coordinator.chromeScale.value) > 0.005 {
                        coordinator.chromeScale.value = scale
                        coordinator.barLayout.setPreferredWidth(FloatingBarLayout.barWidth * scale)
                    }
                    // 两侧各留出左上按钮组（约 110pt）与网速胶囊（约 100pt）的位置，标题居中时也不会重叠。
                    // 标题宽度按缩放前的尺寸计算（控件内部按原尺寸排版）。
                    let width = max(120, min(560, (size.width - 28) / scale - 2 * 150))
                    guard abs(width - coordinator.maxTitleWidth) > 1 else { return }
                    coordinator.maxTitleWidth = width
                    coordinator.topHost?.rootView = PlayerTopBar(
                        title: coordinator.title, status: coordinator.status, maxTitleWidth: width,
                        chromeScale: coordinator.chromeScale)
                }
                context.coordinator.toolbarHost = toolbarHost

                let utilityHost = NSHostingView(rootView: utilityView(coordinator: context.coordinator))
                utilityHost.translatesAutoresizingMaskIntoConstraints = false
                overlayHost.addSubview(utilityHost)
                NSLayoutConstraint.activate([
                    utilityHost.trailingAnchor.constraint(equalTo: overlayHost.trailingAnchor, constant: -14),
                    utilityHost.centerYAnchor.constraint(equalTo: overlayHost.centerYAnchor),
                ])
                context.coordinator.utilityHost = utilityHost

                // 浮层只能跟随播放器的大小，不能反过来把播放器撑大：
                // 不把 SwiftUI 内容的最小尺寸变成约束，横向允许压缩（长标题在内部截断）。
                for host in [topLeadingHost, topHost, networkHost, toolbarHost, utilityHost] as [NSView] {
                    (host as? NSHostingView<PlayerTopBar>)?.sizingOptions = [.intrinsicContentSize]
                    (host as? NSHostingView<PlayerControlsView>)?.sizingOptions = [.intrinsicContentSize]
                    host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                    host.setContentHuggingPriority(.defaultLow, for: .horizontal)
                }
                let hider = context.coordinator.autoHider
                hider.frame = overlayHost.bounds
                hider.autoresizingMask = [.width, .height]
                hider.chrome = [topLeadingHost, topHost, networkHost, toolbarHost, utilityHost]
                hider.attach(player: player)
                hider.onMouseAction = { [weak coordinator = context.coordinator] in coordinator?.perform($0) }
                context.coordinator.controls.bindChrome(of: hider)
                view.onScrollWheel = { [weak hider] event in hider?.scrollWheel(with: event) }
                overlayHost.addSubview(hider, positioned: .below, relativeTo: topLeadingHost)
            } else {
                // 小窗模式：零 Auto Layout 浮层约束，保留单击播放/暂停与滚轮转发。
                let hider = context.coordinator.autoHider
                hider.frame = overlayHost.bounds
                hider.autoresizingMask = [.width, .height]
                hider.chrome = []
                hider.attach(player: player)
                hider.onMouseAction = { [weak coordinator = context.coordinator] in coordinator?.perform($0) }
                context.coordinator.controls.bindChrome(of: hider)
                view.onScrollWheel = { [weak hider] event in hider?.scrollWheel(with: event) }
                overlayHost.addSubview(hider)
            }
        }
        view.controlsStyle = .none
        view.showsFullScreenToggleButton = false
        view.allowsPictureInPicturePlayback = true
        view.videoGravity = PlayerPreferences.videoGravity
        PlayerPreferences.applyHDRDisplay(to: view)
        context.coordinator.controls.setPictureInPicture(
            active: false, available: AVPictureInPictureController.isPictureInPictureSupported())
        context.coordinator.observeCommands()
        return container
    }

    func updateNSView(_ container: PlayerContainerView, context: Context) {
        PlayerPreferences.applyHDRDisplay(to: container.playerView)
        let gravity = PlayerPreferences.videoGravity
        if container.playerView.videoGravity != gravity { container.playerView.videoGravity = gravity }
        let vt = PlayerPreferences.VideoTransform.current
        container.playerView.wantsLayer = true
        if let layer = container.playerView.layer {
            let next = vt.layerTransform()
            if !CATransform3DEqualToTransform(layer.sublayerTransform, next) {
                layer.sublayerTransform = next
            }
        }
        context.coordinator.fullScreenPresenter?.applyVideoGravity(gravity)
        context.coordinator.enhancer.hdrSuspended = stream?.playingIsHDR ?? false
        if let stream { PlayerHDRState.shared.active = stream.playingIsHDR }
        let view = container.playerView
        if view.player !== player {
            view.player = player
            context.coordinator.sourcePlayer = player
        }
        context.coordinator.controls.attach(player, live: onGoLive != nil)
        if context.coordinator.version != danmakuVersion {
            context.coordinator.version = danmakuVersion
            context.coordinator.danmakuItems = danmaku
            context.coordinator.overlay.player = player
            context.coordinator.overlay.setItems(danmaku)
        }
        let coordinator = context.coordinator
        let streamID = stream.map(ObjectIdentifier.init)
        let hasClose = onClose != nil
        let hasOpenSettings = onOpenSettings != nil
        let hasShowPlaylist = onShowPlaylist != nil
        let hasGoLive = onGoLive != nil
        let hasLiveQualityMenu = liveQualityMenu != nil

        coordinator.stream = stream
        coordinator.onGoLive = onGoLive
        coordinator.onCloseAction = onClose
        coordinator.onOpenSettingsAction = onOpenSettings
        coordinator.onShowPlaylistAction = onShowPlaylist
        coordinator.liveQualityMenu = liveQualityMenu
        coordinator.controls.snapshotTitle = title

        // 仅在对应浮层的结构性输入确实变化时才重建 NSHostingView.rootView，避免父视图任意重绘时反复重排 4 套 Liquid Glass 浮层。
        if coordinator.title != title || coordinator.status != status {
            coordinator.topHost?.rootView = topBar(coordinator: coordinator)
        }
        if coordinator.lastHasClose != hasClose {
            coordinator.lastHasClose = hasClose
            coordinator.topLeadingHost?.rootView = topLeadingControls(coordinator: coordinator)
        }
        if coordinator.lastStreamID != streamID
            || coordinator.lastHasGoLive != hasGoLive
            || coordinator.lastHasLiveQualityMenu != hasLiveQualityMenu
            || hasLiveQualityMenu
            || coordinator.lastDanmakuOn != danmakuOn
        {
            coordinator.lastHasGoLive = hasGoLive
            coordinator.lastHasLiveQualityMenu = hasLiveQualityMenu
            coordinator.lastDanmakuOn = danmakuOn
            coordinator.toolbarHost?.rootView = controlsView(for: view, coordinator: coordinator)
        }
        if coordinator.lastStreamID != streamID
            || coordinator.lastHasOpenSettings != hasOpenSettings
            || coordinator.lastHasShowPlaylist != hasShowPlaylist
        {
            coordinator.lastHasOpenSettings = hasOpenSettings
            coordinator.lastHasShowPlaylist = hasShowPlaylist
            coordinator.utilityHost?.rootView = utilityView(coordinator: coordinator)
        }
        coordinator.lastStreamID = streamID
        coordinator.toggleFullScreenAction = { [weak coordinator] in
            coordinator?.toggleFullScreen(
                player: player, danmakuOn: $danmakuOn, title: title, status: status,
                onOpenSettings: onOpenSettings, onShowPlaylist: onShowPlaylist)
        }
    }

    static func dismantleNSView(_ view: PlayerContainerView, coordinator: Coordinator) {
        coordinator.tearDownPictureInPicture()
        coordinator.enhancer.detach()
        coordinator.hdrView.detach()
        coordinator.anime4kView.detach()
        coordinator.stopObservingCommands()
        coordinator.controls.detach()
        coordinator.overlay.player = nil
        coordinator.leaveFullScreen()
        coordinator.barLayout.uninstall()
    }

    private func topBar(coordinator: Coordinator) -> PlayerTopBar {
        coordinator.title = title
        coordinator.status = status
        return PlayerTopBar(
            title: title, status: status, maxTitleWidth: coordinator.maxTitleWidth, chromeScale: coordinator.chromeScale)
    }

    private func controlsView(for view: AVPlayerView, coordinator: Coordinator) -> PlayerControlsView {
        PlayerControlsView(
            model: coordinator.controls,
            danmakuOn: $danmakuOn,
            onToggleFullScreen: { [weak coordinator] in
                coordinator?.toggleFullScreenAction?()
            },
            onOpenSettings: onOpenSettings == nil ? nil : { [weak coordinator] in coordinator?.onOpenSettingsAction?() },
            onShowPlaylist: onShowPlaylist == nil ? nil : { [weak coordinator] in coordinator?.onShowPlaylistAction?() },
            stream: stream,
            onDrag: { [weak coordinator] in coordinator?.barLayout.drag($0) },
            onDragEnded: { [weak coordinator] in coordinator?.barLayout.endDrag() },
            onResetPosition: { [weak coordinator] in coordinator?.barLayout.reset() },
            onGoLive: onGoLive == nil ? nil : { [weak coordinator] in coordinator?.onGoLive?() },
            liveQualityMenu: liveQualityMenu,
            chromeScale: coordinator.chromeScale)
    }

    private func topLeadingControls(coordinator: Coordinator) -> PlayerTopLeadingControls {
        // 全屏里的返回只退出全屏。页面上的返回交给播放页（收成小窗），不要在退出全屏的同时把视频收起来。
        let onBack: (() -> Void)? = onClose == nil ? nil : { [weak coordinator] in
            guard let coordinator else { return }
            if coordinator.controls.fullScreenActive {
                coordinator.leaveFullScreen()
            } else {
                coordinator.onCloseAction?()
            }
        }
        return PlayerTopLeadingControls(
            model: coordinator.controls,
            onBack: onBack,
            onPictureInPicture: { [weak coordinator] in coordinator?.togglePictureInPicture() },
            chromeScale: coordinator.chromeScale)
    }

    private func utilityView(coordinator: Coordinator) -> PlayerUtilityBar {
        PlayerUtilityBar(
            model: coordinator.controls,
            onOpenSettings: onOpenSettings == nil ? nil : { [weak coordinator] in coordinator?.onOpenSettingsAction?() },
            onShowPlaylist: onShowPlaylist == nil ? nil : { [weak coordinator] in coordinator?.onShowPlaylistAction?() },
            stream: stream,
            chromeScale: coordinator.chromeScale)
    }
}

/// AppKit 的画中画代理是 nonisolated 协议；这里只做转发，窗口与播放器状态仍回到主线程修改。
fileprivate final class PictureInPictureDelegate: NSObject, AVPictureInPictureControllerDelegate {
    weak var coordinator: PlayerView.Coordinator?

    init(coordinator: PlayerView.Coordinator) {
        self.coordinator = coordinator
    }

    func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak coordinator] in
            coordinator?.didStartPictureInPicture()
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak coordinator] in
            coordinator?.didStopPictureInPicture()
        }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        // 先把应用和播放窗口带回前台、等窗口真正画出来，再告诉系统“界面已恢复”。
        // 否则小窗会飞向一个还隐藏着的窗口，回去的动画会卡一下。
        // 播放页已经关掉（coordinator 不在了）时也要把应用带回来。
        let done = PiPCompletion(handler: completionHandler)
        Task { @MainActor [weak coordinator] in
            if let coordinator {
                coordinator.restoreFromPictureInPicture()
            } else {
                PictureInPictureRestore.bringAppToFront(window: nil)
            }
            // 等一帧多（取消隐藏与窗口前置的动画开始后），让小窗飞回到可见的播放区域。
            try? await Task.sleep(for: .milliseconds(120))
            done.handler(true)
        }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: any Error
    ) {
        Task { @MainActor [weak coordinator] in
            coordinator?.didFailToStartPictureInPicture()
        }
    }
}


/// 仅音频播放时铺满画面区域的封面（模糊背景 + 封面 + 提示）。不播放仅音频时什么也不画。
struct AudioOnlyArtwork: View {
    let stream: PlayerModel

    var body: some View {
        if stream.audioOnly {
            ZStack {
                Color.black
                RemoteImage(url: stream.coverURL, width: 480)
                    .scaledToFill()
                    .blur(radius: 40)
                    .opacity(0.5)
                    .clipped()
                VStack(spacing: TwinSpacing.m) {
                    RemoteImage(url: stream.coverURL, width: 480)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .frame(maxWidth: 360)
                        .clipShape(RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous))
                        .twinShadow(.overlay)
                    Label("仅音频播放中", systemImage: "headphones")
                        .font(.system(size: TwinFont.Size.body, weight: .semibold))
                        .foregroundStyle(TwinTheme.playerPrimaryText)
                }
                .padding(40)
            }
        }
    }
}

/// 不拦截鼠标的 NSHostingView（点击交给下面的播放器与控件）。
final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}


/// 从画中画回到应用：取消隐藏、强制激活（画中画窗口属于系统进程，macOS 14 起的协作式激活 NSApp.activate()
/// 在别的应用处于前台时可能被拒绝，结果是窗口恢复了却不到前台）、取消最小化并把播放窗口放到最前。
@MainActor
enum PictureInPictureRestore {
    static func bringAppToFront(window: NSWindow?) {
        NSApp.unhide(nil)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate(ignoringOtherApps: true)
        let target = window ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible || $0.isMiniaturized }
        guard let target else { return }
        if target.isMiniaturized { target.deminiaturize(nil) }
        target.makeKeyAndOrderFront(nil)
        target.orderFrontRegardless()
    }
}

/// 画中画恢复的完成回调：AVKit 给的闭包不是 Sendable，包一层在主线程里调用。
private struct PiPCompletion: @unchecked Sendable {
    let handler: (Bool) -> Void
}

/// 只有画中画期间显示的返回按钮接收鼠标操作。
final class PictureInPictureHostView: NSView {
    var playerLayer: AVPlayerLayer? {
        didSet {
            oldValue?.removeFromSuperlayer()
            if let playerLayer {
                wantsLayer = true
                layer?.insertSublayer(playerLayer, at: 0)
                syncLayerFrame()
            }
        }
    }

    var onReturn: (() -> Void)?
    private(set) var showingPlaceholder = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard showingPlaceholder, let hit = super.hitTest(point),
              hit === returnButton || hit.isDescendant(of: returnButton) else { return nil }
        return hit
    }

    private(set) lazy var returnButton: NSButton = {
        let button = NSButton(title: "返回主播放器", target: self, action: #selector(requestReturn))
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.image = NSImage(systemSymbolName: "pip.exit", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.setAccessibilityLabel("返回主播放器")
        button.toolTip = "结束画中画，保留当前播放进度"
        return button
    }()

    @objc private func requestReturn() {
        guard showingPlaceholder else { return }
        onReturn?()
    }

    private lazy var placeholder: NSStackView = {
        let label = NSTextField(labelWithString: "画中画播放中")
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = NSColor.secondaryLabelColor
        let panel = NSStackView(views: [label, returnButton])
        panel.orientation = .vertical
        panel.alignment = .centerX
        panel.spacing = 12
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panel)
        NSLayoutConstraint.activate([
            panel.centerXAnchor.constraint(equalTo: centerXAnchor),
            panel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        return panel
    }()

    func showPlaceholder(_ show: Bool) {
        guard show != showingPlaceholder else { return }
        showingPlaceholder = show
        wantsLayer = true
        layer?.backgroundColor = show ? NSColor(white: 0.075, alpha: 1).cgColor : nil
        placeholder.isHidden = !show
    }

    override func layout() {
        super.layout()
        syncLayerFrame()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncLayerFrame()
    }

    func syncLayerFrame() {
        guard let playerLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}
