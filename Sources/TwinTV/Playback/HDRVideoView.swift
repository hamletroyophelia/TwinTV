@preconcurrency import AVFoundation
import AppKit
import CoreVideo
@preconcurrency import Metal
import QuartzCore
import Synchronization

/// 自己渲染 HDR / 杜比视界画面（做法参考 IINA / mpv：EDR 图层 + 按屏幕能力做色调映射）。
///
/// 1. AVFoundation 解码（含杜比视界 RPU 重塑），用 AVPlayerItemVideoOutput 输出 64 位半浮点、BT.2020 / PQ 的 RGB 帧；
/// 2. 逐帧亮度元数据：杜比视界档读码流里的 RPU（L1 镜头最暗 / 平均 / 最亮 + L2 修饰，见 DolbyVision.swift）；
///    其他 HDR 片源用 GPU 逐帧测光（类似 mpv 的 hdr-compute-peak），平滑后使用；
/// 3. Metal 着色器：PQ → 亮度 → 在 PQ 域用三点曲线（SMPTE ST 2094-10：镜头最暗 / 平均 / 最亮 → 屏幕最暗 / 中间调 / 峰值）
///    做色调映射，再套 L2 修饰（slope / offset / power、饱和度）；没有动态元数据时退回 BT.2390 + MaxCLL
///    → BT.2020 转 Display P3 → 以 203 nit 为参考白写入 EDR 图层（1.0 = SDR 白）；
/// 4. 目标峰值 = 参考白 × 允许的 EDR 余量（按设置：普通画面 1.0、柔和 2.5、完整 = 屏幕能力，最多 8）。
///
/// 只在播放 HDR 档时启用；盖在 AVPlayerView 的画面之上、弹幕之下。
@MainActor
final class HDRVideoView: NSView {
    private var prefsWatch: PreferenceWatch<[String?]>?
    private weak var player: AVPlayer?
    /// 播放器换了视频（currentItem 变化）时重新挂上视频输出。
    private var itemObservation: NSKeyValueObservation?
    private var playStateObservation: NSKeyValueObservation?
    private var output: AVPlayerItemVideoOutput?
    private weak var outputItem: AVPlayerItem?
    private var link: CADisplayLink?
    private let metalLayer = CAMetalLayer()
    private var renderer: HDRMetalRenderer?
    private var lastBuffer: CVPixelBuffer?
    private var lastTime: Double = 0
    /// 逐帧测光的平滑结果（只用于非杜比视界片源）。
    private var smoothed: HDRSceneMetadata?
    /// 上次绘制用的 EDR 余量：屏幕亮度变化时暂停中的画面也要重画。
    private var lastHeadroom: Float = 0
    /// 全屏窗口里用（“自动”模式全屏时用完整 HDR）。
    var isFullScreen = false

    /// 设置为 true 时开始自己渲染；false 时隐藏、释放输出（交回 AVPlayerView 显示）。
    var active = false {
        didSet { if active != oldValue { reconfigure() } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        metalLayer.pixelFormat = .rgba16Float
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        metalLayer.wantsExtendedDynamicRangeContent = true
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.backgroundColor = NSColor.black.cgColor
        layer = metalLayer
        isHidden = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(stateChanged), name: PlayerHDRState.changed, object: nil)
        // 只关心“HDR 显示方式”与“色调映射”两项；其他偏好的写入不重画。
        prefsWatch = PreferenceWatch {
            [UserDefaults.standard.string(forKey: PlayerPreferences.hdrDisplayKey),
             UserDefaults.standard.string(forKey: HDRVideoView.toneMappingKey)]
        } onChange: { [weak self] _ in self?.stateChanged() }
        // 渲染调度：窗口可见性、低电量、发热变化时重新决定这条线路跑不跑、跑多快（见 RenderPolicy）。
        RenderGovernor.install()
        for name in [RenderGovernor.changed, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(renderConditionsChanged), name: name, object: nil)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 进了窗口（可能是被挡住的窗口）：按新窗口的可见性重新决定。
        RenderGovernor.apply(RenderGovernor.decision(.hdr, for: self), to: link)
    }

    @objc private func renderConditionsChanged() {
        Task { @MainActor in self.updateDisplayLinkPause() }
    }

