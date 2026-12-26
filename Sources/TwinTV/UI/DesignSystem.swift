import AppKit
import SwiftUI

// 统一的界面规范：圆角、字号、间距与玻璃效果。B 站与 YouTube 的所有页面都只从这里取值，
// 不在各个视图里各写一份，保证两个来源的界面风格一致。

/// 圆角。外层容器的圆角大于内层，内外差约等于内边距（同心圆角）。
enum TwinRadius {
    // 只有四档：4 / 8 / 12 / 20，相邻两档至少差一半，一眼分得出来。
    // 下面按用途起的名字保留（调用处读起来有意义），但同一档的名字取同一个值。

    /// 20：浮动侧栏与侧边面板。
    static let panel: CGFloat = 20
    /// 12：卡片、播放器、视频封面、面板里的分组。
    static let card: CGFloat = 12
    static let player: CGFloat = card
    static let cover: CGFloat = card
    /// 8：输入框、按钮等控件，缩略图、引用块。
    static let control: CGFloat = 8
    static let small: CGFloat = control
    /// 4：小标签、角标、等级徽章。
    static let badge: CGFloat = 4
    static let tiny: CGFloat = badge
}

/// 字号层级。中文由系统自动用苹方，数字用等宽数字避免跳动。
enum TwinFont {
    static var pageTitle: Font { Font.system(size: 22 * TwinTextScale.current, weight: .bold) }
    static var videoTitle: Font { Font.system(size: 19 * TwinTextScale.current, weight: .semibold) }
    static var sectionTitle: Font { Font.system(size: 14 * TwinTextScale.current, weight: .semibold) }
    static var tab: Font { Font.system(size: 14 * TwinTextScale.current, weight: .semibold) }
    static var subTab: Font { Font.system(size: 13 * TwinTextScale.current, weight: .medium) }
    static var cardTitle: Font { Font.system(size: 13.5 * TwinTextScale.current, weight: .medium) }
    static var body: Font { Font.system(size: 13 * TwinTextScale.current) }
    /// 辅助正文：说明、列表里的次要行。
    static var small: Font { Font.system(size: 12 * TwinTextScale.current) }
    /// 按钮与胶囊上的文字。
    static var label: Font { Font.system(size: 12 * TwinTextScale.current, weight: .medium) }
    static var meta: Font { Font.system(size: 11.5 * TwinTextScale.current) }
    static var caption: Font { Font.system(size: 11 * TwinTextScale.current) }
    static var stat: Font { Font.system(size: 11.5 * TwinTextScale.current, weight: .medium).monospacedDigit() }

    /// 字号阶梯。需要自己指定字重 / 等宽 / 圆体时用 `.system(size: TwinFont.Size.small, weight: …)`，
    /// 不直接写数字。17 以上的大字（页标题、占位图标）是个别场合，各自写。
    enum Size {
        /// 最小的角标（等级徽章）。
        static var nano: CGFloat { 8 * TwinTextScale.current }
        /// 角标、徽章。
        static var micro: CGFloat { 9 * TwinTextScale.current }
        /// 侧栏图标下的小字、紧凑标签。
        static var tiny: CGFloat { 10 * TwinTextScale.current }
        /// 说明文字。
        static var caption: CGFloat { 11 * TwinTextScale.current }
        /// 元信息（UP 主、时间、数据）。
        static var meta: CGFloat { 11.5 * TwinTextScale.current }
        /// 辅助正文、按钮文字。
        static var small: CGFloat { 12 * TwinTextScale.current }
        /// 正文。
        static var body: CGFloat { 13 * TwinTextScale.current }
        /// 卡片标题。
        static var cardTitle: CGFloat { 13.5 * TwinTextScale.current }
        /// 标签、小节标题。
        static var lead: CGFloat { 14 * TwinTextScale.current }
        /// 面板标题。
        static var large: CGFloat { 15 * TwinTextScale.current }
        /// 图标按钮里的符号。
        static var title: CGFloat { 16 * TwinTextScale.current }
    }
}

