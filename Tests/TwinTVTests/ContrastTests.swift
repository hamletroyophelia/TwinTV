import Observation
import SwiftUI
import Synchronization
import Testing
@testable import TwinTV

/// 文字的对比度（WCAG 2.1 AA：正文 ≥ 4.5:1），浅色 / 深色 / 暗夜三套外观都要过。
/// 对“文字色 × 它实际会落在的底色”逐对实测：页面背景、灰底、淡底卡片、中性胶囊、自身颜色的淡底。
@Suite(.serialized) struct ContrastTests {
    static let minimum = 4.5

    /// 某个外观下，一种文字色会遇到的全部底色（名称，颜色）。
    static func backgrounds(for text: RGB, _ appearance: TwinAppearance) -> [(String, RGB)] {
        let bg = TwinPalette.background.resolved(appearance)
        let primary = appearance == .light ? RGB(0, 0, 0) : RGB(255, 255, 255)
        return [
            ("页面背景", bg),
            ("灰底", TwinPalette.grey1.resolved(appearance)),
            ("淡底卡片", primary.blended(over: bg, alpha: TwinPalette.fillAlpha.resolved(appearance))),
            ("中性胶囊", primary.blended(over: bg, alpha: TwinPalette.fillStrongAlpha.resolved(appearance))),
            ("自身淡底", text.blended(over: bg, alpha: TwinCapsuleStyle.tintOpacity)),
        ]
    }

    static func expectReadable(_ name: String, _ color: DynamicRGB, _ appearance: TwinAppearance) {
        let text = color.resolved(appearance)
        for (where_, bg) in backgrounds(for: text, appearance) {
            let ratio = text.contrast(with: bg)
            #expect(ratio >= minimum, "\(name) 在\(where_)上（\(appearance)）= \(ratio)")
        }
    }

    @Test func 对比度公式与标准值一致() {
        #expect(abs(RGB(0, 0, 0).contrast(with: RGB(255, 255, 255)) - 21) < 0.01)
        #expect(abs(RGB(118, 118, 118).contrast(with: RGB(255, 255, 255)) - 4.54) < 0.01)
    }

    @Test(arguments: TwinAppearance.allCases)
    func 次要文字可读(appearance: TwinAppearance) {
        Self.expectReadable("fontGrey", TwinPalette.fontGrey, appearance)
    }

    @Test(arguments: TwinAppearance.allCases)
    func 哔哩哔哩强调色文字可读(appearance: TwinAppearance) {
        Self.expectReadable("bilibiliText", TwinPalette.bilibiliText, appearance)
    }

    @Test(arguments: TwinAppearance.allCases)
    func YouTube强调色文字可读(appearance: TwinAppearance) {
        Self.expectReadable("youtubeText", TwinPalette.youtubeText, appearance)
    }

    @Test(arguments: TwinAppearance.allCases)
    func 语义色文字可读(appearance: TwinAppearance) {
        Self.expectReadable("success", TwinPalette.success, appearance)
        Self.expectReadable("warning", TwinPalette.warning, appearance)
        Self.expectReadable("error", TwinPalette.error, appearance)
    }

    @Test(arguments: TwinAppearance.allCases)
    func 推荐理由标签可读(appearance: TwinAppearance) {
        let ratio = TwinPalette.fontYellow1.resolved(appearance).contrast(with: TwinPalette.yellow1.resolved(appearance))
        #expect(ratio >= Self.minimum, "fontYellow1 / yellow1（\(appearance)）= \(ratio)")
    }

    @Test(arguments: TwinAppearance.allCases)
    func 淡一级的正文可读(appearance: TwinAppearance) {
        let bg = TwinPalette.background.resolved(appearance)
        let primary = appearance == .light ? RGB(0, 0, 0) : RGB(255, 255, 255)
        let ratio = primary.blended(over: bg, alpha: TwinPalette.textSoftAlpha).contrast(with: bg)
        #expect(ratio >= Self.minimum, "textSoft（\(appearance)）= \(ratio)")
    }

    @Test func 暗夜的背景是纯黑且比深色更暗() {
        #expect(TwinPalette.background.resolved(.night) == RGB(0, 0, 0))
        #expect(TwinPalette.grey1.resolved(.night).luminance < TwinPalette.grey1.resolved(.dark).luminance)
    }

    @Test func 外观设置值对应到正确的外观与配色方案() {
        // 0 跟随系统、1 浅色、2 深色、3 暗夜。暗夜是“深色配色方案 + 纯黑调色板”。
        #expect(TwinThemeMode.isNight(setting: 3))
        #expect(!TwinThemeMode.isNight(setting: 2))
        #expect(!TwinThemeMode.isNight(setting: 0))
        #expect(GeneralSettings.colorScheme(for: 3) == .dark)
        #expect(GeneralSettings.colorScheme(for: 1) == .light)
        #expect(GeneralSettings.colorScheme(for: 0) == nil)
    }

    @Test func 暗夜开关决定深色外观下取哪一套颜色() {
        defer { TwinThemeMode.set(night: false) }
        TwinThemeMode.set(night: false)
        #expect(TwinThemeMode.appearance(isDark: true) == .dark)
        TwinThemeMode.set(night: true)
        #expect(TwinThemeMode.appearance(isDark: true) == .night)
        // 系统是浅色外观时，暗夜开关不起作用。
        #expect(TwinThemeMode.appearance(isDark: false) == .light)
    }

    @Test func 切换暗夜模式通过Observation通知并返回不同的Color实例() {
        defer { TwinThemeMode.set(night: false) }
        TwinThemeMode.set(night: false)

        let notified = Mutex(false)
        let before: Color = withObservationTracking {
            TwinTheme.background
        } onChange: {
            notified.withLock { $0 = true }
        }
        TwinThemeMode.apply(setting: TwinThemeMode.nightSetting)
        let after = TwinTheme.background
        #expect(notified.withLock { $0 })
        #expect(before != after)
        // 浅色外观下暗夜开关不生效（Review Focus #1）
        #expect(TwinThemeMode.appearance(isDark: false) == .light)
        #expect(TwinThemeMode.appearance(isDark: true) == .night)
    }

    @Test func 并发读写暗夜状态不崩溃() async {
        defer { TwinThemeMode.set(night: false) }
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<20 {
                group.addTask {
                    TwinThemeMode.set(night: i.isMultiple(of: 2))
                    _ = TwinThemeMode.night
                }
            }
        }
        _ = TwinThemeMode.night
    }
}