    /// 暂停且已有缓存帧时冻结 HDR CADisplayLink，避免静止画面反复空转消耗 CPU。
    private func updateDisplayLinkPause() {
        guard let link else { return }
        let base = RenderGovernor.decision(.hdr, for: self)
        let playing = player?.timeControlStatus == .playing
        let shouldRun = base.run && (playing || lastBuffer == nil)
        RenderGovernor.apply(RenderDecision(run: shouldRun, maxFPS: base.maxFPS), to: link)
    }

    /// 正在播 HDR 档、且设置不是“交给系统”时启用自己的渲染。
    @objc private func stateChanged() {
        Task { @MainActor in
            self.active = PlayerHDRState.shared.active
                && UserDefaults.standard.string(forKey: PlayerPreferences.hdrDisplayKey) != "system"
            if let lastBuffer = self.lastBuffer { self.draw(lastBuffer) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 不拦截鼠标：点击、悬停交给下面的视图与控件。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func attach(player: AVPlayer) {
        self.player = player
        itemObservation = player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.reconfigure() }
        }
        playStateObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateDisplayLinkPause() }
        }
        stateChanged()
        reconfigure()
    }

    func detach() {
        itemObservation = nil
        playStateObservation = nil
        active = false
        stop()
        player = nil
    }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if let lastBuffer { draw(lastBuffer) }
    }

    private func reconfigure() {
        guard active, let player, let item = player.currentItem else {
            stop()
            return
        }
        if item === outputItem, link != nil { return }
        stop()
        if renderer == nil { renderer = HDRMetalRenderer() }
        guard renderer != nil else { return }
        let output = AVPlayerItemVideoOutput(outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            AVVideoAllowWideColorKey: true,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_SMPTE_ST_2084_PQ,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ],
        ])
        item.add(output)
        self.output = output
        outputItem = item
        metalLayer.device = renderer?.device
        let link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        RenderGovernor.apply(RenderGovernor.decision(.hdr, for: self), to: link)
        isHidden = false
        needsLayout = true
    }

    private func stop() {
        link?.invalidate()
        link = nil
        if let output, let outputItem { outputItem.remove(output) }
        output = nil
        outputItem = nil
        lastBuffer = nil
        isHidden = true
    }

    @objc private func tick() {
        guard let output else { return }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        var buffer: CVPixelBuffer?
        var display = CMTime.invalid
        if output.hasNewPixelBuffer(forItemTime: time) {
            buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &display)
        } else if lastBuffer == nil, let current = player?.currentTime() {
            // 暂停状态下刚接管（例如断点续播停在某处）：取当前位置的那一帧，避免黑屏。
            buffer = output.copyPixelBuffer(forItemTime: current, itemTimeForDisplay: &display)
        }
        guard let buffer else {
            // 暂停中：系统逐渐放开 EDR 余量或用户调了屏幕亮度时，按新的余量重画当前帧。
            if let lastBuffer, abs(displayTarget.headroom - lastHeadroom) > 0.03 { draw(lastBuffer) }
            return
        }
        lastBuffer = buffer
        lastTime = display.isValid ? display.seconds : time.seconds
        draw(buffer)
        if player?.timeControlStatus != .playing { updateDisplayLinkPause() }
    }

    private func draw(_ buffer: CVPixelBuffer) {
        guard let renderer, bounds.width > 0, bounds.height > 0 else { return }
        let target = displayTarget
        lastHeadroom = target.headroom
        PlayerHDRState.shared.displayPeak = Int((target.headroom * target.refWhite).rounded())
        renderer.render(
            buffer, into: metalLayer, targetHeadroom: target.headroom, refWhite: target.refWhite,
            sourcePeak: Self.contentPeak(buffer), scene: sceneMetadata(renderer))
    }

    static let toneMappingKey = "player.hdrToneMapping"

    /// 当前帧的动态元数据：杜比视界 RPU 优先，其次是上一帧的 GPU 测光（平滑）；设置为“静态”时不用。
    private func sceneMetadata(_ renderer: HDRMetalRenderer) -> HDRSceneMetadata? {
        guard UserDefaults.standard.string(forKey: Self.toneMappingKey) != "static" else { return nil }
        if let dv = DolbyVisionMetadataStore.shared.metadata(at: lastTime) {
            smoothed = nil
            let source = DolbyVisionMetadataStore.shared.sourceName
            PlayerHDRState.shared.report(source: source.isEmpty ? "动态元数据" : source, meta: dv)
            return dv
        }
        guard let measured = renderer.latestMeasurement else { return smoothed }
        // 测光值抖动较大：同一镜头内按帧缓慢跟随（约 20 帧），平均亮度突变视为切镜头，直接采用新值。
        if var s = smoothed, abs(measured.avgPQ - s.avgPQ) < 0.08 {
            let k: Float = 0.06
            s.minPQ += (measured.minPQ - s.minPQ) * k
            s.avgPQ += (measured.avgPQ - s.avgPQ) * k
            s.maxPQ += (measured.maxPQ - s.maxPQ) * k
            smoothed = s
        } else {
            smoothed = measured
        }
        PlayerHDRState.shared.report(source: "逐帧测光", meta: smoothed)
        return smoothed
    }

    /// 屏幕此刻能给的 EDR 余量与参考白（参考 BiliPai：只按显示设备真实可用的能力输出）。
    ///
    /// - 参考模式（Pro Display XDR / XDR 屏选了“HDR 视频”等参考预设）：按参考余量映射，1.0 = 100 nit；
    /// - 否则用“当前”余量（随屏幕亮度、环境光与省电变化），系统还没给出余量时先用潜在最大值；
    /// - 设置“柔和 / 自动（窗口内）/ SDR”再往下限制。
    private var displayTarget: (headroom: Float, refWhite: Float) {
        let screen = window?.screen
        let potential = Float(screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1)
        let reference = Float(screen?.maximumReferenceExtendedDynamicRangeColorComponentValue ?? 0)
        let current = Float(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1)
        let referenceMode = reference > 1
        let available = referenceMode ? reference : (current > 1.01 ? current : potential)
        let full = max(1, min(available, 16))
        let headroom: Float
        switch UserDefaults.standard.string(forKey: PlayerPreferences.hdrDisplayKey) ?? "auto" {
        case "sdr": headroom = 1
        case "soft": headroom = min(full, 2.5)
        case "full": headroom = full
        default: headroom = isFullScreen ? full : 1
        }
        return (headroom, referenceMode ? 100 : 203)
    }

    /// 片源峰值亮度：读帧附带的 MaxCLL（内容最大亮度），没有时按 1000 nit。
    private static func contentPeak(_ buffer: CVPixelBuffer) -> Float {
        if let data = CVBufferCopyAttachment(buffer, kCVImageBufferContentLightLevelInfoKey, nil) as? Data,
            data.count >= 2
        {
            let maxCLL = Float(UInt16(data[data.startIndex]) << 8 | UInt16(data[data.startIndex + 1]))
            if maxCLL >= 200 { return min(maxCLL, 10000) }
        }
        return 1000
    }
}