/// 阴影层级。离内容越远的东西阴影越大越深；同一层级的元素用同一组参数。
enum TwinShadow {
    /// 贴着内容的小浮起：提示条、旧系统上的玻璃。
    case raised
    /// 内容卡片被抬起：播放器卡片、悬停中的视频卡片。
    case card
    /// 浮在画面上的小控件：播放器里的胶囊、按钮、缩略图。
    case floating
    /// 盖在画面上的大面板：控制条、设置面板、结束页。
    case overlay

    var opacity: Double {
        switch self {
        case .raised: 0.12
        case .card: 0.18
        case .floating: 0.24
        case .overlay: 0.30
        }
    }

    var radius: CGFloat {
        switch self {
        case .raised: 8
        case .card: 14
        case .floating: 8
        case .overlay: 18
        }
    }

    var y: CGFloat {
        switch self {
        case .raised: 3
        case .card: 7
        case .floating: 3
        case .overlay: 8
        }
    }
}

extension View {
    /// 按层级加阴影；`active` 为 false 时没有阴影（悬停才出现的阴影用它，可参与动画）。
    /// 颜色不是纯黑：浅色下带一点冷调（和中性色同一个方向），纯黑阴影压在冷白的背景上会发脏。
    /// 深色 / 暗夜下阴影几乎看不见，所以加重；那两套外观的层次主要靠“更亮一档的面”（fill / fillStrong）来表达。
    func twinShadow(_ level: TwinShadow, active: Bool = true) -> some View {
        shadow(
            color: TwinTheme.shadow.opacity(active ? min(1, level.opacity * TwinPalette.shadowStrengthMax) : 0), radius: active ? level.radius : 0,
            y: active ? level.y : 0)
    }
}

/// 间距。
enum TwinSpacing {
    /// 页面左右边距。
    static let page: CGFloat = 24
    /// 网格卡片之间。
    static let grid: CGFloat = 18
    /// 浮动容器离窗口边缘。
    static let inset: CGFloat = 10
    /// 顶部给红绿灯与标题栏留出的高度。
    static let titleBar: CGFloat = 38

    // 通用阶梯（4 的倍数）。新写的和改动到的界面用这几档，不再写任意数字；
    // 数值正好落在阶梯上的写法已全部换成这几档（DesignTokenLintTests 会拦住再写死的）；
    // 阶梯之外的数值（10、14、6……）还是写死的，改它们会改变布局，逐个页面看过再换。
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    /// 10：行内元素之间、紧凑列表的行距（界面里用得最多的一个值）。
    static let sPlus: CGFloat = 10
    static let m: CGFloat = 12
    /// 14：卡片内边距、分组之间。
    static let mPlus: CGFloat = 14
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
}

private struct TwinGlassSurface<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    let interactive: Bool
    let tint: Color?

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(tint ?? .clear, in: shape)
                .background(TwinTheme.grey1, in: shape)
                .overlay(shape.stroke(TwinTheme.hairline, lineWidth: 1).allowsHitTesting(false))
        } else if #available(macOS 26, *) {
            let glass: Glass = interactive ? .regular.interactive() : .regular
            content.glassEffect(tint.map { glass.tint($0) } ?? glass, in: shape)
        } else {
            // 旧系统没有 Liquid Glass：毛玻璃 + 顶部高光描边 + 很淡的投影，尽量接近“浮在内容上”的层次。
            content.background(.regularMaterial, in: shape)
                .background(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(Color.clear), in: shape)
                .overlay(shape.fill(TwinFinish.sheen(0.16, reach: 0.42)).allowsHitTesting(false))
                .overlay(
                    shape.stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.36), TwinTheme.fill], startPoint: .top,
                            endPoint: .bottom), lineWidth: 0.6)
                )
                .twinShadow(.raised)
        }
    }
}

extension View {
    /// 玻璃效果随系统的“降低透明度”设置切换到不透明表面。
    func twinGlass(in shape: some Shape, interactive: Bool = false, tint: Color? = nil) -> some View {
        modifier(TwinGlassSurface(shape: shape, interactive: interactive, tint: tint))
    }

