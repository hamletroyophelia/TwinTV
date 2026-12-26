import AVFoundation
import AVKit
import AppKit
import SwiftUI

/// 应用外独立悬浮小窗（Always-on-Top `NSPanel`）：
/// 可拖到桌面任意位置、跨空间置顶显示在所有其他应用之上，支持按 16:9 自由缩放。
/// 同时支持 B 站（共享 `AVPlayer`）与 YouTube（无缝借用 `WKWebView` 并在收回时归还）。
@MainActor
final class FloatingMiniWindow {
    static let shared = FloatingMiniWindow()

    private final class FloatingPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    private var panel: FloatingPanel?
    private var previousOrigin: NSPoint?
    private var onDockBack: (() -> Void)?
    private var onClose: (() -> Void)?
    private weak var borrowedWebView: NSView?
    private weak var borrowedController: YouTubePlayerController?
    private weak var originalWebSuperview: NSView?
    private var originalWebFrame: NSRect = .zero

    var isOpen: Bool { panel != nil }

    /// 弹出 B 站独立悬浮小窗。
    func showBilibili(
        player: AVPlayer,
        title: String,
        onDockBack: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        dismissInternal(notify: false)
        self.onDockBack = onDockBack
        self.onClose = onClose

        let view = PassivePlayerView()
        view.isFullScreenHost = true
        view.player = player
        view.controlsStyle = .none
        view.showsFullScreenToggleButton = false
        view.videoGravity = PlayerPreferences.videoGravity

        let content = FloatingPanelContent(
            mediaView: view,
            accent: TwinTheme.bilibili,
            title: title,
            onTogglePlay: {
                if PlaybackControlsModel.shouldPause(status: player.timeControlStatus, rate: player.rate) {
                    player.pause()
                } else { player.play() }
            },
            onDockBack: { [weak self] in self?.dockBack() },
            onClose: { [weak self] in self?.closeAndStop() }
        )
        present(content: content)
    }

    /// 弹出 YouTube 独立悬浮小窗（借用现有 `WKWebView`，收回或关闭时自动归还原宿主）。
    func showYouTube(
        controller: YouTubePlayerController,
        title: String,
        onDockBack: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        dismissInternal(notify: false)
        self.onDockBack = onDockBack
        self.onClose = onClose

        controller.beginTransfer()
        borrowedController = controller
        controller.borrowed = true
        let webView = controller.ensureWebView()
        borrowedWebView = webView
        originalWebSuperview = webView.superview
        originalWebFrame = webView.frame
        webView.removeFromSuperview()

        let content = NSView()
        let titleBar = NSHostingView(rootView: YouTubeWindowBar(
            title: title, onDock: { [weak self] in self?.dockBack() }, onClose: { [weak self] in self?.closeAndStop() }))
        content.addSubview(titleBar)
        content.addSubview(webView)
        titleBar.translatesAutoresizingMaskIntoConstraints = false
        webView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            titleBar.topAnchor.constraint(equalTo: content.topAnchor),
            titleBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            titleBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            titleBar.heightAnchor.constraint(equalToConstant: MiniPlayerMetrics.youtubeBar),
            webView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            webView.topAnchor.constraint(equalTo: titleBar.bottomAnchor),
            webView.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
        present(content: content, youtube: true)
        controller.checkVisibility()
    }

    /// 收回主窗口（不停止播放）。
    func dockBack() {
        let cb = onDockBack
        dismissInternal(notify: false)
        cb?()
    }

    /// 关闭独立悬浮小窗并停止播放。
    func closeAndStop() {
        let cb = onClose
        dismissInternal(notify: false)
        cb?()
    }

    /// 仅关闭窗口（外部已切换视频或停播时调用）。
    func dismiss() {
        dismissInternal(notify: false)
    }

    private func present(content: NSView, youtube: Bool = false) {
        let size = NSSize(width: 400, height: 225 + (youtube ? MiniPlayerMetrics.youtubeBar : 0))
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var rect = NSRect(
            x: screen.maxX - size.width - 28,
            y: screen.minY + 28,
            width: size.width,
            height: size.height)

        if let previousOrigin, NSScreen.screens.contains(where: {
            $0.visibleFrame.contains(NSRect(origin: previousOrigin, size: size))
        }) {
            rect.origin = previousOrigin
        }
        let p = FloatingPanel(
            contentRect: rect,
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        p.hidesOnDeactivate = false
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        if !youtube { p.aspectRatio = NSSize(width: 16, height: 9) }
        p.minSize = youtube ? NSSize(width: 360, height: 202 + MiniPlayerMetrics.youtubeBar) : NSSize(width: 280, height: 158)
        p.maxSize = NSSize(width: 800, height: 450 + (youtube ? MiniPlayerMetrics.youtubeBar : 0))
        p.contentView = content
        p.orderFrontRegardless()
        panel = p
    }

    private func dismissInternal(notify: Bool) {
        if let webView = borrowedWebView {
            borrowedController?.beginTransfer()
            webView.removeFromSuperview()
            webView.translatesAutoresizingMaskIntoConstraints = true
            if let host = originalWebSuperview {
                webView.frame = host.bounds.isEmpty ? originalWebFrame : host.bounds
                webView.autoresizingMask = [.width, .height]
                host.addSubview(webView)
            }
        }
        borrowedController?.borrowed = false
        borrowedController?.checkVisibility()
        borrowedController = nil
        borrowedWebView = nil
        originalWebSuperview = nil
        if let panel { previousOrigin = panel.frame.origin }
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        let cb = onClose
        onDockBack = nil
        onClose = nil
        if notify { cb?() }
    }
}

/// 独立悬浮小窗的悬停状态（由 AppKit tracking area 驱动，SwiftUI 用 `TwinMotion.osdReveal` 呈现浮层控件与高光边框）。
@MainActor
@Observable
private final class FloatingPanelHoverState {
    var isHovered = false
}

private final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 独立悬浮小窗的内容容器：底层原生毛玻璃 + 圆角裁剪 + 任意区域拖动整个窗口 + 悬停显示顶部玻璃操作条 + 高光玻璃描边。
@MainActor
private final class FloatingPanelContent: NSView {
    private let vibrancyBackdrop: NSVisualEffectView
    private let mediaView: NSView
    private let borderHost: PassThroughHostingView<FloatingPanelGlassBorder>
    private let controlsHost: NSHostingView<FloatingPanelControls>
    private let dragLayer: FloatingPanelDragView
    private let hoverState = FloatingPanelHoverState()

