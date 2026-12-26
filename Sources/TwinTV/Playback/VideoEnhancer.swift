@preconcurrency import AVFoundation
import AppKit
import CoreMedia
import QuartzCore
@preconcurrency import VideoToolbox

/// 画质增强设置。
enum EnhanceSettings {
    /// AI 超分：低分辨率片源（≤ 1080p 且小于显示尺寸）放大 2 倍。
    static let superResolutionKey = "enhance.superResolution"
    /// AI 插帧：30fps 及以下的片源插成两倍帧率。
    static let interpolationKey = "enhance.interpolation"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [superResolutionKey: false, interpolationKey: false])
    }

    /// 本机是否支持（macOS 26 起的系统 ML 视频处理）。
    static var superResolutionSupported: Bool {
        if #available(macOS 26, *) { return VTLowLatencySuperResolutionScalerConfiguration.isSupported }
        return false
    }

    static var interpolationSupported: Bool {
        if #available(macOS 26, *) { return VTLowLatencyFrameInterpolationConfiguration.isSupported }
        return false
    }
}

/// 把 CVPixelBuffer 等非 Sendable 的 Core Video 对象在线程间传递；它们本身是线程安全的引用计数对象。
private struct Unchecked<T>: @unchecked Sendable { let value: T }

/// AI 画质增强层：放在播放器画面之上、弹幕之下。
///
/// 数据流：AVPlayerItemVideoOutput（解码后的帧）→ `EnhancementEngine`（系统 ML 插帧 / 超分，在后台 actor 上）
/// → AVSampleBufferDisplayLayer。显示层的时钟直接用当前 item 的 timebase，所以暂停、拖动、倍速都与声音同步，
/// 不需要自己算时间。增强关闭或本机不支持时这一层隐藏，画面由 AVPlayer 自己显示，没有任何额外开销。
@MainActor
final class EnhancedVideoView: NSView {
    private var prefsWatch: PreferenceWatch<[Bool]>?
    private let displayLayer = AVSampleBufferDisplayLayer()
    private weak var player: AVPlayer?
    private var output: AVPlayerItemVideoOutput?
    private weak var outputItem: AVPlayerItem?
    private var link: CADisplayLink?
    private var itemObservation: NSKeyValueObservation?
    private var engine: AnyObject?
    private var lastTime = CMTime.invalid
    private var busy = false
    /// 状态行：只在变化时通知界面。
    private var statusLatch = StatusLatch()

    private func setStatus(_ status: String) {
        if let changed = statusLatch.update(status) { onStatusChange?(changed) }
    }
    private(set) var active = false

    /// 增强状态说明（例如“AI 超分 2× · AI 插帧”），由播放器顶栏显示。
    var onStatusChange: ((String) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(displayLayer)
        isHidden = true
        // 只关心超分 / 插帧两个开关（见 PreferenceWatch）。
        prefsWatch = PreferenceWatch {
            [UserDefaults.standard.bool(forKey: EnhanceSettings.superResolutionKey),
             UserDefaults.standard.bool(forKey: EnhanceSettings.interpolationKey)]
        } onChange: { [weak self] _ in self?.reconfigure() }
        // 渲染调度：窗口可见性、低电量、发热变化时重新决定这条线路跑不跑、跑多快（见 RenderPolicy）。
        RenderGovernor.install()
        for name in [RenderGovernor.changed, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(renderConditionsChanged), name: name, object: nil)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 进了窗口（可能是被挡住的窗口）：先按当前的电量 / 发热重新配置（期间条件可能变过），再按可见性决定。
        reconfigure()
        updateDisplayLinkPause()
    }

    @objc private func renderConditionsChanged() {
        Task { @MainActor in
            // 低电量 / 发热变化可能让增强该停或该恢复；窗口可见性只暂停这条线路，不拆管线。
            self.reconfigure()
            self.updateDisplayLinkPause()
        }
    }

    private var playStateObservation: NSKeyValueObservation?

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func updateDisplayLinkPause() {
        guard let link else { return }
        let base = RenderGovernor.decision(.enhance, for: self)
        let shouldRun = base.run && player?.timeControlStatus == .playing
        RenderGovernor.apply(RenderDecision(run: shouldRun, maxFPS: base.maxFPS), to: link)
    }

    /// 设置里开着增强，但被低电量 / 发热暂停了。
    private var suspendedByGovernor: Bool {
        guard !RenderGovernor.allowsEnhancement, !hdrSuspended, !anime4kActive else { return false }
        let d = UserDefaults.standard
        return (d.bool(forKey: EnhanceSettings.superResolutionKey) && EnhanceSettings.superResolutionSupported)
            || (d.bool(forKey: EnhanceSettings.interpolationKey) && EnhanceSettings.interpolationSupported)
    }

