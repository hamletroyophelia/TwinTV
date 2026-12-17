@preconcurrency import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import QuartzCore
import Vision

/// 智能防挡人像弹幕蒙版器（类似 B 站 / N 站「智能防挡弹幕」）：
/// 利用 Apple Silicon 神经网络引擎（Vision `VNGeneratePersonSegmentationRequest` .fast），
/// 以原生 NV12 YUV 零转码采样，在后台队列实时提取画面人物剪影并反相羽化为 `CALayer.mask`，
/// 让弹幕从人物身后自然穿过，绝不遮挡人脸与主体。
///
/// MacBook Air 极致低功耗优化：
/// 1. 复用单个 `VNSequenceRequestHandler` 与 `VNGeneratePersonSegmentationRequest`，消除每帧重建推理图开销；
/// 2. 先查 `hasNewPixelBuffer(forItemTime:)`，视频帧未变化时直接跳过 Vision 推理；
/// 3. 对极小 `OneComponent8` 输出做步进空检（< 5µs），无人物画面直接跳过 CoreImage 滤镜与 `CALayer.mask` 离屏合成；
/// 4. 禁用 `CIContext` 色彩空间转换（`workingColorSpace: NSNull()`）+ 硬件渲染，避免 4× 浮点色彩管线开销；
/// 5. 懒挂载 `AVPlayerItemVideoOutput`（仅开开关且同屏有弹幕时挂载），暂停、无弹幕超 2 秒、窗口隐藏或过热时自动卸载，回归零拷贝硬件直出；
/// 6. 根据系统低电量与发热状态自适应降频（6fps → 4fps → 过热自动暂停）。
@MainActor
final class DanmakuPersonMasker {
    private weak var player: AVPlayer?
    private weak var outputItem: AVPlayerItem?
    private weak var targetLayer: CALayer?
    private var output: AVPlayerItemVideoOutput?
    private var isEnabled = false
    private let maskLayer = CALayer()
    private var isProcessing = false
    private var lastSampleWallTime: CFTimeInterval = 0
    private var lastActiveDanmakuTime: CFTimeInterval = 0
    private var lastVideoSize: CGSize = .zero
    private let worker = DispatchQueue(label: "twintv.danmaku.personmask", qos: .utility)
    private let visionEngine = VisionPersonEngine()

    /// 默认采样间隔（~6fps），滚动弹幕防挡丝滑且比 8fps 再省 25% ANE/GPU 功耗。
    nonisolated static let sampleInterval: CFTimeInterval = 0.16
    /// 低电量或轻度发热时的降频间隔（4fps）。
    nonisolated static let throttledSampleInterval: CFTimeInterval = 0.25
    /// 连续无弹幕超过该秒数后卸载 VideoOutput，回归零拷贝直出。
    nonisolated static let idleDetachGrace: CFTimeInterval = 2.0

    var isAttached: Bool { output != nil }

    init() {
        maskLayer.contentsGravity = .resize
    }

    /// 按系统低电量与发热状态决定采样间隔；严重发热（`.serious` / `.critical`）返回 `nil` 自动暂停防挡以快速降温。
    nonisolated static func adaptiveSampleInterval(
        lowPower: Bool,
        thermal: ProcessInfo.ThermalState
    ) -> CFTimeInterval? {
        switch thermal {
        case .serious, .critical:
            return nil
        case .fair:
            return throttledSampleInterval
        case .nominal:
            return lowPower ? throttledSampleInterval : sampleInterval
        @unknown default:
            return sampleInterval
        }
    }