    init(
        mediaView: NSView,
        accent: Color,
        title: String,
        onTogglePlay: @escaping () -> Void,
        onDockBack: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.vibrancyBackdrop = NSVisualEffectView()
        self.mediaView = mediaView
        self.borderHost = PassThroughHostingView(
            rootView: FloatingPanelGlassBorder(accent: accent, state: hoverState))
        self.controlsHost = NSHostingView(
            rootView: FloatingPanelControls(
                title: title,
                accent: accent,
                state: hoverState,
                onTogglePlay: onTogglePlay,
                onDockBack: onDockBack,
                onClose: onClose))
        self.dragLayer = FloatingPanelDragView()
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 225))

        wantsLayer = true
        layer?.cornerRadius = TwinRadius.card
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.clear.cgColor

        vibrancyBackdrop.material = .hudWindow
        vibrancyBackdrop.blendingMode = .behindWindow
        vibrancyBackdrop.appearance = NSAppearance(named: .darkAqua)
        vibrancyBackdrop.state = .active
        vibrancyBackdrop.frame = bounds
        vibrancyBackdrop.autoresizingMask = [.width, .height]
        addSubview(vibrancyBackdrop)

        mediaView.frame = bounds
        mediaView.autoresizingMask = [.width, .height]
        addSubview(mediaView)

        dragLayer.frame = bounds
        dragLayer.autoresizingMask = [.width, .height]
        dragLayer.onHover = { [weak self] inside in
            self?.hoverState.isHovered = inside
        }
        dragLayer.onDoubleClick = onDockBack
        addSubview(dragLayer)

        controlsHost.translatesAutoresizingMaskIntoConstraints = false
        addSubview(controlsHost)
        NSLayoutConstraint.activate([
            controlsHost.topAnchor.constraint(equalTo: topAnchor),
            controlsHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            controlsHost.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        borderHost.frame = bounds
        borderHost.autoresizingMask = [.width, .height]
        addSubview(borderHost)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

private struct FloatingPanelGlassBorder: View {
    let accent: Color
    let state: FloatingPanelHoverState

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous)
        shape
            .strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(state.isHovered ? 0.52 : 0.28),
                        accent.opacity(state.isHovered ? 0.28 : 0.08),
                        Color.white.opacity(state.isHovered ? 0.16 : 0.08),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing),
                lineWidth: 1)
            .allowsHitTesting(false)
            .animation(TwinMotion.osdReveal, value: state.isHovered)
    }
}

/// 盖在独立悬浮窗口画面上的拖动层：按住任意位置可直接调用 `window.performDrag(with:)` 拖到桌面任何角落，双击收回主窗口。
@MainActor
private final class FloatingPanelDragView: NSView {
    var onHover: ((Bool) -> Void)?
    var onDoubleClick: (() -> Void)?

    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        window?.performDrag(with: event)
    }
}

private struct FloatingPanelControls: View {
    let title: String
    let accent: Color
    let state: FloatingPanelHoverState
    let onTogglePlay: () -> Void
    let onDockBack: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: TwinSpacing.xs) {
            if !title.isEmpty {
                Text(title)
                    .font(.system(size: TwinFont.Size.caption, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .shadow(color: .black.opacity(0.6), radius: 2, y: 1)
            }
            Spacer(minLength: 4)
            HStack(spacing: TwinSpacing.xs) {
                panelButton("playpause.fill", help: "播放 / 暂停", action: onTogglePlay)
                panelButton("arrow.down.right.and.arrow.up.left", help: "回到主窗口", action: onDockBack)
                panelButton("xmark", help: "关闭", action: onClose)
            }
            .padding(TwinSpacing.xs)
            .twinSpecularGlass(in: Capsule(), accent: accent, hovered: state.isHovered, onMedia: true)
        }
        .padding(.horizontal, TwinSpacing.s)
        .padding(.vertical, TwinSpacing.s)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.58), Color.clear],
                startPoint: .top,
                endPoint: .bottom)
        )
        .opacity(state.isHovered ? 1 : 0)
        .offset(y: state.isHovered ? 0 : -6)
        .scaleEffect(state.isHovered ? 1 : 0.97, anchor: .top)
        .allowsHitTesting(state.isHovered)
        .animation(TwinMotion.osdReveal, value: state.isHovered)
    }

    private func panelButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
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
}


private struct YouTubeWindowBar: View {
    let title: String
    let onDock: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: TwinSpacing.m) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
            Text(title.isEmpty ? "YouTube" : title).font(TwinFont.label).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDock) { Image(systemName: "pip.exit") }.twinIconLabel("收回主窗口")
            Button(action: onClose) { Image(systemName: "xmark") }.twinIconLabel("关闭播放")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, TwinSpacing.m)
        .frame(maxHeight: .infinity)
        .background(.regularMaterial)
        .gesture(WindowDragGesture())
    }
}
