import AppKit
import SwiftUI
import Testing
@testable import TwinTV

/// 播放页右侧面板：旁边的画面再鲜艳，面板也只能是自己的实色底，不能被映出彩色（之前是玻璃，边缘一圈彩虹）。
@MainActor struct PlayerPageRenderTests {
    private static let size = CGSize(width: 1200, height: 800)

    /// 把播放页画成位图：左边放一整块高饱和的彩虹（代替亮色动画 + 彩色弹幕），右边面板不放内容。
    private func render() throws -> NSBitmapImageRep {
        // ImageRenderer 画不出 ScrollView 里的内容，所以彩虹叠在左栏上方，紧贴面板左边（与真实画面位置一致）。
        let rainbow = LinearGradient(
            colors: [.red, .yellow, .green, .cyan, .blue, .purple], startPoint: .leading, endPoint: .trailing)
        let page = PlayerPageScaffold(onClose: {}, showsBackButton: false) {
            Color.clear
        } side: {
            Color.clear
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .overlay(alignment: .leading) {
            let columns = PlayerPageLayout.columns(in: Self.size, showsBackButton: false)
            rainbow.frame(width: max(0, columns.main - TwinSpacing.inset))
        }
        .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: page)
        renderer.scale = 1
        let cg = try #require(renderer.cgImage)
        let rep = NSBitmapImageRep(cgImage: cg)
        // 设了 TWINTV_RENDER_DUMP 时把渲染结果存下来，方便看哪里不对。
        if let path = ProcessInfo.processInfo.environment["TWINTV_RENDER_DUMP"] {
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        return rep
    }

    /// 位图里的原始像素值（不做色彩空间转换，转换会把每个通道挪几级）。
    private func rgb(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> (Int, Int, Int) {
        var p = [Int](repeating: 0, count: 4)
        rep.getPixel(&p, atX: x, y: y)
        return (p[0], p[1], p[2])
    }

    @Test func 侧栏是隔离玻璃底且不折射左侧画面颜色() throws {
        let rep = try render()
        // 面板位置：侧栏退到最小宽度，右边与上下各留 inset。画面占左栏。
        let inset = Int(TwinSpacing.inset)
        let columns = PlayerPageLayout.columns(in: Self.size, showsBackButton: false)
        let panelLeft = Int(Self.size.width) - inset - Int(columns.side)
        let panelRight = Int(Self.size.width) - inset
        // 左边是彩虹：先确认画面区真的是彩色的，测试才有意义。
        let (r0, g0, b0) = rgb(rep, 60, 400)
        #expect(max(r0, g0, b0) - min(r0, g0, b0) > 100, "左侧画面应是高饱和色")

        var samples: [(Int, Int, Int)] = []
        // 靠近画面的左边缘、中间、右边缘，从上到下取点（避开圆角和描边）。
        for x in [panelLeft + 6, panelLeft + 20, (panelLeft + panelRight) / 2, panelRight - 6] {
            for y in stride(from: 40, through: Int(Self.size.height) - 40, by: 60) {
                samples.append(rgb(rep, x, y))
            }
        }
        for (r, g, b) in samples {
            // 隔离玻璃：每个点都必须是中性色（三个通道差不超过几级），不能被左侧彩虹染出彩色边缘。
            #expect(max(r, g, b) - min(r, g, b) <= 6, "面板上出现了彩色 (\(r),\(g),\(b))")
        }
        // 玻璃光泽：顶部高光比底部略亮，且左右边缘一致（说明左侧没有被彩虹折射影响）。
        let topMid = rgb(rep, (panelLeft + panelRight) / 2, 40)
        let botMid = rgb(rep, (panelLeft + panelRight) / 2, Int(Self.size.height) - 40)
        #expect(topMid.0 > botMid.0, "玻璃顶部光泽应略亮于底部")
        let leftEdge = rgb(rep, panelLeft + 6, 400)
        let rightEdge = rgb(rep, panelRight - 6, 400)
        #expect(abs(leftEdge.0 - rightEdge.0) <= 2 && abs(leftEdge.1 - rightEdge.1) <= 2 && abs(leftEdge.2 - rightEdge.2) <= 2,
                "贴近视频的左边缘 \(leftEdge) 应与右边缘 \(rightEdge) 一致，无折射串色")
    }

    @Test func 小窗里的画面待在16比9外框内() throws {
        let canvas = CGSize(width: 480, height: 320)
        let page = ZStack {
            Color.white
            PlayerCard(fillsColumn: false) { Color.red }
                .frame(width: MiniPlayerMetrics.width, height: MiniPlayerMetrics.height)
                .fixedSize()
        }
        .frame(width: canvas.width, height: canvas.height)
        let renderer = ImageRenderer(content: page)
        renderer.scale = 1
        let cg = try #require(renderer.cgImage)
        let rep = NSBitmapImageRep(cgImage: cg)
        let midX = Int(canvas.width / 2)
        let midY = Int(canvas.height / 2)
        let center = rgb(rep, midX, midY)
        #expect(center.0 > center.1 + 80 && center.0 > center.2 + 80, "小窗中央应是画面 \(center)")
        let outside = rgb(rep, 8, Int(canvas.height / 2))
        #expect(outside.0 > 240 && outside.1 > 240 && outside.2 > 240, "画面不应撑出小窗外框 \(outside)")
        let fitted = MiniPlayerMetrics.fittedPicture(
            width: MiniPlayerMetrics.width, height: MiniPlayerMetrics.height)
        let frameY = (canvas.height - MiniPlayerMetrics.height) / 2
        let pictureTop = Int(frameY + (MiniPlayerMetrics.height - fitted.height) / 2) + 2
        let pictureBottom = Int(frameY + (MiniPlayerMetrics.height + fitted.height) / 2) - 2
        let top = rgb(rep, midX, pictureTop)
        let bottom = rgb(rep, midX, pictureBottom)
        #expect(top.0 > top.1 + 80 && bottom.0 > bottom.1 + 80, "16:9 画面应顶到外框内的上下边 \(top) \(bottom)")
    }

    @Test func 非全屏时画面尽量占满左栏高度() {
        let wide = PlayerPageLayout.columns(in: CGSize(width: 1440, height: 900), showsBackButton: false)
        #expect(wide.side == PlayerPageLayout.sideMin)
        #expect(wide.contentWidth > 1000)
        #expect(wide.contentWidth * 9 / 16 > 560)
        #expect(wide.main + wide.side + TwinSpacing.inset * 2 == 1440)

        let short = PlayerPageLayout.columns(in: CGSize(width: 2000, height: 700), showsBackButton: false)
        #expect(short.side > PlayerPageLayout.sideMin)
        let budget = 700 - TwinSpacing.inset - TwinSpacing.xl
        #expect(short.contentWidth * 9 / 16 <= budget + 1)

        let narrow = PlayerPageLayout.columns(in: CGSize(width: 640, height: 480), showsBackButton: false)
        #expect(narrow.side == PlayerPageLayout.sideMin)
        #expect(narrow.main > 0)
        #expect(narrow.main + narrow.side + TwinSpacing.inset * 2 == 640)
    }
}