    /// 把相邻的玻璃元素放进同一个容器（macOS 26 起）：它们共用一次背景采样（更省），
    /// 靠近到 `spacing` 以内时边缘会像液体一样融合，出现 / 消失时互相形变。
    @ViewBuilder
    func twinGlassGroup(spacing: CGFloat = 10) -> some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else {
            self
        }
    }

    /// 带平台色的玻璃（侧栏、标签栏）：颜色很淡，只是让人感觉到现在在哪个平台。可在“设置 › 通用”里关。
    func twinTintedGlass(in shape: some Shape, accent: Color, interactive: Bool = false) -> some View {
        let on = UserDefaults.standard.object(forKey: GeneralSettings.glassTintKey) as? Bool ?? true
        return twinGlass(in: shape, interactive: interactive, tint: on ? accent.opacity(0.10) : nil)
    }

    /// 隔离玻璃效果（用于紧邻视频画面的播放页右侧面板及内嵌标签栏）：
    /// 不使用 Liquid Glass 的广域边缘采样（彻底消除左侧视频/弹幕颜色折射到右侧边缘的彩虹现象），
    /// 通过受控中性半透明底 + 柔和顶部光泽渐变 + 顶部高光玻璃描边 + 轻投影，在浅色 / 深色 / 暗夜外观下提供统一的玻璃质感。
    func twinFrostedGlass(in shape: some InsettableShape, tint: Color? = nil) -> some View {
        self
            .background {
                ZStack {
                    shape.fill(TwinTheme.grey1.opacity(0.94))
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.16), Color.clear, Color.black.opacity(0.04)],
                            startPoint: .top, endPoint: .bottom))
                    if let tint { shape.fill(tint) }
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.42), TwinTheme.hairline, TwinTheme.hairline],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.75)
            )
            .twinShadow(.raised)
    }

    /// 内容层的卡片底板——列表行、信息块、面板里的分组都用这一个。
    /// 按系统的分层：玻璃只用在浮在内容上面的控件层，内容本身用实色淡底，不然玻璃叠玻璃既花又费性能。
    /// `border`：独立的卡片带发丝线描边；嵌在面板里的分组不带。
    func twinSurface(radius: CGFloat = TwinRadius.player, border: Bool = true) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(TwinTheme.fill, in: shape)
            .overlay(shape.strokeBorder(TwinTheme.hairline.opacity(border ? 1 : 0), lineWidth: 0.5))
    }

    /// 纯图标按钮：悬停提示与无障碍标签用同一句话（VoiceOver 才念得出这个按钮是什么）。
    /// 标签取提示里括号前的部分——“返回（Esc）”念作“返回”。
    @ViewBuilder
    func twinIconLabel(_ text: String) -> some View {
        if text.isEmpty {
            self
        } else {
            let name = text.split(whereSeparator: { "（(：:".contains($0) }).first.map(String.init) ?? text
            self.help(text).accessibilityLabel(name)
        }
    }

    /// 内容滚到顶栏下面时的柔和渐隐（macOS 26 的滚动边缘效果），玻璃顶栏下的文字不会和内容搅在一起。
    @ViewBuilder
    func twinScrollEdge() -> some View {
        if #available(macOS 26, *) {
            self.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }
}

/// 图标按钮（返回、刷新、播放器控件等所有纯图标的按钮都用它）。两种外观：
/// - `.glass`：圆形玻璃底，用在页面上（顶栏、列表行）；
/// - `.onMedia`：没有自己的底，用在播放器的玻璃面板和画面上，可以有“激活”（强调色）和“加大”（主要操作）两个状态。
/// 悬停提示同时是无障碍标签。
struct TwinIconButton: View {
    enum Style {
        case glass
        case onMedia
    }

    let systemImage: String
    var size: CGFloat = 32
    var help: String = ""
    var style: Style = .glass
    /// 只对 `.onMedia`：加大（播放 / 暂停这类主要操作）。
    var emphasized = false
    /// 只对 `.onMedia`：激活时图标用强调色。
    var active = false
    var accent: Color = TwinTheme.bilibili
    let action: () -> Void

