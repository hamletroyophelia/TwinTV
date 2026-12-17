import AppKit
import AVFoundation
import CoreText
import SwiftUI

/// 自定义字体与字幕外观配置（系统界面、弹幕、字幕三套独立字体 + 本地字体导入注册 + 描边/阴影/背景透明度）。
enum FontSettings {
    struct ImportedFont: Identifiable, Equatable, Sendable {
        let id: String
        let url: URL
        let familyName: String
    }

    static let supportedFontExtensions: Set<String> = ["ttf", "otf", "ttc", "dfont"]

    static var customFontsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let bundleID = Bundle.main.bundleIdentifier ?? "com.wiliwili.mac"
        return base.appendingPathComponent(bundleID, isDirectory: true).appendingPathComponent("Fonts", isDirectory: true)
    }

    /// 解析字体文件的真实字体族名。
    static func fontFamilyName(at url: URL) -> String? {
        guard let descs = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descs.first,
              let family = CTFontDescriptorCopyAttribute(first, kCTFontFamilyNameAttribute) as? String,
              !family.isEmpty
        else { return nil }
        return family
    }

    /// 扫描并向当前进程注册全部已导入的本地字体文件（启动时调用一次，导入后刷新调用）。
    @discardableResult
    static func registerImportedFonts(in directory: URL? = nil) -> [ImportedFont] {
        let dir = directory ?? customFontsDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var list: [ImportedFont] = []
        for url in files where supportedFontExtensions.contains(url.pathExtension.lowercased()) {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            let family = fontFamilyName(at: url) ?? url.deletingPathExtension().lastPathComponent
            list.append(ImportedFont(id: url.lastPathComponent, url: url, familyName: family))
        }
        return list.sorted { $0.familyName.localizedCaseInsensitiveCompare($1.familyName) == .orderedAscending }
    }

    /// 将用户选择的本地 `.ttf / .otf / .ttc` 字体文件复制到应用字体目录并立即注册生效。
    static func importFontFile(from sourceURL: URL, into directory: URL? = nil) throws -> ImportedFont {
        let ext = sourceURL.pathExtension.lowercased()
        guard supportedFontExtensions.contains(ext) else {
            throw NSError(domain: "FontSettings", code: 1, userInfo: [NSLocalizedDescriptionKey: "仅支持 .ttf、.otf、.ttc 或 .dfont 字体文件"])
        }
        let dir = directory ?? customFontsDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(sourceURL.lastPathComponent)
        if FileManager.default.fileExists(atPath: dest.path) {
            CTFontManagerUnregisterFontsForURL(dest as CFURL, .process, nil)
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: sourceURL, to: dest)
        CTFontManagerRegisterFontsForURL(dest as CFURL, .process, nil)
        let family = fontFamilyName(at: dest) ?? dest.deletingPathExtension().lastPathComponent
        return ImportedFont(id: dest.lastPathComponent, url: dest, familyName: family)
    }

    /// 移除已导入的字体文件并注销进程内注册。
    static func removeImportedFont(_ font: ImportedFont) {
        CTFontManagerUnregisterFontsForURL(font.url as CFURL, .process, nil)
        try? FileManager.default.removeItem(at: font.url)
    }
    enum SubtitleColorPreset: String, CaseIterable, Identifiable, Sendable {
        case white, yellow, cyan, green
        var id: String { rawValue }

        var title: String {
            switch self {
            case .white: "纯白"
            case .yellow: "暖黄"
            case .cyan: "冰青"
            case .green: "柔绿"
            }
        }

        var swiftUIColor: Color {
            switch self {
            case .white: .white
            case .yellow: Color(red: 1.0, green: 0.90, blue: 0.36)
            case .cyan: Color(red: 0.54, green: 0.92, blue: 1.0)
            case .green: Color(red: 0.62, green: 0.96, blue: 0.64)
            }
        }

        /// `[A, R, G, B]`（0–1），供 `kCMTextMarkupAttribute_ForegroundColorARGB` 使用。
        var argb: [Double] {
            switch self {
            case .white: [1.0, 1.0, 1.0, 1.0]
            case .yellow: [1.0, 1.0, 0.90, 0.36]
            case .cyan: [1.0, 0.54, 0.92, 1.0]
            case .green: [1.0, 0.62, 0.96, 0.64]
            }
        }
    }

    static let systemFontKey = "font.systemFamily"
    static let danmakuFontKey = "font.danmakuFamily"
    static let danmakuStrokeWidthKey = "danmaku.strokeWidth"
    static let danmakuShadowKey = "danmaku.dropShadow"
    static let subtitleFontKey = "font.subtitleFamily"
    static let subtitleFontSizeKey = "subtitle.fontSize"
    static let subtitleBgOpacityKey = "subtitle.bgOpacity"
    static let subtitleTextColorKey = "subtitle.textColor"
    static let subtitleBottomOffsetKey = "subtitle.bottomOffset"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            systemFontKey: "",
            danmakuFontKey: "",
            danmakuStrokeWidthKey: 3.5,
            danmakuShadowKey: true,
            subtitleFontKey: "",
            subtitleFontSizeKey: 18.0,
            subtitleBgOpacityKey: 0.68,
            subtitleTextColorKey: SubtitleColorPreset.white.rawValue,
            subtitleBottomOffsetKey: 0.0,
        ])
    }

    static var systemFontFamily: String {
        UserDefaults.standard.string(forKey: systemFontKey) ?? ""
    }

    static var danmakuFontFamily: String {
        UserDefaults.standard.string(forKey: danmakuFontKey) ?? ""
    }

    static var danmakuStrokeWidth: Double {
        let v = UserDefaults.standard.double(forKey: danmakuStrokeWidthKey)
        return v > 0 ? min(6.0, max(1.0, v)) : 3.5
    }

    static var danmakuShadow: Bool {
        UserDefaults.standard.object(forKey: danmakuShadowKey) as? Bool ?? true
    }

    static var subtitleFontFamily: String {
        UserDefaults.standard.string(forKey: subtitleFontKey) ?? ""
    }

    static var subtitleFontSize: Double {
        let v = UserDefaults.standard.double(forKey: subtitleFontSizeKey)
        return v > 0 ? min(32.0, max(13.0, v)) : 18.0
    }

    static var subtitleBgOpacity: Double {
        let d = UserDefaults.standard
        guard d.object(forKey: subtitleBgOpacityKey) != nil else { return 0.68 }
        return min(0.95, max(0.0, d.double(forKey: subtitleBgOpacityKey)))
    }

    static var subtitleTextColor: SubtitleColorPreset {
        SubtitleColorPreset(rawValue: UserDefaults.standard.string(forKey: subtitleTextColorKey) ?? "") ?? .white
    }

    static var subtitleBottomOffset: Double {
        let d = UserDefaults.standard
        guard d.object(forKey: subtitleBottomOffsetKey) != nil else { return 0.0 }
        return min(80.0, max(0.0, d.double(forKey: subtitleBottomOffsetKey)))
    }

    /// 生成应用于 `AVPlayerItem.textStyleRules` 的实时 WebVTT 字幕样式规则。
    static func avTextStyleRules() -> [AVTextStyleRule] {
        let sizePct = max(3.5, min(9.0, subtitleFontSize * 0.28))
        var attrs: [String: Any] = [
            kCMTextMarkupAttribute_BaseFontSizePercentageRelativeToVideoHeight as String: sizePct,
            kCMTextMarkupAttribute_ForegroundColorARGB as String: subtitleTextColor.argb,
            kCMTextMarkupAttribute_BackgroundColorARGB as String: [subtitleBgOpacity, 0.0, 0.0, 0.0],
        ]
        let family = subtitleFontFamily.trimmingCharacters(in: .whitespacesAndNewlines)
        if !family.isEmpty {
            attrs[kCMTextMarkupAttribute_FontFamilyName as String] = family
        }
        guard let rule = AVTextStyleRule(textMarkupAttributes: attrs) else { return [] }
        return [rule]
    }

    /// 已导入字体置顶，其次是常用中英文字体，其余按字母序排列。
    static func availableFontFamilies() -> [String] {
        let imported = registerImportedFonts().map(\.familyName)
        let preferred = [
            "PingFang SC", "Hiragino Sans GB", "Songti SC", "Kaiti SC", "Heiti SC",
            "SF Pro Display", "SF Pro Rounded", "Helvetica Neue", "Avenir Next", "Menlo",
        ]
        let all = Set(NSFontManager.shared.availableFontFamilies).union(imported)
        var seen = Set<String>()
        var result: [String] = []
        for name in imported + preferred where all.contains(name) && seen.insert(name).inserted {
            result.append(name)
        }
        for name in all.sorted() where seen.insert(name).inserted {
            result.append(name)
        }
        return result
    }

    /// 按自定义字体族名构造 `NSFont`（弹幕栅格化用）；空或不可用时安全回退系统字体。
    static func nsFont(family: String, size: CGFloat, weight: NSFont.Weight = .semibold) -> NSFont {
        let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let base = NSFont(name: trimmed, size: size)
            ?? NSFontManager.shared.font(withFamily: trimmed, traits: weight == .bold || weight == .semibold ? .boldFontMask : [], weight: weight == .semibold ? 7 : 5, size: size)
        {
            return base
        }
        return NSFont.systemFont(ofSize: size, weight: weight)
    }

    /// 按自定义字体族名构造 SwiftUI `Font`（字幕浮层与系统界面用）。
    static func swiftUIFont(family: String, size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return Font.custom(trimmed, size: size).weight(weight)
        }
        return Font.system(size: size, weight: weight)
    }

    /// macOS 当前屏幕显示特性摘要（Retina 倍率、ProMotion 刷新率、EDR 峰值亮度）。
    @MainActor
    static func displayCapabilitiesSummary(for screen: NSScreen? = NSScreen.main) -> String {
        guard let screen else { return "标准显示" }
        let scale = Int(screen.backingScaleFactor.rounded())
        let hz = screen.maximumFramesPerSecond
        let edr = screen.maximumPotentialExtendedDynamicRangeColorComponentValue
        var parts = [scale >= 2 ? "\(scale)× Retina" : "\(scale)× 标准"]
        if hz >= 100 {
            parts.append("\(hz)Hz ProMotion")
        } else if hz > 0 {
            parts.append("\(hz)Hz")
        }
        if edr > 1.05 {
            parts.append(String(format: "EDR %.1f×", edr))
        }
        return parts.joined(separator: " · ")
    }
}
