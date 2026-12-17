import Foundation

/// 弹幕设置，键名与默认值对应 wiliwili `DanmakuCore` 的 `DANMAKU_*` 静态变量（`view/danmaku_core.hpp`），
/// 并扩展支持高级特效弹幕（Type 7）、逆向弹幕（Type 6）、自定义字体、描边与平滑渐隐动画。
enum DanmakuSettings {
    enum Key {
        static let on = "danmaku.on"
        /// 显示区域（%），上游 DANMAKU_STYLE_AREA = 100
        static let area = "danmaku.area"
        /// 不透明度（%），上游 DANMAKU_STYLE_ALPHA = 80
        static let alpha = "danmaku.alpha"
        /// 字号，上游 DANMAKU_STYLE_FONTSIZE = 30（以 1080p 屏幕为基准，Mac 上按点数缩小）
        static let fontSize = "danmaku.fontSize"
        /// 行高（%），上游 DANMAKU_STYLE_LINE_HEIGHT = 120
        static let lineHeight = "danmaku.lineHeight"
        /// 速度（%，越大越慢），上游 DANMAKU_STYLE_SPEED = 100
        static let speed = "danmaku.speed"
        static let showTop = "danmaku.showTop"
        static let showBottom = "danmaku.showBottom"
        static let showScroll = "danmaku.showScroll"
        static let showColor = "danmaku.showColor"
        /// 高级特效弹幕（Type 7）与逆向弹幕（Type 6）。
        static let showSpecial = "danmaku.showSpecial"
        /// 顶部/底部弹幕平滑渐入渐出动画。
        static let smoothFade = "danmaku.smoothFade"
        /// 防挡底部字幕区（全屏弹幕时保留底部 16% 字幕/歌词安全区）。
        static let protectSubtitles = "danmaku.protectSubtitles"
        /// 智能防挡人像（Apple Neural Engine 实时识别主体人物，弹幕从人物身后飘过）。
        static let smartMask = "danmaku.smartMask"
        /// 同屏弹幕上限（0 = 不限；超限时优先保留高权重与特效弹幕）。
        static let maxOnScreen = "danmaku.maxOnScreen"
        /// 屏蔽等级，上游 DANMAKU_FILTER_LEVEL = 1
        static let filterLevel = "danmaku.filterLevel"
        /// 屏蔽词（每行一条，/…/ 为正则）。
        static let blockWords = "danmaku.blockWords"
        /// 合并 10 秒内的重复弹幕。
        static let mergeRepeats = "danmaku.mergeRepeats"
    }

    static func registerDefaults() {
        FontSettings.registerDefaults()
        UserDefaults.standard.register(defaults: [
            Key.on: true, Key.area: 100, Key.alpha: 80, Key.fontSize: 30, Key.lineHeight: 120, Key.speed: 100,
            Key.showTop: true, Key.showBottom: true, Key.showScroll: true, Key.showColor: true,
            Key.showSpecial: true, Key.smoothFade: true, Key.protectSubtitles: true, Key.smartMask: false,
            Key.maxOnScreen: 0,
            Key.filterLevel: 1,
            Key.blockWords: "", Key.mergeRepeats: false,
        ])
    }

    struct Snapshot: Equatable {
        var on: Bool
        var area: Double
        var alpha: Double
        var fontSize: Double
        var lineHeight: Double
        var speed: Double
        var showTop: Bool
        var showBottom: Bool
        var showScroll: Bool
        var showColor: Bool
        var showSpecial: Bool = true
        var smoothFade: Bool = true
        var protectSubtitles: Bool = true
        var smartMask: Bool = false
        var maxOnScreen: Int = 0
        var filterLevel: Int
        var blockRules = DanmakuFilter.Rules()
        var mergeRepeats = false
        var fontFamily: String = ""
        var strokeWidth: Double = 3.5
        var dropShadow: Bool = true

        /// 和 `old` 相比，画面上的弹幕要不要清掉重排。
        func requiresReset(from old: Snapshot) -> Bool {
            on != old.on || area != old.area || alpha != old.alpha || fontSize != old.fontSize
                || lineHeight != old.lineHeight || speed != old.speed || showTop != old.showTop
                || showBottom != old.showBottom || showScroll != old.showScroll || showColor != old.showColor
                || showSpecial != old.showSpecial || smoothFade != old.smoothFade
                || protectSubtitles != old.protectSubtitles
                || maxOnScreen != old.maxOnScreen
                || filterLevel != old.filterLevel || mergeRepeats != old.mergeRepeats
                || fontFamily != old.fontFamily || strokeWidth != old.strokeWidth || dropShadow != old.dropShadow
                || blockRules.signature != old.blockRules.signature
        }

        /// 相等 = 没有任何弹幕设置变化（含 smartMask，确保 PreferenceWatch 能感知防挡开关切换）。
        static func == (a: Snapshot, b: Snapshot) -> Bool {
            !a.requiresReset(from: b) && a.smartMask == b.smartMask
        }

        static func current() -> Snapshot {
            let d = UserDefaults.standard
            return Snapshot(
                on: d.bool(forKey: Key.on), area: d.double(forKey: Key.area), alpha: d.double(forKey: Key.alpha),
                fontSize: d.double(forKey: Key.fontSize), lineHeight: d.double(forKey: Key.lineHeight),
                speed: d.double(forKey: Key.speed), showTop: d.bool(forKey: Key.showTop),
                showBottom: d.bool(forKey: Key.showBottom), showScroll: d.bool(forKey: Key.showScroll),
                showColor: d.bool(forKey: Key.showColor),
                showSpecial: d.object(forKey: Key.showSpecial) as? Bool ?? true,
                smoothFade: d.object(forKey: Key.smoothFade) as? Bool ?? true,
                protectSubtitles: d.object(forKey: Key.protectSubtitles) as? Bool ?? true,
                smartMask: d.bool(forKey: Key.smartMask),
                maxOnScreen: d.integer(forKey: Key.maxOnScreen),
                filterLevel: d.integer(forKey: Key.filterLevel),
                blockRules: DanmakuFilter.Rules.current(), mergeRepeats: d.bool(forKey: Key.mergeRepeats),
                fontFamily: FontSettings.danmakuFontFamily,
                strokeWidth: FontSettings.danmakuStrokeWidth,
                dropShadow: FontSettings.danmakuShadow)
        }
    }
}
