import SwiftUI
import WebKit

/// WebKit can briefly report "hidden" (and pause) when there is no superview.
/// Keep only the intent that existed before this particular handoff.
struct YouTubeWindowTransfer {
    private var deadline: ContinuousClock.Instant?
    var resume: Bool { deadline.map { .now < $0 } ?? false }

    mutating func begin(playing: Bool, pendingPause: Bool, now: ContinuousClock.Instant = .now) {
        if pendingPause { cancel() }
        else if playing { deadline = now.advanced(by: .seconds(8)) }
    }

    mutating func cancel() { deadline = nil }

    mutating func finish(visible: Bool, ownsPlayback: Bool, playing: Bool,
                         now: ContinuousClock.Instant = .now) -> Bool {
        guard let deadline, now < deadline, ownsPlayback else { cancel(); return false }
        // Stage Manager may publish several "occluded" notifications for a single transition.
        // Wait for the actual visible window before consuming the one-shot resume.
        guard visible else { return false }
        cancel()
        return !playing
    }
}

@MainActor @Observable
final class YouTubePlayerController: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private(set) var state = -1
    private(set) var ready = false
    private(set) var time = 0.0
    private(set) var duration = 0.0
    private(set) var volume = 100.0
    private(set) var muted = false
    private(set) var rate = 1.0
    private(set) var errorCode: Int?
    private(set) var blocked = false
    private(set) var videoID = ""
    private(set) var resumedFrom: Double?
    private(set) var holdBoost = false
    var isLive = false {
        didSet {
            if PlaybackCenter.shared.isOwner(self) { PlaybackMenuState.shared.live = isLive }
        }
    }
    var fullScreen = false {
        willSet { if newValue != fullScreen { beginTransfer() } }
    }
    var isPlaying: Bool { state == 1 || state == 3 }
    var isKeyOrFullScreen: Bool { !videoID.isEmpty && (fullScreen || webView?.window?.isKeyWindow == true) }

    @ObservationIgnored static weak var current: YouTubePlayerController?
    @ObservationIgnored private var webView: WKWebView?
    @ObservationIgnored private var commandObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var loadTimeout: Task<Void, Never>?
    @ObservationIgnored private var visibilityTask: Task<Void, Never>?
    @ObservationIgnored private var handoff = YouTubeWindowTransfer()
    @ObservationIgnored private var session = ""
    @ObservationIgnored private var scope = ""
    @ObservationIgnored private var progress: PlaybackProgress?
    @ObservationIgnored private var lastSaved = 0.0
    @ObservationIgnored private var played = false
    @ObservationIgnored private var priorRate = 1.0
    @ObservationIgnored private var wantsPlay = false
    @ObservationIgnored private var pendingPause = false
    @ObservationIgnored var borrowed = false
    @ObservationIgnored var nowPlayingTitle = ""
    @ObservationIgnored var nowPlayingArtist = ""
    @ObservationIgnored var onNotice: ((String) -> Void)?
    @ObservationIgnored var openExternalLink: ((URL) -> Void)?
    @ObservationIgnored var onPopOut: (() -> Void)?

    func ensureWebView() -> WKWebView {
        if let webView { return webView }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.isTextInteractionEnabled = false
        config.preferences.isElementFullscreenEnabled = true
        config.userContentController.add(WeakYouTubeHandler(self), name: "twinTV")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.allowsBackForwardNavigationGestures = false
        webView = web
        return web
    }

    func load(_ id: String, start: Double? = nil) {
        guard YouTubeAPI.isValidVideoID(id), videoID != id else { return }
        saveProgress()
        loadTimeout?.cancel()
        let web = ensureWebView()
        handoff.cancel()
        session = UUID().uuidString
        scope = YouTubeAccount.shared.scope
        let store = PlaybackProgress(scope: scope)
        progress = store
        videoID = id
        played = false
        errorCode = nil
        time = 0
        duration = 0
        rate = 1
        isLive = false
        lastSaved = 0
        state = -1
        ready = false
        wantsPlay = true
        pendingPause = false
        blocked = false
        holdBoost = false
        let defaults = UserDefaults.standard
        let initial = store.start(id, explicit: start, enabled: defaults.bool(forKey: AppSettings.Key.resumePlayback))
        resumedFrom = start == nil ? initial : nil
        guard let html = YouTubeFrame.html(
            id: id, start: initial ?? 0, nonce: session,
            language: defaults.string(forKey: YouTubeSettings.languageKey) ?? "zh-CN",
            captions: defaults.bool(forKey: YouTubeSettings.captionsKey)) else {
            errorCode = 2
            return
        }
        PlaybackCenter.shared.claim(owner: self, pause: { [weak self] in self?.pause() }) { [weak self] in self?.stop() }
        Self.current = self
        observeCommands()
        web.loadHTMLString(html, baseURL: URL(string: YouTubeFrame.origin + "/"))
        loadTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard let self, !ready, errorCode == nil else { return }
            errorCode = -2
        }
    }

    func reload() {
        let id = videoID
        let prior = time > 3 && !isLive ? time : resumedFrom
        saveProgress()
        videoID = ""
        load(id, start: prior)
    }

    func stop() {
        saveProgress()
        handoff.cancel()
        session = ""
        videoID = ""
        wantsPlay = false
        loadTimeout?.cancel()
        visibilityTask?.cancel()
        commandObservers.forEach(NotificationCenter.default.removeObserver)
        commandObservers = []
        webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "twinTV")
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView?.loadHTMLString("", baseURL: nil)
        webView = nil
        ready = false
        state = -1
        NowPlaying.clear(owner: self)
        PlaybackCenter.shared.release(owner: self)
        if Self.current === self { Self.current = nil }
        openExternalLink = nil
        onNotice = nil
        onPopOut = nil
        onNext = nil
    }

    /// A single WKWebView is reparented between the page, full screen and the mini window.
    /// Wait until layout settles before evaluating visibility during a transfer.
    func beginTransfer() {
        guard !videoID.isEmpty, errorCode == nil else { return }
        handoff.begin(playing: isPlaying, pendingPause: pendingPause)
        checkVisibility()
    }

    func checkVisibility() {
        visibilityTask?.cancel()
        visibilityTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard let self, ready else { return }
            let visible = isVisible
            if NSApp.isHidden || webView?.window?.isMiniaturized == true { handoff.cancel() }
            let resume = handoff.finish(visible: visible, ownsPlayback: PlaybackCenter.shared.isOwner(self), playing: isPlaying)
            if visible {
                if (wantsPlay || resume) && !pendingPause { play() }
            } else if isPlaying {
                if handoff.resume { command("pauseVideo()") } else { pause() }
            }
        }
    }

    private var isVisible: Bool {
        guard let web = webView, let window = web.window, !NSApp.isHidden, !window.isMiniaturized else { return false }
        if web.fullscreenState != .notInFullscreen { return true }
        let bounds = web.bounds
        let visible = web.visibleRect.intersection(bounds)
        return window.isVisible && window.occlusionState.contains(.visible) && !web.isHiddenOrHasHiddenAncestor
            && bounds.width >= 200 && bounds.height >= 200 && !visible.isEmpty
            && visible.width * visible.height >= bounds.width * bounds.height * 0.5
    }

    func observeCommands() {
        guard commandObservers.isEmpty else { return }
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, _ action: @escaping @MainActor (YouTubePlayerController, Double?) -> Void) {
            commandObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let value = note.object as? Double
                MainActor.assumeIsolated {
                    guard let self, PlaybackCenter.shared.isOwner(self), self.isKeyOrFullScreen,
                          !PlaybackMenuState.isTextInputActive else { return }
                    action(self, value)
                }
            })
        }
        on(.twinTogglePlay) { owner, _ in owner.togglePlay() }
        on(.twinSeekBy) { owner, delta in if let delta { owner.skip(delta) } }
        on(.twinToggleFullScreen) { owner, _ in if !owner.borrowed { owner.fullScreen.toggle() } }
        on(.twinTogglePictureInPicture) { owner, _ in owner.onPopOut?() }
        on(.twinStepFrame) { owner, value in owner.stepFrame(by: (value ?? 1) < 0 ? -1 : 1) }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            commandObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkVisibility() }
            })
        }
    }

    private func command(_ statement: String) {
        guard ready else { return }
        webView?.evaluateJavaScript("if (ready) { player." + statement + "; }")
    }

    func play() {
        guard PlaybackCenter.shared.isOwner(self) else { return }
        pendingPause = false
        guard ready, isVisible else { wantsPlay = true; return }
        wantsPlay = false
        command("playVideo()")
    }

    func pause() {
        handoff.cancel()
        wantsPlay = false
        pendingPause = isPlaying
        command("pauseVideo()")
        saveProgress()
        PlaybackCenter.shared.setPlaying(false, owner: self)
    }

    func togglePlay() { if isPlaying || wantsPlay || handoff.resume { pause() } else { play() } }

    func skip(_ delta: Double) { seek(to: time + delta) }
    func seek(to seconds: Double) {
        guard !isLive, seconds.isFinite else { return }
        let target = max(0, min(seconds, duration > 0 ? duration : 604800))
        command("seekTo(\(target), true)")
    }

    func seekToPercent(_ digit: Int) { seek(to: duration * Double(digit) / 10) }
    func stepFrame(by count: Int) {
        guard !isLive else { return }
        pause()
        seek(to: time + Double(count) / 30)
    }
    func beginHoldBoost() {
        guard isPlaying, !isLive, !holdBoost else { return }
        priorRate = rate
        holdBoost = true
        command("setPlaybackRate(2)")
    }
    func endHoldBoost() {
        guard holdBoost else { return }
        holdBoost = false
        command("setPlaybackRate(\(priorRate))")
    }
    func setVolume(_ value: Double) {
        guard value.isFinite else { return }
        volume = min(100, max(0, value))
        command("setVolume(\(Int(volume)))")
    }
    func setMuted(_ value: Bool) {
        muted = value
        command(value ? "mute()" : "unMute()")
    }

    func saveProgress() {
        guard !videoID.isEmpty, played, !isLive, UserDefaults.standard.bool(forKey: AppSettings.Key.resumePlayback) else { return }
        // Short startup samples cannot overwrite a meaningful position while the iframe seeks.
        guard state == 0 || time >= 5 else { return }
        if let resumedFrom, duration < resumedFrom, state != 0 { return }
        progress?.save(videoID, time: time, duration: duration, finished: state == 0)
        lastSaved = time
    }

    @ObservationIgnored var onNext: (@MainActor () -> Void)?

    func syncNowPlaying() {
        guard !videoID.isEmpty, PlaybackCenter.shared.isOwner(self) else { return }
        NowPlaying.update(
            owner: self, title: nowPlayingTitle.isEmpty ? "YouTube" : nowPlayingTitle,
            artist: nowPlayingArtist, elapsed: time, duration: duration, rate: isPlaying ? rate : 0,
            play: { [weak self] in self?.play() }, pause: { [weak self] in self?.pause() },
            togglePlayPause: { [weak self] in self?.togglePlay() }, seek: { [weak self] in self?.seek(to: $0) }, next: onNext)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "twinTV", message.frameInfo.isMainFrame, message.webView === webView,
              let body = message.body as? [String: Any], body["session"] as? String == session, !session.isEmpty else { return }
        switch body["type"] as? String {
        case "ready":
            ready = true
            errorCode = nil
            loadTimeout?.cancel()
            checkVisibility()
        case "blocked":
            handoff.cancel()
            blocked = true
            wantsPlay = false
        case "error":
            handoff.cancel()
            loadTimeout?.cancel()
            errorCode = body["code"] as? Int ?? -1
            wantsPlay = false
            PlaybackCenter.shared.setPlaying(false, owner: self)
        case "tick":
            guard let value = body["state"] as? Int, [-1,0,1,2,3,5].contains(value) else { return }
            let oldState = state
            let oldTime = time
            if let t = body["time"] as? Double, t.isFinite, t >= 0 { time = t }
            if let d = body["duration"] as? Double, d.isFinite, d > 0 { duration = d }
            if let v = body["volume"] as? Double, (0...100).contains(v) { volume = v }
            if let m = body["muted"] as? Bool { muted = m }
            if let r = body["rate"] as? Double, r.isFinite, r > 0 { rate = r }
            state = value
            if value == 1 || value == 3 {
                guard !pendingPause, isVisible, PlaybackCenter.shared.isOwner(self) else {
                    wantsPlay = false
                    command("pauseVideo()")
                    return
                }
                blocked = false
                errorCode = nil
                wantsPlay = false
                if value == 1, !played {
                    played = true
                    if scope == YouTubeAccount.shared.scope { YouTubeWatchHistory.add(videoID) }
                }
            } else if value == 2 || value == 0 || value == 5 {
                pendingPause = false
                if value == 0 { handoff.cancel() }
            }
            if value == 2 || value == 0 || abs(time - lastSaved) >= 10 { saveProgress() }
            if oldState != value || abs(time - oldTime) >= 3 {
                PlaybackCenter.shared.setPlaying(isPlaying, owner: self)
                syncNowPlaying()
            }
        default: break
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // The wrapper remains fixed. Do not inspect or rewrite requests in the player frame.
        if navigationAction.targetFrame?.isMainFrame == false { return .allow }
        guard let url = navigationAction.request.url else { return .cancel }
        if navigationAction.navigationType == .other,
           url.absoluteString == "about:blank" || url.absoluteString == YouTubeFrame.origin + "/" { return .allow }
        // Preserve clicks on attribution, Watch on YouTube and ad links. Never forward a redirect.
        if navigationAction.navigationType == .linkActivated, Self.canOpenLink(url) { openExternalLink?(url) }
        return .cancel
    }

    nonisolated static func canOpenLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host, !host.isEmpty else { return false }
        return url.user == nil && url.password == nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        handoff.cancel()
        errorCode = -2
        ready = false
        PlaybackCenter.shared.setPlaying(false, owner: self)
    }
}