    var body: some View {
        switch style {
        case .glass:
            Button(action: action) {
                Image(systemName: systemImage)
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .frame(width: size, height: size)
                    .contentShape(Circle())
            }
            .buttonStyle(.twinPress)
            .twinGlass(in: Circle(), interactive: true)
            .twinIconLabel(help)
        case .onMedia:
            Button(action: action) {
                Image(systemName: systemImage)
                    .font(.system(size: emphasized ? 20 : TwinFont.Size.title, weight: .medium))
                    .foregroundStyle(active ? Color.white : TwinTheme.playerForeground)
                    .frame(width: emphasized ? 36 : 30, height: emphasized ? 36 : 30)
                    .onMediaHoverDisc(diameter: emphasized ? 34 : 28, visible: !active)
                    .onMediaAccentCircle(active: active, accent: accent, diameter: emphasized ? 34 : 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.twinIcon)
            .twinIconLabel(help)
        }
    }

    /// 播放器里的图标按钮。
    static func onMedia(
        systemImage: String, help: String, emphasized: Bool = false, active: Bool = false,
        accent: Color = TwinTheme.bilibili, action: @escaping () -> Void
    ) -> TwinIconButton {
        TwinIconButton(
            systemImage: systemImage, help: help, style: .onMedia, emphasized: emphasized, active: active, accent: accent,
            action: action)
    }
}

/// 页面左上角的返回按钮，所有覆盖式页面（播放页、搜索、消息）共用；Esc 同样返回。
struct TwinBackButton: View {
    let action: () -> Void
    var body: some View {
        TwinIconButton(systemImage: "chevron.left", help: "返回（Esc）", action: action)
    }
}

/// 统一的标签栏：选中项是粉色文字加淡粉色胶囊底，整组放在玻璃胶囊里。
/// 首页、热门、我的、搜索、播放页侧栏、消息与 YouTube 都用它。
struct TwinTabBar<T: Hashable>: View {
    let tabs: [T]
    @Binding var selection: T
    let title: KeyPath<T, String>
    var compact = false
    /// 选中色：哔哩页面粉色，YouTube 页面红色。
    var accent: Color = TwinTheme.bilibili
    /// 紧邻视频画面或嵌在玻璃面板内时开启：使用不折射邻近画面的隔离玻璃。
    var frosted = false
    @Namespace private var pill
    @State private var hovered: T?

