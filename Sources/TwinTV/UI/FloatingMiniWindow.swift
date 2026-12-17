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
    private var onDockBack: (() -> Void)?
    private var onClose: (() -> Void)?
    private weak var borrowedWebView: NSView?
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
                if player.timeControlStatus == .playing { player.pause() } else { player.play() }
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

        let webView = controller.ensureWebView()
        borrowedWebView = webView
        originalWebSuperview = webView.superview
        originalWebFrame = webView.frame
        webView.removeFromSuperview()

        let content = FloatingPanelContent(
            mediaView: webView,
            accent: TwinTheme.youtube,
            title: title,
            onTogglePlay: { controller.togglePlay() },
            onDockBack: { [weak self] in self?.dockBack() },
            onClose: { [weak self] in self?.closeAndStop() }
        )
        present(content: content)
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

    private func present(content: FloatingPanelContent) {
        let size = NSSize(width: 400, height: 225)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let rect = NSRect(
            x: screen.maxX - size.width - 28,
            y: screen.minY + 28,
            width: size.width,
            height: size.height)

        let p = FloatingPanel(
            contentRect: rect,
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.aspectRatio = NSSize(width: 16, height: 9)
        p.minSize = NSSize(width: 280, height: 158)
        p.maxSize = NSSize(width: 800, height: 450)
        p.contentView = content
        p.orderFrontRegardless()
        panel = p
    }

    private func dismissInternal(notify: Bool) {
        if let webView = borrowedWebView {
            webView.removeFromSuperview()
            if let host = originalWebSuperview {
                webView.frame = host.bounds.isEmpty ? originalWebFrame : host.bounds
                webView.autoresizingMask = [.width, .height]
                host.addSubview(webView)
            }
        }
        borrowedWebView = nil
        originalWebSuperview = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        let cb = onClose
        onDockBack = nil
        onClose = nil
        if notify { cb?() }
    }
}

/// 独立悬浮小窗的内容容器：圆角裁剪 + 任意区域拖动整个窗口 + 悬停显示顶部操作按钮。
@MainActor
private final class FloatingPanelContent: NSView {
    private let mediaView: NSView
    private let controlsHost: NSHostingView<FloatingPanelControls>
    private let dragLayer: FloatingPanelDragView
    private var hoverVisible = false {
        didSet {
            guard hoverVisible != oldValue else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                controlsHost.animator().alphaValue = hoverVisible ? 1 : 0
            }
        }
    }

    init(
        mediaView: NSView,
        accent: Color,
        title: String,
        onTogglePlay: @escaping () -> Void,
        onDockBack: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.mediaView = mediaView
        self.controlsHost = NSHostingView(
            rootView: FloatingPanelControls(
                title: title,
                accent: accent,
                onTogglePlay: onTogglePlay,
                onDockBack: onDockBack,
                onClose: onClose))
        self.dragLayer = FloatingPanelDragView()
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 225))

        wantsLayer = true
        layer?.cornerRadius = TwinRadius.card
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        layer?.borderWidth = 1

        mediaView.frame = bounds
        mediaView.autoresizingMask = [.width, .height]
        addSubview(mediaView)

        dragLayer.frame = bounds
        dragLayer.autoresizingMask = [.width, .height]
        dragLayer.onHover = { [weak self] inside in self?.hoverVisible = inside }
        dragLayer.onDoubleClick = onDockBack
        addSubview(dragLayer)

        controlsHost.translatesAutoresizingMaskIntoConstraints = false
        controlsHost.alphaValue = 0
        addSubview(controlsHost)
        NSLayoutConstraint.activate([
            controlsHost.topAnchor.constraint(equalTo: topAnchor),
            controlsHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            controlsHost.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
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
            panelButton("playpause.fill", help: "播放 / 暂停", action: onTogglePlay)
            panelButton("arrow.down.right.and.arrow.up.left", help: "回到主窗口", action: onDockBack)
            panelButton("xmark", help: "关闭", action: onClose)
        }
        .padding(.horizontal, TwinSpacing.s)
        .padding(.vertical, TwinSpacing.s)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.62), Color.clear],
                startPoint: .top,
                endPoint: .bottom)
        )
    }

    private func panelButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: TwinFont.Size.caption, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .twinCapsule(.onMedia)
        }
        .buttonStyle(.twinPress)
        .help(help)
    }
}
