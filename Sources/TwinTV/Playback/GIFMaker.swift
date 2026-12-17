import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// GIF 录制参数预设：时长、帧率、宽度上限与是否叠入弹幕。
struct GIFPreset: Equatable, Hashable, Sendable, Codable {
    static let durationOptions: [Double] = [3, 5, 8, 12]
    static let fpsOptions: [Int] = [10, 12, 15]
    static let widthOptions: [Int] = [360, 480, 640]
    static let maxDurationLimit: Double = 15

    var duration: Double = 5
    var fps: Int = 12
    var maxWidth: Int = 480
    var includeDanmaku: Bool = false

    static let durationKey = "gif.duration"
    static let fpsKey = "gif.fps"
    static let widthKey = "gif.maxWidth"
    static let danmakuKey = "gif.includeDanmaku"

    /// 从 UserDefaults 读取用户上次使用的 GIF 预设。
    static var saved: GIFPreset {
        let d = UserDefaults.standard
        let duration = d.double(forKey: durationKey)
        let fps = d.integer(forKey: fpsKey)
        let width = d.integer(forKey: widthKey)
        return GIFPreset(
            duration: duration > 0 ? min(duration, maxDurationLimit) : 5,
            fps: fpsOptions.contains(fps) ? fps : 12,
            maxWidth: widthOptions.contains(width) ? width : 480,
            includeDanmaku: d.bool(forKey: danmakuKey))
    }

    func save() {
        let d = UserDefaults.standard
        d.set(duration, forKey: Self.durationKey)
        d.set(fps, forKey: Self.fpsKey)
        d.set(maxWidth, forKey: Self.widthKey)
        d.set(includeDanmaku, forKey: Self.danmakuKey)
    }
}

/// 零依赖原生 GIF 编码器：使用 macOS ImageIO（CGImageDestination）将连续帧编码为循环动图。
enum GIFEncoder {
    enum EncodeError: Error, LocalizedError, Equatable {
        case noFrames
        case destinationCreationFailed
        case finalizeFailed

        var errorDescription: String? {
            switch self {
            case .noFrames: "没有捕捉到可用画面帧"
            case .destinationCreationFailed: "无法创建 GIF 文件"
            case .finalizeFailed: "GIF 编码写入失败"
            }
        }
    }

    struct Result: Equatable, Sendable {
        let url: URL
        let frameCount: Int
        let width: Int
        let height: Int
        let fileSize: Int64
    }

    /// 按比例将图像缩小到指定最大宽度（不会放大）。
    static func scale(_ image: CGImage, maxWidth: Int) -> CGImage {
        let targetWidth = max(16, maxWidth)
        guard image.width > targetWidth, image.width > 0, image.height > 0 else { return image }
        let ratio = Double(targetWidth) / Double(image.width)
        let newWidth = targetWidth
        let newHeight = max(16, Int((Double(image.height) * ratio).rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: newWidth,
            height: newHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
        return ctx.makeImage() ?? image
    }

    /// 将一组帧编码为循环播放的 GIF89a 文件。
    static func encode(
        frames: [CGImage],
        frameDelay: Double,
        maxWidth: Int = 480,
        loopCount: Int = 0,
        to url: URL
    ) throws -> Result {
        guard !frames.isEmpty else { throw EncodeError.noFrames }
        let clampedDelay = max(0.02, min(1.0, frameDelay))
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.gif.identifier as CFString,
            frames.count,
            nil)
        else {
            throw EncodeError.destinationCreationFailed
        }

        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: max(0, loopCount),
            ],
        ]
        CGImageDestinationSetProperties(dest, fileProperties as CFDictionary)

        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFUnclampedDelayTime: clampedDelay,
                kCGImagePropertyGIFDelayTime: clampedDelay,
            ],
        ]

        var finalWidth = 0
        var finalHeight = 0
        for frame in frames {
            let scaled = scale(frame, maxWidth: maxWidth)
            if finalWidth == 0 {
                finalWidth = scaled.width
                finalHeight = scaled.height
            }
            CGImageDestinationAddImage(dest, scaled, frameProperties as CFDictionary)
        }

        guard CGImageDestinationFinalize(dest) else {
            throw EncodeError.finalizeFailed
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return Result(
            url: url,
            frameCount: frames.count,
            width: finalWidth,
            height: finalHeight,
            fileSize: size)
    }

    /// 将字节数格式化为易读的大小文本（如 `1.4 MB`、`680 KB`）。
    static func formatFileSize(_ bytes: Int64) -> String {
        if bytes >= 1_048_576 {
            return String(format: "%.1f MB", Double(bytes) / 1_048_576.0)
        }
        if bytes >= 1024 {
            return "\(bytes / 1024) KB"
        }
        return "\(bytes) B"
    }
}
