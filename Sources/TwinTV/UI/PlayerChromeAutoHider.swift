import AVFoundation
import AVKit
import AppKit

/// 播放器控件的自动隐藏。铺满视频区域、不拦截点击，只用 tracking area 观察鼠标：
/// - 鼠标移动 → 立即显示全部控件，并重新计时；
/// - 播放中、鼠标静止 2.5 秒且不在控件上 → 淡出控件（全屏时同时隐藏鼠标指针）；
/// - 暂停时始终显示；鼠标离开视频区域 → 1 秒后淡出。
///
/// 内嵌播放器与独立全屏窗口共用；`chrome` 是要一起显隐的控件视图（标题、控制条、工具条等）。
@MainActor
final class PlayerChromeAutoHider: NSView {
    var chrome: [NSView] = []
    weak var player: AVPlayer?
    var hidesCursor = false

    private var hideWork: DispatchWorkItem?
    private var visible = true
    private var rateObservation: NSKeyValueObservation?

    /// 鼠标静止多久后隐藏：与系统播放器、wiliwili 的 OSD 隐藏时间同量级。
    /// 设置里的“控制条自动隐藏”时间；0 为不自动隐藏。
    private static var idleDelay: TimeInterval { PlayerPreferences.chromeHideDelay }

    /// 鼠标操作（单击、双击、滚轮、中键、侧键）对应的动作，由播放器执行。
    var onMouseAction: ((PlayerPreferences.MouseAction) -> Void)?
    /// 控件淡入或淡出。隐藏期间可以停掉只为时间文字服务的刷新。
    var onChromeVisible: ((Bool) -> Void)?
    /// 离开窗口时取消上面的登记。
    var onChromeRemoved: (() -> Void)?
    private var pendingSingleClick: DispatchWorkItem?
    private var chromeObserver: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            if chromeObserver == nil {
                chromeObserver = NotificationCenter.default.addObserver(
                    forName: .twinShowPlayerChrome, object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.show(scheduleHide: true) }
                }
            }
            onChromeVisible?(visible)
        } else {
            if let chromeObserver {
                NotificationCenter.default.removeObserver(chromeObserver)
                self.chromeObserver = nil
            }
            hideWork?.cancel()
            hideWork = nil
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
            longPressWork?.cancel()
            longPressWork = nil
            onChromeRemoved?()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 没有设置任何鼠标操作时完全透明（点击交给下面的视图）；设置了才接收点击。
    /// 右键放行给下层弹幕视图（右键单条弹幕点赞 / 复制 / 屏蔽）。
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let type = NSApp.currentEvent?.type, type == .rightMouseDown || type == .rightMouseUp {
            return nil
        }
        guard onMouseAction != nil, PlayerPreferences.anyMouseActionEnabled,
            let local = superview.map({ convert(point, from: $0) }), bounds.contains(local)
        else { return nil }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var longPressWork: DispatchWorkItem?
    private var longPressActive = false
    private var pendingClick: NSEvent?

    /// 设置了“长按画面 → 按住时加速”：按下先等 0.35 秒，到时开始加速；提前松开则按普通点击处理。
    override func mouseDown(with event: NSEvent) {
        show(scheduleHide: true)
        if event.clickCount == 1, PlayerPreferences.action(for: .longPress) == .holdSpeed {
            pendingClick = event
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.pendingClick != nil else { return }
                    self.pendingClick = nil
                    self.longPressActive = true
                    PlaybackControlsModel.current?.beginHoldSpeed()
                }
            }
            longPressWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
            return
        }
        handleClick(event)
    }

    override func mouseUp(with event: NSEvent) {
        longPressWork?.cancel()
        longPressWork = nil
        if longPressActive {
            longPressActive = false
            PlaybackControlsModel.current?.endHoldSpeed()
        } else if let click = pendingClick {
            pendingClick = nil
            handleClick(click)
        }
    }

    private func handleClick(_ event: NSEvent) {
        let single = PlayerPreferences.action(for: .singleClick)
        let double = PlayerPreferences.action(for: .doubleClick)
        if event.clickCount == 2 {
            pendingSingleClick?.cancel()
            if double != .none { onMouseAction?(double) }
            return
        }
        if event.clickCount > 2 { return }
        guard single != .none else { return }
        if double == .none {
            onMouseAction?(single)
        } else {
            // 同时设置了双击：等双击间隔过去再执行单击，避免双击时先触发一次单击。
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.onMouseAction?(single) } }
            pendingSingleClick = work
            DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        let trigger: PlayerPreferences.MouseTrigger? = switch event.buttonNumber {
        case 2: .middleClick
        case 3: .sideBack
        case 4: .sideForward
        default: nil
        }
        guard let trigger, PlayerPreferences.action(for: trigger) != .none else {
            super.otherMouseDown(with: event)
            return
        }
        onMouseAction?(PlayerPreferences.action(for: trigger))
    }

    private var scrollAccumulator: CGFloat = 0

    override func scrollWheel(with event: NSEvent) {
        let up = PlayerPreferences.action(for: .scrollUp), down = PlayerPreferences.action(for: .scrollDown)
        // 未绑定滚轮动作时，直接越过 AVPlayerView 及其私有内部子视图，交给外层容器/ScrollView 滚动页面。
        guard up != .none || down != .none else {
            forwardScrollPastPlayerView(event)
            return
        }
        if event.phase == .began || event.phase == .ended || event.phase == .cancelled {
            scrollAccumulator = 0
        }
        // 忽略触控板松手后的惯性尾巴与横向为主的滑动，防止连续误触。
        guard event.momentumPhase.isEmpty, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else {
            return
        }
        // 触控板的连续滚动累积到一定距离才触发一次。
        scrollAccumulator += event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 10)
        if scrollAccumulator > 30 {
            scrollAccumulator = 0
            if up != .none { onMouseAction?(up) }
        } else if scrollAccumulator < -30 {
            scrollAccumulator = 0
            if down != .none { onMouseAction?(down) }
        }
    }

    /// 跳过 AVPlayerView 及其私有内容子视图，把滚轮直接交给 AVPlayerView 的外层父视图（即外层 ScrollView）。
    private func forwardScrollPastPlayerView(_ event: NSEvent) {
        var cursor: NSView? = superview
        while let view = cursor {
            if view is AVPlayerView {
                view.superview?.scrollWheel(with: event)
                return
            }
            cursor = view.superview
        }
        nextResponder?.scrollWheel(with: event)
    }

    func attach(player: AVPlayer) {
        self.player = player
        rateObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self else { return }
                // 暂停时把控件叫回来；开始播放后按空闲计时隐藏。
                if player.timeControlStatus == .paused { self.show(scheduleHide: false) } else { self.scheduleHide() }
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds, options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
                owner: self))
    }

    override func mouseMoved(with event: NSEvent) { show(scheduleHide: true) }
    override func mouseEntered(with event: NSEvent) { show(scheduleHide: true) }
    override func mouseExited(with event: NSEvent) { scheduleHide(after: 1) }

    func show(scheduleHide: Bool) {
        if !visible {
            visible = true
            onChromeVisible?(true)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = TwinMotion.chromeInDuration
                chrome.forEach { $0.animator().alphaValue = 1 }
            }
        }
        if scheduleHide { self.scheduleHide() } else { hideWork?.cancel() }
    }

    private func scheduleHide(after delay: TimeInterval = idleDelay) {
        hideWork?.cancel()
        guard delay > 0, Self.idleDelay > 0 else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.hideIfIdle() }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func hideIfIdle() {
        guard visible, player?.timeControlStatus == .playing else { return }
        // 鼠标停在某个控件上（拖进度条、调音量）时不隐藏。
        if let window, chrome.contains(where: { view in
            let p = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            return view.alphaValue > 0 && view.bounds.contains(p)
        }) {
            scheduleHide()
            return
        }
        visible = false
        onChromeVisible?(false)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = TwinMotion.chromeOutDuration
            chrome.forEach { $0.animator().alphaValue = 0 }
        }
        if hidesCursor { NSCursor.setHiddenUntilMouseMoves(true) }
    }
}

