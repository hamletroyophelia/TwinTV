@preconcurrency import AVFoundation
import AppKit
import CoreImage
import QuartzCore
import Observation

/// 一条可切换的音频或字幕轨，`option` 直接交给当前 `AVPlayerItem` 使用。
struct PlaybackMediaTrack: Identifiable {
    let id: String
    let title: String
    let option: AVMediaSelectionOption
}

/// 自定义播放器控件的状态与操作。拥有播放器观察者与交互状态，不持有播放会话或视频资源。
///
/// `attach(_:)` 与 `detach()` 必须成对调用；切换 item 后由周期观察同步时长和字幕可用性。
@MainActor
@Observable
final class PlaybackControlsModel {
    private(set) var isPlaying = false
    private(set) var currentTime = 0.0
    private(set) var duration = 0.0
    private(set) var volume = 1.0
    private(set) var isMuted = false
    private(set) var playbackRate = PlayerPreferences.savedRate
    private(set) var hasSubtitles = false
    private(set) var subtitlesEnabled = false
    private(set) var audioTracks: [PlaybackMediaTrack] = []
    private(set) var subtitleTracks: [PlaybackMediaTrack] = []
    private(set) var selectedAudioTrackID: String?
    private(set) var selectedSubtitleTrackID: String?
    private(set) var networkBitrate = 0.0
    private(set) var pictureInPictureActive = false
    private(set) var pictureInPictureAvailable = false
    private(set) var fullScreenActive = false
    private(set) var abLoop = ABLoopState()
    private(set) var notice: String?

    @ObservationIgnored private weak var player: AVPlayer?
    @ObservationIgnored private let seekDriver = NativeSeekDriver()
    /// 正在拖动进度条。这段时间周期观察不要把 currentTime 拉回去，否则会打断拖动手势。
    @ObservationIgnored private var scrubbing = false
    /// 各表面（窗口内、全屏）的控制条是否可见。全都藏起来时不再写 currentTime，SwiftUI 不必每秒重画 4 次。
    @ObservationIgnored private var chromeVisibility: [ObjectIdentifier: Bool] = [:]
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var itemID: ObjectIdentifier?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var mediaOptionsTask: Task<Void, Never>?
    @ObservationIgnored private var audioGroup: AVMediaSelectionGroup?
    @ObservationIgnored private var subtitleGroup: AVMediaSelectionGroup?
    @ObservationIgnored private var bitrateSampleTick = 0

    var networkRateText: String {
        guard networkBitrate > 0 else { return "" }
        let megabytes = networkBitrate / 8_000_000
        return "\(megabytes.formatted(.number.precision(.fractionLength(1)))) MB/s"
    }

    /// 最近接上播放器的控制模型（长按加速的键盘处理用它找到正在播的播放器）。
    @ObservationIgnored static weak var current: PlaybackControlsModel?

    /// HLS on demand may also have a numeric configuredTimeOffsetFromLive.
    /// Use the presenting page's playback type, including while the item is loading.
    private(set) var isLivePlayback = false

