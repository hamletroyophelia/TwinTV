import AppKit
import SwiftUI

/// 应用内小窗的尺寸，以及相对右下角的偏移。
///
/// 偏移是相对“贴着边距的右下角”的位移：负值往左、往上。布局用右下角对齐加同样的边距，再叠这组偏移。
enum MiniPlayerMetrics {
    static let width: CGFloat = 360
    static let height: CGFloat = 202
    static let youtubeBar: CGFloat = 34
    static let margin: CGFloat = 20

    static var size: CGSize { CGSize(width: width, height: height) }

    /// 右下角（含边距）加上偏移后的左上角。窗口比小窗还小时，停在边距上。
    static func origin(in container: CGSize, offset: CGSize) -> CGPoint {
        let base = defaultOrigin(in: container)
        return CGPoint(x: base.x + offset.width, y: base.y + offset.height)
    }

    /// 把偏移限制在窗口边距内。不改它当前靠近的那个角。
    static func clampedOffset(in container: CGSize, offset: CGSize) -> CGSize {
        let clamped = clampedOrigin(in: container, origin: origin(in: container, offset: offset))
        let base = defaultOrigin(in: container)
        return CGSize(width: clamped.x - base.x, height: clamped.y - base.y)
    }

    /// 松手时吸到最近的角。距离一样时吸到左、上。
    static func snappedOffset(in container: CGSize, offset: CGSize) -> CGSize {
        let origin = clampedOrigin(in: container, origin: origin(in: container, offset: offset))
        let minX = margin
        let minY = margin
        let maxX = max(margin, container.width - width - margin)
        let maxY = max(margin, container.height - height - margin)
        let snapX = origin.x - minX <= maxX - origin.x ? minX : maxX
        let snapY = origin.y - minY <= maxY - origin.y ? minY : maxY
        let base = defaultOrigin(in: container)
        return CGSize(width: snapX - base.x, height: snapY - base.y)
    }

    /// 小窗已经给了宽和高：画面按 16:9 放进这个外框。
    /// 只按宽度再乘 9/16 会高出外框（360×202.5），小窗里就被裁切，看起来像页面比例被拉变形。
    static func fittedPicture(width: CGFloat?, height: CGFloat?) -> CGSize {
        let width = max(0, width ?? 0)
        let height = max(0, height ?? 0)
        if width > 0, height > 0 {
            let fittedWidth = min(width, height * 16 / 9)
            return CGSize(width: fittedWidth, height: fittedWidth * 9 / 16)
        }
        let resolved = width > 0 ? width : Self.width
        return CGSize(width: resolved, height: resolved * 9 / 16)
    }

    /// 将 macOS 屏幕坐标（左下原点、向上为正 Y）的拖拽位移换算成 SwiftUI 偏移（向右、向下为正），
    /// 使用屏幕全局坐标彻底避免移动视图本身时局部坐标系反馈抖动。
    static func screenDeltaToSwiftUI(start: CGPoint, current: CGPoint) -> CGSize {
        CGSize(width: current.x - start.x, height: start.y - current.y)
    }

    /// 进度比例。时长不是有限正数（直播、还没加载出来）时不画。
    static func playbackFraction(current: Double, duration: Double) -> Double? {
        guard duration.isFinite, duration > 0, current.isFinite else { return nil }
        return min(1, max(0, current / duration))
    }

    private static func defaultOrigin(in container: CGSize) -> CGPoint {
        CGPoint(
            x: max(margin, container.width - width - margin),
            y: max(margin, container.height - height - margin))
    }

    static func clampedOrigin(in container: CGSize, origin: CGPoint) -> CGPoint {
        let maxX = max(margin, container.width - width - margin)
        let maxY = max(margin, container.height - height - margin)
        return CGPoint(
            x: min(max(origin.x, margin), maxX),
            y: min(max(origin.y, margin), maxY))
    }

