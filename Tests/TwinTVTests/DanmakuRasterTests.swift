import AVFoundation
import AppKit
import Testing
@testable import TwinTV

@MainActor
@Suite(.serialized) struct DanmakuRasterTests {
    init() { DanmakuSettings.registerDefaults() }

    @Test func identicalDanmakuDrawnOnce() {
        let r = DanmakuRasterizer()
        let a = DanmakuItem(live: "哈哈哈哈", time: 1, color: 0xFFFFFF)
        let b = DanmakuItem(live: "哈哈哈哈", time: 9, color: 0xFFFFFF)
        let first = r.raster(a, base: 24, scale: 2)
        let second = r.raster(b, base: 24, scale: 2)
        #expect(r.drawCount == 1)
        #expect(first.cgImage === second.cgImage)
        #expect(r.cached(b, base: 24, scale: 2) != nil)
        // 颜色、字号、屏幕倍率任一不同都要另画。
        _ = r.raster(DanmakuItem(live: "哈哈哈哈", time: 1, color: 0xFF0000), base: 24, scale: 2)
        _ = r.raster(a, base: 30, scale: 2)
        _ = r.raster(a, base: 24, scale: 1)
        #expect(r.drawCount == 4)
    }

    @Test func measureMatchesDrawnSize() {
        let r = DanmakuRasterizer()
        for text in ["a", "awsl", "前方高能！！！", "🎉🎉 emoji 混排 test"] {
            let item = DanmakuItem(live: text, time: 0, color: 0x00FF00)
            let measured = r.measure(item, base: 27)
            let raster = r.raster(item, base: 27, scale: 2)
            #expect(measured == raster.size, "\(text)")
            #expect(raster.cgImage?.width == Int(raster.size.width * 2))
        }
    }

    @Test func cacheRespectsByteLimit() {
        // 上限只够放几张：画很多条不同内容后，旧的被回收，不会无限占内存。
        let r = DanmakuRasterizer(byteLimit: 200_000)
        for i in 0..<200 { _ = r.raster(DanmakuItem(live: "弹幕内容 \(i)", time: 0, color: 0xFFFFFF), base: 24, scale: 2) }
        let kept = (0..<200).filter { r.cached(DanmakuItem(live: "弹幕内容 \($0)", time: 0, color: 0xFFFFFF), base: 24, scale: 2) != nil }
        #expect(kept.count < 50)
    }

    /// 同一时刻涌进 2000 条：只有排得上行的才画，其余直接丢弃不栅格化。
    @Test func droppedDanmakuAreNotRasterized() {
        let view = DanmakuOverlayView(frame: NSRect(x: 0, y: 0, width: 800, height: 450))
        var t = 0.0
        view.clock = { t }
        view.setItems((0..<2000).map { DanmakuItem(live: "第 \($0) 条弹幕", time: 1, color: 0xFFFFFF) })
        view.tick()
        t = 1
        view.tick()
        #expect(view.activeCount > 0)
        #expect(view.rasterizer.drawCount == view.activeCount)
        #expect(view.rasterizer.drawCount < 100)
    }

    @Test func displayLinkIdlesWhenDetachedPausedOrHidden() {
        let view = DanmakuOverlayView(frame: NSRect(x: 0, y: 0, width: 800, height: 450))
        // 无弹幕时不跑
        #expect(!view.shouldRunDisplayLink)

        // 有弹幕但既无 clock 也无 player 时不跑（防止卸载播放器后 DisplayLink 空转）
        view.setItems([DanmakuItem(live: "测试弹幕", time: 1, color: 0xFFFFFF)])
        #expect(!view.shouldRunDisplayLink)

        // 挂上暂停状态的 AVPlayer 时不跑
        let player = AVPlayer()
        view.player = player
        #expect(!view.shouldRunDisplayLink)

        // 直播 clock 驱动时运行；视图隐藏时立刻冻结
        view.clock = { 1.0 }
        #expect(view.shouldRunDisplayLink)
        view.isHidden = true
        #expect(!view.shouldRunDisplayLink)
        view.isHidden = false
        view.clock = nil
        #expect(!view.shouldRunDisplayLink)
    }

    @Test func cacheRespectsCountLimitAndStyleSnapshot() {
        let r = DanmakuRasterizer(byteLimit: 64 << 20, countLimit: 12)
        let style = DanmakuRasterizer.Style(fontFamily: "", strokeWidth: 2.0, shadow: true)
        for i in 0..<40 {
            let item = DanmakuItem(live: "短弹幕 \(i)", time: 0, color: 0xFFFFFF)
            let size = r.measure(item, base: 20, style: style)
            let raster = r.raster(item, base: 20, scale: 2, measuredSize: size, style: style)
            #expect(raster.size == size)
        }
        let kept = (0..<40).filter {
            r.cached(DanmakuItem(live: "短弹幕 \($0)", time: 0, color: 0xFFFFFF), base: 20, scale: 2, style: style) != nil
        }
        #expect(kept.count <= 12)
    }
}