/// 仅用于把 `CVMetalTexture` 的引用保活到 GPU 命令缓冲区完成，不在回调线程上读写其内容。
struct CVMetalTexturePin: @unchecked Sendable {
    let texture: CVMetalTexture
}

/// 逐帧 GPU 测光结果的线程安全槽：Metal 完成回调在后台线程写入，渲染主线程读取。
final class HDRMeasurementSlot: Sendable {
    private let storage = Mutex<HDRSceneMetadata?>(nil)

    func store(_ meta: HDRSceneMetadata) {
        storage.withLock { $0 = meta }
    }

    var latest: HDRSceneMetadata? {
        storage.withLock { $0 }
    }
}

/// Metal 部分：编译着色器、把一帧画进图层（按画面比例留黑边）。
final class HDRMetalRenderer {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var textureCache: CVMetalTextureCache?

    struct Params {
        var srcPeak: Float
        var dstPeak: Float
        var refWhite: Float
        /// 0 = BT.2390（静态），1 = 三点曲线，2 = 不需要压缩
        var mode: Int32 = 0
        var c1: Float = 0
        var c2: Float = 1
        var c3: Float = 0
        var x3: Float = 1
        var y3: Float = 1
        var trimSlope: Float = 1
        var trimOffset: Float = 0
        var trimPower: Float = 1
        var trimSaturation: Float = 1
        var trimMix: Float = 0
    }