    /// 计算视频内容在 `bounds` 内按 aspect-fit 缩放后的精确显示区域，确保人物蒙版与画面像素对齐。
    nonisolated static func aspectFitRect(videoSize: CGSize, in bounds: CGRect) -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        let scale = min(bounds.width / videoSize.width, bounds.height / videoSize.height)
        let w = videoSize.width * scale
        let h = videoSize.height * scale
        return CGRect(
            x: bounds.origin.x + (bounds.width - w) / 2,
            y: bounds.origin.y + (bounds.height - h) / 2,
            width: w,
            height: h)
    }

    /// 极速步进扫描单通道人像蒙版，判断画面是否存在显著人物主体。
    /// Vision `.fast` 输出分辨率极小（约 256×144），步进 4 像素扫描耗时 < 5 微秒；
    /// 无人物时直接返回 `false`，跳过全部 CoreImage 滤镜与 CoreAnimation 离屏蒙版合成。
    nonisolated static func hasForegroundPerson(in maskBuffer: CVPixelBuffer, threshold: UInt8 = 16) -> Bool {
        CVPixelBufferLockBaseAddress(maskBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(maskBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(maskBuffer) else { return false }
        let width = CVPixelBufferGetWidth(maskBuffer)
        let height = CVPixelBufferGetHeight(maskBuffer)
        guard width > 0, height > 0 else { return false }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(maskBuffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let stepX = max(1, min(4, width))
        let stepY = max(1, min(4, height))
        var y = 0
        while y < height {
            let row = ptr + y * bytesPerRow
            var x = 0
            while x < width {
                if row[x] >= threshold { return true }
                x += stepX
            }
            y += stepY
        }
        return false
    }

    /// 将 Vision 输出的人像蒙版（人像=白 1.0，背景=黑 0.0）反相、柔和羽化并转为 Alpha 蒙版图：
    /// 背景透明通道 = 1.0（弹幕显示），人像主体透明通道 = 0.0（弹幕隐藏在人物身后）。
    ///
    /// 注意：Vision `.fast` 输出本身分辨率约 256×144，1.5px 羽化在 Retina 屏幕上已等效 ~8–10px 柔边，
    /// 显著减小高斯卷积核开销。
    nonisolated static func invertedAlphaMask(
        from maskBuffer: CVPixelBuffer,
        context: CIContext,
        featherRadius: Double = 1.5
    ) -> CGImage? {
        let base = CIImage(cvPixelBuffer: maskBuffer)
        let extent = base.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        guard let invert = CIFilter(name: "CIColorInvert") else { return nil }
        invert.setValue(base, forKey: kCIInputImageKey)
        guard let inverted = invert.outputImage else { return nil }

        let feathered: CIImage
        if featherRadius > 0.1, let blur = CIFilter(name: "CIGaussianBlur") {
            blur.setValue(inverted.clampedToExtent(), forKey: kCIInputImageKey)
            blur.setValue(featherRadius, forKey: kCIInputRadiusKey)
            feathered = (blur.outputImage ?? inverted).cropped(to: extent)
        } else {
            feathered = inverted
        }

        guard let maskToAlpha = CIFilter(name: "CIMaskToAlpha") else { return nil }
        maskToAlpha.setValue(feathered, forKey: kCIInputImageKey)
        guard let alphaImage = maskToAlpha.outputImage?.cropped(to: extent) else { return nil }
        // 传入 nil 色彩空间，完全跳过 ColorSync 色彩转换。
        return context.createCGImage(alphaImage, from: extent, format: .RGBA8, colorSpace: nil)
    }

    /// 更新当前绑定的播放器与开关状态；关闭或解绑时立即移除 VideoOutput 与图层蒙版。
    /// 开启时仅记录状态，等屏幕上真正有弹幕时再懒挂载 `AVPlayerItemVideoOutput`。
    func configure(player: AVPlayer?, enabled: Bool, targetLayer: CALayer?) {
        self.player = player
        self.isEnabled = enabled
        self.targetLayer = targetLayer
        if !enabled || player == nil {
            detach(from: targetLayer)
        }
    }

    func detach(from targetLayer: CALayer?) {
        if let old = output, let oldItem = outputItem {
            oldItem.remove(old)
        }
        output = nil
        outputItem = nil
        isProcessing = false
        lastVideoSize = .zero
        maskLayer.contents = nil
        let layer = targetLayer ?? self.targetLayer
        if layer?.mask === maskLayer {
            layer?.mask = nil
        }
        if targetLayer == nil || targetLayer === self.targetLayer {
            self.targetLayer = nil
        }
    }

    /// 在弹幕帧回调中按自适应节流间隔触发人像分割并更新 `targetLayer.mask`。
    func updateIfNeeded(targetLayer: CALayer?, bounds: CGRect, hasActiveDanmaku: Bool) {
        self.targetLayer = targetLayer
        guard isEnabled, let targetLayer, let player, let item = player.currentItem else {
            detach(from: targetLayer)
            return
        }

        let now = CACurrentMediaTime()
        guard let interval = Self.adaptiveSampleInterval(
            lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
            thermal: ProcessInfo.processInfo.thermalState
        ) else {
            // 设备严重发热时自动卸下 VideoOutput 并清除蒙版，优先降温。
            detach(from: targetLayer)
            return
        }

        guard hasActiveDanmaku else {
            if targetLayer.mask === maskLayer { targetLayer.mask = nil }
            if output != nil, now - lastActiveDanmakuTime >= Self.idleDetachGrace {
                detach(from: targetLayer)
            }
            return
        }
        lastActiveDanmakuTime = now

        ensureOutput(for: item)
        guard let output else { return }

        if lastVideoSize.width > 0, targetLayer.mask === maskLayer {
            let rect = Self.aspectFitRect(videoSize: lastVideoSize, in: bounds)
            if maskLayer.frame != rect {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                maskLayer.frame = rect
                CATransaction.commit()
            }
        }

        guard !isProcessing, now - lastSampleWallTime >= interval else { return }
        let hostTime = output.itemTime(forHostTime: now)
        // 视频帧未更新时（缓冲、低帧率 PPT/静止画面）直接跳过，避免重复 Vision 推理。
        guard output.hasNewPixelBuffer(forItemTime: hostTime),
              let pixelBuffer = output.copyPixelBuffer(forItemTime: hostTime, itemTimeForDisplay: nil)
        else { return }

        lastSampleWallTime = now
        isProcessing = true

        let videoSize = CGSize(
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer))
        let box = PixelBufferBox(buffer: pixelBuffer)
        let currentBounds = bounds
        let engine = visionEngine

        worker.async { [weak self] in
            let maskCG = engine.segmentPersonMask(from: box.buffer)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isProcessing = false
                guard self.isEnabled, self.output != nil, let layer = self.targetLayer else { return }
                self.lastVideoSize = videoSize
                if let maskCG {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.maskLayer.contents = maskCG
                    self.maskLayer.frame = Self.aspectFitRect(videoSize: videoSize, in: currentBounds)
                    if layer.mask !== self.maskLayer {
                        layer.mask = self.maskLayer
                    }
                    CATransaction.commit()
                } else if layer.mask === self.maskLayer {
                    layer.mask = nil
                }
            }
        }
    }

    private func ensureOutput(for item: AVPlayerItem) {
        guard outputItem !== item else { return }
        if let old = output, let oldItem = outputItem { oldItem.remove(old) }
        // 直接请求原生 NV12（420v）格式，无需 32BGRA 色彩转换，Vision 在 Neural Engine 上直读。
        let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        item.add(out)
        output = out
        outputItem = item
    }

    private struct PixelBufferBox: @unchecked Sendable {
        let buffer: CVPixelBuffer
    }

    /// 串行后台队列专用的可复用 Vision + CoreImage 推理引擎：
    /// 复用 `VNSequenceRequestHandler`、`VNGeneratePersonSegmentationRequest` 与无色彩管理 `CIContext`，
    /// 消除每帧重复分配推理图和 ColorSync 色彩空间转换开销。
    private final class VisionPersonEngine: @unchecked Sendable {
        private let sequenceHandler = VNSequenceRequestHandler()
        private let request: VNGeneratePersonSegmentationRequest = {
            let req = VNGeneratePersonSegmentationRequest()
            req.qualityLevel = .fast
            req.outputPixelFormat = kCVPixelFormatType_OneComponent8
            return req
        }()
        private let ciContext = CIContext(options: [
            .cacheIntermediates: false,
            .useSoftwareRenderer: false,
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
        ])

        func segmentPersonMask(from buffer: CVPixelBuffer) -> CGImage? {
            guard (try? sequenceHandler.perform([request], on: buffer)) != nil,
                  let observation = request.results?.first as? VNPixelBufferObservation
            else { return nil }
            let maskBuffer = observation.pixelBuffer
            // 空人物画面快路径：直接跳过 CoreImage 滤镜与离屏蒙版合成。
            guard DanmakuPersonMasker.hasForegroundPerson(in: maskBuffer) else { return nil }
            return DanmakuPersonMasker.invertedAlphaMask(from: maskBuffer, context: ciContext)
        }
    }
}