    /// 判断小窗当前是否停靠在右下角（用于自动避让页面右下角的浮动刷新按钮）。
    static func obscuresBottomTrailing(in container: CGSize, offset: CGSize) -> Bool {
        guard container.width > 0, container.height > 0 else { return true }
        let pos = clampedOrigin(in: container, origin: origin(in: container, offset: offset))
        let rightGap = container.width - (pos.x + width)
        let bottomGap = container.height - (pos.y + height)
        return rightGap < 96 && bottomGap < 96
    }
}

/// 浮动刷新按钮的底部避让距离：当应用内小窗停在右下角时自动上移，避免遮挡刷新按钮。
extension EnvironmentValues {
    @Entry var miniPlayerRefreshLift: CGFloat = 0
}

/// 直接以精确坐标放置播放页 / 应用内小窗的 SwiftUI `Layout`：
/// 不再依赖容易被 `.transition` / `.opacity` 吞掉的 `.alignmentGuide`，拖动位移 100% 真实生效，
/// 且小窗区域以外完全穿透点击给底层页面。
struct MiniPlayerOverlayLayout: Layout {
    var active: Bool
    var offset: CGSize
    var accessoryHeight: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        if active {
            let pos = MiniPlayerMetrics.clampedOrigin(
                in: bounds.size,
                origin: MiniPlayerMetrics.origin(in: bounds.size, offset: offset))
            child.place(
                at: CGPoint(x: bounds.minX + pos.x, y: bounds.minY + max(MiniPlayerMetrics.margin, pos.y - accessoryHeight)),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: MiniPlayerMetrics.width, height: MiniPlayerMetrics.height + accessoryHeight))
        } else {
            child.place(
                at: bounds.origin,
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
        }
    }
}

/// 小窗浮在右下角时的边距和拖动偏移。全屏播放页不加这层。
///
/// 用对齐线挪位置，不用 `offset`：`offset` 只移动画面，点击还留在原来的角落。
struct MiniPlayerPlacement: ViewModifier {
    var active: Bool
    var offset: CGSize

    func body(content: Content) -> some View {
        content
            .padding(active ? MiniPlayerMetrics.margin : 0)
            .alignmentGuide(.trailing) { dimensions in
                dimensions[.trailing] - (active ? offset.width : 0)
            }
            .alignmentGuide(.bottom) { dimensions in
                dimensions[.bottom] - (active ? offset.height : 0)
            }
    }
}

extension View {
    func miniPlayerPlacement(active: Bool, offset: CGSize) -> some View {
        modifier(MiniPlayerPlacement(active: active, offset: offset))
    }

    /// 播放页铺满窗口。小窗只用自己的外框，不把整页缩进 360×202 再拉开。
    @ViewBuilder
    func miniPlayerSlot(active: Bool) -> some View {
        if active {
            self.fixedSize()
        } else {
            self.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// 小窗上的全区域拖动（四角吸附）、单击播放/暂停、双击展开、弹出应用外独立悬浮窗，以及一条不跟着观察者刷新的进度线。
struct MiniPlayerChrome<Content: View>: View {
    var accent: Color
    /// 在时间线里调用。返回 nil 时不画进度。
    var progress: () -> Double?
    var onTogglePlay: (() -> Void)? = nil
    var onPopOut: (() -> Void)? = nil
    var onExpand: () -> Void
    var onClose: () -> Void
    var onDragChanged: (CGSize) -> Void
    var onDragEnded: (CGSize) -> Void
    @ViewBuilder var content: Content

    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        content
            .frame(width: MiniPlayerMetrics.width, height: MiniPlayerMetrics.height)
            .background {
                ZStack {
                    TwinVibrancyView(material: .hudWindow, blendingMode: .withinWindow)
                    Color.black.opacity(0.86)
                }
            }
            .overlay {
                MiniInteractionLayer(
                    hasPopOutButton: onPopOut != nil,
                    onHover: setHovering,
                    onTogglePlay: onTogglePlay,
                    onExpand: onExpand,
                    onDragChanged: { delta in
                        if !dragging { dragging = true }
                        onDragChanged(delta)
                    },
                    onDragEnded: { delta in
                        dragging = false
                        onDragEnded(delta)
                    }
                )
            }
            .overlay(alignment: .top) { grip }
            .overlay(alignment: .topTrailing) { controls }
            .overlay(alignment: .bottom) { progressBar }
            .clipShape(RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(dragging ? 0.62 : (hovering ? 0.44 : 0.24)),
                                accent.opacity(dragging ? 0.36 : (hovering ? 0.26 : 0.08)),
                                Color.white.opacity(dragging ? 0.20 : 0.08),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing),
                        lineWidth: 1)
                    .allowsHitTesting(false))
            .twinShadow(.floating)
            .animation(TwinMotion.osdReveal, value: dragging)
    }

