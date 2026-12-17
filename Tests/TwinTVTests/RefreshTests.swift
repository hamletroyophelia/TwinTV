import Testing
@testable import TwinTV

/// “演进”一档的界面刷新：圆角收敛、阴影带色调、图标统一成系统符号。
@Suite struct RefreshTests {
    @Test func 圆角只有四档() {
        // 之前是 2 / 4 / 6 / 9 / 10 / 12 / 14 / 20 八档，9、10、12、14 肉眼分不出来，等于没有体系。
        let values: Set<Double> = [
            TwinRadius.tiny, TwinRadius.badge, TwinRadius.small, TwinRadius.control, TwinRadius.cover, TwinRadius.card,
            TwinRadius.player, TwinRadius.panel,
        ].reduce(into: []) { $0.insert(Double($1)) }
        #expect(values.count == 4, "现在有 \(values.count) 档：\(values.sorted())")
    }

    @Test func 相邻两档圆角至少差一半() {
        // 档与档之间要一眼看得出差别。
        let sorted = Array(Set([TwinRadius.badge, TwinRadius.control, TwinRadius.card, TwinRadius.panel].map { Double($0) })).sorted()
        for (a, b) in zip(sorted, sorted.dropFirst()) { #expect(b >= a * 1.5, "\(a) 与 \(b) 太接近") }
    }

    @Test func 浅色下的阴影带色调而不是纯黑() {
        let shadow = TwinPalette.shadow.resolved(.light)
        #expect(shadow != RGB(0, 0, 0))
        // 偏冷：蓝分量最高，和冷调的中性色一致。
        #expect(shadow.b > shadow.r && shadow.b > shadow.g)
    }

    @Test func 深色下阴影更重才看得见() {
        // 深色背景上同样的阴影几乎看不出来。
        #expect(TwinPalette.shadowStrength.resolved(.dark) > TwinPalette.shadowStrength.resolved(.light))
        #expect(TwinPalette.shadowStrength.resolved(.night) >= TwinPalette.shadowStrength.resolved(.dark))
    }

    @Test func 浅色下阴影的实际不透明度等于层级定义的值() {
        // 加重倍数只该影响深色与暗夜；浅色下卡片阴影 0.18 就是 0.18。
        #expect(abs(TwinPalette.shadowOpacity(TwinShadow.card.opacity, .light) - 0.18) < 1e-9)
        #expect(TwinPalette.shadowOpacity(TwinShadow.card.opacity, .dark) > 0.18)
        #expect(TwinPalette.shadowOpacity(TwinShadow.overlay.opacity, .night) <= 1)
    }

    @Test(arguments: [
        "lucide-thumbs-up", "lucide-coins", "lucide-star", "lucide-heart", "lucide-share-2", "lucide-message-circle",
        "lucide-message-square-text", "lucide-eye", "lucide-play", "lucide-clock", "lucide-calendar", "lucide-flame",
        "lucide-hash", "lucide-layout-grid", "lucide-users", "lucide-download", "lucide-check",
        "widget-up", "widget-video-danmaku", "widget-video-play-count",
        "ico-home", "ico-dynamic", "ico-mine", "ico-setting",
    ])
    func 界面图标都有对应的系统符号(name: String) {
        #expect(TwinSymbol.name(for: name) != nil, "\(name) 没有对应的系统符号")
    }

    @Test func 侧栏选中态用实心符号() {
        #expect(TwinSymbol.name(for: "ico-home-activate") == "house.fill")
        #expect(TwinSymbol.name(for: "ico-mine-activate") == "person.fill")
    }

    @Test func 清晰度徽标保留原来的字形() {
        // 4K / HD / HDR / 杜比 这类是“文字徽标”，系统符号里没有一致的一套，继续用原来的 SVG。
        #expect(TwinSymbol.name(for: "material-symbols-4k") == nil)
        #expect(TwinSymbol.name(for: "mdi-dolby") == nil)
    }
}
