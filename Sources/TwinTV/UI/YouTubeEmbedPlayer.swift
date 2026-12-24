import AppKit
import SwiftUI
import WebKit
import os

/// YouTube 播放内核：官方嵌入播放器（youtube.com/embed，经 IFrame Player API 创建），外加一段注入到
/// 嵌入页里的桥接脚本。
///
/// - 不提取、不解密媒体流，不伪装客户端：画面仍由 YouTube 自己的播放器播放；
/// - 桥接脚本隐藏 YouTube 自带的标题栏、控制条、暂停推荐、水印、片尾卡片等界面，只留画面、字幕与广告；
///   并直接读取播放器状态（进度、缓冲、清晰度列表、实际分辨率、广告、直播位置），每 250ms 回传；
/// - 鼠标事件不交给网页（点画面暂停 / 双击全屏由 App 处理），只有广告期间放行，以便点 YouTube 的“跳过广告”；
/// - 网页视图由控制器持有：内嵌 / 全屏窗口之间只换父视图，播放不中断。
@MainActor
@Observable
final class YouTubePlayerController: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    /// 播放状态（同 IFrame API）：-1 未开始，0 结束，1 播放，2 暂停，3 缓冲，5 已就绪。
    private(set) var state = -1
    /// 直播聊天的弹幕（画面上浮动）。播放页把聊天消息推给它，各个画面上的弹幕层从它接收。
    @ObservationIgnored let danmaku = YouTubeDanmakuFeed()
    private(set) var ready = false
    private(set) var time = 0.0
    private(set) var duration = 0.0
    /// 已缓冲到的位置（秒）。
    private(set) var bufferedTo = 0.0
    private(set) var rate = 1.0
    private(set) var muted = false
    /// 0…100
    private(set) var volume = 100.0
    private(set) var errorCode: Int?
    private(set) var availableRates: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    private(set) var videoID = ""
    /// 正片或广告真正开始播放过（之前显示封面与加载圈）。
    private(set) var hasStarted = false
    /// 正在缓冲（画面停住等数据）。
    private(set) var waiting = false
    /// 正在播广告：控制条不显示进度，点击放行给 YouTube（“跳过广告”按钮）。
    private(set) var adShowing = false
    /// 清晰度：可选档位（YouTube 的 quality 编码 + 显示名，高到低）与当前档位。
    private(set) var qualities: [(id: String, label: String)] = []
    private(set) var quality = ""
    /// 画面实际分辨率。
    private(set) var videoSize = CGSize.zero
    /// 直播：是否在最新位置。
    private(set) var atLiveHead = true
    /// 画中画中。
    private(set) var inPictureInPicture = false
    /// 这次是从上次看到的位置继续播放（秒），用于提示。
    private(set) var resumedFrom: Double?
    /// 字幕：可选轨道（语言代码, 名称）与当前轨道（nil = 关）。
    private(set) var captionTracks: [(code: String, name: String)] = []
    private(set) var captionCode: String?
    /// 当前字幕是 YouTube 自动翻译成中文的。
    private(set) var captionTranslated = false
    /// 双语字幕模式（原语 + 中文同步浮层渲染，由 YouTubeTimedText 提供）。
    private(set) var bilingualCaptionOn = false
    private(set) var bilingualDocument: LyricsDocument?
    @ObservationIgnored private var bilingualTask: Task<Void, Never>?
    /// 按住 → 临时加速中（松开恢复）。
    private(set) var holdBoost = false
    /// 全屏（独立全屏窗口，由播放页打开 / 关闭）。
    var fullScreen = false
    /// A-B 片段循环状态。
    private(set) var abLoop = ABLoopState()
    /// 空降助手（YouTube SponsorBlock）：进度条标记片段、手动跳过按钮、撤销提示与高能空降点。
    private(set) var sponsorSegments: [SponsorBlock.Segment] = []
    private(set) var manualSkip: SponsorBlock.Segment?
    private(set) var sponsorHighlight: SponsorBlock.Highlight?
    private(set) var skipNotice: (title: String, undoTo: Double)?
    /// 本次播放已自动跳过的 YouTube 广告数。
    private(set) var adsSkippedCount = 0
    /// 直播不记进度。由播放页在拿到视频信息后设置。
    var isLive = false
    /// 系统“正在播放”（控制中心与媒体键）展示的标题与频道名。
    @ObservationIgnored var nowPlayingTitle = ""
    @ObservationIgnored var nowPlayingArtist = ""
    /// 截图或操作后的轻量提示（由播放页接上 Toast）。
    @ObservationIgnored var onNotice: ((String) -> Void)?
    /// 键盘或鼠标活动时唤起浮层控制条。
    @ObservationIgnored var onUserActivity: (() -> Void)?
    /// 嵌入页内触发切换到其他 YouTube 视频时在应用内打开（不跳转外部浏览器）。
    @ObservationIgnored var onOpenVideo: ((String) -> Void)?

    /// 当前活跃的 YouTube 控制器（供统一的键盘监听使用）。
    @ObservationIgnored static weak var current: YouTubePlayerController?

    @ObservationIgnored private var commandObservers: [NSObjectProtocol] = []

    @ObservationIgnored private var rateBeforeBoost = 1.0
    @ObservationIgnored private var captionPicked = false
    @ObservationIgnored private var lastSaved = Date.distantPast
    @ObservationIgnored private(set) var webView: WKWebView?
    @ObservationIgnored private var loadedID = ""
    /// 拖动进度后，回传的旧时间先不覆盖（避免进度条跳回去）。
    @ObservationIgnored private var seekGuardUntil = Date.distantPast
    @ObservationIgnored private var scrubGate = NativeScrubGate()
    /// 嵌入页（youtube.com/embed）所在的框架：桥接命令发到这里。
    @ObservationIgnored private var embedFrame: WKFrameInfo?
    @ObservationIgnored private var bridgeAlive = Date.distantPast
    /// 已按偏好设置过清晰度的“视频 + 档位列表”。
    @ObservationIgnored private var qualityAppliedKey = ""
    @ObservationIgnored private var sponsorEngine = SponsorSkipEngine()
    @ObservationIgnored private var sponsorTask: Task<Void, Never>?
    @ObservationIgnored private var skipNoticeTask: Task<Void, Never>?
    @ObservationIgnored private var sponsorGeneration: UInt64 = 0
    @ObservationIgnored private var lastSentAdBlock: Bool?

    var isPlaying: Bool { state == 1 || state == 3 }
    var bufferedFraction: Double { duration > 0 ? min(bufferedTo / duration, 1) : 0 }

    /// 嵌入页的来源：App 的 Bundle ID 形式的 https 地址（YouTube 对原生 App 的身份要求）。
    static let appOrigin = "https://com.wiliwili.mac"
    /// 偏好的清晰度（YouTube 编码，例如 hd1080；auto 交给 YouTube）。
    static let preferredQualityKey = "youtube.preferredQuality"
    static let qualityRank = ["tiny", "small", "medium", "large", "hd720", "hd1080", "hd1440", "hd2160", "highres"]

    static var preferredQuality: String {
        UserDefaults.standard.string(forKey: preferredQualityKey) ?? "hd1080"
    }

    func load(_ videoID: String, start: Int = 0) {
        guard YouTubeEmbedView.isValid(videoID), loadedID != videoID else { return }
        saveProgress()
        loadedID = videoID
        self.videoID = videoID
        YouTubeWatchHistory.add(videoID)
        // 断点续播：没有指定起点时从上次看到的位置继续。
        var start = start
        resumedFrom = nil
        if start == 0, let saved = YouTubeResume.position(videoID) {
            start = Int(saved)
            resumedFrom = saved
        }
        ready = false
        hasStarted = false
        waiting = false
        adShowing = false
        qualities = []
        quality = ""
        videoSize = .zero
        atLiveHead = true
        captionTracks = []
        captionCode = nil
        captionPicked = false
        bilingualCaptionOn = false
        bilingualDocument = nil
        bilingualTask?.cancel()
        bilingualTask = nil
        holdBoost = false
        abLoop.clear()
        sponsorTask?.cancel()
        sponsorTask = nil
        skipNoticeTask?.cancel()
        skipNoticeTask = nil
        sponsorGeneration &+= 1
        sponsorEngine.reset()
        sponsorSegments = []
        manualSkip = nil
        sponsorHighlight = nil
        skipNotice = nil
        adsSkippedCount = 0
        isLive = false
        state = -1
        time = Double(start)
        duration = 0
        bufferedTo = 0
        errorCode = nil
        embedFrame = nil
        bridgeAlive = .distantPast
        qualityAppliedKey = ""
        lastSentAdBlock = nil
        let view = ensureWebView()
        YouTubeAdBlocker.applyContentRules(
            to: view.configuration.userContentController,
            enabled: YouTubeSettings.adBlockEnabled)
        loadSponsorData(videoID: videoID, token: sponsorGeneration)
        let d = UserDefaults.standard
        let volume = Int((d.object(forKey: PlayerPreferences.savedVolumeKey) as? Double ?? 1) * 100)
        let muted = PlayerPreferences.savedMuted
        let rate = min(max(PlayerPreferences.savedRate, 0.25), 2)
        var vars: [String: String] = [
            "autoplay": "1", "playsinline": "1", "rel": "0", "controls": "0", "disablekb": "1", "fs": "0",
            "iv_load_policy": "3", "modestbranding": "1", "start": "\(start)", "origin": Self.appOrigin,
        ]
        for part in YouTubeSettings.embedParameters.split(separator: "&") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { vars[kv[0]] = kv[1] }
        }
        let varsJSON = String(
            data: (try? JSONSerialization.data(withJSONObject: vars)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
        // YouTube 要求嵌入方通过 Referer 表明身份（否则报“错误 153”）：页面以 App 标识为来源，iframe 请求带上它。
        let html = """
            <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
            <meta name="referrer" content="strict-origin-when-cross-origin">
            <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}#p,iframe{border:0;width:100%;height:100%}</style>
            </head><body><div id="p"></div>
            <script>
            var player;
            function post(m){try{window.webkit.messageHandlers.yt.postMessage(m)}catch(e){}}
            window.onerror = function(msg, src, line){ post({type:'log', text: String(msg) + ' @' + src + ':' + line}); };
            function onYouTubeIframeAPIReady(){
              player = new YT.Player('p', {
                videoId: '\(videoID)', host: 'https://www.youtube.com', playerVars: \(varsJSON),
                events: {
                  onReady: function(){
                    try { player.loadModule('captions'); } catch (e) {}
                    player.setVolume(\(volume)); \(muted ? "player.mute();" : "player.unMute();")
                    player.setPlaybackRate(\(rate));
                    post({type:'ready', rates: player.getAvailablePlaybackRates ? player.getAvailablePlaybackRates() : []});
                  },
                  onStateChange: function(e){ post({type:'state', state:e.data}); },
                  onError: function(e){ post({type:'error', code:e.data}); }
                }
              });
              \(Self.pagePollScript)
            }
            </script>
            <script src="https://www.youtube.com/iframe_api"></script>
            </body></html>
            """
        view.loadHTMLString(html, baseURL: URL(string: Self.appOrigin))
        // 加入全局单一播放：别的视频开始播放时暂停这里。
        Self.current = self
        PlaybackCenter.shared.claim(owner: self) { [weak self] in self?.pause() }
        observeCommands()
    }

    /// 出错时在应用内重新加载当前视频。
    func reload() {
        let id = videoID
        guard YouTubeEmbedView.isValid(id) else { return }
        loadedID = ""
        load(id)
    }

    /// 关闭播放页：停掉网页里的视频（WKWebView 被移出视图后仍可能继续出声）。
    func stop() {
        saveProgress()
        if Self.current === self { Self.current = nil }
        stopObservingCommands()
        NowPlaying.clear(owner: self)
        PlaybackCenter.shared.release(owner: self)
        webView?.stopLoading()
        webView?.pauseAllMediaPlayback()
        webView?.loadHTMLString("", baseURL: nil)
        loadedID = ""
        abLoop.clear()
        sponsorTask?.cancel()
        sponsorTask = nil
        skipNoticeTask?.cancel()
        skipNoticeTask = nil
        sponsorEngine.reset()
        sponsorSegments = []
        manualSkip = nil
        sponsorHighlight = nil
        skipNotice = nil
        ready = false
        embedFrame = nil
    }

    // MARK: - YouTube 空降助手

    private func loadSponsorData(videoID: String, token: UInt64) {
        guard SponsorBlock.enabled else { return }
        sponsorTask = Task { [weak self] in
            let data = await SponsorBlock.youtubeData(videoID: videoID)
            guard let self, token == self.sponsorGeneration, !Task.isCancelled else { return }
            self.sponsorEngine.reset(with: data)
            self.sponsorSegments = data.segments
            self.sponsorHighlight = self.sponsorEngine.activeHighlight(at: self.time)
        }
    }

    private func evaluateSponsorBlock(at currentTime: Double) {
        guard !isLive, !adShowing, SponsorBlock.enabled else {
            if manualSkip != nil { manualSkip = nil }
            if sponsorHighlight != nil { sponsorHighlight = nil }
            return
        }
        let nextHighlight = sponsorEngine.activeHighlight(at: currentTime)
        if nextHighlight != sponsorHighlight { sponsorHighlight = nextHighlight }
        switch sponsorEngine.evaluate(at: currentTime) {
        case .autoSkip(let seg):
            let from = currentTime
            manualSkip = nil
            seek(to: seg.to)
            showSkipNotice("已跳过\(seg.category.title)", undoTo: from)
        case .manualPrompt(let seg):
            if manualSkip != seg { manualSkip = seg }
        case .none:
            if manualSkip != nil { manualSkip = nil }
        }
    }

    func skipCurrentSegment() {
        guard let seg = manualSkip else { return }
        sponsorEngine.markHandled(seg)
        manualSkip = nil
        let from = time
        seek(to: seg.to)
        showSkipNotice("已跳过\(seg.category.title)", undoTo: from)
    }

    func undoSkip() {
        guard let notice = skipNotice else { return }
        skipNotice = nil
        seek(to: notice.undoTo)
    }

    func jumpToHighlight() {
        guard let highlight = sponsorHighlight else { return }
        let from = time
        sponsorHighlight = nil
        seek(to: highlight.time)
        showSkipNotice("已空降至 \(TwinFormat.sec2Time(Int(highlight.time)))", undoTo: from)
    }

    private func showSkipNotice(_ title: String, undoTo: Double) {
        skipNotice = (title, undoTo)
        skipNoticeTask?.cancel()
        skipNoticeTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            skipNotice = nil
        }
    }

    /// 订阅菜单栏“播放”命令与自定义快捷键（播放/暂停、快进/快退、全屏、画中画、截图）。
    func observeCommands() {
        guard commandObservers.isEmpty else { return }
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, _ action: @escaping @MainActor (Double?) -> Void) {
            commandObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                let value = note.object as? Double
                MainActor.assumeIsolated { action(value) }
            })
        }
        on(.twinTogglePlay) { [weak self] _ in
            if self?.respondsToCommands == true { self?.togglePlay() }
        }
        on(.twinSeekBy) { [weak self] delta in
            if self?.respondsToCommands == true, let delta { self?.skip(delta) }
        }
        on(.twinToggleFullScreen) { [weak self] _ in
            if self?.respondsToCommands == true { self?.fullScreen.toggle() }
        }
        on(.twinTogglePictureInPicture) { [weak self] _ in
            if self?.respondsToCommands == true { self?.togglePictureInPicture() }
        }
        on(.twinScreenshot) { [weak self] _ in
            if self?.respondsToCommands == true { self?.takeScreenshot() }
        }
        on(.twinABLoopMark) { [weak self] _ in
            if self?.respondsToCommands == true { self?.toggleABLoopMark() }
        }
        on(.twinStepFrame) { [weak self] delta in
            if self?.respondsToCommands == true, let delta { self?.stepFrame(by: delta >= 0 ? 1 : -1) }
        }
    }

    func toggleABLoopMark() {
        guard !isLive else { return }
        let msg = abLoop.mark(at: time)
        onNotice?(msg)
    }

    func stopObservingCommands() {
        commandObservers.forEach(NotificationCenter.default.removeObserver)
        commandObservers = []
    }

    var isKeyOrFullScreen: Bool {
        !loadedID.isEmpty && (fullScreen || webView?.window?.isKeyWindow == true)
    }

    private var respondsToCommands: Bool {
        guard PlaybackCenter.shared.isOwner(self) else { return false }
        return isKeyOrFullScreen
    }

    /// 同步播放状态到 macOS 控制中心与键盘媒体键。
    func syncNowPlaying() {
        guard !loadedID.isEmpty, PlaybackCenter.shared.isOwner(self) else { return }
        let title = nowPlayingTitle.isEmpty ? "YouTube" : nowPlayingTitle
        NowPlaying.update(
            owner: self,
            title: title,
            artist: nowPlayingArtist,
            elapsed: time,
            duration: duration,
            rate: isPlaying ? rate : 0,
            play: { [weak self] in self?.play() },
            pause: { [weak self] in self?.pause() },
            togglePlayPause: { [weak self] in self?.togglePlay() },
            seek: { [weak self] seconds in self?.seek(to: seconds) }
        )
    }

    /// 截取当前 YouTube 播放器画面并按设置保存与复制到剪贴板。
    func takeScreenshot() {
        guard let webView else { return }
        let title = nowPlayingTitle.isEmpty ? videoID : nowPlayingTitle
        webView.takeSnapshot(with: nil) { [weak self] image, error in
            Task { @MainActor in
                guard let self else { return }
                guard let image, error == nil, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else {
                    self.onNotice?("截图失败")
                    return
                }
                let isJPEG = PlayerPreferences.screenshotIsJPEG
                let data = isJPEG
                    ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92])
                    : rep.representation(using: .png, properties: [:])
                guard let data else {
                    self.onNotice?("截图失败")
                    return
                }
                let folder = PlayerPreferences.screenshotFolder
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let safeTitle = title.replacingOccurrences(of: "/", with: "-")
                    .replacingOccurrences(of: ":", with: "-")
                    .prefix(40)
                let stamp = Int(Date().timeIntervalSince1970)
                let ext = isJPEG ? "jpg" : "png"
                let url = folder.appendingPathComponent("\(safeTitle)_\(stamp).\(ext)")
                do {
                    try data.write(to: url)
                    if UserDefaults.standard.bool(forKey: PlayerPreferences.screenshotCopyKey) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([image])
                        self.onNotice?("已保存截图并复制到剪贴板")
                    } else {
                        self.onNotice?("已保存截图")
                    }
                } catch {
                    self.onNotice?("截图保存失败")
                }
            }
        }
    }

    /// 网页视图（第一次用到时创建；布局容器与 load 都从这里取，保证是同一个）。
    func ensureWebView() -> WKWebView {
        if let webView { return webView }
        let configuration = WKWebViewConfiguration()
        configuration.allowsAirPlayForMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.isElementFullscreenEnabled = false
        // 关闭 WebKit 实况文本 / 媒体帧图像分析，避免 YouTube 播放器唤醒系统 mediaanalysisd 拉高 CPU。
        configuration.preferences.isTextInteractionEnabled = false
        let handler = WeakScriptHandler(self)
        configuration.userContentController.add(handler, name: "yt")
        configuration.userContentController.add(handler, name: "ytb")
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.setValue(false, forKey: "drawsBackground")
        view.allowsMagnification = false
        webView = view
        return view
    }

    // MARK: 操作

    /// IFrame API（外层页面）。
    private func call(_ js: String) {
        webView?.evaluateJavaScript("player && player.\(js)", completionHandler: nil)
    }

    /// 桥接脚本（嵌入页框架里的 window.__tt）。
    private func bridge(_ js: String) {
        guard let webView, let frame = embedFrame else { return }
        webView.evaluateJavaScript("window.__tt && window.__tt.\(js)", in: frame, in: .page, completionHandler: nil)
    }

    func play() { call("playVideo()") }
    func pause() { call("pauseVideo()") }

    func togglePlay() {
        if isPlaying {
            pause()
            state = 2
        } else {
            if state == 0 { seek(to: 0) }
            play()
            state = 1
        }
        PlaybackCenter.shared.setPlaying(isPlaying, owner: self)
    }

    func seek(to seconds: Double) {
        let t = max(0, duration > 0 ? min(seconds, duration - 0.5) : seconds)
        call("seekTo(\(t), true)")
        time = t
        seekGuardUntil = Date().addingTimeInterval(0.8)
        syncNowPlaying()
    }

    /// 拖动进度条：隔开关键帧再让嵌入页跳，避免每个像素都打一次 JavaScript。
    /// 不写 `time`，免得每移动一点就重画控制条、把拖动手势打断。画面跟关键帧走，松手再对齐。
    func scrub(to seconds: Double) {
        guard !isLive, !adShowing else { return }
        let t = max(0, duration > 0 ? min(seconds, max(0, duration - 0.05)) : seconds)
        seekGuardUntil = Date().addingTimeInterval(0.8)
        guard scrubGate.allow(seconds: t, precise: false) else { return }
        call("seekTo(\(t), true)")
    }

    /// 松手落到目标时间。
    func finishScrub(to seconds: Double) {
        _ = scrubGate.allow(seconds: seconds, precise: true)
        seek(to: seconds)
    }

    func skip(_ delta: Double) { seek(to: time + delta) }

    /// 逐帧步进（`,` 上一帧 / `.` 下一帧）：暂停并精确跳转约 1 帧（1/30 秒）。
    func stepFrame(by count: Int) {
        guard count != 0, !isLive, !adShowing else { return }
        if isPlaying {
            pause()
            state = 2
            PlaybackCenter.shared.setPlaying(false, owner: self)
        }
        let target = max(0, duration > 0 ? min(time + Double(count) / 30.0, duration) : time + Double(count) / 30.0)
        seek(to: target)
        let label = count > 0 ? "下一帧" : "上一帧"
        onNotice?("\(label) · \(PlaybackControlsModel.formatFrameTime(target))")
    }

    /// 数字键 `0`–`9` 按百分比跳转（`0` → 0%，`5` → 50%）。
    func seekToPercent(_ digit: Int) {
        guard (0...9).contains(digit), !isLive, !adShowing, duration > 0 else { return }
        let target = duration * (Double(digit) / 10.0)
        seek(to: target)
        onNotice?("跳转至 \(digit * 10)%（\(TwinFormat.sec2Time(Int(target)))）")
    }

    /// 直播：回到最新位置。
    func goLive() {
        if embedFrame != nil { bridge("liveHead()") } else { seek(to: duration) }
        atLiveHead = true
        play()
    }

    /// 清晰度：auto 交给 YouTube，其余固定在该档。选择会记住，用于之后的视频（取不高于它的最高档）。
    func setQuality(_ id: String) {
        UserDefaults.standard.set(id, forKey: Self.preferredQualityKey)
        applyQuality(id)
    }

    private func applyQuality(_ id: String) {
        bridge("quality('\(id.filter { $0.isLetter || $0.isNumber })')")
        if id != "auto" { quality = id }
    }

    /// 画中画（WebKit 的视频画中画）。
    func togglePictureInPicture() { bridge("pip()") }

    /// 按住 → 临时加速（YouTube 最高 2 倍），不改保存的倍速。
    func beginHoldBoost() {
        guard !holdBoost, isPlaying, !adShowing else { return }
        holdBoost = true
        rateBeforeBoost = rate
        let target = min(max(UserDefaults.standard.double(forKey: PlayerPreferences.holdRateKey), 1.25), 2)
        call("setPlaybackRate(\(target))")
        rate = target
    }

    func endHoldBoost() {
        guard holdBoost else { return }
        holdBoost = false
        call("setPlaybackRate(\(rateBeforeBoost))")
        rate = rateBeforeBoost
    }

    /// YouTube 自动翻译字幕（播放器自带的机器翻译）：以当前轨道（没有则英文 / 第一条）为原文，译成简体中文。
    func setTranslatedCaption() {
        guard let base = captionCode ?? captionTracks.first(where: { $0.code.hasPrefix("en") })?.code
            ?? captionTracks.first?.code
        else { return }
        let code = base.replacingOccurrences(of: "'", with: "")
        call("loadModule('captions')")
        webView?.evaluateJavaScript(
            "player && player.setOption('captions', 'track', {languageCode: '\(code)', translationLanguage: {languageCode: 'zh-Hans'}})",
            completionHandler: nil)
        captionCode = base
        captionTranslated = true
    }

    /// 字幕：nil 关闭，否则切到该语言轨道。
    func setCaption(_ code: String?) {
        captionTranslated = false
        bilingualCaptionOn = false
        if let code {
            call("loadModule('captions')")
            webView?.evaluateJavaScript(
                "player && player.setOption('captions', 'track', {languageCode: '\(code.replacingOccurrences(of: "'", with: ""))'})",
                completionHandler: nil)
        } else {
            webView?.evaluateJavaScript("player && player.setOption('captions', 'track', {})", completionHandler: nil)
        }
        captionCode = code
    }

    /// 开关 YouTube 双语字幕（关闭播放器原生单语字幕，叠加渲染原文 + 中文双语浮层）。
    func setBilingualCaption(_ on: Bool) {
        guard on else {
            bilingualCaptionOn = false
            bilingualTask?.cancel()
            bilingualTask = nil
            return
        }
        let primary = captionTracks.first(where: { !$0.code.hasPrefix("zh") })?.code
            ?? captionCode
            ?? captionTracks.first?.code
        guard let primary, !primary.isEmpty else {
            onNotice?("当前视频暂无可用字幕轨道")
            return
        }
        let nativeZh = captionTracks.first(where: { $0.code.hasPrefix("zh") })?.code
        // 隐藏 YouTube 自带单语字幕，避免与双语浮层重叠。
        webView?.evaluateJavaScript("player && player.setOption('captions', 'track', {})", completionHandler: nil)
        captionCode = nil
        captionTranslated = false
        bilingualCaptionOn = true
        let targetID = videoID
        bilingualTask?.cancel()
        bilingualTask = Task { [weak self] in
            let doc = await YouTubeTimedText.fetchBilingual(
                videoID: targetID,
                primaryLang: primary,
                nativeZhLang: nativeZh)
            guard let self, !Task.isCancelled, self.videoID == targetID else { return }
            if let doc, !doc.isEmpty {
                self.bilingualDocument = doc
            } else {
                self.bilingualCaptionOn = false
                self.onNotice?("双语字幕加载失败，可改用自动翻译为中文")
            }
        }
    }

    static func isPreferredCaption(_ code: String) -> Bool {
        code.hasPrefix("zh") || code.hasPrefix("en")
    }

    /// 记录播放进度（直播不记；开头 10 秒内与最后 15 秒视为没看 / 看完，删除记录）。
    func saveProgress() {
        // 兴趣画像的观看完成度（广告期间与直播不计）。
        if !videoID.isEmpty, !isLive, !adShowing, hasStarted, duration > 0, time >= 1 {
            InterestStore.shared.updateProgress(
                .youtube, id: videoID, fraction: time / duration, watchedSeconds: time, durationSeconds: duration)
        }
        // 起播前或广告期间报告的进度不可信：这时不记录，也不删除已有记录。
        guard !videoID.isEmpty, !isLive, !adShowing, duration > 60, hasStarted, time >= 1 else { return }
        if time < 10 || time > duration - 15 {
            YouTubeResume.remove(videoID)
        } else {
            YouTubeResume.save(videoID, time)
        }
        lastSaved = Date()
    }

    func setRate(_ r: Double) {
        call("setPlaybackRate(\(r))")
        rate = r
        UserDefaults.standard.set(r, forKey: PlayerPreferences.savedRateKey)
    }

    func setMuted(_ m: Bool) {
        call(m ? "mute()" : "unMute()")
        muted = m
        UserDefaults.standard.set(m, forKey: PlayerPreferences.savedMutedKey)
    }

    func setVolume(_ v: Double) {
        let v = min(max(v, 0), 100)
        call("setVolume(\(Int(v)))")
        volume = v
        UserDefaults.standard.set(v / 100, forKey: PlayerPreferences.savedVolumeKey)
        if muted, v > 0 { setMuted(false) }
    }

    static func qualityLabel(_ id: String) -> String {
        switch id {
        case "highres": "4320p"
        case "hd2160": "2160p"
        case "hd1440": "1440p"
        case "hd1080": "1080p"
        case "hd720": "720p"
        case "large": "480p"
        case "medium": "360p"
        case "small": "240p"
        case "tiny": "144p"
        case "auto": "自动"
        default: id
        }
    }

    /// 档位列表出现（新视频、广告结束）时按偏好选一次：不高于偏好的最高档。
    private func applyPreferredQualityIfNeeded() {
        guard !adShowing, !qualities.isEmpty else { return }
        let key = videoID + "|" + qualities.map(\.id).joined(separator: ",")
        guard key != qualityAppliedKey else { return }
        qualityAppliedKey = key
        let preferred = Self.preferredQuality
        guard preferred != "auto", let limit = Self.qualityRank.firstIndex(of: preferred) else { return }
        let best = qualities.first { (Self.qualityRank.firstIndex(of: $0.id) ?? 99) <= limit }
        if let best, best.id != quality { applyQuality(best.id) }
    }

    // MARK: 回传

    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            guard let body = message.body as? [String: Any] else { return }
            if message.name == "ytb" {
                if !message.frameInfo.isMainFrame { embedFrame = message.frameInfo }
                bridgeAlive = Date()
                receiveBridge(body)
            } else {
                receivePage(body)
            }
        }
    }

    private func receivePage(_ body: [String: Any]) {
        let type = body["type"] as? String
        let state = body["state"] as? Int ?? body["s"] as? Int
        if type != "tick" {
            Logger(subsystem: "com.wiliwili.mac", category: "YouTubePlayer")
                .info("\(type ?? "?", privacy: .public) state=\(state ?? -9) \(body["text"] as? String ?? "", privacy: .public)")
        }
        switch type {
        case "ready":
            ready = true
            if let rates = (body["rates"] as? [NSNumber])?.map(\.doubleValue), !rates.isEmpty { availableRates = rates }
        case "state":
            if let state { updateState(state) }
        case "cc":
            let list: [(code: String, name: String)] = ((body["tracks"] as? [[String: Any]]) ?? []).compactMap { t in
                guard let code = t["code"] as? String, !code.isEmpty else { return nil }
                return (code, (t["name"] as? String) ?? code)
            }
            let current = (body["current"] as? String) ?? ""
            captionTracks = list
            captionCode = current.isEmpty ? nil : current
            captionTranslated = !((body["translated"] as? String) ?? "").isEmpty
            // YouTube 自动打开字幕时可能选到无关语言（例如俄语）：第一次拿到列表时按 中文 → 英文 改选。
            if !captionPicked, !list.isEmpty {
                captionPicked = true
                if !current.isEmpty, !Self.isPreferredCaption(current),
                    let better = list.first(where: { $0.code.hasPrefix("zh") }) ?? list.first(where: { $0.code.hasPrefix("en") })
                {
                    setCaption(better.code)
                }
            }
        case "error":
            errorCode = body["code"] as? Int
        case "tick":
            // 桥接脚本在工作时进度等以它为准；音量与静音只认 IFrame API（嵌入页内部的音量含响度均衡，不是用户设置的值）。
            if Date().timeIntervalSince(bridgeAlive) > 1.5 { applyTick(body) }
            applyVolume(body)
        default:
            break
        }
    }

    private func receiveBridge(_ body: [String: Any]) {
        if body["type"] as? String == "adSkipped" {
            adsSkippedCount += 1
            onNotice?("已自动跳过 YouTube 广告")
            return
        }
        let adBlock = YouTubeSettings.adBlockEnabled
        if lastSentAdBlock != adBlock {
            lastSentAdBlock = adBlock
            bridge("setAdBlock(\(adBlock ? "true" : "false"))")
        }
        applyTick(body)
        let ad = body["ad"] as? Bool ?? false
        if ad != adShowing { adShowing = ad }
        let wait = body["wait"] as? Bool ?? false
        if wait != waiting { waiting = wait }
        if let w = (body["w"] as? NSNumber)?.doubleValue, let h = (body["h"] as? NSNumber)?.doubleValue {
            let size = CGSize(width: w, height: h)
            if size != videoSize { videoSize = size }
        }
        if let b = (body["b"] as? NSNumber)?.doubleValue, abs(b - bufferedTo) > 0.5 { bufferedTo = b }
        if let head = body["head"] as? Bool, head != atLiveHead { atLiveHead = head }
        let pip = body["pip"] as? Bool ?? false
        if pip != inPictureInPicture { inPictureInPicture = pip }
        if let qs = body["qs"] as? [[String: Any]] {
            let list: [(id: String, label: String)] = qs.compactMap { q in
                guard let id = q["q"] as? String, id != "auto", !id.isEmpty else { return nil }
                let label = (q["l"] as? String).flatMap { $0.isEmpty || $0 == id ? nil : $0 } ?? Self.qualityLabel(id)
                return (id, label)
            }
            if list.map(\.id) != qualities.map(\.id) || list.map(\.label) != qualities.map(\.label) { qualities = list }
        }
        if let q = body["q"] as? String, !q.isEmpty, q != "unknown", q != quality { quality = q }
        applyPreferredQualityIfNeeded()
    }

    private func applyTick(_ body: [String: Any]) {
        if let s = body["s"] as? Int, s != state { updateState(s) }
        if isPlaying, Date().timeIntervalSince(lastSaved) > 5 { saveProgress() }
        let t = (body["t"] as? NSNumber)?.doubleValue
        // 起播前报告的 0 不覆盖起点（断点续播的位置）。
        if let t, Date() > seekGuardUntil, abs(t - time) > 0.05, t > 0.5 || hasStarted {
            time = t
            if let target = abLoop.loopTarget(for: t) {
                seek(to: target)
            } else {
                evaluateSponsorBlock(at: t)
            }
        }
        if let d = (body["d"] as? NSNumber)?.doubleValue, d != duration { duration = d }
        if let r = (body["r"] as? NSNumber)?.doubleValue, r != rate { rate = r }
    }

    private func applyVolume(_ body: [String: Any]) {
        if let m = body["m"] as? Bool, m != muted { muted = m }
        if let v = (body["v"] as? NSNumber)?.doubleValue, abs(v - volume) > 0.5 { volume = v }
    }

    private func updateState(_ s: Int) {
        state = s
        if s == 1 { hasStarted = true }
        if s == 0, !adShowing { YouTubeResume.remove(videoID) }
        if s == 2 { saveProgress() }
        PlaybackCenter.shared.setPlaying(isPlaying, owner: self)
        syncNowPlaying()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        let url = navigationAction.request.url
        // 允许：本页（App 来源或 about:）、YouTube 与 Google 的地址；其余跳转一律拦截。
        if url?.scheme == "about" || url?.absoluteString.hasPrefix(Self.appOrigin) == true { return .allow }
        guard let host = url?.host else { return .cancel }
        if YouTubeSettings.adBlockEnabled, YouTubeAdBlocker.isAdHost(host) { return .cancel }
        guard host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtube-nocookie.com"
            || host.hasSuffix(".youtube-nocookie.com") || host == "google.com" || host.hasSuffix(".google.com")
            || host.hasSuffix(".googlevideo.com") || host.hasSuffix(".ytimg.com")
            || host.hasSuffix(".doubleclick.net") || host.hasSuffix(".googlesyndication.com")
        else { return .cancel }
        // 新窗口或整页跳到 youtube.com/watch：如果是视频链接则在应用内切换，其余一律拦截，不跳转外部浏览器。
        if navigationAction.targetFrame == nil
            || (navigationAction.targetFrame?.isMainFrame == true && url?.path.hasPrefix("/watch") == true)
        {
            if let url, let targetID = YouTubeAPI.extractVideoID(from: url), targetID != videoID {
                onOpenVideo?(targetID)
            }
            return .cancel
        }
        return .allow
    }

    /// 外层页面的取样脚本。页面自己不开定时器：嵌入框架里的桥接脚本每 500ms 用 postMessage 发一次 `{twintv:'pulse'}`，
    /// 这里随之经 IFrame API 取音量、静音与后备进度（内容没变就不发），每 3 次（1.5 秒）查一次字幕列表。
    /// 整个播放器因此只有桥接脚本那一个定时器。
    nonisolated static let pagePollScript = #"""
        var lastTick = '', pulses = 0;
        function pollCaptions(){
          if (!player || !player.getOption) return;
          try {
            var list = player.getOption('captions', 'tracklist') || [];
            var cur = player.getOption('captions', 'track') || {};
            var tl = (cur.translationLanguage && cur.translationLanguage.languageCode) || '';
            var key = JSON.stringify([list.map(function(t){return t.languageCode}), cur.languageCode || '', tl]);
            if (key !== window.__cc) {
              window.__cc = key;
              post({type:'cc', tracks: list.map(function(t){ return {code: t.languageCode, name: t.displayName || t.languageName || t.languageCode}; }),
                    current: cur.languageCode || '', translated: tl});
            }
          } catch (e) {}
        }
        function pollTick(){
          if (!player || !player.getCurrentTime) return;
          var o = {type:'tick', t:player.getCurrentTime()||0, d:player.getDuration()||0,
                r:player.getPlaybackRate()||1, m:player.isMuted(), v:player.getVolume(), s:player.getPlayerState()};
          var key = JSON.stringify(o);
          if (key === lastTick) return;
          lastTick = key;
          post(o);
        }
        window.addEventListener('message', function(ev){
          var m = ev.data;
          if (!m || typeof m !== 'object' || m.twintv !== 'pulse') return;
          if (!/^https:\/\/([a-z0-9-]+\.)*youtube(-nocookie)?\.com$/.test(ev.origin || '')) return;
          try { pollTick(); } catch (e) {}
          if (pulses++ % 3 === 0) pollCaptions();
        });
        """#

    /// 注入到每个框架的桥接脚本：只在 youtube.com/embed 框架里生效。
    /// 它的 250ms 定时器是整个播放器唯一的时钟：每隔一拍顺带叫醒外层页面取样（见 `pagePollScript`）。
    nonisolated static let bridgeScript = #"""
        (function(){
          if (window.top === window) return;
          if (!/(^|\.)youtube(-nocookie)?\.com$/.test(location.hostname) || location.pathname.indexOf('/embed/') !== 0) return;
          var css = [
            '.ytp-chrome-top,.ytp-chrome-bottom,.ytp-gradient-top,.ytp-gradient-bottom,.ytp-pause-overlay,',
            '.ytp-pause-overlay-container,.ytp-watermark,.ytp-youtube-button,.ytp-large-play-button,.ytp-cued-thumbnail-overlay,',
            '.ytp-spinner,.ytp-ce-element,.ytp-cards-teaser,.ytp-cards-button,.ytp-endscreen-content,.html5-endscreen,',
            '.ytp-show-cards-title,.ytp-impression-link,.ytp-paid-content-overlay,.ytp-contextmenu,.ytp-popup,.ytp-tooltip,',
            '.iv-branding,.annotation,.ytp-suggested-action,.ytp-bezel,.ytp-bezel-text-wrapper,.ytp-doubletap-ui-legacy,',
            '.ytp-title,.ytp-embed-overlays,.ytp-error,.ytp-overflow-panel,.ytp-share-panel,.ytp-more-videos-view,',
            '.ytp-player-content.ytp-iv-player-content,.branding-img-container,',
            // 新版嵌入播放器（2025 起）：标题、中间播放键、分享、“更多视频”、“在 YouTube 上观看”与暗色底都在这个容器里。
            '.ytPlayerControlsContainerHost,.ytp-timely-actions-content,.ytmVideoInfoHost,.fullscreen-action-menu,',
            '.player-controls-background,.fullscreen-controls,.ytFullscreenVideoRecommendationsHost',
            '{display:none!important}',
            'html,body,#player,.html5-video-player{background:#000!important;cursor:default!important}',
            '.ytp-caption-window-bottom{margin-bottom:0!important}'
          ].join('');
          var adCss = '\#(YouTubeAdBlocker.cosmeticCSS)';
          var adBlockOn = true, adStyleEl = null, wasAd = false, savedMuted = null, notifiedAdSkip = false;
          function syncAdStyle(){
            if (adBlockOn) {
              if (!adStyleEl) {
                adStyleEl = document.createElement('style');
                adStyleEl.textContent = adCss;
                (document.head || document.documentElement).appendChild(adStyleEl);
              }
            } else if (adStyleEl && adStyleEl.parentNode) {
              adStyleEl.parentNode.removeChild(adStyleEl);
              adStyleEl = null;
            }
          }
          function addStyle(){
            var s = document.createElement('style'); s.textContent = css;
            (document.head || document.documentElement).appendChild(s);
            syncAdStyle();
          }
          if (document.documentElement) addStyle(); else document.addEventListener('DOMContentLoaded', addStyle);
          function post(m){ try { window.webkit.messageHandlers.ytb.postMessage(m); } catch (e) {} }
          function mp(){ return document.getElementById('movie_player'); }
          function vid(){ return document.querySelector('video.html5-main-video') || document.querySelector('video'); }
          window.__tt = {
            setAdBlock: function(on){
              if (adBlockOn === !!on) return;
              adBlockOn = !!on;
              syncAdStyle();
            },
            quality: function(q){
              var p = mp(); if (!p) return;
              try {
                if (q === 'auto') { p.setPlaybackQualityRange('auto'); if (p.setPlaybackQuality) p.setPlaybackQuality('auto'); }
                else { p.setPlaybackQualityRange(q, q); if (p.setPlaybackQuality) p.setPlaybackQuality(q); }
              } catch (e) {}
            },
            pip: function(){
              var e = vid(); if (!e) return;
              try {
                if (e.webkitSupportsPresentationMode && e.webkitSupportsPresentationMode('picture-in-picture')) {
                  e.webkitSetPresentationMode(e.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture');
                } else if (document.pictureInPictureElement) { document.exitPictureInPicture(); }
                else { e.requestPictureInPicture(); }
              } catch (x) {}
            },
            liveHead: function(){
              var p = mp(); if (!p) return;
              try { if (p.seekToLiveHead) p.seekToLiveHead(); else p.seekTo(p.getDuration(), true); } catch (e) {}
            }
          };
          var lastKey = '', lastPost = 0, beat = 0;
          setInterval(function(){
            // 先叫醒外层页面（即使这里取不到播放器，外层的后备进度也照常工作）。
            if (++beat % 2 === 0) { try { window.parent.postMessage({twintv: 'pulse'}, '*'); } catch (x) {} }
            var p = mp(); if (!p || !p.getPlayerState) return;
            var e = vid(), o = {type: 'tick'};
            try { o.s = p.getPlayerState(); o.t = p.getCurrentTime() || 0; o.d = p.getDuration() || 0;
                  o.r = p.getPlaybackRate() || 1; } catch (x) {}
            o.ad = p.classList.contains('ad-showing') || p.classList.contains('ad-interrupting');
            if (adBlockOn && o.ad) {
              if (!wasAd) {
                wasAd = true;
                notifiedAdSkip = false;
                if (e && savedMuted === null) savedMuted = !!e.muted;
              }
              try {
                var skipBtn = document.querySelector('.ytp-skip-ad-button,.ytp-ad-skip-button,.ytp-ad-skip-button-modern,.videoAdUiSkipButton');
                if (skipBtn) { skipBtn.click(); }
                if (e) {
                  e.muted = true;
                  if (isFinite(e.duration) && e.duration > 0 && e.currentTime < e.duration - 0.15) {
                    e.currentTime = e.duration - 0.1;
                  }
                  if (e.playbackRate < 16) e.playbackRate = 16;
                }
                if (!notifiedAdSkip) {
                  notifiedAdSkip = true;
                  post({type: 'adSkipped'});
                }
              } catch (x) {}
            } else if (wasAd) {
              wasAd = false;
              notifiedAdSkip = false;
              try {
                if (e) {
                  if (savedMuted !== null) { e.muted = savedMuted; savedMuted = null; }
                  if (e.playbackRate > 2) e.playbackRate = 1;
                }
              } catch (x) {}
            }
            if (e) {
              o.w = e.videoWidth || 0; o.h = e.videoHeight || 0;
              o.wait = !e.paused && e.readyState < 3;
              var b = 0;
              try { for (var i = 0; i < e.buffered.length; i++) { if (e.buffered.start(i) <= e.currentTime + 1) b = Math.max(b, e.buffered.end(i)); } } catch (x) {}
              o.b = b;
              o.pip = e.webkitPresentationMode === 'picture-in-picture' || document.pictureInPictureElement === e;
            }
            try {
              var qd = p.getAvailableQualityData ? p.getAvailableQualityData() : null;
              if (qd && qd.length) {
                o.qs = qd.filter(function(x){ return x.isPlayable !== false; }).map(function(x){ return {q: x.quality, l: x.qualityLabel || ''}; });
              } else {
                o.qs = (p.getAvailableQualityLevels() || []).map(function(q){ return {q: q, l: ''}; });
              }
              o.q = p.getPlaybackQuality();
            } catch (x) {}
            try { var ps = p.getProgressState && p.getProgressState(); if (ps && p.getVideoData && p.getVideoData().isLive) { o.head = !!ps.isAtLiveHead; } } catch (x) {}
            // 内容没变（暂停、停在片尾）时只每秒发一次心跳，让 App 知道桥接还在；播放中进度在变，照常每 250ms 一次。
            var key = JSON.stringify(o), now = Date.now();
            if (key === lastKey && now - lastPost < 1000) return;
            lastKey = key; lastPost = now;
            post(o);
          }, 250);
        })();
        """#
}

/// WKUserContentController 会强引用处理者：用弱引用转发，避免控制器无法释放。
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: (NSObject & WKScriptMessageHandler)?
    init(_ target: NSObject & WKScriptMessageHandler) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(c, didReceive: message)
    }
}

/// 网页视图的容器：鼠标事件不交给网页（避免 YouTube 自己的点击暂停、右键菜单与悬停界面），
/// 单击 / 双击 / 长按 / 滚轮统一走 `PlayerPreferences`（与 B 站播放器一致）；
/// 未绑定滚轮动作时直接把滚轮交给外层 `ScrollView` 上下滚动页面，绝不吞事件或改播放进度。
final class YouTubeHostView: NSView {
    var passthrough = false
    var onMouseAction: ((PlayerPreferences.MouseAction) -> Void)?
    var onHoldBoost: ((Bool) -> Void)?
    var onMove: (() -> Void)?

    private var pendingSingleClick: DispatchWorkItem?
    private var longPressWork: DispatchWorkItem?
    private var longPressActive = false
    private var pendingClick: NSEvent?
    private var scrollAccumulator: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if passthrough { return super.hitTest(point) }
        return frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        onMove?()
        if event.clickCount == 1, PlayerPreferences.action(for: .longPress) == .holdSpeed {
            pendingClick = event
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.pendingClick != nil else { return }
                    self.pendingClick = nil
                    self.longPressActive = true
                    self.onHoldBoost?(true)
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
            onHoldBoost?(false)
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
        guard let trigger else {
            super.otherMouseDown(with: event)
            return
        }
        let action = PlayerPreferences.action(for: trigger)
        if action != .none { onMouseAction?(action) }
    }

    override func scrollWheel(with event: NSEvent) {
        let up = PlayerPreferences.action(for: .scrollUp), down = PlayerPreferences.action(for: .scrollDown)
        guard up != .none || down != .none else {
            nextResponder?.scrollWheel(with: event)
            return
        }
        if event.phase == .began || event.phase == .ended || event.phase == .cancelled {
            scrollAccumulator = 0
        }
        guard event.momentumPhase.isEmpty, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else {
            return
        }
        scrollAccumulator += event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 10)
        if scrollAccumulator > 30 {
            scrollAccumulator = 0
            if up != .none { onMouseAction?(up) }
        } else if scrollAccumulator < -30 {
            scrollAccumulator = 0
            if down != .none { onMouseAction?(down) }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { onMove?() }
}

/// 把控制器持有的网页视图放进布局（换布局时网页视图只换父视图）。
struct YouTubeEmbedView: NSViewRepresentable {
    let controller: YouTubePlayerController
    var passthrough = false
    var onMouseAction: (PlayerPreferences.MouseAction) -> Void = { _ in }
    var onHoldBoost: (Bool) -> Void = { _ in }
    var onMove: () -> Void = {}

    static func isValid(_ id: String) -> Bool {
        id.count == 11 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: YouTubeHostView, context: Context) -> CGSize? {
        // 跟 B 站播放器一样吃父视图给的尺寸。不写的话网页视图用自己的固有尺寸，
        // 未进全屏就收成小窗时，画面还停在播放页那一块的比例上。
        let width = proposal.width ?? 640
        return CGSize(width: width, height: proposal.height ?? width * 9 / 16)
    }

    func makeNSView(context: Context) -> YouTubeHostView { YouTubeHostView(frame: .zero) }

    func updateNSView(_ container: YouTubeHostView, context: Context) {
        container.passthrough = passthrough
        container.onMouseAction = onMouseAction
        container.onHoldBoost = onHoldBoost
        container.onMove = onMove
        let web = controller.ensureWebView()
        guard web.superview !== container else { return }
        web.removeFromSuperview()
        web.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(web)
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            web.topAnchor.constraint(equalTo: container.topAnchor),
            web.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}

/// 播放器区域：画面 + 与 B 站播放器同样的浮层（顶部标题、底部双层玻璃控制面板），
/// 悬停显示，播放中 2.5 秒无操作自动隐藏；单击暂停、双击全屏；快捷键与 B 站一致。
struct YouTubePlayerSurface: View {
    let controller: YouTubePlayerController
    var title = ""
    var chapters: [YouTubeChapter] = []
    var mostReplayed: [Double] = []
    var isLive = false
    /// 播完后的下一个视频（播放清单下一项或相关推荐第一条）。
    var nextItem: PlaybackNextItem?
    var onPlayNext: (() -> Void)?
    var onClose: (() -> Void)?
    /// 页面上的返回：收成应用内小窗。全屏窗口不传，那里的返回只退出全屏。
    var onBack: (() -> Void)?
    /// 在独立全屏窗口里（控件不随播放器缩小，隐藏鼠标）。
    var inFullScreenWindow = false
    /// 小窗模式下不叠加整套大控制栏（小窗自带 `MiniPlayerChrome`）。
    var showsChrome = true
    /// 小窗里不铺结束页，连播由播放页直接接下一项。
    var showsEndScreen = true
    /// 用户已经从这次结束页返回，不再重新倒计时。
    var holdsAutoplay = false

    @State private var showControls = true
    @State private var lastActivity = Date()
    @State private var showResume = false
    @State private var chromeScale = ChromeScale()
    @State private var flash: String?
    @AppStorage(YouTubeDanmakuFeed.enabledKey) private var liveDanmaku = true
    @AppStorage(DanmakuSettings.Key.on) private var globalDanmakuOn = true
    @AppStorage(FontSettings.subtitleFontKey) private var subtitleFont = ""
    @AppStorage(FontSettings.subtitleFontSizeKey) private var subtitleSize = 18.0
    @AppStorage(FontSettings.subtitleBgOpacityKey) private var subtitleBgOpacity = 0.68
    @AppStorage(FontSettings.subtitleTextColorKey) private var subtitleColorRaw = FontSettings.SubtitleColorPreset.white.rawValue
    @AppStorage(FontSettings.subtitleBottomOffsetKey) private var subtitleBottomOffset = 0.0

    private var chromeVisible: Bool {
        showControls || !controller.isPlaying || controller.state == 0
    }

    var body: some View {
        ZStack {
            YouTubeEmbedView(
                controller: controller, passthrough: controller.adShowing,
                onMouseAction: performMouseAction,
                onHoldBoost: { on in if on { controller.beginHoldBoost() } else { controller.endHoldBoost() } },
                onMove: touch)
            // 直播聊天的弹幕：在画面之上、控件之下，不拦截鼠标。
            if isLive, liveDanmaku {
                YouTubeDanmakuLayer(feed: controller.danmaku).allowsHitTesting(false).transition(.opacity)
            }
            if !controller.hasStarted, controller.errorCode == nil { poster }
            if controller.hasStarted, controller.waiting, controller.errorCode == nil {
                ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false)
            }
            if let flash {
                Image(systemName: flash)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 72, height: 72)
                    .background(TwinTheme.scrim, in: Circle())
                    .transition(.twinPlayerFlash)
                    .allowsHitTesting(false)
            }
            if let code = controller.errorCode { errorView(code) }
            if showsEndScreen, controller.state == 0, !isLive, !controller.adShowing { endScreen }
            if showsChrome { chrome }
        }
        .background(Color.black)
        .clipped()
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { chromeScale.value = ChromeScale.value(forPlayerWidth: geo.size.width) }
                    .onChange(of: geo.size.width) { _, w in chromeScale.value = ChromeScale.value(forPlayerWidth: w) }
            }
        }
        .onContinuousHover { phase in
            if case .active = phase { touch() }
        }
        .task {
            // 播放中无操作 2.5 秒隐藏控件（全屏时同时隐藏鼠标）。
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                if controller.isPlaying, Date().timeIntervalSince(lastActivity) > 2.5, showControls {
                    showControls = false
                    if inFullScreenWindow { NSCursor.setHiddenUntilMouseMoves(true) }
                }
            }
        }
        .onAppear {
            controller.isLive = isLive
            controller.onUserActivity = { touch() }
        }
        .onChange(of: isLive) { _, live in controller.isLive = live }
        .onChange(of: globalDanmakuOn) { _, on in
            if isLive, PlaybackCenter.shared.isOwner(controller) { liveDanmaku = on }
        }
        // 弹幕只在画面真的在走的时候飘：暂停、缓冲、广告期间不推；开关关掉也不推。
        .onChange(of: controller.isPlaying, initial: true) { _, _ in syncDanmaku() }
        .onChange(of: controller.adShowing) { _, _ in syncDanmaku() }
        .onChange(of: liveDanmaku, initial: true) { _, _ in syncDanmaku() }
        .onChange(of: controller.hasStarted) { _, started in
            guard started, controller.resumedFrom != nil else { return }
            withAnimation(TwinMotion.feedbackIn) { showResume = true }
            Task {
                try? await Task.sleep(for: .seconds(6))
                withAnimation(TwinMotion.feedbackOut) { showResume = false }
            }
        }
        .onChange(of: controller.state) { _, state in
            if state == 0, !isLive, !controller.adShowing, PlayStrategy.current == .loop {
                controller.seek(to: 0)
                controller.play()
            }
        }
    }

    // MARK: 浮层

    private var scale: ChromeScale? { inFullScreenWindow ? nil : chromeScale }

    private var chrome: some View {
        VStack(spacing: 0) {
            ZStack {
                if !title.isEmpty, chromeVisible {
                    PlayerTopBar(title: title, status: "", maxTitleWidth: 460, chromeScale: scale)
                        .transition(.opacity)
                }
                HStack {
                    if chromeVisible {
                        if inFullScreenWindow {
                            chromeButton("chevron.backward", help: "退出全屏（Esc）") { controller.fullScreen = false }
                        } else if let onBack {
                            chromeButton("chevron.backward", help: "返回（Esc）") { onBack() }
                        }
                    }
                    Spacer()
                    if controller.adShowing {
                        badge("广告", tint: Color(rgb: 0xF2C94C), foreground: .black)
                    } else if chromeVisible, controller.qualities.isEmpty, let res = resolutionText {
                        badge(res).transition(.opacity)
                    }
                }
            }
            .padding(.horizontal, TwinSpacing.mPlus)
            .padding(.top, inFullScreenWindow ? 18 : 12)
            Spacer(minLength: 0)
            VStack(spacing: TwinSpacing.s) {
                if controller.bilingualCaptionOn,
                   let line = controller.bilingualDocument?.activeLine(at: controller.time)
                {
                    let subColor = (FontSettings.SubtitleColorPreset(rawValue: subtitleColorRaw) ?? .white).swiftUIColor
                    VStack(spacing: 3) {
                        Text(line.text)
                            .font(FontSettings.swiftUIFont(family: subtitleFont, size: subtitleSize, weight: .semibold))
                            .foregroundStyle(subColor)
                            .shadow(color: .black.opacity(0.85), radius: 2, y: 1)
                            .multilineTextAlignment(.center)
                        if let trans = line.translation, !trans.isEmpty {
                            Text(trans)
                                .font(FontSettings.swiftUIFont(family: subtitleFont, size: max(12, subtitleSize * 0.84), weight: .medium))
                                .foregroundStyle(subColor.opacity(0.92))
                                .shadow(color: .black.opacity(0.85), radius: 2, y: 1)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding(.horizontal, TwinSpacing.m)
                    .padding(.vertical, TwinSpacing.s)
                    .background(
                        Color.black.opacity(subtitleBgOpacity),
                        in: RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous))
                    .padding(.bottom, subtitleBottomOffset)
                    .id(line.id)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .animation(.easeOut(duration: 0.18), value: line.id)
                    .allowsHitTesting(false)
                }
                if controller.holdBoost {
                    badge("▶▶ \(SpeedMenuButton.title(controller.rate)) 加速中", tint: TwinTheme.youtube)
                }
                youtubeSponsorPill
                if showResume, let from = controller.resumedFrom {
                    HStack(spacing: TwinSpacing.sPlus) {
                        Text("从 \(TwinFormat.sec2Time(Int(from))) 继续播放").font(TwinFont.label)
                        Button("从头播放") {
                            controller.seek(to: 0)
                            showResume = false
                        }
                        .buttonStyle(.twinPress)
                        .font(.system(size: TwinFont.Size.small, weight: .semibold))
                        .foregroundStyle(TwinTheme.youtube)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, TwinSpacing.m).frame(height: 30)
                    .playerGlass(in: Capsule(), tint: TwinTheme.playerGlassTint)
                    .transition(.opacity)
                }
                if chromeVisible {
                    YouTubeControlPanel(
                        controller: controller, chapters: chapters, mostReplayed: mostReplayed,
                        isLive: isLive, onActivity: touch)
                        .chromeScaled(scale)
                        .transition(
                            .asymmetric(
                                insertion: .opacity
                                    .combined(with: .move(edge: .bottom))
                                    .combined(with: .scale(scale: 0.97, anchor: .bottom)),
                                removal: .opacity
                                    .combined(with: .move(edge: .bottom))
                                    .combined(with: .scale(scale: 0.98, anchor: .bottom))
                            ))
                }
            }
            .padding(.horizontal, TwinSpacing.mPlus)
            .padding(.bottom, inFullScreenWindow ? 28 : TwinSpacing.mPlus)
        }
        // IINA 风格平滑浮现/淡出。
        .animation(TwinMotion.osdReveal, value: chromeVisible)
        .animation(TwinMotion.feedbackIn, value: controller.holdBoost)
        .animation(TwinMotion.feedbackIn, value: showResume)
    }

    private func syncDanmaku() {
        controller.danmaku.enabled = liveDanmaku
        controller.danmaku.paused = !controller.isPlaying || controller.adShowing
    }

    private var resolutionText: String? {
        let h = Int(controller.videoSize.height), w = Int(controller.videoSize.width)
        guard h > 0, w > 0 else { return nil }
        let p = min(w, h)
        return p >= 2160 ? "4K" : p >= 1440 ? "2K" : "\(p)p"
    }

    private func chromeButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(TwinFont.sectionTitle)
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.twinIcon)
        .playerGlass(in: Circle(), interactive: true, tint: TwinTheme.playerGlassTint)
        .twinIconLabel(help)
    }

    private func badge(_ text: String, tint: Color? = nil, foreground: Color = .white) -> some View {
        Text(text)
            .font(.system(size: TwinFont.Size.meta, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 11).frame(height: 28)
            .background { if let tint { Capsule().fill(tint.opacity(0.92)) } }
            .playerGlass(in: Capsule(), tint: tint == nil ? TwinTheme.playerGlassTint : nil)
    }

    /// YouTube 空降助手：与 B 站播放器保持一致的撤销 / 手动跳过 / 空降高能点浮层按钮。
    @ViewBuilder
    private var youtubeSponsorPill: some View {
        if let notice = controller.skipNotice {
            Button(action: controller.undoSkip) {
                HStack(spacing: TwinSpacing.xs) {
                    Image(systemName: "arrow.uturn.backward").font(.system(size: TwinFont.Size.tiny, weight: .bold))
                    Text("\(notice.title) · 撤销").font(.system(size: TwinFont.Size.meta, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .twinCapsule(.onMedia)
                .contentShape(Capsule())
            }
            .buttonStyle(.twinPress)
            .transition(.opacity)
        } else if let seg = controller.manualSkip {
            Button(action: controller.skipCurrentSegment) {
                HStack(spacing: TwinSpacing.xs) {
                    Text("跳过\(seg.category.title)").font(.system(size: TwinFont.Size.meta, weight: .semibold))
                    Image(systemName: "forward.end.fill").font(.system(size: TwinFont.Size.tiny, weight: .bold))
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .twinCapsule(.filled(Color(rgb: seg.category.color)))
                .contentShape(Capsule())
            }
            .buttonStyle(.twinPress)
            .help("空降助手：跳过这段\(seg.category.title)")
            .transition(.opacity)
        } else if let highlight = controller.sponsorHighlight {
            Button(action: controller.jumpToHighlight) {
                HStack(spacing: TwinSpacing.xs) {
                    Image(systemName: "paperplane.fill").font(.system(size: TwinFont.Size.tiny, weight: .bold))
                    Text("空降 \(TwinFormat.sec2Time(Int(highlight.time)))").font(.system(size: TwinFont.Size.meta, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .twinCapsule(.onMediaAccent(TwinTheme.youtube))
                .contentShape(Capsule())
            }
            .buttonStyle(.twinPress)
            .help("空降助手：跳转到社区标注的高能空降点")
            .transition(.opacity)
        }
    }

    private func showFlash(_ icon: String) {
        withAnimation(TwinMotion.feedbackIn) { flash = icon }
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            withAnimation(TwinMotion.feedbackOut) { if flash == icon { flash = nil } }
        }
    }

    // MARK: 封面 / 结束页 / 错误

    /// 嵌入播放器要几秒才出画面：先显示视频封面与加载圈，开始播放（包括广告）后移除。
    private var poster: some View {
        Color.black
            .overlay {
                // 封面只作为背景铺满，不参与布局（否则会把播放器撑高）。
                GeometryReader { geo in
                    RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(controller.videoID)/hqdefault.jpg"), width: 960)
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .opacity(0.55)
                }
            }
            .overlay { ProgressView().controlSize(.large).tint(.white) }
            .clipped()
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    private var endScreen: some View {
        PlaybackEndOverlay(
            next: nextItem,
            accent: TwinTheme.youtube,
            onClose: {
                if inFullScreenWindow {
                    controller.fullScreen = false
                } else if let onBack {
                    onBack()
                } else {
                    onClose?()
                }
            },
            holdsAutoplay: holdsAutoplay,
            backHelp: inFullScreenWindow ? "退出全屏（Esc）" : "返回（Esc）",
            onReplay: {
                controller.seek(to: 0)
                controller.play()
            },
            onPlayNext: { onPlayNext?() })
    }

    private func errorView(_ code: Int) -> some View {
        VStack(spacing: TwinSpacing.sPlus) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 26)).foregroundStyle(TwinTheme.playerPrimaryText)
            Text(code == 101 || code == 150 || code == 153 ? "该视频的所有者不允许在其他应用中播放" : "播放出错（\(code)）")
                .font(TwinFont.subTab).foregroundStyle(.white)
            HStack(spacing: TwinSpacing.sPlus) {
                Button("重试") { controller.reload() }
                    .buttonStyle(.twinPress)
                    .font(.system(size: TwinFont.Size.small, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, TwinSpacing.mPlus).frame(height: 30)
                    .twinCapsule(.onMediaAccent(TwinTheme.youtube))
                Button("复制链接") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("https://youtu.be/\(controller.videoID)", forType: .string)
                }
                .buttonStyle(.twinPress)
                .font(.system(size: TwinFont.Size.small, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, TwinSpacing.mPlus).frame(height: 30)
                .twinCapsule(.onMedia)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }

    private func touch() {
        lastActivity = Date()
        if !showControls { showControls = true }
    }

    private func performMouseAction(_ action: PlayerPreferences.MouseAction) {
        touch()
        switch action {
        case .none: break
        case .playPause:
            controller.togglePlay()
            showFlash(controller.isPlaying ? "play.fill" : "pause.fill")
        case .fullScreen:
            controller.fullScreen.toggle()
        case .seekForward:
            if !isLive { controller.skip(PlayerPreferences.seekStep) }
        case .seekBackward:
            if !isLive { controller.skip(-PlayerPreferences.seekStep) }
        case .volumeUp:
            controller.setVolume(controller.volume + PlayerPreferences.volumeStep * 100)
        case .volumeDown:
            controller.setVolume(controller.volume - PlayerPreferences.volumeStep * 100)
        case .toggleDanmaku:
            if isLive { liveDanmaku.toggle() }
        case .pictureInPicture:
            controller.togglePictureInPicture()
        case .screenshot:
            controller.takeScreenshot()
        case .toggleMute:
            controller.setMuted(!controller.muted)
        case .holdSpeed:
            break
        }
    }
}

/// 底部双层玻璃控制面板（与 B 站播放器同样的排版）：上层时间与进度（章节分隔、缓冲），
/// 下层音量、后退 / 播放 / 前进、字幕、清晰度、倍速、画中画、全屏。
private struct YouTubeControlPanel: View {
    let controller: YouTubePlayerController
    let chapters: [YouTubeChapter]
    var mostReplayed: [Double] = []
    let isLive: Bool
    let onActivity: () -> Void
    @AppStorage(YouTubeDanmakuFeed.enabledKey) private var liveDanmaku = true
    @State private var showSubtitleSettings = false
    @State private var hoveringDock = false

    var body: some View {
        VStack(spacing: TwinSpacing.s) {
            if controller.adShowing {
                HStack(spacing: 6) {
                    Text("广告播放中").font(.system(size: TwinFont.Size.meta, weight: .semibold))
                    Text("可以点画面上 YouTube 的“跳过”按钮").font(TwinFont.caption).foregroundStyle(TwinTheme.playerSecondaryText)
                    Spacer()
                }
                .frame(height: 20)
            } else if isLive {
                HStack(spacing: TwinSpacing.s) {
                    Circle().fill(controller.atLiveHead ? TwinTheme.youtube : TwinTheme.playerTertiaryText).frame(width: 7, height: 7)
                    Text(controller.atLiveHead ? "直播中" : "直播 · 已落后").font(.system(size: TwinFont.Size.meta, weight: .semibold))
                    YouTubeChapterLabel(controller: controller, chapters: chapters)
                    Spacer()
                }
                .frame(height: 20)
            } else {
                // 时间与进度单独成一个视图：每次进度回传只重画这一行，不重算整个面板。
                YouTubeTimeRow(controller: controller, chapters: chapters, mostReplayed: mostReplayed, onActivity: onActivity)
            }
            ViewThatFits(in: .horizontal) {
                buttonRow(showVolume: true, showSkip: true, showChapter: true)
                buttonRow(showVolume: true, showSkip: true, showChapter: false)
                buttonRow(showVolume: false, showSkip: true, showChapter: false)
                buttonRow(showVolume: false, showSkip: false, showChapter: false)
            }
            .foregroundStyle(TwinTheme.playerForeground)
        }
        .padding(.horizontal, TwinSpacing.l)
        .padding(.vertical, 11)
        .frame(maxWidth: 660)
        .contentShape(RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous))
        .onTapGesture {}  // 面板空白处的点击不落到画面上（不暂停）
        .playerGlass(
            in: RoundedRectangle(cornerRadius: TwinRadius.panel, style: .continuous),
            interactive: true,
            tint: TwinTheme.playerGlassTint,
            hovered: hoveringDock)
        .twinShadow(.overlay)
        .onHover { hoveringDock = $0 }
        .animation(TwinMotion.osdReveal, value: hoveringDock)
        .environment(\.colorScheme, .dark)
    }

    private func buttonRow(showVolume: Bool, showSkip: Bool, showChapter: Bool) -> some View {
        HStack(spacing: TwinSpacing.s) {
            if showVolume {
                TwinIconButton.onMedia(systemImage: volumeIcon, help: controller.muted ? "取消静音（M）" : "静音（M）") {
                    controller.setMuted(!controller.muted)
                }
                PlayerVolumeSlider(volume: controller.muted ? 0 : controller.volume / 100) { controller.setVolume($0 * 100) }
                    .frame(width: 86)
                    .help("音量")
            }
            if showChapter, !isLive, !controller.adShowing, !chapters.isEmpty {
                YouTubeChapterLabel(controller: controller, chapters: chapters)
            }
            Spacer(minLength: 6)
            if isLive {
                TwinIconButton.onMedia(
                    systemImage: liveDanmaku ? "text.bubble.fill" : "text.bubble",
                    help: liveDanmaku ? "关闭聊天弹幕（D）" : "聊天显示成弹幕（D）", active: liveDanmaku, accent: TwinTheme.youtube
                ) { liveDanmaku.toggle() }
                if !controller.atLiveHead {
                    Button(action: controller.goLive) {
                        Text("回到直播").font(.system(size: TwinFont.Size.meta, weight: .semibold))
                            .padding(.horizontal, TwinSpacing.sPlus).frame(height: 24)
                            .twinCapsule(.onMediaAccent(TwinTheme.youtube))
                    }
                    .buttonStyle(.twinPress)
                    .help("跳到直播最新位置")
                }
            } else if showSkip {
                TwinIconButton.onMedia(systemImage: "gobackward.10", help: "后退 10 秒（J）") { controller.skip(-10) }
            }
            TwinIconButton.onMedia(
                systemImage: controller.isPlaying ? "pause.fill" : "play.fill",
                help: controller.isPlaying ? "暂停（空格）" : "播放（空格）", emphasized: true
            ) { controller.togglePlay() }
            if showSkip, !isLive {
                TwinIconButton.onMedia(systemImage: "goforward.10", help: "前进 10 秒（L）") { controller.skip(10) }
            }
            if !controller.captionTracks.isEmpty { captionMenu }
            if !controller.qualities.isEmpty { qualityMenu }
            if !isLive {
                PlayStrategyButton(accent: TwinTheme.youtube)
                speedMenu
            }
            TwinIconButton.onMedia(
                systemImage: "camera", help: "截图（⌘⇧S）", accent: TwinTheme.youtube
            ) { controller.takeScreenshot() }
            TwinIconButton.onMedia(
                systemImage: controller.inPictureInPicture ? "pip.exit" : "pip.enter", help: "画中画（P）",
                active: controller.inPictureInPicture, accent: TwinTheme.youtube
            ) { controller.togglePictureInPicture() }
            TwinIconButton.onMedia(
                systemImage: controller.fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                help: controller.fullScreen ? "退出全屏（Esc）" : "全屏（F）", active: controller.fullScreen,
                accent: TwinTheme.youtube
            ) { controller.fullScreen.toggle() }
        }
    }

    private var volumeIcon: String {
        if controller.muted || controller.volume == 0 { return "speaker.slash.fill" }
        if controller.volume < 34 { return "speaker.wave.1.fill" }
        if controller.volume < 68 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func pill(_ text: String, active: Bool) -> some View {
        Text(text)
            .font(.system(size: TwinFont.Size.meta, weight: .semibold))
            .foregroundStyle(TwinTheme.playerForeground)
            .padding(.horizontal, TwinSpacing.s)
            .frame(height: 26)
            .twinHoverPill(accent: TwinTheme.youtube, active: active, onMedia: true)
            .contentShape(Capsule())
    }

    private var captionMenu: some View {
        Menu {
            Button {
                controller.setCaption(nil)
            } label: {
                if controller.captionCode == nil && !controller.bilingualCaptionOn {
                    Label("关闭", systemImage: "checkmark")
                } else {
                    Text("关闭")
                }
            }
            Button {
                controller.setBilingualCaption(!controller.bilingualCaptionOn)
            } label: {
                if controller.bilingualCaptionOn {
                    Label("双语字幕（原语 + 中文）", systemImage: "checkmark")
                } else {
                    Text("双语字幕（原语 + 中文）")
                }
            }
            if !controller.captionTracks.contains(where: { $0.code.hasPrefix("zh") }) {
                Button {
                    controller.setTranslatedCaption()
                } label: {
                    if controller.captionTranslated {
                        Label("自动翻译为中文", systemImage: "checkmark")
                    } else {
                        Text("自动翻译为中文")
                    }
                }
            }
            Section("字幕") {
                ForEach(controller.captionTracks, id: \.code) { track in
                    Button {
                        controller.setCaption(track.code)
                    } label: {
                        if controller.captionCode == track.code, !controller.captionTranslated {
                            Label(track.name, systemImage: "checkmark")
                        } else {
                            Text(track.name)
                        }
                    }
                }
            }
            Divider()
            Button {
                showSubtitleSettings = true
            } label: {
                Label("字幕样式设置…", systemImage: "textformat.size")
            }
        } label: {
            let active = controller.captionCode != nil || controller.bilingualCaptionOn
            Image(systemName: active ? "captions.bubble.fill" : "captions.bubble")
                .font(.system(size: TwinFont.Size.title, weight: .medium))
                .foregroundStyle(active ? Color.white : TwinTheme.playerForeground)
                .frame(width: 30, height: 30)
                .onMediaHoverDisc(visible: !active)
                .onMediaAccentCircle(active: active, accent: TwinTheme.youtube)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("字幕（C）")
        .popover(isPresented: $showSubtitleSettings, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: TwinSpacing.m) {
                Text("字幕样式设置")
                    .font(TwinFont.sectionTitle)
                SubtitleSettingsPane(accent: TwinTheme.youtube)
            }
            .padding(TwinSpacing.l)
            .frame(width: 320)
        }
    }

    private var qualityMenu: some View {
        let preferred = YouTubePlayerController.preferredQuality
        return Menu {
            Section("清晰度") {
                Button {
                    controller.setQuality("auto")
                } label: {
                    if preferred == "auto" { Label("自动", systemImage: "checkmark") } else { Text("自动") }
                }
                ForEach(controller.qualities, id: \.id) { q in
                    Button {
                        controller.setQuality(q.id)
                    } label: {
                        if preferred != "auto", controller.quality == q.id {
                            Label(q.label, systemImage: "checkmark")
                        } else {
                            Text(q.label)
                        }
                    }
                }
            }
        } label: {
            pill(
                (preferred == "auto" ? "自动 " : "")
                    + (controller.qualities.first { $0.id == controller.quality }?.label
                        ?? YouTubePlayerController.qualityLabel(controller.quality)),
                active: false)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("清晰度")
    }

    private var speedMenu: some View {
        Menu {
            Section("播放速度") {
                ForEach(controller.availableRates, id: \.self) { r in
                    Button {
                        controller.setRate(r)
                    } label: {
                        if abs(controller.rate - r) < 0.001 {
                            Label(SpeedMenuButton.title(r), systemImage: "checkmark")
                        } else {
                            Text(SpeedMenuButton.title(r))
                        }
                    }
                }
            }
        } label: {
            pill(controller.rate == 1 ? "倍速" : SpeedMenuButton.title(controller.rate), active: controller.rate != 1)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("播放速度")
    }
}

/// YouTube 控制面板的时间与进度行。单独成视图：进度每秒回传几次，只有这一行跟着重画。
private struct YouTubeTimeRow: View {
    let controller: YouTubePlayerController
    let chapters: [YouTubeChapter]
    var mostReplayed: [Double] = []
    let onActivity: () -> Void

    var body: some View {
        let hasCurve = !extras.replayCurve.isEmpty || !extras.density.isEmpty
        HStack(spacing: TwinSpacing.m) {
            PlayerTimeLabel(seconds: controller.time)
            ZStack(alignment: .bottomLeading) {
                GeometryReader { geo in
                    Capsule()
                        .fill(TwinTheme.playerFill)
                        .frame(width: geo.size.width * controller.bufferedFraction, height: 4)
                        .frame(maxHeight: .infinity)
                }
                .frame(height: 18)
                .allowsHitTesting(false)
                PlayerSeekBar(
                    progress: controller.duration > 0 ? controller.time / controller.duration : 0,
                    duration: controller.duration,
                    extras: extras,
                    onScrub: { fraction in
                        controller.scrub(to: fraction * controller.duration)
                    },
                    onSeek: { fraction in
                        controller.finishScrub(to: fraction * controller.duration)
                        onActivity()
                    })
            }
            .frame(height: hasCurve ? 34 : 24)
            PlayerDurationLabel(current: controller.time, duration: controller.duration)
        }
    }

    private var extras: SeekBarExtras {
        var e = SeekBarExtras()
        e.chapters = chapters.enumerated().map { i, c in
            PlayerPage.Chapter(
                from: Double(c.start), to: i + 1 < chapters.count ? Double(chapters[i + 1].start) : controller.duration,
                title: c.title)
        }
        if !mostReplayed.isEmpty {
            e.replayCurve = mostReplayed
            e.replayStep = controller.duration / Double(max(1, mostReplayed.count))
        }
        if SponsorBlock.enabled, !controller.sponsorSegments.isEmpty {
            e.segments = controller.sponsorSegments.filter { $0.category.mode != .off }.map {
                .init(from: $0.from, to: $0.to, color: $0.category.color, title: $0.category.title)
            }
        }
        return e
    }
}

/// 当前章节名。读播放进度的只有它自己，章节没变时面板其余部分不受影响。
private struct YouTubeChapterLabel: View {
    let controller: YouTubePlayerController
    let chapters: [YouTubeChapter]

    var body: some View {
        if let title = chapters.last(where: { Double($0.start) <= controller.time })?.title {
            Text(title)
                .font(TwinFont.meta)
                .foregroundStyle(TwinTheme.playerSecondaryText)
                .lineLimit(1)
                .frame(maxWidth: 180, alignment: .leading)
        }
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

/// YouTube 断点续播记录（本机 UserDefaults，最多 300 条，按最近使用保留）。
enum YouTubeResume {
    private static let key = "youtube.resumePositions"
    private static let orderKey = "youtube.resumeOrder"

    static func position(_ id: String) -> Double? {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Double])?[id]
    }

    static func save(_ id: String, _ seconds: Double) {
        let d = UserDefaults.standard
        var map = (d.dictionary(forKey: key) as? [String: Double]) ?? [:]
        var order = d.stringArray(forKey: orderKey) ?? []
        map[id] = seconds.rounded()
        order.removeAll { $0 == id }
        order.append(id)
        while order.count > 300 { map[order.removeFirst()] = nil }
        d.set(map, forKey: key)
        d.set(order, forKey: orderKey)
    }

    static func remove(_ id: String) {
        let d = UserDefaults.standard
        guard var map = d.dictionary(forKey: key) as? [String: Double], map[id] != nil else { return }
        map[id] = nil
        d.set(map, forKey: key)
        d.set((d.stringArray(forKey: orderKey) ?? []).filter { $0 != id }, forKey: orderKey)
    }
}