    private var grip: some View {
        Capsule()
            .fill(Color.white.opacity(dragging ? 0.96 : (hovering ? 0.85 : 0.40)))
            .frame(width: 36, height: 4)
            .padding(.top, TwinSpacing.s)
            .allowsHitTesting(false)
    }

    private var controls: some View {
        let visible = hovering && !dragging
        return HStack(spacing: TwinSpacing.xs) {
            if let onPopOut {
                miniButton("macwindow.on.rectangle", help: "弹出到应用外独立悬浮窗（可拖到任意位置）", action: onPopOut)
            }
            miniButton("arrow.up.left.and.arrow.down.right", help: "展开视频页（⌘⇧I）", action: onExpand)
            miniButton("xmark", help: "关闭小窗", action: onClose)
        }
        .padding(TwinSpacing.xs)
        .twinSpecularGlass(in: Capsule(), accent: accent, hovered: visible, onMedia: true)
        .padding(TwinSpacing.s)
        .opacity(visible ? 1 : 0)
        .offset(y: visible ? 0 : -5)
        .scaleEffect(visible ? 1 : 0.95, anchor: .topTrailing)
        .allowsHitTesting(visible)
        .animation(TwinMotion.osdReveal, value: visible)
    }

    private var progressBar: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            if let fraction = progress(), fraction.isFinite {
                let value = min(1, max(0, fraction))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.28))
                        Capsule()
                            .fill(accent)
                            .frame(width: max(0, geo.size.width * value))
                    }
                }
                .frame(height: 3)
                .padding(.horizontal, TwinSpacing.s)
                .padding(.bottom, TwinSpacing.xs)
            }
        }
        .allowsHitTesting(false)
    }

    private func miniButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: TwinFont.Size.caption, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .twinHoverPill(accent: accent, onMedia: true)
        }
        .buttonStyle(.twinPress)
        .help(help)
    }

    private func setHovering(_ on: Bool) {
        guard on != hovering else { return }
        withAnimation(TwinMotion.osdReveal) { hovering = on }
    }
}

/// 盖在小窗视频之上的原生 AppKit 交互层（通过 `NSEvent.addLocalMonitorForEvents` 在 `AVPlayerView` / `WKWebView` 之前截获左键拖动）：
/// - 按住小窗除右上角按钮外的任意区域即可拖动，直接读全局屏幕坐标 `NSEvent.mouseLocation` 零抖动；
/// - 轻点切换播放/暂停，双击展开视频页；
/// - 追踪悬停显示右上角控制按钮。
private struct MiniInteractionLayer: NSViewRepresentable {
    var hasPopOutButton: Bool
    var onHover: (Bool) -> Void
    var onTogglePlay: (() -> Void)?
    var onExpand: () -> Void
    var onDragChanged: (CGSize) -> Void
    var onDragEnded: (CGSize) -> Void

    func makeNSView(context: Context) -> MiniInteractionView {
        let view = MiniInteractionView()
        update(view)
        return view
    }

