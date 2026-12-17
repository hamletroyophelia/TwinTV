import AppKit
import Observation
import SwiftUI
import Synchronization

/// 一个 sRGB 颜色（0–255），用来在测试里实测对比度。
struct RGB: Sendable, Equatable {
    var r: Double, g: Double, b: Double

    init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// WCAG 2.1 的相对亮度。
    var luminance: Double {
        func channel(_ v: Double) -> Double {
            let c = v / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }

    /// WCAG 2.1 对比度，1（相同）到 21（黑白）。
    func contrast(with other: RGB) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// 以 `alpha` 的不透明度叠在 `background` 上的结果。
    func blended(over background: RGB, alpha: Double) -> RGB {
        RGB(
            r * alpha + background.r * (1 - alpha), g * alpha + background.g * (1 - alpha),
            b * alpha + background.b * (1 - alpha))
    }
}

/// 三套外观：浅色、深色、暗夜。暗夜是“系统的深色配色方案 + 纯黑的调色板”，适合夜间和 OLED 屏。
enum TwinAppearance: CaseIterable, Sendable {
    case light, dark, night
}

/// 暗夜开关（设置 › 通用 › 外观 › 暗夜）。
/// 通过 `ObservationRegistrar` 暴露给 SwiftUI：视图读取 `TwinTheme` 动态色时自动订阅暗夜切换，
/// 深色 ↔ 暗夜原地切换到暗夜版 Color 实例，不再需要重建 `MainView`（不中断播放）。
enum TwinThemeMode {
    private final class Store: Observable, @unchecked Sendable {
        let registrar = ObservationRegistrar()
        let storage = Mutex<Bool>(false)
        var night: Bool { storage.withLock { $0 } }
    }

    private static let store = Store()

    /// 外观设置值：0 跟随系统、1 浅色、2 深色、3 暗夜。
    static let nightSetting = 3

    static func isNight(setting: Int) -> Bool { setting == nightSetting }

    static var night: Bool {
        store.registrar.access(store, keyPath: \.night)
        return store.night
    }

    static func set(night: Bool) {
        let changed = store.storage.withLock { $0 != night }
        guard changed else { return }
        store.registrar.withMutation(of: store, keyPath: \.night) {
            store.storage.withLock { $0 = night }
        }
    }

    /// 按外观设置值套用（见 TwinTVApp.body）。
    static func apply(setting: Int) { set(night: isNight(setting: setting)) }

    /// 系统给的是深色还是浅色外观 → 实际用哪一套颜色。浅色外观下暗夜开关不起作用。
    static func appearance(isDark: Bool) -> TwinAppearance {
        isDark ? (night ? .night : .dark) : .light
    }

    static func appearance(_ appearance: NSAppearance) -> TwinAppearance {
        self.appearance(isDark: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    }
}

/// 随外观变化的不透明度（淡底在越暗的背景上要越明显一点才看得出层次）。
struct DynamicAlpha: Sendable {
    var light: Double, dark: Double, night: Double

    func resolved(_ appearance: TwinAppearance) -> Double {
        switch appearance {
        case .light: light
        case .dark: dark
        case .night: night
        }
    }

    /// 主文字色（浅色下黑、深色下白）乘这个不透明度。
    var overlay: Color { overlay(night: false) }

    func overlay(night useNight: Bool) -> Color {
        let alpha = self
        return Color(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let resolved: TwinAppearance = isDark ? (useNight ? .night : .dark) : .light
                return (resolved == .light ? NSColor.black : NSColor.white).withAlphaComponent(alpha.resolved(resolved))
            })
    }

    var overlayPair: (standard: Color, night: Color) { (overlay(night: false), overlay(night: true)) }
}

/// 随外观变化的颜色：浅色、深色、暗夜各一个取值（暗夜不给时同深色）。
struct DynamicRGB: Sendable {
    var light: RGB
    var dark: RGB
    var night: RGB

