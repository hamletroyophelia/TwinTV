import AppKit
import QuartzCore
import SwiftUI

/// 能接收弹幕的东西（弹幕浮层；测试里是一个记录器）。
@MainActor
protocol DanmakuSink: AnyObject {
    func append(_ item: DanmakuItem)
}

extension DanmakuOverlayView: DanmakuSink {}

/// YouTube 直播聊天 → 画面上浮动的弹幕（和哔哩哔哩直播一样）。
///
/// 聊天消息来一条推一条：转成一条滚动弹幕，送到所有挂着的浮层（内嵌播放器和全屏窗口各有一个）。
/// YouTube 的画面在网页视图里，没有 AVPlayer 的时间轴可用，所以弹幕用一个单调时钟排布。
/// 样式、区域、字号、屏蔽词、合并重复都沿用“设置 › 弹幕”——浮层就是哔哩哔哩用的那一个。
@MainActor
final class YouTubeDanmakuFeed {
    /// 是否把直播聊天显示成弹幕（设置 › 播放 › YouTube）。
    static let enabledKey = "youtube.liveDanmaku"
    /// 一条弹幕最多多少个字；聊天里常有长段文字，整段飘过去会盖住画面。
    nonisolated static let maxLength = 60

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [enabledKey: true])
    }

    var enabled = true
    /// 视频暂停、缓冲或在放广告：聊天还在走，但不往静止的画面上飘。
    var paused = false

    /// 浮层用的时钟（秒，单调递增）。
    let clock: () -> Double

    private struct Weak {
        weak var sink: DanmakuSink?
    }

    private var sinks: [Weak] = []

    init(clock: @escaping () -> Double = { CACurrentMediaTime() }) {
        self.clock = clock
    }

    func attach(_ sink: DanmakuSink) {
        sinks.removeAll { $0.sink == nil || $0.sink === sink }
        sinks.append(Weak(sink: sink))
    }

    func detach(_ sink: DanmakuSink) {
        sinks.removeAll { $0.sink == nil || $0.sink === sink }
    }

    func push(_ message: LiveDanmakuMessage) {
        guard enabled, !paused else { return }
        // 稍微往后一点出现，保证从屏幕右边完整滚入。
        guard let item = Self.item(for: message, at: clock() + 0.05) else { return }
        for entry in sinks { entry.sink?.append(item) }
    }

    /// 一条聊天消息对应的弹幕；空白消息返回 nil。
    /// 主播 / 管理员 / 会员 / Super Chat 的消息用它们徽标的颜色，其余白色。
    nonisolated static func item(for message: LiveDanmakuMessage, at time: Double) -> DanmakuItem? {
        var text = message.text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        guard !text.isEmpty else { return nil }
        if text.count > maxLength { text = String(text.prefix(maxLength)) + "…" }
        let color = message.badge.isEmpty || message.badgeColor == 0 ? 0xFFFFFF : message.badgeColor & 0xFFFFFF
        return DanmakuItem(live: text, time: time, color: color)
    }
}

/// 盖在 YouTube 画面上的弹幕层。不拦截鼠标。
struct YouTubeDanmakuLayer: NSViewRepresentable {
    let feed: YouTubeDanmakuFeed

    func makeNSView(context: Context) -> DanmakuOverlayView {
        let view = DanmakuOverlayView(frame: .zero)
        view.clock = feed.clock
        feed.attach(view)
        return view
    }

    func updateNSView(_ view: DanmakuOverlayView, context: Context) {}

    static func dismantleNSView(_ view: DanmakuOverlayView, coordinator: ()) {}
}
