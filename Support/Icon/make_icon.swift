// 生成“双台 TwinTV”的应用图标：浅色圆角方形上两台交叠的小电视——后面红色（YouTube），前面粉色（哔哩哔哩）。
// 每台电视：圆角机身、两根天线、屏幕里一个白色播放三角。
// 用法：swift make_icon.swift <输出目录>   → 生成 AppIcon.iconset 里各尺寸的 PNG
import AppKit
import CoreGraphics

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

/// 画一台电视。rect 为机身（不含天线）。
func drawTV(_ ctx: CGContext, body rect: CGRect, top: CGColor, bottom: CGColor, scale s: CGFloat) {
    let radius = rect.width * 0.2
    // 天线
    ctx.saveGState()
    ctx.setStrokeColor(bottom)
    ctx.setLineWidth(rect.width * 0.065)
    ctx.setLineCap(.round)
    let baseY = rect.maxY - rect.height * 0.02
    ctx.move(to: CGPoint(x: rect.midX - rect.width * 0.12, y: baseY))
    ctx.addLine(to: CGPoint(x: rect.midX - rect.width * 0.26, y: rect.maxY + rect.height * 0.22))
    ctx.move(to: CGPoint(x: rect.midX + rect.width * 0.12, y: baseY))
    ctx.addLine(to: CGPoint(x: rect.midX + rect.width * 0.26, y: rect.maxY + rect.height * 0.22))
    ctx.strokePath()
    ctx.restoreGState()

    // 机身：阴影 + 渐变
    let body = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.035, color: color(0, 0, 0, 0.28))
    ctx.addPath(body)
    ctx.setFillColor(bottom)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(body)
    ctx.clip()
    let g = CGGradient(colorsSpace: nil, colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])
    ctx.restoreGState()

    // 屏幕
    let screen = rect.insetBy(dx: rect.width * 0.13, dy: rect.height * 0.17)
    let screenPath = CGPath(
        roundedRect: screen, cornerWidth: screen.width * 0.14, cornerHeight: screen.width * 0.14, transform: nil)
    ctx.addPath(screenPath)
    ctx.setFillColor(color(255, 255, 255, 0.22))
    ctx.fillPath()

    // 播放三角
    let t = screen.height * 0.5
    let c = CGPoint(x: screen.midX + t * 0.08, y: screen.midY)
    let tri = CGMutablePath()
    tri.move(to: CGPoint(x: c.x - t * 0.4, y: c.y + t * 0.5))
    tri.addLine(to: CGPoint(x: c.x - t * 0.4, y: c.y - t * 0.5))
    tri.addLine(to: CGPoint(x: c.x + t * 0.5, y: c.y))
    tri.closeSubpath()
    ctx.addPath(tri)
    ctx.setFillColor(color(255, 255, 255))
    ctx.fillPath()
}

func render(_ px: Int) -> Data? {
    let s = CGFloat(px)
    guard let ctx = CGContext(
        data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    let inset = s * 0.1
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let squircle = CGPath(roundedRect: rect, cornerWidth: rect.width * 0.225, cornerHeight: rect.width * 0.225, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.04, color: color(0, 0, 0, 0.3))
    ctx.addPath(squircle)
    ctx.setFillColor(color(250, 248, 252))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let bg = CGGradient(colorsSpace: nil, colors: [color(255, 255, 255), color(238, 234, 244)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])

    let w = rect.width * 0.5, h = w * 0.74
    // 后：YouTube 红（右上）；前：哔哩哔哩粉（左下）。
    drawTV(ctx, body: CGRect(x: rect.midX - w * 0.18, y: rect.midY - h * 0.08, width: w, height: h),
           top: color(255, 92, 92), bottom: color(220, 28, 40), scale: s)
    drawTV(ctx, body: CGRect(x: rect.midX - w * 0.84, y: rect.midY - h * 0.92, width: w, height: h),
           top: color(255, 150, 190), bottom: color(245, 90, 145), scale: s)
    ctx.restoreGState()

    guard let image = ctx.makeImage() else { return nil }
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
}

let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in sizes {
    try? render(px)?.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
}
try? render(1024)?.write(to: URL(fileURLWithPath: "\(out)/../AppIcon-1024.png"))
print("done")