    func attach(_ player: AVPlayer, live: Bool = false) {
        guard self.player !== player || isLivePlayback != live else { return }
        detach()
        self.player = player
        isLivePlayback = live
        Self.current = self
        seekDriver.bind { [weak self] request, token in
            self?.performSeek(request, token: token)
        }
        // 记住的音量、静音与倍速：每次打开播放器都沿用上次的设置。
        player.volume = Float(PlayerPreferences.savedVolume)
        player.isMuted = PlayerPreferences.savedMuted
        player.defaultRate = Float(effectiveRate)
        if player.timeControlStatus == .playing, player.rate != player.defaultRate { player.rate = player.defaultRate }
        applyTimePitch(rate: effectiveRate)
        let initialVolume = Double(player.volume)
        if volume != initialVolume { volume = initialVolume }
        if isMuted != player.isMuted { isMuted = player.isMuted }
        let initialPlaying = Self.shouldPause(status: player.timeControlStatus, rate: player.rate)
        if isPlaying != initialPlaying { isPlaying = initialPlaying }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                self?.synchronize(at: time)
            }
        }
        observations = [
            player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
                let playing = Self.shouldPause(status: player.timeControlStatus, rate: player.rate)
                Task { @MainActor in
                    guard let self, self.player === player, self.isPlaying != playing else { return }
                    self.isPlaying = playing
                }
            },
            player.observe(\.volume, options: [.new]) { [weak self] player, _ in
                let nextVolume = Double(player.volume)
                Task { @MainActor in
                    guard let self, self.player === player, self.volume != nextVolume else { return }
                    self.volume = nextVolume
                    UserDefaults.standard.set(nextVolume, forKey: PlayerPreferences.savedVolumeKey)
                }
            },
            player.observe(\.isMuted, options: [.new]) { [weak self] player, _ in
                let muted = player.isMuted
                Task { @MainActor in
                    guard let self, self.player === player, self.isMuted != muted else { return }
                    self.isMuted = muted
                    UserDefaults.standard.set(muted, forKey: PlayerPreferences.savedMutedKey)
                }
            },
        ]
    }

    func detach() {
        if Self.current === self { Self.current = nil }
        seekDriver.reset()
        scrubbing = false
        chromeVisibility.removeAll()
        noticeTask?.cancel()
        noticeTask = nil
        thumbnailTask?.cancel()
        thumbnailTask = nil
        gifTask?.cancel()
        gifTask = nil
        gifFrames.removeAll()
        mediaOptionsTask?.cancel()
        mediaOptionsTask = nil
        if let timeObserver {
            player?.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        observations = []
        itemID = nil
        audioGroup = nil
        subtitleGroup = nil
        if isLivePlayback { isLivePlayback = false }
        if isPlaying { isPlaying = false }
        if holdSpeeding { holdSpeeding = false }
        if isRecordingGIF { isRecordingGIF = false }
        if isEncodingGIF { isEncodingGIF = false }
        if currentTime != 0 { currentTime = 0 }
        if duration != 0 { duration = 0 }
        if !audioTracks.isEmpty { audioTracks = [] }
        if !subtitleTracks.isEmpty { subtitleTracks = [] }
        if hasSubtitles { hasSubtitles = false }
        if subtitlesEnabled { subtitlesEnabled = false }
        if selectedAudioTrackID != nil { selectedAudioTrackID = nil }
        if selectedSubtitleTrackID != nil { selectedSubtitleTrackID = nil }
        if networkBitrate != 0 { networkBitrate = 0 }
        if notice != nil { notice = nil }
        if screenshotThumbnail != nil { screenshotThumbnail = nil }
        abLoop.clear()
        detachSnapshotOutput()
        player = nil
    }

    /// 判断当前播放器是否应执行“暂停”：只要未处于 `.paused`（包含 `.playing` 与 `.waitingToPlayAtSpecifiedRate` 缓冲中）
    /// 或 `rate > 0`，用户点暂停 / 按空格都应立即暂停，而不是再次调用 `playImmediately`。
    nonisolated static func shouldPause(status: AVPlayer.TimeControlStatus, rate: Float) -> Bool {
        status != .paused || rate > 0
    }

    func togglePlayback() {
        guard let player else { return }
        if Self.shouldPause(status: player.timeControlStatus, rate: player.rate) {
            player.pause()
            isPlaying = false
        } else {
            playFromUser()
        }
    }

    /// 用户按下播放：立刻按目标倍速起播，不等“先缓冲够再放”（QuickTime 点播放就是马上出声）。
    private func playFromUser() {
        guard let player else { return }
        let rate = effectiveRate
        player.defaultRate = Float(rate)
        applyTimePitch(rate: rate)
        player.playImmediately(atRate: Float(rate))
    }

    func skip(_ seconds: Double) {
        guard !isLivePlayback, seconds.isFinite, duration.isFinite, duration > 0 else { return }
        scrubbing = false
        let clock = player?.currentTime().seconds
        let origin = publishesPlaybackClock ? currentTime : (clock.flatMap { $0.isFinite ? $0 : nil } ?? currentTime)
        let target = max(0, min(duration, origin + seconds))
        if target != currentTime { currentTime = target }
        seekDriver.seek(seconds: target, precise: true)
    }

    /// 逐帧步进（`,` 上一帧 / `.` 下一帧）：暂停播放并精确推进 1 帧，无法原生步进时按 1/30 秒精确跳转。
    func stepFrame(by count: Int) {
        guard !isLivePlayback, count != 0, let player, let item = player.currentItem else { return }
        if Self.shouldPause(status: player.timeControlStatus, rate: player.rate) {
            player.pause()
            isPlaying = false
        }
        if (count > 0 && item.canStepForward) || (count < 0 && item.canStepBackward) {
            item.step(byCount: count)
            let approx = max(0, currentTime + Double(count) / 30.0)
            currentTime = duration > 0 ? min(approx, duration) : approx
        } else {
            let target = max(0, currentTime + Double(count) / 30.0)
            let clamped = duration > 0 ? min(target, duration) : target
            scrubbing = false
            seekDriver.seek(seconds: clamped, precise: true)
            currentTime = clamped
        }
        let label = count > 0 ? "下一帧" : "上一帧"
        showNotice("\(label) · \(Self.formatFrameTime(currentTime))")
    }

    /// 数字键 `0`–`9` 按百分比跳转（`0` → 0%，`5` → 50%）。
    func seekToPercent(_ digit: Int) {
        guard (0...9).contains(digit), duration > 0 else { return }
        let fraction = Double(digit) / 10.0
        seek(toFraction: fraction)
        showNotice("跳转至 \(digit * 10)%（\(TwinFormat.sec2Time(Int(duration * fraction)))）")
    }

    static func formatFrameTime(_ seconds: Double) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let whole = Int(clamped)
        let cs = Int(((clamped - Double(whole)) * 100).rounded(.down)) % 100
        return "\(TwinFormat.sec2Time(whole)).\(String(format: "%02d", cs))"
    }

    /// 拖动进度条：关键帧跟手，不打断 SwiftUI 手势（不写 currentTime）。
    func scrub(toFraction fraction: Double) {
        guard !isLivePlayback, let target = fractionSeconds(fraction) else { return }
        scrubbing = true
        seekDriver.seek(seconds: target, precise: false)
    }

    /// 松手：精确落到目标帧。
    func finishScrub(toFraction fraction: Double) {
        guard !isLivePlayback, let target = fractionSeconds(fraction) else {
            scrubbing = false
            return
        }
        scrubbing = true
        if target != currentTime { currentTime = target }
        seekDriver.seek(seconds: target, precise: true)
    }

    func seek(toFraction fraction: Double) {
        guard !isLivePlayback, let target = fractionSeconds(fraction) else { return }
        scrubbing = false
        if target != currentTime { currentTime = target }
        seekDriver.seek(seconds: target, precise: true)
    }

    private func fractionSeconds(_ fraction: Double) -> Double? {
        guard fraction.isFinite, duration.isFinite, duration > 0 else { return nil }
        return min(max(fraction, 0), 1) * duration
    }

    /// 控制条显隐。全屏和窗口内各登记一次；只要还有一处可见就继续刷新时间。
    func bindChrome(of hider: PlayerChromeAutoHider) {
        let id = ObjectIdentifier(hider)
        hider.onChromeVisible = { [weak self] visible in
            self?.setChromeVisible(visible, source: id)
        }
        hider.onChromeRemoved = { [weak self] in
            self?.removeChromeSource(id)
        }
    }

    func setChromeVisible(_ visible: Bool, source: ObjectIdentifier) {
        if chromeVisibility[source] == visible { return }
        let wasPublishing = publishesPlaybackClock
        chromeVisibility[source] = visible
        if !wasPublishing, publishesPlaybackClock { refreshDisplayedTime() }
    }

    func removeChromeSource(_ source: ObjectIdentifier) {
        guard chromeVisibility[source] != nil else { return }
        let wasPublishing = publishesPlaybackClock
        chromeVisibility.removeValue(forKey: source)
        if !wasPublishing, publishesPlaybackClock { refreshDisplayedTime() }
    }

    var publishesPlaybackClock: Bool {
        chromeVisibility.isEmpty || chromeVisibility.values.contains(true)
    }

    private func refreshDisplayedTime() {
        guard !scrubbing, let seconds = player?.currentTime().seconds, seconds.isFinite, seconds != currentTime else { return }
        currentTime = seconds
    }

    private func performSeek(_ request: NativeSeekCoalescer.Request, token: Int) {
        guard let player else {
            seekDriver.cancel(token: token)
            if request.precise { scrubbing = false }
            return
        }
        let time = CMTime(seconds: max(0, request.seconds), preferredTimescale: 600)
        let tolerance: CMTime = request.precise ? .zero : .positiveInfinity
        player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let result = self.seekDriver.complete(token: token)
                if result == .idle, request.precise { self.scrubbing = false }
            }
        }
    }

    private func applyTimePitch(rate: Double) {
        player?.currentItem?.audioTimePitchAlgorithm = NativePlaybackTuning.timePitchAlgorithm(forRate: rate)
    }

    func setVolume(_ value: Double) {
        guard let player else { return }
        player.volume = Float(min(max(value, 0), 1))
        if player.volume > 0, player.isMuted { player.isMuted = false }
    }

    func adjustVolume(by delta: Double) {
        setVolume(min(1, max(0, volume + delta)))
    }

    func toggleMute() {
        guard let player else { return }
        player.isMuted.toggle()
    }

    private var effectiveRate: Double { isLivePlayback ? 1 : playbackRate }

    func setRate(_ value: Double) {
        guard !isLivePlayback, value.isFinite, value > 0 else { return }
        if playbackRate != value { playbackRate = value }
        UserDefaults.standard.set(value, forKey: PlayerPreferences.savedRateKey)
        guard let player else { return }
        applyTimePitch(rate: value)
        if player.defaultRate != Float(value) { player.defaultRate = Float(value) }
        if player.timeControlStatus == .playing, player.rate != Float(value) { player.rate = Float(value) }
    }

    func toggleSubtitles() {
        guard !subtitleTracks.isEmpty else { return }
        guard subtitlesEnabled, let selectedSubtitleTrackID,
            let index = subtitleTracks.firstIndex(where: { $0.id == selectedSubtitleTrackID })
        else {
            selectSubtitle(subtitleTracks.first)
            return
        }
        selectSubtitle(index + 1 < subtitleTracks.count ? subtitleTracks[index + 1] : nil)
    }

    var isAttached: Bool { player != nil }

    /// 长按加速中（按住 → 或长按画面）。
    private(set) var holdSpeeding = false

    /// 开始长按加速：临时用设置里的倍速播放（直播不加速），不改记住的倍速。
    func beginHoldSpeed() {
        guard let player, !holdSpeeding, !isLivePlayback, player.timeControlStatus == .playing else { return }
        holdSpeeding = true
        applyTimePitch(rate: PlayerPreferences.holdRate)
        player.rate = Float(PlayerPreferences.holdRate)
        NotificationCenter.default.post(name: .twinShowPlayerChrome, object: nil)
    }

    func endHoldSpeed() {
        guard holdSpeeding else { return }
        holdSpeeding = false
        guard let player, player.timeControlStatus != .paused || player.rate != 0 else { return }
        let rate = effectiveRate
        applyTimePitch(rate: rate)
        player.rate = Float(rate)
    }

    func cyclePlaybackRate() {
        let rates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
        let index = rates.firstIndex(of: playbackRate) ?? 2
        setRate(rates[(index + 1) % rates.count])
    }

    func setPictureInPicture(active: Bool, available: Bool) {
        if pictureInPictureActive != active { pictureInPictureActive = active }
        if pictureInPictureAvailable != available { pictureInPictureAvailable = available }
    }

    func setFullScreen(_ active: Bool) {
        if fullScreenActive != active { fullScreenActive = active }
    }

    func cycleAudioTrack() {
        guard !audioTracks.isEmpty else { return }
        guard let selectedAudioTrackID,
            let index = audioTracks.firstIndex(where: { $0.id == selectedAudioTrackID })
        else {
            selectAudio(audioTracks[0])
            return
        }
        selectAudio(audioTracks[(index + 1) % audioTracks.count])
    }

    func selectAudio(_ track: PlaybackMediaTrack) {
        guard let item = player?.currentItem, let audioGroup else { return }
        item.select(track.option, in: audioGroup)
        selectedAudioTrackID = track.id
        showNotice("音轨：\(track.title)")
    }

    func selectSubtitle(_ track: PlaybackMediaTrack?) {
        guard let item = player?.currentItem, let subtitleGroup else { return }
        item.select(track?.option, in: subtitleGroup)
        item.textStyleRules = FontSettings.avTextStyleRules()
        selectedSubtitleTrackID = track?.id
        subtitlesEnabled = track != nil
        if let track {
            showNotice("字幕：\(track.title)")
        } else {
            showNotice("字幕已关闭")
        }
    }

    /// 立即将当前字幕样式设置（字号/颜色/字体/背景透明度）同步到正在播放的 `AVPlayerItem`。
    func applySubtitleStyle() {
        player?.currentItem?.textStyleRules = FontSettings.avTextStyleRules()
    }

    /// 截图用的视频输出：HLS 不能用 AVAssetImageGenerator 取帧，只能从正在显示的画面里取。
    /// 输出只在截图时被读取，平时不产生额外解码。8 位 BGRA，HDR 画面由系统色调映射成 SDR。
    @ObservationIgnored private var snapshotOutput: AVPlayerItemVideoOutput?
    @ObservationIgnored private weak var snapshotItem: AVPlayerItem?
    /// 截图时叠加弹幕用：返回弹幕层（由播放器视图提供）。
    @ObservationIgnored var danmakuLayerProvider: (() -> CALayer?)?
    /// 截图文件名里的标题。
    @ObservationIgnored var snapshotTitle = ""
    /// 最近一次截图文件。
    private(set) var lastScreenshotURL: URL?
    /// 截图后在控制条上方短暂显示的缩略图，点击在访达中显示。
    private(set) var screenshotThumbnail: NSImage?
    @ObservationIgnored private var thumbnailTask: Task<Void, Never>?

    static let includeDanmakuKey = "screenshot.includeDanmaku"

    private func ensureSnapshotOutput(for item: AVPlayerItem) {
        guard snapshotItem !== item else { return }
        if let old = snapshotOutput, let oldItem = snapshotItem { oldItem.remove(old) }
        // 指定 BT.709 输出：HDR / 杜比视界画面由系统色调映射成 SDR，截图不会发白、过曝。
        let output = AVPlayerItemVideoOutput(outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        item.add(output)
        snapshotOutput = output
        snapshotItem = item
    }

    private func detachSnapshotOutput() {
        if let old = snapshotOutput, let oldItem = snapshotItem {
            oldItem.remove(old)
        }
        snapshotOutput = nil
        snapshotItem = nil
    }

    /// 是否已挂载按需截图/GIF 帧输出（正常播放期间始终为 false，确保 AVPlayer 零拷贝硬解直出）。
    var hasAttachedVideoOutput: Bool { snapshotOutput != nil }

    /// 截图：按需临时挂载 AVPlayerItemVideoOutput，抓取单帧后立刻卸载，确保正常播放零拷贝硬解低 CPU。
    func takeScreenshot() {
        guard let player, let item = player.currentItem else { return }
        ensureSnapshotOutput(for: item)
        guard let output = snapshotOutput else { return }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        // 刚挂上输出时可能还没有帧：等一帧再试一次，结束后立即卸载输出恢复硬件零拷贝直出。
        guard let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
            ?? output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: nil)
        else {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                if let b = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: nil) {
                    self.save(buffer: b)
                } else {
                    self.showNotice("截图失败：暂时取不到画面")
                }
                if !self.isRecordingGIF { self.detachSnapshotOutput() }
            }
            return
        }
        save(buffer: buffer)
        if !isRecordingGIF { detachSnapshotOutput() }
    }

    private func save(buffer: CVPixelBuffer) {
        let ci = CIImage(cvPixelBuffer: buffer)
        guard let frame = gifCIContext.createCGImage(ci, from: ci.extent) else {
            showNotice("截图失败")
            return
        }
        var image = frame
        if UserDefaults.standard.bool(forKey: Self.includeDanmakuKey), let layer = danmakuLayerProvider?(),
            let composed = Self.compose(frame: frame, overlay: layer)
        {
            image = composed
        }
        let rep = NSBitmapImageRep(cgImage: image)
        let jpeg = PlayerPreferences.screenshotIsJPEG
        guard let png = jpeg
            ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92])
            : rep.representation(using: .png, properties: [:])
        else { return }
        let copy = UserDefaults.standard.bool(forKey: PlayerPreferences.screenshotCopyKey)
        if copy {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([NSImage(cgImage: image, size: .zero)])
        }

        let folder = PlayerPreferences.screenshotFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Self.screenshotDateFormat.string(from: Date())
        let safeTitle = String(snapshotTitle.replacingOccurrences(of: "/", with: "／").prefix(40))
        let name = (safeTitle.isEmpty ? "截图" : safeTitle) + " " + stamp + (jpeg ? ".jpg" : ".png")
        let url = folder.appendingPathComponent(name)
        do {
            try png.write(to: url)
            lastScreenshotURL = url
            showThumbnail(image)
            showNotice((copy ? "截图已保存并复制" : "截图已保存") + "（\(image.width)×\(image.height)）")
        } catch {
            showNotice("已复制到剪贴板，保存失败：\(error.localizedDescription)")
        }
    }

    private static let screenshotDateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f
    }()

    /// 把弹幕层按画面大小缩放后叠到帧上。
    private static func compose(frame: CGImage, overlay: CALayer) -> CGImage? {
        let w = frame.width, h = frame.height
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return nil }
        ctx.draw(frame, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bounds = overlay.bounds
        guard bounds.width > 0, bounds.height > 0 else { return ctx.makeImage() }
        // 弹幕层铺满播放区域；按视频的显示比例对齐到画面区域。
        let scale = min(bounds.width / CGFloat(w), bounds.height / CGFloat(h))
        let shown = CGSize(width: CGFloat(w) * scale, height: CGFloat(h) * scale)
        let origin = CGPoint(x: (bounds.width - shown.width) / 2, y: (bounds.height - shown.height) / 2)
        ctx.saveGState()
        ctx.scaleBy(x: 1 / scale, y: 1 / scale)
        ctx.translateBy(x: -origin.x, y: -origin.y)
        if !overlay.isGeometryFlipped {
            overlay.presentation()?.render(in: ctx) ?? overlay.render(in: ctx)
        } else {
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
            overlay.presentation()?.render(in: ctx) ?? overlay.render(in: ctx)
        }
        ctx.restoreGState()
        return ctx.makeImage()
    }

    private func showThumbnail(_ image: CGImage) {
        let width: CGFloat = 168
        let size = NSSize(width: width, height: width * CGFloat(image.height) / CGFloat(max(1, image.width)))
        screenshotThumbnail = NSImage(cgImage: image, size: size)
        thumbnailTask?.cancel()
        thumbnailTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            screenshotThumbnail = nil
        }
    }

    func dismissThumbnail() {
        thumbnailTask?.cancel()
        screenshotThumbnail = nil
    }

    func revealLastScreenshot() {
        if let url = lastScreenshotURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    // MARK: - GIF 录制与导出

    private(set) var isRecordingGIF = false
    private(set) var isEncodingGIF = false
    private(set) var gifElapsed: Double = 0
    private(set) var gifTargetDuration: Double = 5
    private(set) var gifFrameCount = 0
    private(set) var lastGIFURL: URL?
    @ObservationIgnored private var gifTask: Task<Void, Never>?
    @ObservationIgnored private var gifFrames: [CGImage] = []
    @ObservationIgnored private var gifActivePreset = GIFPreset()
    @ObservationIgnored private lazy var gifCIContext = CIContext()

    /// 快捷键 `⌘⇧G`：空闲时按上次预设快速录制 GIF；录制中则立刻停止并导出。
    func toggleQuickGIF() {
        if isRecordingGIF {
            stopGIFRecordingAndExport()
        } else {
            startGIFRecording(preset: GIFPreset.saved)
        }
    }

    /// 开始实时采集播放器画面并录制 GIF；可选直接录制当前 A-B 循环区间。
    func startGIFRecording(preset: GIFPreset, abRange: ClosedRange<Double>? = nil) {
        guard !isRecordingGIF, !isEncodingGIF else { return }
        guard let player, let item = player.currentItem else {
            showNotice("当前没有可录制的视频画面")
            return
        }
        ensureSnapshotOutput(for: item)
        guard let output = snapshotOutput else {
            showNotice("暂时无法采集画面")
            return
        }
        preset.save()
        let targetDuration: Double
        if let range = abRange {
            let span = max(1.0, range.upperBound - range.lowerBound)
            targetDuration = min(span, GIFPreset.maxDurationLimit)
            player.seek(
                to: CMTime(seconds: range.lowerBound, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero)
            if player.rate == 0 { player.play() }
        } else {
            targetDuration = min(max(1.0, preset.duration), GIFPreset.maxDurationLimit)
            if player.rate == 0 { player.play() }
        }

        gifActivePreset = preset
        gifFrames = []
        gifElapsed = 0
        gifFrameCount = 0
        gifTargetDuration = targetDuration
        isRecordingGIF = true
        showNotice("开始录制 GIF（最多 \(Int(targetDuration.rounded())) 秒）")

        let fps = max(5, min(20, preset.fps))
        let intervalNs = UInt64((1_000_000_000.0 / Double(fps)).rounded())
        let maxFrames = Int((targetDuration * Double(fps)).rounded(.up))
        let startWall = CACurrentMediaTime()

        gifTask?.cancel()
        gifTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.isRecordingGIF {
                let elapsed = CACurrentMediaTime() - startWall
                self.gifElapsed = min(elapsed, targetDuration)
                if let frame = self.captureCurrentFrame(output: output, preset: preset) {
                    self.gifFrames.append(frame)
                    self.gifFrameCount = self.gifFrames.count
                }
                if elapsed >= targetDuration || self.gifFrames.count >= maxFrames {
                    break
                }
                try? await Task.sleep(nanoseconds: intervalNs)
            }
            guard !Task.isCancelled, self.isRecordingGIF else { return }
            self.stopGIFRecordingAndExport()
        }
    }

    /// 停止录制并在后台编码导出 GIF。
    func stopGIFRecordingAndExport() {
        guard isRecordingGIF else { return }
        isRecordingGIF = false
        gifTask?.cancel()
        gifTask = nil
        detachSnapshotOutput()
        let frames = gifFrames
        gifFrames = []
        guard !frames.isEmpty else {
            showNotice("GIF 录制失败：未采集到画面帧")
            return
        }

        let preset = gifActivePreset
        let frameDelay = 1.0 / Double(max(5, preset.fps))
        let folder = PlayerPreferences.screenshotFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Self.screenshotDateFormat.string(from: Date())
        let safeTitle = String(snapshotTitle.replacingOccurrences(of: "/", with: "／").prefix(40))
        let name = (safeTitle.isEmpty ? "动图" : safeTitle) + " " + stamp + ".gif"
        let outputURL = folder.appendingPathComponent(name)
        let previewFrame = frames.first

        isEncodingGIF = true
        showNotice("正在生成 GIF（\(frames.count) 帧）…")

        Task.detached(priority: .userInitiated) {
            do {
                let result = try GIFEncoder.encode(
                    frames: frames,
                    frameDelay: frameDelay,
                    maxWidth: preset.maxWidth,
                    to: outputURL)
                await MainActor.run {
                    self.isEncodingGIF = false
                    self.lastGIFURL = result.url
                    self.lastScreenshotURL = result.url
                    if let previewFrame { self.showThumbnail(previewFrame) }
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.writeObjects([result.url as NSURL])
                    let sizeText = GIFEncoder.formatFileSize(result.fileSize)
                    self.showNotice("GIF 已保存并复制（\(result.width)×\(result.height) · \(result.frameCount) 帧 · \(sizeText)）")
                }
            } catch {
                await MainActor.run {
                    self.isEncodingGIF = false
                    self.showNotice("GIF 导出失败：\(error.localizedDescription)")
                }
            }
        }
    }

    /// 取消当前 GIF 录制并丢弃已采集帧。
    func cancelGIFRecording() {
        gifTask?.cancel()
        gifTask = nil
        isRecordingGIF = false
        detachSnapshotOutput()
        gifFrames = []
        gifElapsed = 0
        gifFrameCount = 0
        showNotice("已取消 GIF 录制")
    }

    func revealLastGIF() {
        if let url = lastGIFURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    private func captureCurrentFrame(output: AVPlayerItemVideoOutput, preset: GIFPreset) -> CGImage? {
        guard let player else { return nil }
        let hostTime = output.itemTime(forHostTime: CACurrentMediaTime())
        guard let buffer = output.copyPixelBuffer(forItemTime: hostTime, itemTimeForDisplay: nil)
            ?? output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: nil)
        else { return nil }
        let ci = CIImage(cvPixelBuffer: buffer)
        guard let raw = gifCIContext.createCGImage(ci, from: ci.extent) else { return nil }
        var image = raw
        if preset.includeDanmaku, let layer = danmakuLayerProvider?(),
            let composed = Self.compose(frame: raw, overlay: layer)
        {
            image = composed
        }
        return GIFEncoder.scale(image, maxWidth: preset.maxWidth)
    }

    private func synchronize(at time: CMTime) {
        // @Observable 每次赋值都会通知读者（即使值没变），所以只在真的变了时才写。
        // 控制条藏着或正在拖动时不写 currentTime：拖动中写它会重画进度条、打断手势。
        guard let player, let item = player.currentItem else { return }
        let nextID = ObjectIdentifier(item)
        let changed = itemID != nextID
        if changed {
            itemID = nextID
            abLoop.clear()
            seekDriver.reset()
            scrubbing = false
            duration = 0
            networkBitrate = 0
            audioGroup = nil
            subtitleGroup = nil
            audioTracks = []
            subtitleTracks = []
        }
        let seconds = time.seconds.isFinite ? time.seconds : 0
        if !scrubbing, publishesPlaybackClock,
            abs(seconds - currentTime) >= 0.01 || (seconds == 0 && currentTime != 0)
        {
            currentTime = seconds
        }
        let itemDuration = item.duration.seconds
        if itemDuration.isFinite, itemDuration > 0, itemDuration != duration { duration = itemDuration }
        if isLivePlayback {
            if player.defaultRate != 1 { player.defaultRate = 1 }
            if !holdSpeeding, player.rate > 0, player.rate != 1 {
                applyTimePitch(rate: 1)
                player.rate = 1
            }
        }
        if !scrubbing, let target = abLoop.loopTarget(for: seconds) {
            player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            if publishesPlaybackClock, target != currentTime { currentTime = target }
        }
        if publishesPlaybackClock {
            bitrateSampleTick &+= 1
            if bitrateSampleTick % 8 == 1, let event = item.accessLog()?.events.last {
                // 每 2 秒采样一次网速，避免 4Hz 频繁拷贝 AVPlayerItemAccessLog 数组增加 CPU 分配。
                let bitrate = (event.observedBitrate / 800_000).rounded() * 800_000
                if bitrate.isFinite, bitrate > 0, bitrate != networkBitrate { networkBitrate = bitrate }
            }
        }
        guard changed else { return }
        let pitchRate = holdSpeeding ? PlayerPreferences.holdRate : effectiveRate
        applyTimePitch(rate: pitchRate)
        // 不再在起播时常驻挂载 32BGRA VideoOutput，保持 Apple Silicon 零拷贝硬件直出（截图/GIF 时按需挂载并立刻卸载）。
        if !isRecordingGIF { detachSnapshotOutput() }
        if subtitlesEnabled { subtitlesEnabled = false }
        if selectedSubtitleTrackID != nil { selectedSubtitleTrackID = nil }
        if selectedAudioTrackID != nil { selectedAudioTrackID = nil }
        loadMediaOptions(for: item)
    }

    private func loadMediaOptions(for item: AVPlayerItem) {
        mediaOptionsTask?.cancel()
        mediaOptionsTask = Task { [weak self] in
            async let audibleResult = try? item.asset.loadMediaSelectionGroup(for: .audible)
            async let legibleResult = try? item.asset.loadMediaSelectionGroup(for: .legible)
            let audible = await audibleResult
            let legible = await legibleResult
            guard let self, !Task.isCancelled, item === self.player?.currentItem else { return }
            self.audioGroup = audible
            self.subtitleGroup = legible
            let nextAudio = self.makeTracks(audible?.options ?? [])
            let nextSubtitles = self.makeTracks(legible?.options ?? [])
            if !self.audioTracks.isEmpty || !nextAudio.isEmpty { self.audioTracks = nextAudio }
            if !self.subtitleTracks.isEmpty || !nextSubtitles.isEmpty { self.subtitleTracks = nextSubtitles }
            let nextHasSubtitles = !nextSubtitles.isEmpty
            if self.hasSubtitles != nextHasSubtitles { self.hasSubtitles = nextHasSubtitles }
            if nextHasSubtitles { item.textStyleRules = FontSettings.avTextStyleRules() }
            if let audible {
                let audioID = self.trackID(for: item.currentMediaSelection.selectedMediaOption(in: audible))
                if self.selectedAudioTrackID != audioID { self.selectedAudioTrackID = audioID }
            }
            if let legible {
                let subID = self.trackID(for: item.currentMediaSelection.selectedMediaOption(in: legible))
                if self.selectedSubtitleTrackID != subID { self.selectedSubtitleTrackID = subID }
                let enabled = subID != nil
                if self.subtitlesEnabled != enabled { self.subtitlesEnabled = enabled }
            }
        }
    }

    private func makeTracks(_ options: [AVMediaSelectionOption]) -> [PlaybackMediaTrack] {
        options.map { option in
            PlaybackMediaTrack(
                id: trackID(for: option) ?? "\(option.displayName)-\(ObjectIdentifier(option))",
                title: option.displayName,
                option: option)
        }
    }

    private func trackID(for option: AVMediaSelectionOption?) -> String? {
        guard let option else { return nil }
        return "\(option.displayName)|\(option.extendedLanguageTag ?? "")"
    }

    func toggleABLoopMark() {
        let message = abLoop.mark(at: currentTime)
        showNotice(message)
    }

    func showNotice(_ text: String) {
        noticeTask?.cancel()
        notice = text
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            notice = nil
        }
    }
}


extension Notification.Name {
    /// 请播放器把控件显示出来（例如开始长按加速时）。
    static let twinShowPlayerChrome = Notification.Name("TwinShowPlayerChrome")
}