    func updateNSView(_ view: MiniInteractionView, context: Context) {
        update(view)
    }

    private func update(_ view: MiniInteractionView) {
        view.controlsExclusionWidth = hasPopOutButton ? 106 : 74
        view.onHover = onHover
        view.onTogglePlay = onTogglePlay
        view.onExpand = onExpand
        view.onDragChanged = onDragChanged
        view.onDragEnded = onDragEnded
    }
}

private final class MiniInteractionView: NSView {
    var controlsExclusionWidth: CGFloat = 106
    var onHover: ((Bool) -> Void)?
    var onTogglePlay: (() -> Void)?
    var onExpand: (() -> Void)?
    var onDragChanged: ((CGSize) -> Void)?
    var onDragEnded: ((CGSize) -> Void)?

    private var mouseMonitor: Any?
    private var dragStartScreen: CGPoint?
    private var isDragging = false
    private var pendingSingleClick: DispatchWorkItem?
    private static let dragThreshold: CGFloat = 4

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorIfNeeded()
            DispatchQueue.main.async { [weak self] in self?.reportCurrent() }
        } else {
            removeMonitor()
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
            if isDragging {
                isDragging = false
                NSCursor.pop()
            }
            dragStartScreen = nil
        }
    }

    deinit {
        MainActor.assumeIsolated {
            removeMonitor()
        }
    }

    private func installMonitorIfNeeded() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                self?.handleMonitoredEvent(event) == nil
            }
            return consumed ? nil : event
        }
    }

    private func removeMonitor() {
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
    }

    private func handleMonitoredEvent(_ event: NSEvent) -> NSEvent? {
        guard let window, !isHiddenOrHasHiddenAncestor, alphaValue > 0.01 else { return event }
        switch event.type {
        case .leftMouseDown:
            guard event.window === window else { return event }
            let local = convert(event.locationInWindow, from: nil)
            guard bounds.contains(local) else { return event }
            // 右上角控制按钮区域放行给 SwiftUI Button 处理。
            let inControls = local.x >= bounds.maxX - controlsExclusionWidth && local.y >= bounds.maxY - 42
            if inControls { return event }
            dragStartScreen = NSEvent.mouseLocation
            isDragging = false
            return nil

        case .leftMouseDragged:
            guard let start = dragStartScreen else { return event }
            let delta = MiniPlayerMetrics.screenDeltaToSwiftUI(start: start, current: NSEvent.mouseLocation)
            if !isDragging {
                if hypot(delta.width, delta.height) < Self.dragThreshold { return nil }
                isDragging = true
                pendingSingleClick?.cancel()
                pendingSingleClick = nil
                NSCursor.closedHand.push()
            }
            onDragChanged?(delta)
            return nil

        case .leftMouseUp:
            guard let start = dragStartScreen else { return event }
            dragStartScreen = nil
            if isDragging {
                isDragging = false
                NSCursor.pop()
                let delta = MiniPlayerMetrics.screenDeltaToSwiftUI(start: start, current: NSEvent.mouseLocation)
                onDragEnded?(delta)
                reportCurrent()
                return nil
            }
            if event.clickCount == 2 {
                pendingSingleClick?.cancel()
                pendingSingleClick = nil
                onExpand?()
            } else if event.clickCount == 1 {
                pendingSingleClick?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { self?.onTogglePlay?() }
                }
                pendingSingleClick = work
                DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
            }
            return nil

        default:
            return event
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        reportCurrent()
    }

    override func mouseExited(with event: NSEvent) {
        reportCurrent()
    }

    /// 光标还在小窗矩形里（例如移到上层按钮上）时保持展开，真正离开才收起。
    private func reportCurrent() {
        guard let window else {
            onHover?(false)
            return
        }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let inside = bounds.insetBy(dx: -1, dy: -1).contains(point)
        onHover?(inside)
    }
}
