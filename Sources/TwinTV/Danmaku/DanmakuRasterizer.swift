import AppKit

/// 弹幕位图：把一条弹幕画成高分位图（支持自定义字体、Display P3 广色域、可调描边、柔和投影与 Type 7 多行特效弹幕），并缓存画好的结果。
///
/// - 先 `measure` 再 `raster`：排布只需要宽度，没有空行要丢弃的弹幕不画（密集时这是大多数）；
/// - 相同内容、颜色、字号、字体、描边、阴影与屏幕倍率的弹幕只画一次；
/// - 字体按「字体名 + 字号」复用，不每条新建。
///
/// 只在主线程用（弹幕层的每帧回调里）。
final class DanmakuRasterizer {
    struct Raster {
        let cgImage: CGImage?
        let size: CGSize
        let scale: CGFloat
    }

    /// 每帧复用的弹幕样式快照，避免在热路径中对每条弹幕重复查询 `UserDefaults`。
    struct Style: Equatable, Sendable {
        let fontFamily: String
        let strokeWidth: Double
        let strokeKey: Int
        let shadow: Bool

        init(fontFamily: String, strokeWidth: Double, shadow: Bool) {
            self.fontFamily = fontFamily
            self.strokeWidth = strokeWidth
            self.strokeKey = Int((strokeWidth * 10).rounded())
            self.shadow = shadow
        }

        static func current() -> Style {
            Style(
                fontFamily: FontSettings.danmakuFontFamily,
                strokeWidth: FontSettings.danmakuStrokeWidth,
                shadow: FontSettings.danmakuShadow)
        }
    }

    private final class Box {
        let raster: Raster
        init(_ raster: Raster) { self.raster = raster }
    }

    private let cache = NSCache<NSString, Box>()
    private var fonts: [String: NSFont] = [:]
    private var measureAttrs: [String: [NSAttributedString.Key: Any]] = [:]
    /// macOS 广色域 Display P3 渲染，彩色弹幕在 Retina 屏上更通透。
    private static let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpace(name: CGColorSpace.sRGB)!
    private static let pad: CGFloat = 4

    /// 实际画过的次数（测试用）。
    private(set) var drawCount = 0

    init(byteLimit: Int = 24 << 20, countLimit: Int = 512) {
        cache.totalCostLimit = byteLimit
        cache.countLimit = countLimit
    }

    /// 这条弹幕的点数字号：基准字号 × 弹幕自带的字号倍数，取到 0.5 点，避免浮点误差让缓存键不同。
    static func pointSize(_ item: DanmakuItem, base: CGFloat) -> CGFloat {
        (base * CGFloat(item.fontScale) * 2).rounded() / 2
    }

    private func resolvedFamily(for item: DanmakuItem, style: Style) -> String {
        if let specialFont = item.special?.fontFamily, !specialFont.isEmpty {
            return specialFont
        }
        return style.fontFamily
    }

    private func key(_ item: DanmakuItem, points: CGFloat, scale: CGFloat, style: Style) -> NSString {
        let family = resolvedFamily(for: item, style: style)
        let outline = item.special?.outline ?? true
        let stroke = outline ? style.strokeKey : 0
        let shadow = style.shadow ? 1 : 0
        return "\(points)|\(scale)|\(item.color & 0xFFFFFF)|\(family)|\(stroke)|\(shadow)|\(item.text)" as NSString
    }

    private func font(for item: DanmakuItem, points: CGFloat, style: Style) -> (font: NSFont, attrs: [NSAttributedString.Key: Any]) {
        let family = resolvedFamily(for: item, style: style)
        let cacheKey = "\(family)|\(points)"
        if let f = fonts[cacheKey], let attrs = measureAttrs[cacheKey] { return (f, attrs) }
        if fonts.count > 48 {
            fonts.removeAll(keepingCapacity: true)
            measureAttrs.removeAll(keepingCapacity: true)
        }
        let f = FontSettings.nsFont(family: family, size: points, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: f]
        fonts[cacheKey] = f
        measureAttrs[cacheKey] = attrs
        return (f, attrs)
    }

