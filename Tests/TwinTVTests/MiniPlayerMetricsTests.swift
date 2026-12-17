import CoreGraphics
import Testing
@testable import TwinTV

@Suite("应用内小窗位置")
struct MiniPlayerMetricsTests {
    private let container = CGSize(width: 1200, height: 800)

    @Test func 默认停在右下角边距内() {
        let origin = MiniPlayerMetrics.origin(in: container, offset: .zero)
        #expect(origin.x == 820)
        #expect(origin.y == 578)
    }

    @Test func 拖出窗口时夹回边距() {
        let offset = MiniPlayerMetrics.clampedOffset(
            in: container, offset: CGSize(width: -1000, height: -1000))
        #expect(offset.width == -800)
        #expect(offset.height == -558)
        let origin = MiniPlayerMetrics.origin(in: container, offset: offset)
        #expect(origin.x == 20)
        #expect(origin.y == 20)

        let pastCorner = MiniPlayerMetrics.clampedOffset(
            in: container, offset: CGSize(width: 100, height: 100))
        #expect(pastCorner == .zero)
    }

    @Test func 松手吸到最近的角() {
        // 靠近左上 (30, 30)。
        let topLeading = MiniPlayerMetrics.snappedOffset(
            in: container, offset: CGSize(width: -790, height: -548))
        #expect(topLeading.width == -800)
        #expect(topLeading.height == -558)

        // 右下区域吸回默认角。
        let bottomTrailing = MiniPlayerMetrics.snappedOffset(
            in: container, offset: CGSize(width: -120, height: -78))
        #expect(bottomTrailing == .zero)

        // 右上。
        let topTrailing = MiniPlayerMetrics.snappedOffset(
            in: container, offset: CGSize(width: -120, height: -538))
        #expect(topTrailing.width == 0)
        #expect(topTrailing.height == -558)

        // 左下。
        let bottomLeading = MiniPlayerMetrics.snappedOffset(
            in: container, offset: CGSize(width: -780, height: -78))
        #expect(bottomLeading.width == -800)
        #expect(bottomLeading.height == 0)
    }

    @Test func 距离相等时吸到左上() {
        // 水平中点 420，垂直仍靠近下边。
        let offset = MiniPlayerMetrics.snappedOffset(
            in: container, offset: CGSize(width: -400, height: -78))
        #expect(offset.width == -800)
        #expect(offset.height == 0)
    }

    @Test func 窗口比小窗还小时停在边距() {
        let tiny = CGSize(width: 200, height: 200)
        let offset = MiniPlayerMetrics.clampedOffset(
            in: tiny, offset: CGSize(width: -50, height: 80))
        #expect(offset == .zero)
        let origin = MiniPlayerMetrics.origin(in: tiny, offset: offset)
        #expect(origin.x == 20)
        #expect(origin.y == 20)
        let snapped = MiniPlayerMetrics.snappedOffset(
            in: tiny, offset: CGSize(width: -40, height: -40))
        #expect(snapped == .zero)
    }

    @Test func 小窗外框里画面保持16比9() {
        let fitted = MiniPlayerMetrics.fittedPicture(
            width: MiniPlayerMetrics.width, height: MiniPlayerMetrics.height)
        #expect(fitted.width <= MiniPlayerMetrics.width)
        #expect(fitted.height <= MiniPlayerMetrics.height + 0.01)
        #expect(abs(fitted.width / fitted.height - 16 / 9) < 0.001)
        // 只按宽度乘 9/16 会高出 360×202 的外框，小窗里会被裁切。
        #expect(MiniPlayerMetrics.width * 9 / 16 > MiniPlayerMetrics.height)

        let column = MiniPlayerMetrics.fittedPicture(width: 1000, height: nil)
        #expect(abs(column.width - 1000) < 0.1)
        #expect(abs(column.height - 1000 * 9 / 16) < 0.1)
    }

    @Test func 直播和未知时长不画进度() {
        #expect(MiniPlayerMetrics.playbackFraction(current: 10, duration: .infinity) == nil)
        #expect(MiniPlayerMetrics.playbackFraction(current: 10, duration: .nan) == nil)
        #expect(MiniPlayerMetrics.playbackFraction(current: 10, duration: 0) == nil)
        #expect(MiniPlayerMetrics.playbackFraction(current: 10, duration: -3) == nil)
        #expect(MiniPlayerMetrics.playbackFraction(current: .nan, duration: 10) == nil)
        #expect(MiniPlayerMetrics.playbackFraction(current: 5, duration: 10) == 0.5)
        #expect(MiniPlayerMetrics.playbackFraction(current: -1, duration: 10) == 0)
        #expect(MiniPlayerMetrics.playbackFraction(current: 20, duration: 10) == 1)
    }

    @Test func 屏幕全局坐标位移正确转换为小窗自由偏移() {
        // macOS 屏幕坐标向上拖动（Y 增大 120）、向左拖动（X 减小 200）→ SwiftUI 偏移应为 (-200, -120)。
        let delta = MiniPlayerMetrics.screenDeltaToSwiftUI(
            start: CGPoint(x: 900, y: 300),
            current: CGPoint(x: 700, y: 420))
        #expect(delta.width == -200)
        #expect(delta.height == -120)

        // 自由停放在窗口中间任意位置，只夹在边距内。
        let clamped = MiniPlayerMetrics.clampedOffset(in: container, offset: delta)
        #expect(clamped == delta)

        // 停在右下角时触发刷新按钮避让，拖到左上角后不再遮挡右下角刷新按钮。
        #expect(MiniPlayerMetrics.obscuresBottomTrailing(in: container, offset: .zero))
        #expect(!MiniPlayerMetrics.obscuresBottomTrailing(in: container, offset: CGSize(width: -800, height: -558)))
    }
}