    var body: some View {
        let content = HStack(spacing: 2) {
            ForEach(tabs, id: \.self) { tab in
                let selected = tab == selection
                Button {
                    withAnimation(TwinMotion.quick) { selection = tab }
                } label: {
                    Text(tab[keyPath: title])
                        .font(compact ? TwinFont.subTab : TwinFont.tab)
                        .foregroundStyle(selected ? TwinTheme.text(for: accent) : TwinTheme.textSoft)
                        .padding(.horizontal, compact ? 10 : 13)
                        .padding(.vertical, compact ? 5 : 7)
                        .background {
                            if selected {
                                ZStack {
                                    Capsule().fill(accent.opacity(0.16))
                                    Capsule().fill(TwinFinish.sheen(0.22, reach: 0.7))
                                    Capsule().strokeBorder(
                                        LinearGradient(
                                            colors: [accent.opacity(0.45), accent.opacity(0.12)],
                                            startPoint: .top, endPoint: .bottom),
                                        lineWidth: 0.6)
                                }
                                .matchedGeometryEffect(id: "pill", in: pill)
                            } else if hovered == tab {
                                Capsule().fill(TwinTheme.fillStrong)
                                    .overlay(Capsule().fill(TwinFinish.sheen(0.12)))
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.twinPress)
                .onHover { inside in
                    if inside { hovered = tab } else if hovered == tab { hovered = nil }
                }
            }
        }
        .animation(TwinMotion.hover, value: hovered)
        .padding(3)

        if frosted {
            content.twinFrostedGlass(in: Capsule())
        } else {
            content.twinTintedGlass(in: Capsule(), accent: accent)
        }
    }
}

/// 统一的排序 / 筛选菜单：玻璃胶囊按钮，显示当前选项，点开是选项列表（搜索、UP 主空间、播放页投稿等共用）。
struct TwinFilterMenu<T: Hashable>: View {
    let systemImage: String
    let options: [T]
    @Binding var selection: T
    let title: KeyPath<T, String>

    var body: some View {
        Menu {
            Picker("", selection: $selection) {
                ForEach(options, id: \.self) { Text($0[keyPath: title]).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: systemImage).font(.system(size: TwinFont.Size.caption, weight: .semibold))
                Text(selection[keyPath: title]).font(.system(size: TwinFont.Size.small, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: TwinFont.Size.micro, weight: .bold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, TwinSpacing.m)
            .frame(height: 28)
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .twinGlass(in: Capsule(), interactive: true)
    }
}

// MARK: - 动效

/// 统一的动画节奏。各处不再各写时长：切换类用 quick，布局变化用 standard，整页进出用 page。
/// 系统打开“减弱动态效果”时，位移类过渡退化为淡入淡出。
enum TwinMotion {
    /// 悬停、按下等即时反馈。
    static let hover = Animation.easeOut(duration: 0.14)
    /// 内容淡入（图片加载完成、骨架屏换成内容）。
    static let fade = Animation.easeOut(duration: 0.18)
    /// 标签、胶囊、开关等小范围切换。
    static let quick = Animation.snappy(duration: 0.22, extraBounce: 0)
    /// 列表与布局变化。
    static let standard = Animation.snappy(duration: 0.3, extraBounce: 0)
    /// 整页进出（播放页、搜索、UP 空间）。
    static let page = Animation.spring(response: 0.34, dampingFraction: 0.92)

    // 播放器（B 站 AVPlayer 与 YouTube 嵌入播放器共用，保证两边手感一致）
    /// 浮层控件出现：要快，鼠标一动就到位。
    static let chromeInDuration: TimeInterval = 0.18
    /// 浮层控件隐藏：慢一点淡出，不抢画面。
    static let chromeOutDuration: TimeInterval = 0.35
    static let chromeIn = Animation.easeOut(duration: chromeInDuration)
    static let chromeOut = Animation.easeIn(duration: chromeOutDuration)
    /// 播放器里的即时提示（倍速、音量、跳过、中央的播放 / 暂停图标）出现。
    static let feedbackIn = Animation.easeOut(duration: 0.14)
    /// 上述提示消失。
    static let feedbackOut = Animation.easeIn(duration: 0.22)
    /// 截图缩略图等弹出的小卡片。
    static let pop = Animation.spring(response: 0.3, dampingFraction: 0.8)
    /// 聊天 / 弹幕列表新消息进入与滚动。
    static let chat = Animation.easeOut(duration: 0.22)
    /// 歌词滚动与焦点切换（Apple Music 风格柔和弹簧）。
    static let lyricSpring = Animation.spring(response: 0.48, dampingFraction: 0.86)
    /// 浮动 OSD 控制条与面板显隐。
    static let osdReveal = Animation.spring(response: 0.24, dampingFraction: 0.88)
    /// 控制条复位等 AppKit 布局动画的时长（与 quick 一致）。
    static let quickDuration: TimeInterval = 0.22

    static func chrome(visible: Bool) -> Animation { visible ? chromeIn : chromeOut }

    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

extension AnyTransition {
    /// 覆盖式页面：从右侧滑入并淡入；减弱动态效果时只淡入。
    static var twinPage: AnyTransition {
        TwinMotion.reduced
            ? .opacity
            : .asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .move(edge: .trailing).combined(with: .opacity))
    }

    /// 播放器里的提示条 / 浮层小卡片：从下方轻微上浮淡入。
    static var twinPlayerNotice: AnyTransition {
        TwinMotion.reduced ? .opacity : .opacity.combined(with: .offset(y: 8))
    }

    /// 播放器中央的操作图标（播放 / 暂停 / 快进）：放大淡出。
    static var twinPlayerFlash: AnyTransition {
        TwinMotion.reduced ? .opacity : .scale(scale: 1.2).combined(with: .opacity)
    }

    /// 内容替换（栏目、标签页）：轻微上浮淡入。
    static var twinContent: AnyTransition {
        TwinMotion.reduced ? .opacity : .opacity.combined(with: .offset(y: 6))
    }
}

/// 统一的按下反馈：轻微缩小，颜色只淡一点，字形还认得出来。卡片、胶囊、图标按钮都用它，代替没有任何反馈的 `.plain`。
struct TwinPressStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !TwinMotion.reduced ? scale : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(TwinMotion.hover, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == TwinPressStyle {
    static var twinPress: TwinPressStyle { TwinPressStyle() }
    /// 小图标按钮（播放器控件）：面积小，缩得明显一些才看得出反馈。
    static var twinIcon: TwinPressStyle { TwinPressStyle(scale: 0.88) }
    /// 大面积的卡片：缩得更少。
    static var twinCard: TwinPressStyle { TwinPressStyle(scale: 0.985) }
}

// MARK: - 通用组件

/// 控件受光：顶部一条高光，描边从上到下变暗。胶囊、圆片、玻璃退路都用这一套，质感才一致。
enum TwinFinish {
    static func sheen(_ opacity: Double, reach: CGFloat = 0.65) -> LinearGradient {
        LinearGradient(
            colors: [Color.white.opacity(opacity), Color.clear],
            startPoint: .top,
            endPoint: UnitPoint(x: 0.5, y: reach))
    }

    static func rim(top: Double, bottom: Double) -> LinearGradient {
        LinearGradient(
            colors: [Color.white.opacity(top), Color.white.opacity(bottom)],
            startPoint: .top, endPoint: .bottom)
    }
}

/// 胶囊的底色样式。标签、按钮、徽章只要是胶囊形，底色都从这里取，同一种语义各处深浅一致。
enum TwinCapsuleStyle {
    /// 中性淡底：普通标签、次要按钮、“已关注”。
    case neutral
    /// 带色淡底：选中的筛选项、话题标签、当前倍速。
    case tinted(Color)
    /// 实色底（配白字）：主要操作、徽章。
    case filled(Color)
    /// 画面上的浅色底。
    case onMedia
    /// 画面上的半透玻璃强调底（配白字）：比实心色更通透，融入深色玻璃控制条。
    case onMediaAccent(Color)
    /// 没有底（未选中的筛选项）。
    case clear

    /// 带色淡底的不透明度。
    static let tintOpacity = 0.14
    /// 画面上玻璃强调底的不透明度与高光描边。
    static let onMediaAccentFillOpacity = 0.28
    static let onMediaAccentStrokeOpacity = 0.55

    var fill: Color {
        switch self {
        case .neutral: TwinTheme.fillStrong
        case .tinted(let color): color.opacity(Self.tintOpacity)
        case .filled(let color): color
        case .onMedia: TwinTheme.playerFill
        case .onMediaAccent(let color): color.opacity(Self.onMediaAccentFillOpacity)
        case .clear: .clear
        }
    }

    /// 顶光强度。`nil` 表示不铺底（`.clear`）。
    var sheen: Double? {
        switch self {
        case .clear: nil
        case .onMedia: 0.16
        case .onMediaAccent: 0.26
        case .filled: 0.22
        case .neutral, .tinted: 0.08
        }
    }

    var rimTop: Color? {
        switch self {
        case .onMedia: Color.white.opacity(0.34)
        case .onMediaAccent(let color): color.opacity(Self.onMediaAccentStrokeOpacity)
        case .filled: Color.white.opacity(0.38)
        default: nil
        }
    }

    var rimBottom: Color? {
        switch self {
        case .onMedia: Color.white.opacity(0.08)
        case .onMediaAccent(let color): color.opacity(0.22)
        case .filled: Color.black.opacity(0.12)
        default: nil
        }
    }

    var rimWidth: CGFloat {
        if case .onMediaAccent = self { return 0.75 }
        return 0.6
    }
}

extension View {
    /// 胶囊形的底。内边距、高度、文字颜色由各处自己定，这里只统一形状、底色和受光面。
    func twinCapsule(_ style: TwinCapsuleStyle) -> some View {
        modifier(TwinCapsuleFinish(style: style))
    }

    /// 画面上的图标：悬停时出现一枚浅色圆片。激活态自己有强调底时把 `visible` 关掉。
    func onMediaHoverDisc(diameter: CGFloat = 28, visible: Bool = true) -> some View {
        modifier(OnMediaHoverDisc(diameter: diameter, visible: visible))
    }

    /// 播放器深色玻璃控制条上圆形图标的激活态：半透品牌色底 + 顶光 + 细高光描边。
    func onMediaAccentCircle(active: Bool, accent: Color, diameter: CGFloat = 28) -> some View {
        background {
            if active {
                Circle()
                    .fill(accent.opacity(TwinCapsuleStyle.onMediaAccentFillOpacity))
                    .overlay(Circle().fill(TwinFinish.sheen(0.28)).allowsHitTesting(false))
                    .overlay(
                        Circle().strokeBorder(
                            LinearGradient(
                                colors: [
                                    accent.opacity(TwinCapsuleStyle.onMediaAccentStrokeOpacity),
                                    accent.opacity(0.22),
                                ],
                                startPoint: .top, endPoint: .bottom),
                            lineWidth: 0.75)
                    )
                    .frame(width: diameter, height: diameter)
            }
        }
    }
}

private struct TwinCapsuleFinish: ViewModifier {
    let style: TwinCapsuleStyle

    func body(content: Content) -> some View {
        content
            .background {
                if let sheen = style.sheen {
                    ZStack {
                        Capsule().fill(style.fill)
                        Capsule().fill(TwinFinish.sheen(sheen))
                    }
                    .allowsHitTesting(false)
                }
            }
            .overlay {
                if let top = style.rimTop, let bottom = style.rimBottom {
                    Capsule()
                        .strokeBorder(
                            LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom),
                            lineWidth: style.rimWidth)
                        .allowsHitTesting(false)
                }
            }
    }
}

private struct OnMediaHoverDisc: ViewModifier {
    var diameter: CGFloat
    var visible: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background {
                Circle()
                    .fill(TwinTheme.playerFill)
                    .opacity(visible && hovering ? 1 : 0)
                    .frame(width: diameter, height: diameter)
                    .allowsHitTesting(false)
            }
            .onHover { hovering = $0 }
            .animation(TwinMotion.hover, value: hovering)
            .animation(TwinMotion.quick, value: visible)
    }
}

/// 统一的选择胶囊（话题、预设、筛选）：选中是实色底白字，未选中是淡灰底，悬停加深。
struct TwinChip: View {
    let title: String
    var systemImage: String?
    let selected: Bool
    var accent: Color = TwinTheme.bilibili
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage { Image(systemName: systemImage).font(.system(size: TwinFont.Size.caption, weight: .semibold)) }
                Text(title).font(TwinFont.subTab)
            }
            .foregroundStyle(selected ? Color.white : hovering ? TwinTheme.textStrong : TwinTheme.textSoft)
            .padding(.horizontal, TwinSpacing.m)
            .frame(height: 30)
            .background(
                selected ? AnyShapeStyle(accent) : AnyShapeStyle(hovering ? TwinTheme.fillHover : TwinTheme.fillStrong), in: Capsule()
            )
            .overlay {
                Capsule()
                    .fill(TwinFinish.sheen(selected ? 0.24 : 0.10))
                    .allowsHitTesting(false)
            }
            .overlay {
                if selected {
                    Capsule().strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.42), Color.black.opacity(0.12)],
                            startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.6)
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.twinPress)
        .onHover { hovering = $0 }
        .animation(TwinMotion.hover, value: hovering)
        .animation(TwinMotion.quick, value: selected)
    }
}

/// 统一的空状态 / 错误状态：图标、说明、可选的操作按钮。
struct TwinEmptyState: View {
    var systemImage = "tray"
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: TwinSpacing.m) {
            Image(systemName: systemImage).font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
            Text(message).font(TwinFont.body).foregroundStyle(TwinTheme.fontGrey).multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.bordered).controlSize(.regular)
            }
        }
        .padding(TwinSpacing.xl)
        .transition(.opacity)
    }
}