    private let measurePipeline: MTLComputePipelineState?
    private var measureBuffers: [MTLBuffer] = []
    private var measureIndex = 0
    private let measurementSlot = HDRMeasurementSlot()
    /// 上一帧（GPU 已完成的）测光结果：PQ 域最暗 / 平均 / 最亮。
    var latestMeasurement: HDRSceneMetadata? { measurementSlot.latest }

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
            let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
            let vertex = library.makeFunction(name: "hdr_vertex"),
            let fragment = library.makeFunction(name: "hdr_fragment")
        else { return nil }
        measurePipeline = library.makeFunction(name: "hdr_measure").flatMap {
            try? device.makeComputePipelineState(function: $0)
        }
        measureBuffers = (0..<3).compactMap { _ in device.makeBuffer(length: 16, options: .storageModeShared) }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = fragment
        desc.colorAttachments[0].pixelFormat = .rgba16Float
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)
    }

    func render(
        _ buffer: CVPixelBuffer, into layer: CAMetalLayer, targetHeadroom: Float, refWhite: Float = 203,
        sourcePeak: Float, scene: HDRSceneMetadata?
    ) {
        guard let textureCache else { return }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        var cvTexture: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, buffer, nil, .rgba16Float, w, h, 0, &cvTexture)
        guard let cvTexture, let texture = CVMetalTextureGetTexture(cvTexture),
            let drawable = layer.nextDrawable(), let commands = queue.makeCommandBuffer()
        else { return }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        measure(texture, commands: commands)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }

        // 等比缩放、居中（与 AVPlayerView 的 resizeAspect 相同）。
        let dw = Double(drawable.texture.width), dh = Double(drawable.texture.height)
        let scale = min(dw / Double(w), dh / Double(h))
        let vw = Double(w) * scale, vh = Double(h) * scale
        encoder.setViewport(MTLViewport(originX: (dw - vw) / 2, originY: (dh - vh) / 2, width: vw, height: vh, znear: 0, zfar: 1))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(texture, index: 0)
        var params = Self.params(
            scene: scene, sourcePeak: sourcePeak, dstPeak: refWhite * targetHeadroom, refWhite: refWhite)
        encoder.setFragmentBytes(&params, length: MemoryLayout<Params>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commands.present(drawable)
        let pinned = CVMetalTexturePin(texture: cvTexture)
        commands.addCompletedHandler { _ in _ = pinned }
        commands.commit()
    }

    /// 逐帧测光：在 160×90 的网格上取样，原子操作求 PQ 域最亮通道的最大值、亮度的最小值与和。
    /// 结果在命令完成后读出，供下一帧使用（一帧延迟，看不出来）。
    private func measure(_ texture: MTLTexture, commands: MTLCommandBuffer) {
        guard let measurePipeline, measureBuffers.count == 3,
            let encoder = commands.makeComputeCommandEncoder()
        else { return }
        let buffer = measureBuffers[measureIndex]
        measureIndex = (measureIndex + 1) % 3
        let p = buffer.contents().bindMemory(to: UInt32.self, capacity: 4)
        p[0] = 0
        p[1] = 65535
        p[2] = 0
        p[3] = 0
        encoder.setComputePipelineState(measurePipeline)
        encoder.setTexture(texture, index: 0)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        let grid = MTLSize(width: 160, height: 90, depth: 1)
        encoder.dispatchThreads(grid, threadsPerThreadgroup: MTLSize(width: 16, height: 9, depth: 1))
        encoder.endEncoding()
        commands.addCompletedHandler { [weak slot = measurementSlot] _ in
            let v = buffer.contents().bindMemory(to: UInt32.self, capacity: 4)
            let count = Float(160 * 90)
            let maxPQ = Float(v[0]) / 65535, minPQ = Float(v[1]) / 65535
            let avgPQ = min(max(Float(v[2]) / 1024 / count, minPQ), maxPQ)
            let meta = HDRSceneMetadata(minPQ: minPQ, avgPQ: avgPQ, maxPQ: maxPQ)
            slot?.store(meta)
        }
    }

    /// 把元数据换算成着色器参数。
    ///
    /// 三点曲线（ST 2094-10 的思路）：在 PQ 域里，镜头最暗 x1 → 屏幕最暗 y1，镜头平均 x2 → 中间调 y2（放得下就不动），
    /// 镜头最亮 x3 → 屏幕峰值 y3。曲线 y = (c1 + c2·x) / (1 + c3·x)，三个点是 c1、c2、c3 的线性方程组；
    /// 解出来不单调时退回 BT.2390。L2 修饰取目标峰值与当前屏幕最接近的一组，越接近权重越大。
    static func params(scene: HDRSceneMetadata?, sourcePeak: Float, dstPeak: Float, refWhite: Float) -> Params {
        var p = Params(srcPeak: sourcePeak, dstPeak: dstPeak, refWhite: refWhite)
        guard let scene else { return p }
        let y3 = pqInverse(dstPeak)
        p.y3 = y3
        let x1 = max(scene.minPQ, 0)
        let x2 = max(scene.avgPQ, x1 + 0.002)
        let x3 = max(scene.maxPQ, x2 + 0.002)
        p.x3 = x3
        p.srcPeak = pqEOTF(x3)
        if x3 <= y3 {
            p.mode = 2
        } else {
            let y1 = min(x1, y3 * 0.1)
            let y2 = max(min(x2, y1 + (y3 - y1) * 0.75), y1 + 0.001)
            if let (c1, c2, c3) = solve([(x1, y1), (x2, y2), (x3, y3)]),
                c2 - c1 * c3 > 0, 1 + c3 > 0, c3 > -1 / max(x3, 0.001)
            {
                p.mode = 1
                p.c1 = c1
                p.c2 = c2
                p.c3 = c3
            }
        }
        if let trim = scene.trims.min(by: { abs($0.targetMaxPQ - y3) < abs($1.targetMaxPQ - y3) }) {
            let distance = abs(trim.targetMaxPQ - y3)
            if distance < 0.1 {
                p.trimMix = 1 - distance / 0.1
                p.trimSlope = trim.slope
                p.trimOffset = trim.offset
                p.trimPower = trim.power
                p.trimSaturation = trim.saturationGain
            }
        }
        return p
    }

    /// 解 c1 + c2·x − c3·x·y = y（三个点）。
    private static func solve(_ pts: [(Float, Float)]) -> (Float, Float, Float)? {
        let m = pts.map { [1.0, Double($0.0), -Double($0.0) * Double($0.1)] }
        let b = pts.map { Double($0.1) }
        func det(_ a: [[Double]]) -> Double {
            a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
                + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
        }
        let d = det(m)
        guard abs(d) > 1e-9 else { return nil }
        var result: [Float] = []
        for col in 0..<3 {
            var a = m
            for row in 0..<3 { a[row][col] = b[row] }
            result.append(Float(det(a) / d))
        }
        return (result[0], result[1], result[2])
    }

    static func pqInverse(_ nits: Float) -> Float {
        let m1: Float = 2610.0 / 16384.0, m2: Float = 2523.0 / 4096.0 * 128.0
        let c1: Float = 3424.0 / 4096.0, c2: Float = 2413.0 / 4096.0 * 32.0, c3: Float = 2392.0 / 4096.0 * 32.0
        let y = pow(max(nits, 0) / 10000, m1)
        return pow((c1 + c2 * y) / (1 + c3 * y), m2)
    }

    static func pqEOTF(_ e: Float) -> Float {
        let m1: Float = 2610.0 / 16384.0, m2: Float = 2523.0 / 4096.0 * 128.0
        let c1: Float = 3424.0 / 4096.0, c2: Float = 2413.0 / 4096.0 * 32.0, c3: Float = 2392.0 / 4096.0 * 32.0
        let p = pow(max(e, 0), 1 / m2)
        return pow(max(p - c1, 0) / (c2 - c3 * p), 1 / m1) * 10000
    }

    /// PQ 解码、BT.2390 EETF（按亮度通道映射、保持色相）、BT.2020 → Display P3、按参考白归一。
    static let shaderSource = """
        #include <metal_stdlib>
        using namespace metal;

        struct VOut { float4 pos [[position]]; float2 uv; };
        struct Params {
            float srcPeak; float dstPeak; float refWhite;
            int mode; float c1; float c2; float c3; float x3; float y3;
            float trimSlope; float trimOffset; float trimPower; float trimSaturation; float trimMix;
        };

        vertex VOut hdr_vertex(uint vid [[vertex_id]]) {
            float2 p = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? -1.0 : 1.0);
            VOut o;
            o.pos = float4(p, 0, 1);
            o.uv = float2((p.x + 1) * 0.5, (1 - p.y) * 0.5);
            return o;
        }

        constant float m1 = 2610.0 / 16384.0;
        constant float m2 = 2523.0 / 4096.0 * 128.0;
        constant float c1 = 3424.0 / 4096.0;
        constant float c2 = 2413.0 / 4096.0 * 32.0;
        constant float c3 = 2392.0 / 4096.0 * 32.0;

        // PQ 编码值 → 亮度（nit）
        float pq_eotf(float e) {
            float p = pow(max(e, 0.0), 1.0 / m2);
            return pow(max(p - c1, 0.0) / (c2 - c3 * p), 1.0 / m1) * 10000.0;
        }
        // 亮度（nit）→ PQ 编码值
        float pq_inv(float l) {
            float y = pow(max(l, 0.0) / 10000.0, m1);
            return pow((c1 + c2 * y) / (1.0 + c3 * y), m2);
        }

        // BT.2390 EETF：在 PQ 域里对亮部做 Hermite 压缩，暗部与中间调不变。
        float eetf(float nits, float srcPeak, float dstPeak) {
            if (dstPeak >= srcPeak) return nits;
            float srcPQ = pq_inv(srcPeak);
            float e1 = pq_inv(nits) / srcPQ;
            float maxLum = pq_inv(dstPeak) / srcPQ;
            float ks = 1.5 * maxLum - 0.5;
            float e2 = e1;
            if (e1 > ks) {
                float t = (e1 - ks) / (1.0 - ks);
                float t2 = t * t, t3 = t2 * t;
                e2 = (2 * t3 - 3 * t2 + 1) * ks + (t3 - 2 * t2 + t) * (1.0 - ks) + (-2 * t3 + 3 * t2) * maxLum;
            }
            return pq_eotf(min(e2, 1.0) * srcPQ);
        }

        fragment float4 hdr_fragment(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]],
                                     constant Params &prm [[buffer(0)]]) {
            constexpr sampler s(filter::linear, address::clamp_to_edge);
            float3 pq = tex.sample(s, in.uv).rgb;
            float3 rgb = float3(pq_eotf(pq.r), pq_eotf(pq.g), pq_eotf(pq.b));   // BT.2020 线性，单位 nit
            float y = dot(rgb, float3(0.2627, 0.6780, 0.0593));
            if (y > 0.0) {
                float ypq = pq_inv(y);
                float m;
                if (prm.mode == 1) {
                    float x = min(ypq, prm.x3);
                    m = clamp((prm.c1 + prm.c2 * x) / (1.0 + prm.c3 * x), 0.0, prm.y3);
                } else if (prm.mode == 2) {
                    m = ypq;
                } else {
                    m = pq_inv(eetf(y, prm.srcPeak, prm.dstPeak));
                }
                float sat = 1.0;
                if (prm.trimMix > 0.0) {
                    // 杜比视界 L2：在“相对目标峰值”的 PQ 值上做 slope / offset / power。
                    float n = m / prm.y3;
                    float t = pow(clamp(n * prm.trimSlope + prm.trimOffset, 0.0, 1.0), prm.trimPower);
                    m = mix(m, t * prm.y3, prm.trimMix);
                    sat = mix(1.0, prm.trimSaturation, prm.trimMix);
                }
                float mapped = pq_eotf(m);
                rgb *= mapped / y;
                if (sat != 1.0) rgb = max(mapped + (rgb - mapped) * sat, 0.0);
                // 映射后个别通道仍可能超过目标峰值：按最大通道整体压回，避免偏色。
                float mx = max(rgb.r, max(rgb.g, rgb.b));
                if (mx > prm.dstPeak) rgb *= prm.dstPeak / mx;
            }
            // BT.2020 → Display P3（线性）
            const float3x3 toP3 = float3x3(
                float3( 1.3434, -0.0653,  0.0028),
                float3(-0.2822,  1.0758, -0.0196),
                float3(-0.0612, -0.0105,  1.0168));
            float3 p3 = max(toP3 * rgb, 0.0);
            return float4(p3 / prm.refWhite, 1.0);
        }

        kernel void hdr_measure(texture2d<float, access::read> tex [[texture(0)]],
                                device atomic_uint *out [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]],
                                uint2 grid [[threads_per_grid]]) {
            uint w = tex.get_width(), h = tex.get_height();
            uint2 p = uint2(min((gid.x * w + w / 2) / grid.x, w - 1), min((gid.y * h + h / 2) / grid.y, h - 1));
            float3 pq = clamp(tex.read(p).rgb, 0.0, 1.0);
            float3 rgb = float3(pq_eotf(pq.r), pq_eotf(pq.g), pq_eotf(pq.b));
            float ypq = pq_inv(dot(rgb, float3(0.2627, 0.6780, 0.0593)));
            float mx = max(pq.r, max(pq.g, pq.b));
            atomic_fetch_max_explicit(&out[0], uint(mx * 65535.0), memory_order_relaxed);
            atomic_fetch_min_explicit(&out[1], uint(ypq * 65535.0), memory_order_relaxed);
            atomic_fetch_add_explicit(&out[2], uint(ypq * 1024.0), memory_order_relaxed);
        }
        """
}