    init(light: RGB, dark: RGB, night: RGB? = nil) {
        self.light = light
        self.dark = dark
        self.night = night ?? dark
    }

    func resolved(_ appearance: TwinAppearance) -> RGB {
        switch appearance {
        case .light: light
        case .dark: dark
        case .night: night
        }
    }

    var color: Color { color(night: false) }

    func color(night useNight: Bool) -> Color {
        let value = self
        return Color(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let resolved: TwinAppearance = isDark ? (useNight ? .night : .dark) : .light
                let c = value.resolved(resolved)
                return NSColor(srgbRed: c.r / 255, green: c.g / 255, blue: c.b / 255, alpha: 1)
            })
    }

    var colorPair: (standard: Color, night: Color) { (color(night: false), color(night: true)) }
}

/// 调色板：文字与底色在三套外观下的取值。`TwinTheme` 从这里取，测试（ContrastTests）对它们实测对比度。
///
/// 色调：中性色不是纯灰，都带一点冷调（蓝分量略高），和玻璃、和两个品牌色放在一起更干净；
/// 深色的背景是偏冷的近黑而不是平的中灰，暗夜是纯黑、层次靠稍亮的淡底拉开。
/// 品牌色保持原值用于图形（按钮底、选中底、图标），当“文字”用时换成各外观下够深 / 够亮的变体。
enum TwinPalette {
    // 底色
    static let background = DynamicRGB(light: RGB(251, 251, 253), dark: RGB(22, 23, 26), night: RGB(0, 0, 0))
    /// 侧栏、标签栏、次一级的面。
    static let grey1 = DynamicRGB(light: RGB(242, 243, 246), dark: RGB(38, 40, 45), night: RGB(17, 18, 21))
    /// 推荐理由标签的底。
    static let yellow1 = DynamicRGB(light: RGB(253, 246, 230), dark: RGB(46, 33, 17), night: RGB(33, 23, 10))

    // 文字
    /// 次要文字。wiliwili 原值是不分外观的 (148, 153, 160)，白底上只有 2.87:1；
    /// 这里保持色相，各外观下调到在五种底（见 ContrastTests）上都 ≥ 4.5:1。
    static let fontGrey = DynamicRGB(light: RGB(98, 102, 106), dark: RGB(152, 158, 165), night: RGB(148, 153, 160))
    static let fontYellow1 = DynamicRGB(light: RGB(160, 87, 5), dark: RGB(219, 125, 19), night: RGB(217, 118, 7))
    /// 哔哩哔哩粉当文字用：浅色下压深成玫红，深色下原值已够亮。
    static let bilibiliText = DynamicRGB(light: RGB(166, 66, 99), dark: RGB(255, 112, 160), night: RGB(255, 102, 153))
    /// YouTube 红当文字用：浅色下压深，深色下提亮（纯红在近黑上发闷）。
    static let youtubeText = DynamicRGB(light: RGB(191, 38, 38), dark: RGB(255, 96, 96), night: RGB(255, 72, 72))

    // 语义色（文字与图标）
    static let success = DynamicRGB(light: RGB(33, 115, 65), dark: RGB(64, 172, 106), night: RGB(52, 166, 96))
    static let warning = DynamicRGB(light: RGB(153, 83, 5), dark: RGB(222, 130, 26), night: RGB(217, 118, 7))
    static let error = DynamicRGB(light: RGB(184, 50, 50), dark: RGB(238, 114, 114), night: RGB(234, 88, 88))

    // 阴影
    /// 阴影的颜色：浅色下是很深的冷蓝灰（不是纯黑），深色 / 暗夜下纯黑。
    static let shadow = DynamicRGB(light: RGB(22, 28, 46), dark: RGB(0, 0, 0), night: RGB(0, 0, 0))
    /// 阴影不透明度的倍数：深色背景上要更重才看得见。
    static let shadowStrength = DynamicAlpha(light: 1, dark: 1.6, night: 1.9)
    static let shadowStrengthMax = 1.9