@MainActor private final class WeakYouTubeHandler: NSObject, WKScriptMessageHandler {
    private weak var owner: YouTubePlayerController?
    init(_ owner: YouTubePlayerController) { self.owner = owner }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.userContentController(userContentController, didReceive: message)
    }
}

final class YouTubeHostView: NSView {
    weak var controller: YouTubePlayerController?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        controller?.checkVisibility()
    }

    override func layout() {
        super.layout()
        // The host may have a zero frame when SwiftUI calls updateNSView.
        guard let web = subviews.first as? WKWebView, web.frame != bounds else { return }
        web.frame = bounds
        controller?.checkVisibility()
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
}

struct YouTubeEmbedView: NSViewRepresentable {
    let controller: YouTubePlayerController
    static func isValid(_ id: String) -> Bool { YouTubeAPI.isValidVideoID(id) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: YouTubeHostView, context: Context) -> CGSize? {
        let width = max(200, proposal.width ?? 640)
        return CGSize(width: width, height: max(200, proposal.height ?? width * 9 / 16))
    }
    func makeNSView(context: Context) -> YouTubeHostView { YouTubeHostView(frame: .zero) }

    func updateNSView(_ host: YouTubeHostView, context: Context) {
        guard !controller.borrowed else { return }
        let web = controller.ensureWebView()
        host.controller = controller
        guard web.superview !== host else { return }
        controller.beginTransfer()
        web.removeFromSuperview()
        web.translatesAutoresizingMaskIntoConstraints = true
        web.frame = host.bounds
        web.autoresizingMask = [.width, .height]
        host.addSubview(web)
        host.needsLayout = true
        controller.checkVisibility()
    }
}
/// YouTube 的独立全屏窗口（与 B 站全屏相同：不改主窗口，退出时直接关闭本窗口）。
/// 网页视图从播放页移到这里继续播放。
@MainActor
final class YouTubeFullScreenWindow {
    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    private let window: NSWindow
    private let host: NSHostingView<AnyView>
    private let savedPresentationOptions: NSApplication.PresentationOptions

    init(content: AnyView, screen: NSScreen) {
        savedPresentationOptions = NSApp.presentationOptions
        window = KeyWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.level = .mainMenu
        window.hasShadow = false
        host = NSHostingView(rootView: content)
        window.contentView = host
        NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        window.setFrame(screen.frame, display: true)
        window.makeKeyAndOrderFront(nil)
    }

    func update(_ content: AnyView) { host.rootView = content }

    func close() {
        NSApp.presentationOptions = savedPresentationOptions
        window.orderOut(nil)
        window.close()
    }
}
