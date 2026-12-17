import AppKit
import SwiftUI

/// 开源图标（Material Symbols / Material Design Icons / Lucide，经 Iconify 获取的 SVG，
/// 来源与许可见 Resources/icons/LICENSES.md）。作为模板图使用，颜色跟随 foregroundStyle。
/// 资源缺失（例如直接运行调试版）时退回 SF Symbol。
struct OpenIcon: View {
    let name: String
    var size: CGFloat = 14
    var fallback: String = "circle"

    var body: some View {
        if let symbol = TwinSymbol.name(for: name) {
            // 界面图标统一用系统符号（见 TwinSymbol）；只有清晰度这类文字徽标还走下面的 SVG。
            Image(systemName: symbol).font(.system(size: size * 0.88, weight: .medium))
                .frame(width: size, height: size)
        } else if let image = Self.image(named: name) {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: fallback).font(.system(size: size * 0.8, weight: .semibold))
                .frame(width: size, height: size)
        }
    }

    @MainActor private static var cache: [String: NSImage] = [:]
    /// 找不到的图标也记下来，不再每次重绘都去磁盘上找。
    @MainActor private static var missing: Set<String> = []

    @MainActor static func image(named name: String) -> NSImage? {
        if let cached = cache[name] { return cached }
        if missing.contains(name) { return nil }
        defer { if cache[name] == nil { missing.insert(name) } }
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("icons/\(name).svg"),
            // 开发时直接从仓库读取。
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Support/Icons/\(name).svg"),
        ].compactMap { $0 }
        for url in candidates {
            if let image = NSImage(contentsOf: url) {
                image.isTemplate = true
                cache[name] = image
                return image
            }
        }
        return nil
    }
}