    /// 某个层级（不透明度 `base`）的阴影在某个外观下实际的不透明度。
    static func shadowOpacity(_ base: Double, _ appearance: TwinAppearance) -> Double {
        min(1, base * shadowStrength.resolved(appearance))
    }

    // 淡底的不透明度
    static let fillAlpha = DynamicAlpha(light: 0.05, dark: 0.06, night: 0.08)
    static let fillStrongAlpha = DynamicAlpha(light: 0.07, dark: 0.09, night: 0.11)
    static let fillHoverAlpha = DynamicAlpha(light: 0.11, dark: 0.14, night: 0.17)
    static let hairlineAlpha = DynamicAlpha(light: 0.06, dark: 0.08, night: 0.11)
    /// textSoft 的不透明度。
    static let textSoftAlpha = 0.75
}

/// 颜色取自 wiliwili `utils/register_helper.cpp` 的亮色与暗色主题，跟随系统外观切换。
enum TwinTheme {
    /// color/bilibili：B 站粉 (255, 102, 153)。
    static let bilibili = Color(red: 255 / 255, green: 102 / 255, blue: 153 / 255)
    /// YouTube 红，只用于标识 YouTube 来源（侧栏分组、选中态）。
    static let youtube = Color(red: 1, green: 0.2, blue: 0.2)

    // MARK: 强调色当文字用 / 语义色
    // 动态色各缓存“标准 / 暗夜”两份实例，读取属性时访问 TwinThemeMode.night 触发 SwiftUI Observation 依赖。
    private static let _bilibiliText = TwinPalette.bilibiliText.colorPair
    private static let _youtubeText = TwinPalette.youtubeText.colorPair
    private static let _success = TwinPalette.success.colorPair
    private static let _warning = TwinPalette.warning.colorPair
    private static let _error = TwinPalette.error.colorPair
    private static let _grey1 = TwinPalette.grey1.colorPair
    private static let _fontGrey = TwinPalette.fontGrey.colorPair
    private static let _yellow1 = TwinPalette.yellow1.colorPair
    private static let _fontYellow1 = TwinPalette.fontYellow1.colorPair
    private static let _fill = TwinPalette.fillAlpha.overlayPair
    private static let _fillStrong = TwinPalette.fillStrongAlpha.overlayPair
    private static let _fillHover = TwinPalette.fillHoverAlpha.overlayPair
    private static let _hairline = TwinPalette.hairlineAlpha.overlayPair
    private static let _background = TwinPalette.background.colorPair
    private static let _shadow: (standard: Color, night: Color) = {
        func make(night useNight: Bool) -> Color {
            let rgb = TwinPalette.shadow, strength = TwinPalette.shadowStrength
            return Color(
                nsColor: NSColor(name: nil) { appearance in
                    let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    let resolved: TwinAppearance = isDark ? (useNight ? .night : .dark) : .light
                    let c = rgb.resolved(resolved)
                    // 各外观的加重倍数折进 alpha（按最大倍数归一，暗夜为 1）；调用处的层级不透明度再乘回这个最大倍数，
                    // 这样浅色下的实际不透明度正好等于层级定义的值，深色 / 暗夜按倍数加重。
                    let alpha = strength.resolved(resolved) / TwinPalette.shadowStrengthMax
                    return NSColor(srgbRed: c.r / 255, green: c.g / 255, blue: c.b / 255, alpha: min(1, alpha))
                })
        }
        return (make(night: false), make(night: true))
    }()

    /// 品牌色原值只用于图形（按钮底、选中底、图标）；写成文字时用这两个，三套外观下都读得清。
    static var bilibiliText: Color { TwinThemeMode.night ? _bilibiliText.night : _bilibiliText.standard }
    static var youtubeText: Color { TwinThemeMode.night ? _youtubeText.night : _youtubeText.standard }
    static var success: Color { TwinThemeMode.night ? _success.night : _success.standard }
    static var warning: Color { TwinThemeMode.night ? _warning.night : _warning.standard }
    static var error: Color { TwinThemeMode.night ? _error.night : _error.standard }