    /// 缓存里已经画好的位图。
    func cached(_ item: DanmakuItem, base: CGFloat, scale: CGFloat, style: Style? = nil) -> Raster? {
        let resolved = style ?? .current()
        return cache.object(forKey: key(item, points: Self.pointSize(item, base: base), scale: scale, style: resolved))?.raster
    }

    /// 只量尺寸（点），不画。
    func measure(_ item: DanmakuItem, base: CGFloat, style: Style? = nil) -> CGSize {
        let resolved = style ?? .current()
        let (_, attrs) = font(for: item, points: Self.pointSize(item, base: base), style: resolved)
        let size = (item.text as NSString).size(withAttributes: attrs)
        return CGSize(width: ceil(size.width + Self.pad * 2), height: ceil(size.height + Self.pad * 2))
    }

    /// 取位图：缓存里有就直接用，否则画一张并放进缓存。
    func raster(
        _ item: DanmakuItem,
        base: CGFloat,
        scale: CGFloat,
        measuredSize: CGSize? = nil,
        style: Style? = nil
    ) -> Raster {
        let resolved = style ?? .current()
        let points = Self.pointSize(item, base: base)
        let key = key(item, points: points, scale: scale, style: resolved)
        if let hit = cache.object(forKey: key) { return hit.raster }
        let raster = draw(item, points: points, scale: scale, measuredSize: measuredSize, style: resolved)
        let cost = Int(raster.size.width * scale) * Int(raster.size.height * scale) * 4
        cache.setObject(Box(raster), forKey: key, cost: cost)
        return raster
    }

    /// 深色文字（亮度 < 60000/1000）用白色描边，其余用黑色描边，配合可调描边与柔和投影提升 Retina 清晰度。
    private func draw(
        _ item: DanmakuItem,
        points: CGFloat,
        scale: CGFloat,
        measuredSize: CGSize?,
        style: Style
    ) -> Raster {
        drawCount += 1
        let (f, attrs) = font(for: item, points: points, style: style)
        let r = (item.color >> 16) & 0xFF, g = (item.color >> 8) & 0xFF, b = item.color & 0xFF
        let fill = NSColor(displayP3Red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        let dark = r * 299 + g * 587 + b * 114 < 60000
        let border = dark ? NSColor.white.withAlphaComponent(0.85) : NSColor.black.withAlphaComponent(0.68)
        let showOutline = item.special?.outline ?? true
        let strokeWidth = CGFloat(style.strokeWidth)

        var fillAttrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: fill]
        if style.shadow {
            let shadow = NSShadow()
            shadow.shadowColor = dark ? NSColor.white.withAlphaComponent(0.45) : NSColor.black.withAlphaComponent(0.65)
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowBlurRadius = 2.5
            fillAttrs[.shadow] = shadow
        }
        let strokeAttrs: [NSAttributedString.Key: Any] = [
            .font: f,
            .strokeColor: border,
            .strokeWidth: strokeWidth,
        ]
        let text = item.text as NSString
        let pad = Self.pad
        let size: CGSize
        if let measuredSize {
            size = measuredSize
        } else {
            let textSize = text.size(withAttributes: attrs)
            size = CGSize(width: ceil(textSize.width + pad * 2), height: ceil(textSize.height + pad * 2))
        }

        let pixelsWide = Int(size.width * scale), pixelsHigh = Int(size.height * scale)
        guard pixelsWide > 0, pixelsHigh > 0,
            let ctx = CGContext(
                data: nil, width: pixelsWide, height: pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0,
                space: Self.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return Raster(cgImage: nil, size: size, scale: scale) }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setShouldSmoothFonts(true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        if showOutline {
            text.draw(at: CGPoint(x: pad, y: pad), withAttributes: strokeAttrs)
        }
        text.draw(at: CGPoint(x: pad, y: pad), withAttributes: fillAttrs)
        NSGraphicsContext.restoreGraphicsState()
        return Raster(cgImage: ctx.makeImage(), size: size, scale: scale)
    }
}
