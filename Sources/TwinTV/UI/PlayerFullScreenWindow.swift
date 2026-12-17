import AVKit
import SwiftUI

/// 只承载视频播放器的独立全屏窗口。不移动或重建主页面容器，关闭时直接销毁本窗口。
@MainActor
final class PlayerFullScreenWindow {
    private let window: NSWindow
    private let playerView: PassivePlayerView
    private let overlay = DanmakuOverlayView(frame: .zero)
    private let controls: PlaybackControlsModel
    private let danmakuOn: Binding<Bool>
    private let title: String
    private let status: String
    private let onClose: () -> Void
    private let onOpenSettings: (() -> Void)?
    private let onShowPlaylist: (() -> Void)?
    private let onPictureInPicture: () -> Void
    private let savedPresentationOptions: NSApplication.PresentationOptions
    private let autoHider = PlayerChromeAutoHider(frame: .zero)
    private let barLayout = FloatingBarLayout()
    private let hdrView = HDRVideoView(frame: .zero)
    private let anime4kView = Anime4KView(frame: .zero)
    private weak var stream: PlayerModel?
    private let onGoLive: (() -> Void)?
    private let liveQualityMenu: AnyView?

    var screenWindow: NSWindow { window }
    /// 鼠标操作（与内嵌播放器同一套设置）。
    var onMouseAction: ((PlayerPreferences.MouseAction) -> Void)? {
        get { autoHider.onMouseAction }
        set { autoHider.onMouseAction = newValue }
    }
    var fullScreenOverlay: DanmakuOverlayView { overlay }