    /// 某个强调色对应的文字色（组件收到的是 `accent` 参数时用）。不是两个品牌色时原样返回。
    static func text(for accent: Color) -> Color {
        if accent == bilibili { return bilibiliText }
        if accent == youtube { return youtubeText }
        return accent
    }
    /// color/grey_1：侧栏与标签栏背景。
    static var grey1: Color { TwinThemeMode.night ? _grey1.night : _grey1.standard }
    /// font/grey：次要文字（UP 主、时间）。
    static var fontGrey: Color { TwinThemeMode.night ? _fontGrey.night : _fontGrey.standard }
    /// color/yellow_1 与 font/yellow_1：推荐理由标签。
    static var yellow1: Color { TwinThemeMode.night ? _yellow1.night : _yellow1.standard }
    static var fontYellow1: Color { TwinThemeMode.night ? _fontYellow1.night : _fontYellow1.standard }
    // MARK: 中性色阶
    // 都基于 Color.primary 的透明度，自动适应深浅色。界面里不再直接写 primary.opacity(x)。

    /// 淡底：内容卡片、输入框、引用块。
    static var fill: Color { TwinThemeMode.night ? _fill.night : _fill.standard }
    /// 较明显的底：胶囊按钮、占位块、悬停前的可点击区域。
    static var fillStrong: Color { TwinThemeMode.night ? _fillStrong.night : _fillStrong.standard }
    /// 悬停时的底。
    static var fillHover: Color { TwinThemeMode.night ? _fillHover.night : _fillHover.standard }
    /// 发丝线：卡片与头像的描边、分隔。
    static var hairline: Color { TwinThemeMode.night ? _hairline.night : _hairline.standard }
    /// 次一级的正文与未选中的标签文字（比 .secondary 深）。
    static let textSoft = Color.primary.opacity(TwinPalette.textSoftAlpha)
    /// 接近主文字但略轻：长段正文、悬停中的标签。
    static let textStrong = Color.primary.opacity(0.88)
    /// 图片加载前的占位底。
    static let placeholder = Color.gray.opacity(0.16)

    /// borealis 的页面背景。
    static var background: Color { TwinThemeMode.night ? _background.night : _background.standard }
    /// 阴影色（见 TwinPalette.shadow；深色下已乘上加重的倍数）。
    static var shadow: Color { TwinThemeMode.night ? _shadow.night : _shadow.standard }
    static let playerGlassTint = Color.black.opacity(0.3)
    /// 播放器浮层上的主文字与图标。
    static let playerForeground = Color.white
    /// 播放器浮层上的次要文字。
    static let playerSecondaryText = Color.white.opacity(0.72)
    /// 画面上的正文（比纯白略轻，长文字不刺眼）。
    static let playerPrimaryText = Color.white.opacity(0.85)
    /// 画面上最次要的文字与描边。
    static let playerTertiaryText = Color.white.opacity(0.6)
    /// 画面上的浅色底：胶囊、未填充的进度、按钮底。
    static let playerFill = Color.white.opacity(0.14)
    /// 压暗层（盖在画面或封面上让白字可读）：浅 / 标准 / 深。
    static let scrimLight = Color.black.opacity(0.35)
    static let scrim = Color.black.opacity(0.5)
    static let scrimStrong = Color.black.opacity(0.8)
    /// 首页右上角搜索框：亮色 #E3E5E7，文字 #18191C。
    static let searchBackground = dynamic(light: (227, 229, 231), dark: (60, 62, 64))
    static let searchText = dynamic(light: (24, 25, 28), dark: (220, 222, 224))

    private static func dynamic(light: (Int, Int, Int), dark: (Int, Int, Int)) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let c = isDark ? dark : light
                return NSColor(
                    srgbRed: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255, blue: CGFloat(c.2) / 255, alpha: 1)
            })
    }
}

