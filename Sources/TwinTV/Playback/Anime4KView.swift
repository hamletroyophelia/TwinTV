@preconcurrency import AVFoundation
import AppKit
import CoreVideo
import Metal
import QuartzCore

/// 内容是否为动画（番剧、动画区）。“仅动画内容”时据此决定是否启用 Anime4K；由播放页设置。
@MainActor
enum PlayerContentInfo {
    static let changed = Notification.Name("TwinPlayerContentChanged")
    static var isAnime = false {
        didSet { if isAnime != oldValue { NotificationCenter.default.post(name: changed, object: nil) } }
    }

    /// B 站分区名是否属于动画类。
    static func isAnimeCategory(_ tname: String) -> Bool {
        ["动画", "番剧", "国创", "MAD", "MMD", "手书", "动漫", "特摄"].contains { tname.contains($0) }
    }
}

/// Anime4K 画面层：从播放器取 BGRA 帧 → Anime4K 着色器链 → 等比画到 Metal 图层。
/// 盖在 AVPlayerView 画面之上、弹幕之下；只在启用、且画面不是 HDR 时工作。
@MainActor
final class Anime4KView: NSView {
    private var prefsWatch: PreferenceWatch<[String]>?
    private weak var player: AVPlayer?
    /// 播放器换了视频（currentItem 变化）时重新挂上视频输出。
    private var itemObservation: NSKeyValueObservation?
    private var playStateObservation: NSKeyValueObservation?
    private var output: AVPlayerItemVideoOutput?
    private weak var outputItem: AVPlayerItem?
    private var link: CADisplayLink?
    private let metalLayer = CAMetalLayer()
    private var device: MTLDevice?
    private var queue: MTLCommandQueue?
    private var present: MTLRenderPipelineState?
    private var textureCache: CVMetalTextureCache?
    private var pipeline: Anime4KPipeline?
    private var pipelineKey = ""
    private var lastBuffer: CVPixelBuffer?
    private var busy = false
    private var outputRevision = 0
    private var loggedWidth = 0

    /// 实际是否在工作（供 AI 超分 / 插帧让位）。
    private(set) var running = false
    var onRunningChange: ((Bool) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = false
        metalLayer.backgroundColor = NSColor.clear.cgColor
        layer = metalLayer
        isHidden = true
        for name in [PlayerHDRState.changed, PlayerContentInfo.changed] {
            NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: name, object: nil)
        }
        // 偏好里只关心 Anime4K 的模式、质量与“只对动画生效”（见 PreferenceWatch）。
        prefsWatch = PreferenceWatch {
            let d = UserDefaults.standard
            return [d.string(forKey: Anime4K.modeKey) ?? "", d.string(forKey: Anime4K.qualityKey) ?? "",
                    String(d.bool(forKey: Anime4K.animeOnlyKey))]
        } onChange: { [weak self] _ in self?.reconfigure() }
        // 渲染调度：窗口可见性、低电量、发热变化时重新决定这条线路跑不跑、跑多快（见 RenderPolicy）。
        RenderGovernor.install()
        for name in [RenderGovernor.changed, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(renderConditionsChanged), name: name, object: nil)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func updateDisplayLinkPause() {
        guard let link else { return }
        let base = RenderGovernor.decision(.anime4k, for: self)
        let playing = player?.timeControlStatus == .playing
        let shouldRun = base.run && (playing || lastBuffer == nil)
        RenderGovernor.apply(RenderDecision(run: shouldRun, maxFPS: base.maxFPS), to: link)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 进了窗口（可能是被挡住的窗口）：先按当前的电量 / 发热重新配置，再按可见性决定。
        reconfigure()
        updateDisplayLinkPause()
    }

