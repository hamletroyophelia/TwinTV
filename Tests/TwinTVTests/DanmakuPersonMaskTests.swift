import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import QuartzCore
import Testing
@testable import TwinTV

@Suite("智能防挡人像弹幕蒙版测试")
struct DanmakuPersonMaskTests {

    @Test("aspectFitRect 精确计算黑边与竖屏留白区域")
    func aspectFitRectAlignment() {
        // 16:9 视频放在更宽的 2000x900 视图内（左右留黑边 / pillarbox）
        let pillar = DanmakuPersonMasker.aspectFitRect(
            videoSize: CGSize(width: 1920, height: 1080),
            in: CGRect(x: 0, y: 0, width: 2000, height: 900))
        #expect(abs(pillar.width - 1600) < 0.5)
        #expect(abs(pillar.height - 900) < 0.5)
        #expect(abs(pillar.origin.x - 200) < 0.5)
        #expect(abs(pillar.origin.y - 0) < 0.5)

        // 16:9 视频放在更高的 1600x1200 视图内（上下留黑边 / letterbox）
        let letter = DanmakuPersonMasker.aspectFitRect(
            videoSize: CGSize(width: 1920, height: 1080),
            in: CGRect(x: 0, y: 0, width: 1600, height: 1200))
        #expect(abs(letter.width - 1600) < 0.5)
        #expect(abs(letter.height - 900) < 0.5)
        #expect(abs(letter.origin.x - 0) < 0.5)
        #expect(abs(letter.origin.y - 150) < 0.5)

        // 非法视频尺寸时回退为原始 bounds
        let bounds = CGRect(x: 10, y: 20, width: 800, height: 450)
        #expect(DanmakuPersonMasker.aspectFitRect(videoSize: .zero, in: bounds) == bounds)
    }

    @Test("hasForegroundPerson 空画面快速返回 false，有人物时返回 true")
    func emptyMaskFastPathDetection() throws {
        let width = 32
        let height = 16
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_OneComponent8,
            nil,
            &pixelBuffer)
        #expect(status == kCVReturnSuccess)
        let buffer = try #require(pixelBuffer)

        CVPixelBufferLockBaseAddress(buffer, [])
        let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                base[y * bytesPerRow + x] = 0
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        #expect(!DanmakuPersonMasker.hasForegroundPerson(in: buffer))

        CVPixelBufferLockBaseAddress(buffer, [])
        base[8 * bytesPerRow + 12] = 220
        CVPixelBufferUnlockBaseAddress(buffer, [])

        #expect(DanmakuPersonMasker.hasForegroundPerson(in: buffer))
    }

    @Test("invertedAlphaMask 将人像区域转为透明(遮挡弹幕)、背景区域转为不透明(显示弹幕)")
    func invertedAlphaMaskSemantics() throws {
        let width = 32
        let height = 16
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_OneComponent8,
            nil,
            &pixelBuffer)
        #expect(status == kCVReturnSuccess)
        let buffer = try #require(pixelBuffer)

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                // 左半边 = 255（人物主体），右半边 = 0（背景）
                base[y * bytesPerRow + x] = x < width / 2 ? 255 : 0
            }
        }

        let ciContext = CIContext(options: [
            .cacheIntermediates: false,
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
        ])
        let cgMask = try #require(
            DanmakuPersonMasker.invertedAlphaMask(from: buffer, context: ciContext, featherRadius: 0)
        )
        #expect(cgMask.width == width)
        #expect(cgMask.height == height)

        // 绘制到 RGBA8 缓冲以读取左右两侧 Alpha 通道
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmap = try #require(CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.draw(cgMask, in: CGRect(x: 0, y: 0, width: width, height: height))

        let midY = height / 2
        let personAlpha = rgba[(midY * width + 4) * 4 + 3]
        let backgroundAlpha = rgba[(midY * width + (width - 4)) * 4 + 3]

        #expect(personAlpha < 15, "人像区域 Alpha 应接近 0，使弹幕从人物身后穿过")
        #expect(backgroundAlpha > 240, "背景区域 Alpha 应接近 255，正常显示弹幕")
    }

    @Test("adaptiveSampleInterval 按低电量与发热状态自动降频并在严重发热时暂停")
    func thermalAndLowPowerAdaptiveSampling() {
        #expect(DanmakuPersonMasker.adaptiveSampleInterval(lowPower: false, thermal: .nominal) == DanmakuPersonMasker.sampleInterval)
        #expect(DanmakuPersonMasker.adaptiveSampleInterval(lowPower: true, thermal: .nominal) == DanmakuPersonMasker.throttledSampleInterval)
        #expect(DanmakuPersonMasker.adaptiveSampleInterval(lowPower: false, thermal: .fair) == DanmakuPersonMasker.throttledSampleInterval)
        #expect(DanmakuPersonMasker.adaptiveSampleInterval(lowPower: false, thermal: .serious) == nil)
        #expect(DanmakuPersonMasker.adaptiveSampleInterval(lowPower: false, thermal: .critical) == nil)
    }

    @Test("关闭智能防挡时不挂载 VideoOutput 且清除图层蒙版")
    @MainActor
    func disabledLeavesZeroCopyUntouched() {
        let masker = DanmakuPersonMasker()
        let layer = CALayer()
        masker.configure(player: nil, enabled: false, targetLayer: layer)
        #expect(!masker.isAttached)
        #expect(layer.mask == nil)
    }

    @Test("仅切换 smartMask 不触发弹幕清屏重排，但 Snapshot 仍能感知变化")
    func smartMaskToggleDoesNotForceLayoutReset() {
        var a = DanmakuSettings.Snapshot.current()
        var b = a
        a.smartMask = false
        b.smartMask = true
        #expect(a != b)
        #expect(!b.requiresReset(from: a))
    }
}
