import AVFoundation
import AppKit
import QuartzCore

/// 弹幕层，挂在 AVPlayerView 的 `contentOverlayView` 上（画面之上、控制条之下）。
///
/// 排布算法移植自 wiliwili `DanmakuCore::draw`（`view/danmaku_core.cpp`），行为一致：
/// - 滚动弹幕速度 = (宽度 + 文字宽) / SECOND，SECOND = 0.12 × 速度设置；
/// - 一行可以放下新的滚动弹幕，需要上一条已完全进入屏幕（`scrollLines[k].first`），
///   且新弹幕到达左边缘时上一条已经离开（`scrollLines[k].second`）；
/// - 顶部弹幕从上往下找空行，底部弹幕从下往上找，各停留 CENTER_SECOND = 0.04 × 速度设置。
///
/// 与上游不同的地方（为了 Mac 上的性能与同步）：
/// - 位置只由播放器的媒体时间计算，不混用系统时钟：暂停、拖动、倍速天然同步，不需要另外校正；
/// - 每条弹幕的文字栅格化成位图交给 CALayer（只画排得上的，相同内容复用缓存），之后每帧只改位置，合成在 GPU 上完成；
/// - 由屏幕刷新驱动（`NSView.displayLink`），媒体时间没变时（暂停中）不做任何工作。
final class DanmakuOverlayView: NSView {
    weak var player: AVPlayer? {
        didSet {
            guard player !== oldValue else { return }
            playerStateObservation = player?.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in self?.updateDisplayLinkPause() }
            }
            personMasker.configure(player: player, enabled: settings.smartMask, targetLayer: layer)
            updateDisplayLinkPause()
        }
    }
    private var playerStateObservation: NSKeyValueObservation?
    private let personMasker = DanmakuPersonMasker()
    /// 没有 AVPlayer 时用的时钟（秒，单调递增）。YouTube 的画面在网页视图里，直播弹幕用它排布。
    var clock: (() -> Double)? {
        didSet { updateDisplayLinkPause() }
    }
    /// 当前时间：有时钟用时钟，否则取播放器的时间。
    private var now: Double? { clock?() ?? player?.currentTime().seconds }
    /// 全屏播放器镜像；直播追加弹幕时同步到第二个视频窗口。
    weak var mirror: DanmakuOverlayView?

    private var items: [DanmakuItem] = []
    /// 合并前的原始弹幕（切换“合并重复弹幕”时重新计算）。
    private var sourceItems: [DanmakuItem] = []
    /// 直播：最近出现过的内容与时间，用于合并重复。
    private var recentLive: [String: Double] = [:]
    private var nextIndex = 0
    private var lastTime: Double = -1
    private var active: [Active] = []
    private var scrollLines: [(first: Double, second: Double)] = []
    private var centerLines: [Double] = []
    private var settings = DanmakuSettings.Snapshot.current()
    private var settingsWatch: PreferenceWatch<DanmakuSettings.Snapshot>?
    private var displayLink: CADisplayLink?
    private var lastSize: CGSize = .zero
    private var lastBackingScale: CGFloat = 2
    /// 直播：弹幕只追加不回看，已经过去的可以丢掉（否则看几个小时直播，列表一直涨）。
    private var isStreaming = false
    /// 用完的图层留着给下一条弹幕用，不每条都新建、销毁。
    private var layerPool: [CALayer] = []
    /// 弹幕位图与缓存（见 DanmakuRasterizer）。
    let rasterizer = DanmakuRasterizer()
    /// 正在屏幕上的弹幕条数（测试用）。
    var activeCount: Int { active.count }

    private struct Active {
        let layer: CALayer
        let item: DanmakuItem
        let line: Int
        let length: CGFloat
        let speed: CGFloat
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        autoresizingMask = [.width, .height]
        // 弹幕设置变了才重排；拖音量、保存续播位置等无关写入不会走到这里（见 PreferenceWatch）。
        settingsWatch = PreferenceWatch { DanmakuSettings.Snapshot.current() } onChange: { [weak self] in self?.apply($0) }
        // 渲染调度与 macOS 显示切换（外接屏 / Retina 切换 / 窗口可见性 / 低电量）监听。
        RenderGovernor.install()
        for name in [
            RenderGovernor.changed,
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didChangeBackingPropertiesNotification,
            NSWindow.didChangeScreenNotification,
        ] {
            NotificationCenter.default.addObserver(self, selector: #selector(renderConditionsChanged), name: name, object: nil)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func renderConditionsChanged() {
        Task { @MainActor in
            self.updateDisplayLinkPause()
            let newScale = self.window?.backingScaleFactor ?? 2
            if newScale != self.lastBackingScale {
                self.lastBackingScale = newScale
                self.reset(at: self.lastTime)
            }
        }
    }

    /// 当前弹幕层是否应当驱动 DisplayLink（供调度与单元测试统一判定）。
    var shouldRunDisplayLink: Bool {
        guard !isHiddenOrHasHiddenAncestor, settings.on, !items.isEmpty else { return false }
        let base = RenderGovernor.decision(.danmaku, for: self)
        let playerActive = clock != nil || player?.timeControlStatus == .playing
        return base.run && playerActive
    }

    /// CPU 调度优化：弹幕关闭、没有弹幕、无播放器/暂停或视图隐藏时直接冻结 CADisplayLink，空闲 CPU 占用降至 0%；
    /// 同时卸载智能防挡 VideoOutput，避免暂停/隐藏窗口时保留采样管线。
    private func updateDisplayLinkPause() {
        guard let link = displayLink else { return }
        let base = RenderGovernor.decision(.danmaku, for: self)
        let shouldRun = shouldRunDisplayLink
        RenderGovernor.apply(RenderDecision(run: shouldRun, maxFPS: base.maxFPS), to: link)
        if !shouldRun {
            personMasker.detach(from: layer)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    /// 弹幕的互动：在一条弹幕上点右键（或按住 Control 点击）弹出菜单——复制、屏蔽这条内容、点赞。
    /// 左键照常穿透（单击暂停、双击全屏、拖进度条都不受影响），只有“右键点在某条弹幕上”时这个视图才接事件。
    /// 点赞需要弹幕编号与登录，由外面提供；nil 或直播弹幕没有“点赞”一项。
    var onLike: ((DanmakuItem) -> Void)?
    /// 操作结果的提示（“已复制”“已屏蔽”），由外面显示。
    var onNotice: ((String) -> Void)?

    /// 鼠标位置（本视图坐标）下的那条弹幕。命中范围比文字略大一点，快速滚动时也点得中。
    private func item(at point: NSPoint) -> DanmakuItem? {
        active.last { $0.layer.frame.insetBy(dx: -6, dy: -4).contains(point) }?.item
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent, settings.on else { return nil }
        let isContextClick = event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard isContextClick, let superview else { return nil }
        return item(at: convert(point, from: superview)) == nil ? nil : self
    }

    override func rightMouseDown(with event: NSEvent) { showMenu(for: event) }

    override func mouseDown(with event: NSEvent) {
        // 只有 Control + 点击会走到这里（见 hitTest）。
        showMenu(for: event)
    }

    private var menuItem: DanmakuItem?

    private func showMenu(for event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let item = item(at: point) else { return }
        menuItem = item
        let text = DanmakuFilter.originalText(item.text)
        let menu = NSMenu()
        // 第一行是弹幕原文（太长就截断），不可点，让人确认点中的是哪一条。
        let title = NSMenuItem(title: text.count > 24 ? String(text.prefix(24)) + "…" : text, action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(.separator())
        if onLike != nil, !item.dmid.isEmpty {
            menu.addItem(withTitle: "点赞这条弹幕", action: #selector(menuLike), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "复制", action: #selector(menuCopy), keyEquivalent: "").target = self
        menu.addItem(withTitle: "屏蔽这条内容", action: #selector(menuBlock), keyEquivalent: "").target = self
        // 菜单开着的时候弹幕停在原地（菜单是同步弹出的），关掉后继续。
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        menuItem = nil
    }

    @objc private func menuLike() { if let menuItem { onLike?(menuItem) } }

    @objc private func menuCopy() {
        guard let menuItem else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(DanmakuFilter.originalText(menuItem.text), forType: .string)
        onNotice?("已复制弹幕")
    }

    @objc private func menuBlock() {
        guard let menuItem else { return }
        // 写进屏蔽词：设置变化会让弹幕层按新规则重排，相同内容的弹幕立刻消失。
        DanmakuFilter.block(menuItem.text)
        onNotice?("已屏蔽“\(DanmakuFilter.originalText(menuItem.text))”，可在“设置 › 弹幕”里取消")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        if window != nil {
            let link = displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            displayLink = link
            personMasker.configure(player: player, enabled: settings.smartMask, targetLayer: layer)
            updateDisplayLinkPause()
        } else {
            personMasker.detach(from: layer)
        }
    }

    /// 直播：弹幕按到达顺序追加（时间递增），不重排、不清屏。
    func append(_ item: DanmakuItem) {
        if settings.mergeRepeats {
            let key = DanmakuFilter.normalize(item.text)
            if let last = recentLive[key], item.time - last < 10 { return }
            recentLive[key] = item.time
            if recentLive.count > 500 { recentLive = recentLive.filter { item.time - $0.value < 10 } }
        }
        isStreaming = true
        items.append(item)
        updateDisplayLinkPause()
        mirror?.isStreaming = true
        mirror?.items.append(item)
        mirror?.updateDisplayLinkPause()
    }

    /// 直播：丢掉已经播过的弹幕。留下最近 `second` 秒以内的，窗口大小或设置变化重排时还能补出来。
    private func trimConsumed() {
        guard isStreaming, nextIndex > 1024 else { return }
        let keepFrom = lastTime - second - 1
        let drop = items[..<nextIndex].firstIndex { $0.time >= keepFrom } ?? nextIndex
        guard drop > 0 else { return }
        items.removeFirst(drop)
        nextIndex -= drop
    }

    func setItems(_ newItems: [DanmakuItem]) {
        sourceItems = newItems
        isStreaming = false
        mirror?.isStreaming = false
        let newItems = settings.mergeRepeats ? DanmakuFilter.merge(newItems) : newItems
        items = newItems
        reset(at: player?.currentTime().seconds ?? 0)
        updateDisplayLinkPause()
        mirror?.items = newItems
        mirror?.reset(at: mirror?.player?.currentTime().seconds ?? 0)
        mirror?.updateDisplayLinkPause()
    }

    private func apply(_ new: DanmakuSettings.Snapshot) {
        let smartMaskOnlyChanged = new.smartMask != settings.smartMask
        let needsLayoutReset = new.requiresReset(from: settings)
        guard needsLayoutReset || smartMaskOnlyChanged else { return }
        let mergeChanged = new.mergeRepeats != settings.mergeRepeats
        settings = new
        if mergeChanged, !sourceItems.isEmpty {
            items = new.mergeRepeats ? DanmakuFilter.merge(sourceItems) : sourceItems
        }
        personMasker.configure(player: player, enabled: new.smartMask && new.on, targetLayer: layer)
        if needsLayoutReset {
            reset(at: lastTime)
        }
        updateDisplayLinkPause()
    }

    // MARK: - 每帧

    private var second: Double { 0.12 * settings.speed }
    private var centerSecond: Double { 0.04 * settings.speed }
    /// wiliwili 的字号以 720p 的界面坐标为基准，这里按视图高度等比换算，保证窗口大小变化时比例一致。
    private var fontSize: CGFloat { max(12, CGFloat(settings.fontSize) * bounds.height / 720) }
    private var lineHeight: CGFloat { fontSize * CGFloat(settings.lineHeight) / 100 }

    @objc func tick() {
        guard settings.on, !items.isEmpty, bounds.width > 0, let t = now else {
            if !active.isEmpty { clear() }
            return
        }
        guard t.isFinite else { return }
        if bounds.size != lastSize {
            lastSize = bounds.size
            reset(at: t)
        }
        // 往回跳或向前跳超过 1 秒视为 seek：清屏，从新位置重新排。
        if t < lastTime - 0.05 || t > lastTime + 1 { reset(at: t) }
        guard t != lastTime else { return }
        lastTime = t

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateActive(t)
        spawn(upTo: t)
        CATransaction.commit()
        if settings.smartMask {
            personMasker.updateIfNeeded(targetLayer: layer, bounds: bounds, hasActiveDanmaku: !active.isEmpty)
        }
        trimConsumed()
    }

    private func updateActive(_ t: Double) {
        let width = bounds.width
        let baseAlpha = Float(settings.alpha / 100)
        active.removeAll { a in
            let done: Bool
            if let special = a.item.special {
                let elapsed = t - a.item.time
                done = elapsed < 0 || elapsed > special.duration
                if !done {
                    let state = special.state(at: elapsed, in: bounds.size)
                    a.layer.position = state.point
                    a.layer.opacity = Float(state.alpha) * baseAlpha
                }
            } else if a.item.isReverseScroll {
                let position = a.speed * CGFloat(t - a.item.time)
                done = position > width + a.length
                if !done { a.layer.position.x = position - a.length / 2 }
            } else if a.item.isScroll {
                let position = a.speed * CGFloat(t - a.item.time)
                done = position > width + a.length
                if !done { a.layer.position.x = width - position + a.length / 2 }
            } else {
                let elapsed = t - a.item.time
                done = elapsed < 0 || elapsed > centerSecond
                if !done, settings.smoothFade {
                    let fadeIn = min(1.0, elapsed / 0.18)
                    let fadeOut = min(1.0, max(0.0, (centerSecond - elapsed) / 0.25))
                    a.layer.opacity = baseAlpha * Float(min(fadeIn, fadeOut))
                }
            }
            if done { recycle(a.layer) }
            return done
        }
    }

    private func spawn(upTo t: Double) {
        // 绝大多数帧没有新弹幕到达，直接早退避免重复算行数与样式快照。
        guard nextIndex < items.count, items[nextIndex].time <= t else { return }
        let width = bounds.width
        // 防挡字幕区：开启且显示区域 > 84% 时，自动保留底部 16% 区域不排滚动/底部弹幕。
        let effectiveArea = (settings.protectSubtitles && settings.area > 84) ? 84.0 : settings.area
        let lines = min(Int(bounds.height / lineHeight * CGFloat(effectiveArea) / 100), 64)
        guard lines > 0 else { return }
        if scrollLines.count != lines {
            scrollLines = Array(repeating: (0, 0), count: lines)
            centerLines = Array(repeating: 0, count: lines)
        }

        let scale = window?.backingScaleFactor ?? lastBackingScale
        lastBackingScale = scale
        // 本帧复用已缓存的样式快照，消除每条弹幕 3–9 次 UserDefaults 查询。
        let style = DanmakuRasterizer.Style(
            fontFamily: settings.fontFamily,
            strokeWidth: settings.strokeWidth,
            shadow: settings.dropShadow)

        while nextIndex < items.count, items[nextIndex].time <= t {
            let item = items[nextIndex]
            nextIndex += 1
            // 已经错过显示时间（例如刚 seek 过来）的不再补出。
            if let special = item.special {
                if t > item.time + special.duration { continue }
            } else if item.isScroll || item.isReverseScroll {
                if t > item.time + second { continue }
            } else if t > item.time + centerSecond {
                continue
            }
            guard passesFilter(item) else { continue }
            // 同屏弹幕上限控制：超限时保留特效弹幕与高权重（>= 8）弹幕，避免密集弹幕墙完全遮挡视频。
            if settings.maxOnScreen > 0, active.count >= settings.maxOnScreen, !item.isSpecial, item.level < 8 {
                continue
            }

            // Type 7 高级特效弹幕：自由定位、路径移动、3D 旋转与透明度渐变，不占普通行槽。
            if let special = item.special {
                let image = rasterizer.cached(item, base: fontSize, scale: scale, style: style)
                    ?? rasterizer.raster(item, base: fontSize, scale: scale, style: style)
                let layer = layerPool.popLast() ?? CALayer()
                layer.contents = image.cgImage
                layer.contentsScale = image.scale
                layer.bounds = CGRect(origin: .zero, size: image.size)
                layer.allowsEdgeAntialiasing = true
                var transform = CATransform3DIdentity
                if special.zRotation != 0 || special.yRotation != 0 {
                    transform.m34 = -1.0 / 800.0
                    if special.zRotation != 0 {
                        transform = CATransform3DRotate(transform, CGFloat(special.zRotation) * .pi / 180, 0, 0, 1)
                    }
                    if special.yRotation != 0 {
                        transform = CATransform3DRotate(transform, CGFloat(special.yRotation) * .pi / 180, 0, 1, 0)
                    }
                }
                layer.transform = transform
                let state = special.state(at: t - item.time, in: bounds.size)
                layer.position = state.point
                layer.opacity = Float(state.alpha) * Float(settings.alpha / 100)
                self.layer?.addSublayer(layer)
                active.append(Active(layer: layer, item: item, line: -1, length: image.size.width, speed: 0))
                continue
            }

            // 先只量宽度排行；找不到空行的弹幕直接丢弃，不画。缓存里有就连量都省了。
            let cached = rasterizer.cached(item, base: fontSize, scale: scale, style: style)
            let measured = cached?.size ?? rasterizer.measure(item, base: fontSize, style: style)
            let length = measured.width
            let speed = (width + length) / CGFloat(second)
            var line: Int?
            for k in 0..<lines {
                switch item.type {
                case 4:  // 底部：从下往上
                    let idx = lines - k - 1
                    if item.time < centerLines[idx] { continue }
                    centerLines[idx] = item.time + centerSecond
                    line = idx
                case 5:  // 顶部：从上往下
                    if item.time < centerLines[k] { continue }
                    centerLines[k] = item.time + centerSecond
                    line = k
                default:  // 滚动 & 逆向滚动
                    if item.time < scrollLines[k].first
                        || item.time + Double(width / speed) < scrollLines[k].second
                    {
                        continue
                    }
                    scrollLines[k] = (item.time + Double(length / speed), item.time + second)
                    line = k
                }
                if line != nil { break }
            }
            guard let line else { continue }  // 没有空行：丢弃，与上游一致

            let image = cached ?? rasterizer.raster(item, base: fontSize, scale: scale, measuredSize: measured, style: style)
            let layer = layerPool.popLast() ?? CALayer()
            layer.contents = image.cgImage
            layer.contentsScale = image.scale
            layer.bounds = CGRect(origin: .zero, size: image.size)
            layer.transform = CATransform3DIdentity
            layer.opacity = Float(settings.alpha / 100)
            let y = CGFloat(line) * lineHeight + lineHeight / 2 + 4
            if item.isReverseScroll {
                let position = speed * CGFloat(t - item.time)
                layer.position = CGPoint(x: position - length / 2, y: y)
            } else if item.isScroll {
                let position = speed * CGFloat(t - item.time)
                layer.position = CGPoint(x: width - position + length / 2, y: y)
            } else {
                layer.position = CGPoint(x: width / 2, y: y)
            }
            self.layer?.addSublayer(layer)
            active.append(Active(layer: layer, item: item, line: line, length: length, speed: speed))
        }
    }

    private func passesFilter(_ item: DanmakuItem) -> Bool {
        if item.level < settings.filterLevel { return false }
        if settings.blockRules.blocks(item.text) { return false }
        switch item.type {
        case 4: if !settings.showBottom { return false }
        case 5: if !settings.showTop { return false }
        case 1, 2, 3: if !settings.showScroll { return false }
        case 6: if !settings.showSpecial { return false }
        case 7: if !settings.showSpecial || item.special == nil { return false }
        default: return false
        }
        if !item.isDefaultColor && !settings.showColor { return false }
        return true
    }

    private func reset(at t: Double) {
        clear()
        lastTime = t
        // 二分找到 time >= t - SECOND 的第一条。
        let start = t - second
        var lo = 0, hi = items.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if items[mid].time < start { lo = mid + 1 } else { hi = mid }
        }
        nextIndex = lo
        scrollLines = []
        centerLines = []
    }

    private func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        active.forEach { recycle($0.layer) }
        CATransaction.commit()
        active.removeAll()
    }

    private func recycle(_ layer: CALayer) {
        layer.removeFromSuperlayer()
        layer.contents = nil
        layer.transform = CATransform3DIdentity
        layer.allowsEdgeAntialiasing = false
        if layerPool.count < 128 { layerPool.append(layer) }
    }
}