    /// 正在运行的引擎是按哪种配置建的。
    private var runningConfig: EnhancerConfig?

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()
    }

    func attach(player: AVPlayer) {
        self.player = player
        itemObservation = player.observe(\.currentItem, options: [.initial, .new]) { [weak self] player, _ in
            Task { @MainActor in self?.reconfigure() }
        }
        playStateObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateDisplayLinkPause() }
        }
    }

    func detach() {
        stop()
        itemObservation = nil
        playStateObservation = nil
        player = nil
    }

    /// 正在播 HDR 时暂停增强：系统超分 / 插帧只处理 8 位 SDR 帧，套在 HDR 画面上会丢掉高光与广色域。
    var hdrSuspended = false {
        didSet { if hdrSuspended != oldValue { reconfigure() } }
    }

    /// Anime4K 在工作时，AI 超分 / 插帧让位（两者都要接管画面）。
    var anime4kActive = false {
        didSet { if anime4kActive != oldValue { reconfigure() } }
    }

    private var wantsSR: Bool {
        !hdrSuspended && !anime4kActive && RenderGovernor.allowsEnhancement
            && UserDefaults.standard.bool(forKey: EnhanceSettings.superResolutionKey)
            && EnhanceSettings.superResolutionSupported
    }

    private var wantsInterpolation: Bool {
        !hdrSuspended && !anime4kActive && RenderGovernor.allowsEnhancement
            && UserDefaults.standard.bool(forKey: EnhanceSettings.interpolationKey)
            && EnhanceSettings.interpolationSupported
    }

    /// 按当前设置与 item 重新搭建管线。
    private func reconfigure() {
        guard #available(macOS 26, *), let player, let item = player.currentItem, wantsSR || wantsInterpolation else {
            // 被低电量 / 发热自动暂停时，状态行说明原因（否则清空）。先停再设状态，只通知一次。
            stop(status: suspendedByGovernor ? (RenderGovernor.enhancementPauseReason ?? "") : "")
            return
        }
        // 同一个视频、开着的项目也没变：不动。运行中单独切换超分或插帧（配置变了）要重建，
        // 之前只看是不是同一个视频，切换后要等下一个视频才生效。
        let wanted = EnhancerConfig(superResolution: wantsSR, interpolation: wantsInterpolation)
        if active, !EnhancerConfig.needsRebuild(running: runningConfig, wanted: wanted, sameItem: item === outputItem) { return }
        stop()
        let output = Self.makeOutput()
        item.add(output)
        self.output = output
        outputItem = item
        displayLayer.sampleBufferRenderer.flush()
        displayLayer.controlTimebase = item.timebase
        engine = EnhancementEngine(superResolution: wanted.superResolution, interpolation: wanted.interpolation)
        runningConfig = wanted
        let link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        updateDisplayLinkPause()
        active = true
        isHidden = false
        setStatus("")
    }

    /// 系统 ML 处理要求 IOSurface 支持的 4:2:0 双平面缓冲。
    nonisolated private static func makeOutput() -> AVPlayerItemVideoOutput {
        AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
        ])
    }

    private func stop(status: String = "") {
        if #available(macOS 26, *), let engine = engine as? EnhancementEngine { Task { await engine.shutdown() } }
        link?.invalidate()
        link = nil
        if let output, let outputItem { outputItem.remove(output) }
        output = nil
        outputItem = nil
        engine = nil
        runningConfig = nil
        busy = false
        lastTime = .invalid
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        active = false
        isHidden = true
        setStatus(status)
    }

    /// 每帧：取出新解码的帧交给引擎；引擎忙时跳过（低延迟优先，不排队积压）。
    @objc private func tick() {
        guard #available(macOS 26, *), let output, let engine = engine as? EnhancementEngine, !busy else { return }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: time),
            let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
        else { return }
        // 往回跳或跳跃超过 1 秒视为 seek：清掉已排队的帧与插帧参考帧。
        if lastTime.isValid, (time < lastTime || (time - lastTime).seconds > 1) {
            displayLayer.sampleBufferRenderer.flush()
            Task { await engine.reset() }
        }
        lastTime = time
        busy = true
        let box = Unchecked(value: buffer)
        let viewPixels = Int(bounds.width * (window?.backingScaleFactor ?? 2))
        Task { [weak self] in
            let frames = await engine.process(box.value, time: time, viewPixelWidth: viewPixels)
            guard let self else { return }
            for frame in frames { self.enqueue(frame.value.0, at: frame.value.1) }
            // 状态只显示实际生效的处理（例如 1080p 片源系统不提供超分倍率，就不显示“AI 超分”）。
            let status = await engine.statusText
            self.setStatus(status)
            self.busy = false
        }
    }

    private func enqueue(_ buffer: CVPixelBuffer, at time: CMTime) {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: buffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        if displayLayer.sampleBufferRenderer.status == .failed { displayLayer.sampleBufferRenderer.flush() }
        displayLayer.sampleBufferRenderer.enqueue(sample)
    }
}