    init(
        player: AVPlayer,
        screen: NSScreen,
        danmaku: [DanmakuItem],
        danmakuOn: Binding<Bool>,
        title: String,
        status: String,
        controls: PlaybackControlsModel,
        onClose: @escaping () -> Void,
        onOpenSettings: (() -> Void)?,
        onShowPlaylist: (() -> Void)?,
        onPictureInPicture: @escaping () -> Void,
        stream: PlayerModel? = nil,
        onGoLive: (() -> Void)? = nil,
        liveQualityMenu: AnyView? = nil
    ) {
        self.liveQualityMenu = liveQualityMenu
        self.stream = stream
        self.onGoLive = onGoLive
        self.controls = controls
        self.danmakuOn = danmakuOn
        self.title = title
        self.status = status
        self.onClose = onClose
        self.onOpenSettings = onOpenSettings
        self.onShowPlaylist = onShowPlaylist
        self.onPictureInPicture = onPictureInPicture
        savedPresentationOptions = NSApp.presentationOptions

        window = NSWindow(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.level = .mainMenu
        window.hasShadow = false

        playerView = PassivePlayerView()
        playerView.isFullScreenHost = true
        playerView.onScrollWheel = { [weak autoHider] event in autoHider?.scrollWheel(with: event) }
        playerView.player = player
        playerView.controlsStyle = .none
        playerView.showsFullScreenToggleButton = false
        playerView.videoGravity = PlayerPreferences.videoGravity
        PlayerPreferences.applyHDRDisplay(to: playerView, fullScreen: true)

        let content = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.black.cgColor
        // 带刘海的屏幕：画面与控件放在刘海以下，刘海两侧留黑（与系统全屏 App 一致），标题不会被挡住。
        let notch = screen.safeAreaInsets.top
        playerView.frame = CGRect(x: 0, y: 0, width: content.bounds.width, height: content.bounds.height - notch)
        playerView.autoresizingMask = [.width, .height]
        content.addSubview(playerView)
        window.contentView = content

        if let overlayHost = playerView.contentOverlayView {
            hdrView.frame = overlayHost.bounds
            hdrView.isFullScreen = true
            overlayHost.addSubview(hdrView)
            hdrView.attach(player: player)
            anime4kView.frame = overlayHost.bounds
            overlayHost.addSubview(anime4kView)
            anime4kView.attach(player: player)
            overlay.frame = overlayHost.bounds
            overlay.player = player
            overlay.setItems(danmaku)
            overlayHost.addSubview(overlay)
            installChrome(on: overlayHost)
            autoHider.frame = overlayHost.bounds
            autoHider.hidesCursor = true
            autoHider.attach(player: player)
            controls.bindChrome(of: autoHider)
            overlayHost.addSubview(autoHider, positioned: .above, relativeTo: overlay)
        }
    }

    func applyVideoGravity(_ gravity: AVLayerVideoGravity) {
        if playerView.videoGravity != gravity { playerView.videoGravity = gravity }
    }

    func show() {
        NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        window.setFrame(window.screen?.frame ?? window.frame, display: true)
        window.makeKeyAndOrderFront(nil)
        controls.setFullScreen(true)
        autoHider.show(scheduleHide: true)
    }

    func close() {
        barLayout.uninstall()
        hdrView.detach()
        anime4kView.detach()
        NSApp.presentationOptions = savedPresentationOptions
        playerView.player = nil
        overlay.player = nil
        window.orderOut(nil)
        window.close()
        controls.setFullScreen(false)
    }

    private func installChrome(on overlayHost: NSView) {
        let leading = NSHostingView(
            rootView: PlayerTopLeadingControls(
                model: controls,
                onBack: onClose,
                onPictureInPicture: onPictureInPicture))
        leading.translatesAutoresizingMaskIntoConstraints = false
        overlayHost.addSubview(leading)

        let top = NSHostingView(
            rootView: PlayerTopBar(title: title, status: status, maxTitleWidth: max(160, min(720, overlayHost.bounds.width - 2 * 150 - 28))))
        top.translatesAutoresizingMaskIntoConstraints = false
        overlayHost.addSubview(top)

        let network = NSHostingView(rootView: PlayerNetworkBadge(model: controls))
        network.translatesAutoresizingMaskIntoConstraints = false
        overlayHost.addSubview(network)

        let toolbar = NSHostingView(
            rootView: PlayerControlsView(
                model: controls,
                danmakuOn: danmakuOn,
                onToggleFullScreen: onClose,
                onOpenSettings: onOpenSettings,
                onShowPlaylist: onShowPlaylist,
                stream: stream,
                onDrag: { [weak barLayout] in barLayout?.drag($0) },
                onDragEnded: { [weak barLayout] in barLayout?.endDrag() },
                onResetPosition: { [weak barLayout] in barLayout?.reset() },
                onGoLive: onGoLive,
                liveQualityMenu: liveQualityMenu))
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        toolbar.clipsToBounds = false
        toolbar.wantsLayer = true
        toolbar.layer?.masksToBounds = false
        overlayHost.addSubview(toolbar)

        let utility = NSHostingView(
            rootView: PlayerUtilityBar(
                model: controls,
                onOpenSettings: onOpenSettings,
                onShowPlaylist: onShowPlaylist,
                stream: stream))
        utility.translatesAutoresizingMaskIntoConstraints = false
        overlayHost.addSubview(utility)

        toolbar.sizingOptions = [.intrinsicContentSize]
        toolbar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        autoHider.chrome = [leading, top, network, toolbar, utility]
        NSLayoutConstraint.activate([
            leading.topAnchor.constraint(equalTo: overlayHost.topAnchor, constant: 14),
            leading.leadingAnchor.constraint(equalTo: overlayHost.leadingAnchor, constant: 14),
            {
                let c = top.centerXAnchor.constraint(equalTo: overlayHost.centerXAnchor)
                c.priority = .defaultHigh
                return c
            }(),
            top.topAnchor.constraint(equalTo: overlayHost.topAnchor, constant: 14),
            top.leadingAnchor.constraint(greaterThanOrEqualTo: leading.trailingAnchor, constant: 10),
            network.topAnchor.constraint(equalTo: overlayHost.topAnchor, constant: 14),
            network.trailingAnchor.constraint(equalTo: overlayHost.trailingAnchor, constant: -14),
            top.trailingAnchor.constraint(lessThanOrEqualTo: network.leadingAnchor, constant: -8),
            utility.trailingAnchor.constraint(equalTo: overlayHost.trailingAnchor, constant: -14),
            utility.centerYAnchor.constraint(equalTo: overlayHost.centerYAnchor),
        ])
        barLayout.install(bar: toolbar, in: overlayHost, width: 680)
    }
}