/// 浮动控制条的位置：固定宽度（不随窗口放大），可以在画面内拖动。位置按“可移动范围的比例”保存，
/// 窗口缩放、进出全屏后仍落在画面内的同一相对位置。内嵌播放器与全屏窗口共用同一份位置。
@MainActor
final class FloatingBarLayout {
    static let positionKey = "player.barPosition"
    static let barWidth: CGFloat = 620

    private weak var container: NSView?
    private weak var bar: NSView?
    private var centerX: NSLayoutConstraint?
    private var preferredWidth: NSLayoutConstraint?

    /// 控件缩放时改控制条的首选宽度（只缩不放）。
    func setPreferredWidth(_ width: CGFloat) {
        preferredWidth?.constant = width
        apply()
    }
    private var bottom: NSLayoutConstraint?
    private var dragStart: CGPoint?
    private var frameObserver: NSObjectProtocol?
    /// 容器尺寸变化时的额外回调（例如按宽度调整标题区）。
    var onContainerResize: ((CGSize) -> Void)?

    func install(bar: NSView, in container: NSView, width: CGFloat = FloatingBarLayout.barWidth) {
        self.bar = bar
        self.container = container
        let preferred = bar.widthAnchor.constraint(equalToConstant: width)
        preferred.priority = .init(740)
        preferredWidth = preferred
        let centerX = bar.centerXAnchor.constraint(equalTo: container.centerXAnchor)
        centerX.priority = .init(760)
        let bottom = bar.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14)
        bottom.priority = .init(760)
        let minLeading = bar.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 16)
        minLeading.priority = .init(900)
        let maxTrailing = bar.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -16)
        maxTrailing.priority = .init(900)
        let maxBottom = bar.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -8)
        maxBottom.priority = .init(900)
        let minTop = bar.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor, constant: 54)
        minTop.priority = .init(900)
        NSLayoutConstraint.activate([
            preferred, centerX, bottom,
            minLeading, maxTrailing, maxBottom, minTop,
        ])
        self.centerX = centerX
        self.bottom = bottom
        container.postsFrameChangedNotifications = true
        frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: container, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.apply()
                if let size = self.container?.bounds.size { self.onContainerResize?(size) }
            }
        }
        apply()
    }

    func uninstall() {
        if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
        frameObserver = nil
    }

    /// 保存的位置：x ∈ [-1, 1]（0 为居中），y ∈ [0, 1]（0 为贴底）。
    private var position: CGPoint {
        get {
            let parts = (UserDefaults.standard.string(forKey: Self.positionKey) ?? "").split(separator: ",")
            guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) else { return .zero }
            return CGPoint(x: x, y: y)
        }
        set {
            let x = min(1, max(-1, newValue.x)), y = min(1, max(0, newValue.y))
            UserDefaults.standard.set(String(format: "%.4f,%.4f", x, y), forKey: Self.positionKey)
        }
    }

    private var room: CGSize {
        guard let container, let bar else { return .zero }
        let size = container.bounds.size
        let barSize = bar.frame.size == .zero ? bar.fittingSize : bar.frame.size
        return CGSize(width: max(0, (size.width - barSize.width) / 2 - 16), height: max(0, size.height - barSize.height - 70))
    }

    func apply() {
        let p = position, r = room
        centerX?.constant = p.x * r.width
        bottom?.constant = -14 - p.y * r.height
    }

    /// 拖动中：translation 为按下后的位移（向下为正）。
    func drag(_ translation: CGSize) {
        if dragStart == nil { dragStart = position }
        guard let start = dragStart else { return }
        let r = room
        position = CGPoint(
            x: r.width > 0 ? start.x + translation.width / r.width : 0,
            y: r.height > 0 ? start.y - translation.height / r.height : 0)
        apply()
    }

    func endDrag() { dragStart = nil }

    func reset() {
        position = .zero
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = TwinMotion.quickDuration
            ctx.allowsImplicitAnimation = true
            apply()
            container?.layoutSubtreeIfNeeded()
        }
    }
}