/// 骨架屏的微光：一条斜向高光从左到右循环扫过。只在可见时运行。
private struct Shimmer: ViewModifier {
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .overlay {
                GeometryReader { geo in
                    LinearGradient(
                        colors: [.clear, TwinTheme.fillStrong, .clear], startPoint: .leading, endPoint: .trailing
                    )
                    .frame(width: geo.size.width * 0.6)
                    .offset(x: phase * geo.size.width)
                }
                .allowsHitTesting(false)
            }
            .clipped()
            .onAppear {
                guard !TwinMotion.reduced else { return }
                withAnimation(.linear(duration: 1.25).repeatForever(autoreverses: false)) { phase = 1.4 }
            }
    }
}

extension View {
    func twinShimmer() -> some View { modifier(Shimmer()) }
}

/// 视频网格首次加载时的骨架屏：与真实卡片同样的列宽和比例，加载完成后内容原位出现，不跳动。
struct TwinSkeletonGrid: View {
    var count = 12
    private let columns = [GridItem(.adaptive(minimum: 230, maximum: 330), spacing: TwinSpacing.grid, alignment: .top)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: TwinSpacing.grid + 8) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 9) {
                    RoundedRectangle(cornerRadius: TwinRadius.cover, style: .continuous)
                        .fill(TwinTheme.fillStrong)
                        .aspectRatio(16 / 9, contentMode: .fit)
                    RoundedRectangle(cornerRadius: TwinRadius.badge).fill(TwinTheme.fillStrong).frame(height: 13)
                    RoundedRectangle(cornerRadius: TwinRadius.badge).fill(TwinTheme.fill).frame(width: 120, height: 11)
                }
            }
        }
        .padding(.horizontal, TwinSpacing.page)
        .padding(.top, TwinSpacing.s)
        .twinShimmer()
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 列表加载时的骨架（评论、消息这类“头像 + 几行字”的列表）：形状和真实的行一致，加载完内容原位出现，不跳动。
struct TwinSkeletonList: View {
    var rows = 6
    /// 每行左边有没有头像。
    var avatar = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<rows, id: \.self) { index in
                HStack(alignment: .top, spacing: TwinSpacing.sPlus) {
                    if avatar { Circle().fill(TwinTheme.fillStrong).frame(width: 34, height: 34) }
                    VStack(alignment: .leading, spacing: TwinSpacing.s) {
                        RoundedRectangle(cornerRadius: TwinRadius.badge).fill(TwinTheme.fillStrong).frame(width: 90, height: 11)
                        RoundedRectangle(cornerRadius: TwinRadius.badge).fill(TwinTheme.fill).frame(height: 12)
                        // 每行第二条的长度不一样，不是一排一模一样的格子。
                        RoundedRectangle(cornerRadius: TwinRadius.badge).fill(TwinTheme.fill)
                            .frame(width: [220, 150, 260, 120, 190, 240][index % 6], height: 12)
                    }
                }
                .padding(.horizontal, TwinSpacing.m)
                .padding(.vertical, TwinSpacing.sPlus)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .twinShimmer()
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityHidden(true)
    }
}

/// 播放页标题区加载时的骨架：标题、一行数据、作者行、简介卡片。
struct TwinSkeletonDetail: View {
    var body: some View {
        VStack(alignment: .leading, spacing: TwinSpacing.mPlus) {
            RoundedRectangle(cornerRadius: TwinRadius.badge).fill(TwinTheme.fillStrong).frame(height: 20).frame(maxWidth: 420)
            RoundedRectangle(cornerRadius: TwinRadius.badge).fill(TwinTheme.fill).frame(width: 260, height: 12)
            HStack(spacing: TwinSpacing.sPlus) {
                Circle().fill(TwinTheme.fillStrong).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: TwinSpacing.s) {
                    RoundedRectangle(cornerRadius: TwinRadius.badge).fill(TwinTheme.fillStrong).frame(width: 120, height: 13)
                    RoundedRectangle(cornerRadius: TwinRadius.badge).fill(TwinTheme.fill).frame(width: 80, height: 11)
                }
            }
            RoundedRectangle(cornerRadius: TwinRadius.card, style: .continuous).fill(TwinTheme.fill).frame(height: 96)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .twinShimmer()
        .accessibilityHidden(true)
    }
}
