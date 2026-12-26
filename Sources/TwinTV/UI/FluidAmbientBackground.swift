import AppKit
import CoreGraphics
import SwiftUI

extension EnvironmentValues {
    /// 控制所在页面内的流体氛围背景是否允许推进动画（非当前标签页或被全屏浮层遮挡时自动暂停，避免后台空耗 GPU）。
    @Entry var twinAmbientActive: Bool = true
}

/// 动态流体氛围背景（灵感来自 Apple Music 专辑封面 MeshGradient 与 FluidGradient）。
/// 使用 macOS 15 原生 3×3 `MeshGradient` 随播放状态缓慢流动；暂停、不可见、应用退至后台或开启“减弱动态效果”时优雅静止。
struct FluidAmbientBackground: View {
    private let explicitColors: [Color]?
    private let coverURL: URL?
    private let accent: Color
    private let isPlaying: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.twinAmbientActive) private var environmentActive
    @State private var extractedPalette: [AmbientRGB]?
    @State private var appActive = NSApp?.isActive ?? true
    @State private var isVisible = false

    init(
        colors: [Color]? = nil,
        coverURL: URL? = nil,
        accent: Color = TwinTheme.bilibili,
        isPlaying: Bool = true
    ) {
        self.explicitColors = colors
        self.coverURL = coverURL
        self.accent = accent
        self.isPlaying = isPlaying
    }

    /// 决定是否驱动 24fps 网格动画：任一暂停或不可见条件生效时即停止计时，零空闲 GPU 开销。
    nonisolated static func shouldAnimate(
        isPlaying: Bool,
        reduceMotion: Bool,
        environmentActive: Bool,
        appActive: Bool,
        isVisible: Bool
    ) -> Bool {
        isPlaying && !reduceMotion && environmentActive && appActive && isVisible
    }

    private var meshColors: [Color] {
        if let explicitColors, !explicitColors.isEmpty {
            return Self.expandExplicitColors(explicitColors)
        }
        if let extractedPalette, extractedPalette.count == 9 {
            return extractedPalette.map(\.color)
        }
        return Self.fallbackPalette(accent: accent)
    }

    var body: some View {
        let colors = meshColors
        let animating = Self.shouldAnimate(
            isPlaying: isPlaying,
            reduceMotion: reduceMotion,
            environmentActive: environmentActive,
            appActive: appActive,
            isVisible: isVisible
        )
        Group {
            if animating {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: false)) { context in
                    meshLayer(at: context.date.timeIntervalSinceReferenceDate, colors: colors)
                }
            } else {
                meshLayer(at: 0.0, colors: colors)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            appActive = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            appActive = false
        }
        .task(id: coverURL) {
            guard explicitColors == nil || explicitColors?.isEmpty == true else { return }
            guard let coverURL else {
                withAnimation(TwinMotion.page) { extractedPalette = nil }
                return
            }

            if let cached = await CoverPaletteCache.shared.palette(for: coverURL) {
                guard !Task.isCancelled else { return }
                withAnimation(TwinMotion.page) { extractedPalette = cached }
                return
            }

            let image: NSImage?
            if let hit = ImagePipeline.shared.cached(coverURL, pixelWidth: 64) {
                image = hit
            } else {
                image = await ImagePipeline.shared.image(for: coverURL, pixelWidth: 64)
            }
            guard !Task.isCancelled, let image else { return }
            guard let pixels = Self.downsampleRGBA(image: image, side: 16) else { return }

            let palette = await Task.detached(priority: .utility) {
                CoverPaletteExtractor.extractMeshPalette(from: pixels)
            }.value
            guard !Task.isCancelled else { return }

            await CoverPaletteCache.shared.store(palette, for: coverURL)
            withAnimation(TwinMotion.page) { extractedPalette = palette }
        }
    }

    private func meshLayer(at t: TimeInterval, colors: [Color]) -> some View {
        MeshGradient(
            width: 3,
            height: 3,
            points: Self.animatedPoints(at: t),
            colors: colors,
            smoothsColors: true
        )
        .overlay {
            // 柔和压暗渐变，确保前景白色歌词与浮动控件在任何亮色封面下都具备清晰对比度。
            LinearGradient(
                colors: [
                    Color.black.opacity(0.22),
                    Color.black.opacity(0.14),
                    Color.black.opacity(0.36),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    // MARK: - Mesh Control Points

    /// 3×3 网格控制点：四角固定贴边，避免流动时露出边缘空隙；四边中点与中心点按互质周期缓慢漂移。
    private static func animatedPoints(at t: TimeInterval) -> [SIMD2<Float>] {
        let topX = Float(0.5 + 0.18 * sin(t * 0.23))
        let bottomX = Float(0.5 + 0.18 * cos(t * 0.19 + 1.1))
        let leftY = Float(0.5 + 0.16 * cos(t * 0.21 + 0.4))
        let rightY = Float(0.5 + 0.16 * sin(t * 0.17 + 2.3))
        let centerX = Float(0.5 + 0.14 * sin(t * 0.29 + 0.7))
        let centerY = Float(0.5 + 0.14 * cos(t * 0.25 + 1.6))

        return [
            SIMD2(0.0, 0.0), SIMD2(topX, 0.0), SIMD2(1.0, 0.0),
            SIMD2(0.0, leftY), SIMD2(centerX, centerY), SIMD2(1.0, rightY),
            SIMD2(0.0, 1.0), SIMD2(bottomX, 1.0), SIMD2(1.0, 1.0),
        ]
    }

    // MARK: - Palette Adaptation

    private static func expandExplicitColors(_ colors: [Color]) -> [Color] {
        if colors.count >= 9 {
            return Array(colors.prefix(9))
        }
        return (0..<9).map { idx in
            colors[idx % colors.count]
        }
    }

    /// 无封面时的优雅退路：基于强调色构造深邃、低眩光的 3×3 氛围色板。
    private static func fallbackPalette(accent: Color) -> [Color] {
        let base = AmbientRGB(color: accent)
        let (h, s, _) = base.hsb
        let sat = max(0.32, min(0.72, s))
        let c0 = AmbientRGB(hue: h, saturation: sat * 0.85, brightness: 0.22).color
        let c1 = AmbientRGB(hue: (h + 0.05).truncatingRemainder(dividingBy: 1.0), saturation: sat, brightness: 0.30).color
        let c2 = AmbientRGB(hue: (h + 0.92).truncatingRemainder(dividingBy: 1.0), saturation: sat * 0.75, brightness: 0.16).color
        let c3 = AmbientRGB(hue: (h + 0.96).truncatingRemainder(dividingBy: 1.0), saturation: sat * 0.9, brightness: 0.26).color
        let c4 = AmbientRGB(hue: h, saturation: min(0.82, sat * 1.08), brightness: 0.34).color
        let c5 = AmbientRGB(hue: (h + 0.09).truncatingRemainder(dividingBy: 1.0), saturation: sat * 0.78, brightness: 0.20).color
        let c6 = AmbientRGB(hue: (h + 0.88).truncatingRemainder(dividingBy: 1.0), saturation: sat * 0.65, brightness: 0.11).color
        let c7 = AmbientRGB(hue: h, saturation: sat * 0.72, brightness: 0.15).color
        let c8 = AmbientRGB(hue: (h + 0.06).truncatingRemainder(dividingBy: 1.0), saturation: sat * 0.62, brightness: 0.10).color
        return [c0, c1, c2, c3, c4, c5, c6, c7, c8]
    }

    /// 在主线程将已解码的 64px 缩略图绘制到 16×16 RGBA8 缓冲，输出纯 `Sendable` 字节供后台提取主色。
    private static func downsampleRGBA(image: NSImage, side: Int) -> [UInt8]? {
        let bytesPerRow = side * 4
        var buffer = [UInt8](repeating: 0, count: side * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ptr = raw.baseAddress,
                  let ctx = CGContext(
                      data: ptr,
                      width: side,
                      height: side,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo)
            else { return false }
            ctx.interpolationQuality = .low
            if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
                return true
            }
            NSGraphicsContext.saveGraphicsState()
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.current = nsCtx
            image.draw(
                in: NSRect(x: 0, y: 0, width: side, height: side),
                from: .zero,
                operation: .copy,
                fraction: 1.0)
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        return drawn ? buffer : nil
    }
}

// MARK: - Cover Palette Extraction & Cache

private struct AmbientRGB: Sendable, Equatable {
    let r: Double
    let g: Double
    let b: Double

    var color: Color { Color(red: r, green: g, blue: b) }

    init(r: Double, g: Double, b: Double) {
        self.r = min(1, max(0, r))
        self.g = min(1, max(0, g))
        self.b = min(1, max(0, b))
    }

    init(color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(srgbRed: 1, green: 0.4, blue: 0.6, alpha: 1)
        self.r = Double(ns.redComponent)
        self.g = Double(ns.greenComponent)
        self.b = Double(ns.blueComponent)
    }

    init(hue: Double, saturation: Double, brightness: Double) {
        let h = ((hue.truncatingRemainder(dividingBy: 1.0)) + 1.0).truncatingRemainder(dividingBy: 1.0)
        let s = min(1, max(0, saturation))
        let v = min(1, max(0, brightness))
        let sector = h * 6.0
        let i = Int(floor(sector)) % 6
        let f = sector - floor(sector)
        let p = v * (1 - s)
        let q = v * (1 - f * s)
        let t = v * (1 - (1 - f) * s)
        switch i {
        case 0: self.init(r: v, g: t, b: p)
        case 1: self.init(r: q, g: v, b: p)
        case 2: self.init(r: p, g: v, b: t)
        case 3: self.init(r: p, g: q, b: v)
        case 4: self.init(r: t, g: p, b: v)
        default: self.init(r: v, g: p, b: q)
        }
    }

    var hsb: (h: Double, s: Double, b: Double) {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let delta = maxC - minC
        let brightness = maxC
        let saturation = maxC > 0.0001 ? delta / maxC : 0
        var hue: Double = 0
        if delta > 0.0001 {
            if maxC == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxC == g {
                hue = ((b - r) / delta) + 2
            } else {
                hue = ((r - g) / delta) + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        return (hue, saturation, brightness)
    }

    func tuned(saturationScale: Double, brightnessTarget: Double) -> AmbientRGB {
        let (h, s, v) = hsb
        let newS = min(0.86, max(0.28, s * saturationScale))
        let newB = min(0.44, max(0.09, v * 0.45 + brightnessTarget * 0.55))
        return AmbientRGB(hue: h, saturation: newS, brightness: newB)
    }
}

private enum CoverPaletteExtractor {
    private struct Bucket {
        var rSum: Double = 0
        var gSum: Double = 0
        var bSum: Double = 0
        var weightSum: Double = 0
    }

    /// 从 16×16 RGBA8 像素缓冲按色相分桶提取主色，并调整饱和度与亮度生成适合白色歌词前景的 9 色网格。
    static func extractMeshPalette(from rgba: [UInt8]) -> [AmbientRGB] {
        var hueBuckets = Array(repeating: Bucket(), count: 12)
        var neutral = Bucket()

        let pixelCount = rgba.count / 4
        for idx in 0..<pixelCount {
            let offset = idx * 4
            let a = Double(rgba[offset + 3]) / 255.0
            if a < 0.25 { continue }
            let r = Double(rgba[offset]) / 255.0 / a
            let g = Double(rgba[offset + 1]) / 255.0 / a
            let b = Double(rgba[offset + 2]) / 255.0 / a

            let rgb = AmbientRGB(r: r, g: g, b: b)
            let (h, s, v) = rgb.hsb
            if v < 0.07 || (v > 0.94 && s < 0.12) { continue }

            let weight = (0.30 + s * 1.65) * (0.45 + min(v, 0.85))
            if s < 0.14 {
                neutral.rSum += rgb.r * weight
                neutral.gSum += rgb.g * weight
                neutral.bSum += rgb.b * weight
                neutral.weightSum += weight
            } else {
                let bucketIndex = min(11, Int(h * 12.0))
                hueBuckets[bucketIndex].rSum += rgb.r * weight
                hueBuckets[bucketIndex].gSum += rgb.g * weight
                hueBuckets[bucketIndex].bSum += rgb.b * weight
                hueBuckets[bucketIndex].weightSum += weight
            }
        }

        let ranked = hueBuckets
            .enumerated()
            .filter { $0.element.weightSum > 0.01 }
            .sorted { $0.element.weightSum > $1.element.weightSum }

        var chosenIndices: [Int] = []
        var seeds: [AmbientRGB] = []

        for (bucketIndex, bucket) in ranked {
            // 优先挑选色相间隔足够的主色，避免 3×3 网格退化成单色。
            let tooClose = chosenIndices.contains { existing in
                let dist = abs(existing - bucketIndex)
                return min(dist, 12 - dist) <= 1
            }
            if tooClose && seeds.count >= 2 { continue }
            let avg = AmbientRGB(
                r: bucket.rSum / bucket.weightSum,
                g: bucket.gSum / bucket.weightSum,
                b: bucket.bSum / bucket.weightSum
            )
            seeds.append(avg)
            chosenIndices.append(bucketIndex)
            if seeds.count == 4 { break }
        }

        if seeds.isEmpty, neutral.weightSum > 0.01 {
            let avg = AmbientRGB(
                r: neutral.rSum / neutral.weightSum,
                g: neutral.gSum / neutral.weightSum,
                b: neutral.bSum / neutral.weightSum
            )
            seeds.append(avg)
        }

        if seeds.isEmpty {
            seeds = [AmbientRGB(r: 0.18, g: 0.16, b: 0.24)]
        }

        while seeds.count < 4 {
            let base = seeds[seeds.count - 1]
            let (h, s, v) = base.hsb
            let shifted = AmbientRGB(
                hue: (h + 0.08 * Double(seeds.count)).truncatingRemainder(dividingBy: 1.0),
                saturation: max(0.26, s * 0.88),
                brightness: max(0.14, v * 0.82)
            )
            seeds.append(shifted)
        }

        let primary = seeds[0]
        let secondary = seeds[1]
        let tertiary = seeds[2]
        let quaternary = seeds[3]

        return [
            primary.tuned(saturationScale: 1.18, brightnessTarget: 0.26),
            secondary.tuned(saturationScale: 1.24, brightnessTarget: 0.30),
            tertiary.tuned(saturationScale: 1.10, brightnessTarget: 0.20),
            secondary.tuned(saturationScale: 1.15, brightnessTarget: 0.24),
            primary.tuned(saturationScale: 1.30, brightnessTarget: 0.34),
            quaternary.tuned(saturationScale: 1.14, brightnessTarget: 0.22),
            tertiary.tuned(saturationScale: 0.95, brightnessTarget: 0.12),
            primary.tuned(saturationScale: 1.05, brightnessTarget: 0.16),
            quaternary.tuned(saturationScale: 0.90, brightnessTarget: 0.10),
        ]
    }
}

private actor CoverPaletteCache {
    static let shared = CoverPaletteCache()

    private var storage: [String: [AmbientRGB]] = [:]
    private var order: [String] = []
    private let capacity = 64

    func palette(for url: URL) -> [AmbientRGB]? {
        storage[url.absoluteString]
    }

    func store(_ palette: [AmbientRGB], for url: URL) {
        let key = url.absoluteString
        if storage[key] == nil {
            order.append(key)
            if order.count > capacity {
                let oldest = order.removeFirst()
                storage.removeValue(forKey: oldest)
            }
        }
        storage[key] = palette
    }
}