/// 系统 ML 视频处理（插帧 + 超分），在自己的 actor 上运行，不占主线程。
@available(macOS 26, *)
private actor EnhancementEngine {
    let useSR: Bool
    let useInterpolation: Bool

    private var srProcessor: VTFrameProcessor?
    private var srConfig: VTLowLatencySuperResolutionScalerConfiguration?
    private var srPool: CVPixelBufferPool?
    private var fiProcessor: VTFrameProcessor?
    private var fiConfig: VTLowLatencyFrameInterpolationConfiguration?
    private var fiPool: CVPixelBufferPool?
    private var configuredSize = (0, 0)
    private var previous: (CVPixelBuffer, CMTime)?

    init(superResolution: Bool, interpolation: Bool) {
        useSR = superResolution
        useInterpolation = interpolation
    }

    func reset() { previous = nil }

    /// 实际生效的处理，例如“AI 超分 2× · AI 插帧”。
    var statusText: String {
        var parts: [String] = []
        if srProcessor != nil, let f = srConfig?.scaleFactor {
            parts.append("AI 超分 \(f == f.rounded() ? String(Int(f)) : String(f))×")
        }
        if fiProcessor != nil { parts.append("AI 插帧") }
        return parts.joined(separator: " · ")
    }

    /// 返回要显示的帧（插帧时为“中间帧 + 当前帧”），时间是 item 时间。
    func process(_ buffer: CVPixelBuffer, time: CMTime, viewPixelWidth: Int) async -> [Unchecked<(CVPixelBuffer, CMTime)>] {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        if configuredSize != (w, h) { configure(width: w, height: h, viewPixelWidth: viewPixelWidth) }

        var frames: [(CVPixelBuffer, CMTime)] = []
        if useInterpolation, let fi = fiProcessor, let pool = fiPool, let (prevBuffer, prevTime) = previous,
            time > prevTime, (time - prevTime).seconds < 0.1,
            let mid = makeBuffer(pool),
            let src = VTFrameProcessorFrame(buffer: buffer, presentationTimeStamp: time),
            let prev = VTFrameProcessorFrame(buffer: prevBuffer, presentationTimeStamp: prevTime)
        {
            let midTime = CMTimeAdd(prevTime, CMTimeMultiplyByFloat64(time - prevTime, multiplier: 0.5))
            if let dst = VTFrameProcessorFrame(buffer: mid, presentationTimeStamp: midTime),
                let params = VTLowLatencyFrameInterpolationParameters(
                    sourceFrame: src, previousFrame: prev, interpolationPhase: [0.5], destinationFrames: [dst]),
                (try? await fi.process(parameters: params)) != nil
            {
                frames.append((mid, midTime))
            }
        }
        previous = (buffer, time)
        frames.append((buffer, time))

        if useSR, let sr = srProcessor, let pool = srPool {
            var out: [(CVPixelBuffer, CMTime)] = []
            for (b, t) in frames {
                guard let dstBuffer = makeBuffer(pool),
                    let src = VTFrameProcessorFrame(buffer: b, presentationTimeStamp: t),
                    let dst = VTFrameProcessorFrame(buffer: dstBuffer, presentationTimeStamp: t)
                else {
                    out.append((b, t))
                    continue
                }
                let params = VTLowLatencySuperResolutionScalerParameters(sourceFrame: src, destinationFrame: dst)
                if (try? await sr.process(parameters: params)) != nil { out.append((dstBuffer, t)) } else { out.append((b, t)) }
            }
            frames = out
        }
        return frames.map { Unchecked(value: $0) }
    }

    private func configure(width: Int, height: Int, viewPixelWidth: Int) {
        srProcessor?.endSession()
        fiProcessor?.endSession()
        srProcessor = nil
        fiProcessor = nil
        srConfig = nil
        fiConfig = nil
        previous = nil
        configuredSize = (width, height)

        // 超分只在片源比显示区域小、且在系统支持的输入尺寸内时启用（放大 1080p 以上没有意义还耗电）。
        if useSR, width * 3 / 2 <= viewPixelWidth, height <= 1080 {
            let factors = VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(
                frameWidth: width, frameHeight: height)
            if let factor = factors.contains(2) ? 2 : factors.first {
                let config = VTLowLatencySuperResolutionScalerConfiguration(
                    frameWidth: width, frameHeight: height, scaleFactor: factor)
                let processor = VTFrameProcessor()
                if (try? processor.startSession(configuration: config)) != nil {
                    srProcessor = processor
                    srConfig = config
                    srPool = makePool(config.destinationPixelBufferAttributes)
                }
            }
        }
        // 插帧：每两帧之间插一帧。
        if useInterpolation,
            let config = VTLowLatencyFrameInterpolationConfiguration(
                frameWidth: width, frameHeight: height, numberOfInterpolatedFrames: 1)
        {
            let processor = VTFrameProcessor()
            if (try? processor.startSession(configuration: config)) != nil {
                fiProcessor = processor
                fiConfig = config
                fiPool = makePool(config.destinationPixelBufferAttributes)
            }
        }
    }

    private func makePool(_ attributes: [String: Any]) -> CVPixelBufferPool? {
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey: 4] as CFDictionary, attributes as CFDictionary, &pool)
        return pool
    }

    private func makeBuffer(_ pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }

    /// 结束系统处理会话；由显示层在停止增强时调用。
    func shutdown() {
        srProcessor?.endSession()
        fiProcessor?.endSession()
        srProcessor = nil
        fiProcessor = nil
        previous = nil
    }
}
