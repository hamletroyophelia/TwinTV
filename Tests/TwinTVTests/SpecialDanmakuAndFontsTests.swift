import AppKit
import Foundation
import Testing
@testable import TwinTV

@Suite("自定义字体与 B 站高级特效弹幕测试")
struct SpecialDanmakuAndFontsTests {
    @Test("B 站 Type 7 高级特效弹幕解析与位置/透明度插值")
    func parseAndInterpolateType7SpecialDanmaku() throws {
        let json = #"[0.1, 0.2, "1-0", 4.0, "第一行/n第二行", 30, 15, 0.9, 0.8, 2000, 1000, 0, "PingFang SC", 1]"#
        let item = try #require(DanmakuItem(text: json, attributes: "12.5,7,36,16711680,1700000000,0,abc,999,8"))
        #expect(item.isSpecial)
        #expect(item.text == "第一行\n第二行")
        let effect = try #require(item.special)
        #expect(effect.isNormalized)
        #expect(effect.zRotation == 30)
        #expect(effect.yRotation == 15)
        #expect(!effect.outline)
        #expect(effect.fontFamily == "PingFang SC")
        #expect(effect.linearSpeed)

        let stage = CGSize(width: 1000, height: 500)
        // t = 0.5s（尚未超过 1.0s moveDelay）：停在起点，透明度已衰减 12.5%
        let s0 = effect.state(at: 0.5, in: stage)
        #expect(abs(s0.point.x - 100) < 0.01)
        #expect(abs(s0.point.y - 100) < 0.01)
        #expect(abs(s0.alpha - 0.875) < 0.01)

        // t = 2.0s（线性移动过半）：位于中点 (500, 250)，透明度 0.5
        let sMid = effect.state(at: 2.0, in: stage)
        #expect(abs(sMid.point.x - 500) < 0.01)
        #expect(abs(sMid.point.y - 250) < 0.01)
        #expect(abs(sMid.alpha - 0.5) < 0.01)

        // 经典像素坐标系（672×438）
        let pixelJSON = #"[336, 219, "0.8-0.8", 3.0, "居中特效"]"#
        let pixelItem = try #require(DanmakuItem(text: pixelJSON, attributes: "5.0,7,25,16777215,1700000000,0,abc,888,5"))
        let pState = try #require(pixelItem.special).state(at: 1.0, in: CGSize(width: 1280, height: 720))
        #expect(abs(pState.point.x - 640) < 1.0)
        #expect(abs(pState.point.y - 360) < 1.0)

        // Type 6 逆向滚动弹幕
        let reverse = try #require(DanmakuItem(text: "逆向弹幕", attributes: "3.0,6,25,16777215,1700000000,0,abc,777,5"))
        #expect(reverse.isReverseScroll)
    }

    @Test("FontSettings 字体解析与 DanmakuSettings.Snapshot 变更检测")
    func fontSettingsAndSnapshotDiff() {
        #expect(!FontSettings.availableFontFamilies().isEmpty)

        let fallback = FontSettings.nsFont(family: "NonExistentFont_XYZ_123", size: 20, weight: .semibold)
        #expect(fallback.pointSize == 20)

        let custom = FontSettings.nsFont(family: "Helvetica Neue", size: 22, weight: .bold)
        #expect(custom.pointSize == 22)

        let base = DanmakuSettings.Snapshot.current()
        var modified = base
        #expect(!modified.requiresReset(from: base))

        modified.fontFamily = "PingFang SC"
        #expect(modified.requiresReset(from: base))

        modified = base
        modified.showSpecial.toggle()
        #expect(modified.requiresReset(from: base))

        modified = base
        modified.strokeWidth = 5.0
        #expect(modified.requiresReset(from: base))
    }

    @Test("DanmakuOverlayView 正常渲染 Type 7 高级特效弹幕")
    @MainActor
    func overlayRendersSpecialDanmaku() throws {
        DanmakuSettings.registerDefaults()
        var clockNow = 10.0
        let overlay = DanmakuOverlayView(frame: NSRect(x: 0, y: 0, width: 800, height: 450))
        overlay.clock = { clockNow }
        let json = #"[0.2, 0.3, "1-0.5", 3.0, "高能字幕特效", 15, 0, 0.8, 0.3, 2000, 0, 1, "", 1]"#
        let item = try #require(DanmakuItem(text: json, attributes: "10.0,7,25,16777215,1700000000,0,u,1001,10"))
        overlay.setItems([item])

        overlay.tick() // 初始化 bounds 与 lastTime = 10.0
        clockNow = 10.5
        overlay.tick()
        #expect(overlay.activeCount == 1)

        // 超过持续时间后自动回收
        clockNow = 13.5
        overlay.tick()
        #expect(overlay.activeCount == 0)
    }
}