/// wiliwili 的 SVG 图标（`resources/svg`，由 `build.sh` 复制进 App）；读不到时用相近的 SF Symbol 代替。
struct TwinIcon: View {
    let name: String
    let fallback: String
    var size: CGFloat = 24

    var body: some View {
        if let symbol = TwinSymbol.name(for: name) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.72, weight: .medium))
                .frame(width: size, height: size)
        } else if let image = Self.load(name) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Image(systemName: fallback)
                .font(.system(size: size * 0.8))
                .frame(width: size, height: size)
        }
    }

    /// 图标缓存：之前每次重绘（每张卡片 2–3 个图标）都从磁盘读一遍 SVG，是网格滚动时主线程的固定开销。
    /// 读不到的也记下来，不再反复找文件。只在主线程访问。
    @MainActor private static var cache: [String: NSImage?] = [:]

    @MainActor
    private static func load(_ name: String) -> NSImage? {
        if let cached = cache[name] { return cached }
        let image = read(name)
        cache[name] = .some(image)
        return image
    }

    private static func read(_ name: String) -> NSImage? {
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("svg/\(name).svg"),
            ResourcePaths.repoResources?.appendingPathComponent("svg/\(name).svg"),
        ]
        for case let url? in candidates {
            if let image = NSImage(contentsOf: url) { return image }
        }
        return nil
    }
}

/// 开发时（`swift run`）资源不在 App 包里，回退到仓库中的 Support/wiliwili。
enum ResourcePaths {
    static let repoResources: URL? = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // UI
            .deletingLastPathComponent()  // TwinTV
            .deletingLastPathComponent()  // Sources
            .deletingLastPathComponent()  // TwinTV 包
            .appendingPathComponent("Support/wiliwili")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }()
}

/// 界面图标 → 系统符号（SF Symbols）。
///
/// 之前混用四套图标：wiliwili 自带的 SVG、Lucide、Material Symbols、系统符号，线条粗细和造型各不相同。
/// 现在界面图标统一用系统符号（和工具栏、播放器控件一致，也自动跟随字重与外观）。
/// 例外：清晰度 / HDR / 杜比这类“文字徽标”系统符号里没有一致的一套，继续用原来的 SVG（返回 nil）。
enum TwinSymbol {
    private static let map: [String: String] = [
        // 播放页的操作与数据
        "lucide-thumbs-up": "hand.thumbsup", "lucide-coins": "bitcoinsign.circle", "lucide-star": "star",
        "lucide-heart": "heart", "lucide-share-2": "square.and.arrow.up", "lucide-message-circle": "bubble.left",
        "lucide-message-square-text": "text.bubble", "lucide-eye": "eye", "lucide-play": "play.rectangle",
        "lucide-clock": "clock", "lucide-calendar": "calendar", "lucide-flame": "flame", "lucide-hash": "number",
        "lucide-layout-grid": "square.grid.2x2", "lucide-users": "person.2", "lucide-download": "arrow.down.to.line",
        "lucide-check": "checkmark", "lucide-radio": "dot.radiowaves.left.and.right", "lucide-volume-x": "speaker.slash",
        // 卡片上的数据
        "widget-up": "person.crop.circle", "widget-video-danmaku": "text.bubble", "widget-video-play-count": "play.rectangle",
        // 侧栏
        "ico-home": "house", "ico-dynamic": "sparkles.rectangle.stack", "ico-mine": "person", "ico-setting": "gearshape",
        "ico-inbox": "tray",
    ]

    /// 名字以 `-activate` 结尾的是选中态：用同一个符号的实心版本。
    static func name(for icon: String) -> String? {
        if icon.hasSuffix("-activate") {
            return map[String(icon.dropLast("-activate".count))].map { $0 + ".fill" }
        }
        return map[icon]
    }
}