    @objc private func renderConditionsChanged() {
        Task { @MainActor in
            self.reconfigure()
            self.updateDisplayLinkPause()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func attach(player: AVPlayer) {
        self.player = player
        itemObservation = player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.reconfigure() }
        }
        playStateObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateDisplayLinkPause() }
        }
        reconfigure()
    }

    func detach() {
        itemObservation = nil
        playStateObservation = nil
        stop()
        player = nil
    }

    @objc private func settingsChanged() {
        Task { @MainActor in self.reconfigure() }
    }

    private var wanted: Bool {
        let mode = Anime4K.mode
        // 低电量或发热严重时让位（见 RenderPolicy），条件恢复后自动回来。
        guard mode != .off, !PlayerHDRState.shared.active, RenderGovernor.allowsEnhancement else { return false }
        if UserDefaults.standard.bool(forKey: Anime4K.animeOnlyKey) && !PlayerContentInfo.isAnime { return false }
        return true
    }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
    }

    private func reconfigure() {
        guard wanted, let player, let item = player.currentItem else {
            stop()
            return
        }
        if device == nil { setUpMetal() }
        guard let device else { return }
        let key = "\(Anime4K.mode.rawValue)|\(UserDefaults.standard.string(forKey: Anime4K.qualityKey) ?? "m")"
        if key != pipelineKey {
            pipeline = Anime4KPipeline(
                device: device, mode: Anime4K.mode,
                highQuality: UserDefaults.standard.string(forKey: Anime4K.qualityKey) != "s")
            pipelineKey = key
        }
        guard pipeline != nil else {
            NSLog("[Anime4K] 着色器加载或编译失败，已停用")
            stop()
            return
        }
        if item === outputItem, link != nil { return }
        stopOutput()
        let output = AVPlayerItemVideoOutput(outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        item.add(output)
        self.output = output
        outputItem = item
        let link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        updateDisplayLinkPause()
        // A hidden view can suspend its own display link. The backing layer
        // remains transparent until the first processed frame is presented.
        isHidden = false
        setRunning(true)
        needsLayout = true
    }

    private func setUpMetal() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
            let library = try? device.makeLibrary(source: Self.presentSource, options: nil),
            let vertex = library.makeFunction(name: "a4k_vertex"), let fragment = library.makeFunction(name: "a4k_fragment")
        else { return }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = fragment
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let state = try? device.makeRenderPipelineState(descriptor: desc),
              CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache) == kCVReturnSuccess,
              textureCache != nil else { return }
        present = state
        self.device = device
        self.queue = queue
        metalLayer.device = device
    }

    private func stopOutput() {
        outputRevision &+= 1
        link?.invalidate()
        link = nil
        if let output, let outputItem { outputItem.remove(output) }
        output = nil
        outputItem = nil
        lastBuffer = nil
        pipeline?.releaseTextures()
        if let textureCache { CVMetalTextureCacheFlush(textureCache, 0) }
    }

    private func stop() {
        stopOutput()
        isHidden = true
        setRunning(false)
    }

    private func setRunning(_ value: Bool) {
        guard running != value else { return }
        running = value
        onRunningChange?(value)
    }

    @objc private func tick() {
        guard let output, !busy else { return }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        var buffer: CVPixelBuffer?
        if output.hasNewPixelBuffer(forItemTime: time) {
            buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
        } else if lastBuffer == nil, let current = player?.currentTime() {
            buffer = output.copyPixelBuffer(forItemTime: current, itemTimeForDisplay: nil)
        }
        guard let buffer else { return }
        lastBuffer = buffer
        render(buffer)
        if player?.timeControlStatus != .playing { updateDisplayLinkPause() }
    }

    private func render(_ buffer: CVPixelBuffer) {
        guard let textureCache, let queue, let present, let pipeline, bounds.width > 0,
            let commands = queue.makeCommandBuffer()
        else { return }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        var cvTexture: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, buffer, nil, .bgra8Unorm, w, h, 0, &cvTexture)
        guard let cvTexture, let input = CVMetalTextureGetTexture(cvTexture) else { return }

        let viewPixels = Int(metalLayer.drawableSize.width)
        guard let result = pipeline.encode(input: input, viewPixelWidth: viewPixels, commands: commands) else {
            // Exhausted GPU memory must not interrupt playback or leave a frozen frame.
            stop()
            return
        }
        if result.width != loggedWidth {
            loggedWidth = result.width
            NSLog("[Anime4K] %dx%d → %dx%d（显示宽 %d px）", w, h, result.width, result.height, viewPixels)
        }

        guard let drawable = metalLayer.nextDrawable() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let dw = Double(drawable.texture.width), dh = Double(drawable.texture.height)
        let scale = min(dw / Double(w), dh / Double(h))
        let vw = Double(w) * scale, vh = Double(h) * scale
        encoder.setViewport(MTLViewport(originX: (dw - vw) / 2, originY: (dh - vh) / 2, width: vw, height: vh, znear: 0, zfar: 1))
        encoder.setRenderPipelineState(present)
        encoder.setFragmentTexture(result, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commands.present(drawable)
        busy = true
        let pinned = CVMetalTexturePin(texture: cvTexture)
        let revision = outputRevision
        commands.addCompletedHandler { [weak self] completed in
            _ = pinned
            let succeeded = completed.status == .completed
            Task { @MainActor in
                guard let self else { return }
                self.busy = false
                guard self.outputRevision == revision, self.running else { return }
                if !succeeded { self.stop() }
            }
        }
        commands.commit()
    }

    /// 把结果等比画到图层；放大后的画面再用高质量的双线性采样缩放到显示尺寸。
    static let presentSource = """
        #include <metal_stdlib>
        using namespace metal;
        struct VOut { float4 pos [[position]]; float2 uv; };
        vertex VOut a4k_vertex(uint vid [[vertex_id]]) {
            float2 p = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? -1.0 : 1.0);
            VOut o; o.pos = float4(p, 0, 1); o.uv = float2((p.x + 1) * 0.5, (1 - p.y) * 0.5);
            return o;
        }
        fragment float4 a4k_fragment(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
            constexpr sampler s(filter::linear, address::clamp_to_edge);
            return float4(saturate(tex.sample(s, in.uv).rgb), 1.0);
        }
        """
}
