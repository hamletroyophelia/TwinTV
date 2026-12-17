import Testing
@testable import TwinTV

@MainActor
@Suite struct YouTubeDanmakuTests {
    final class Recorder: DanmakuSink {
        var items: [DanmakuItem] = []
        func append(_ item: DanmakuItem) { items.append(item) }
    }

    static func message(_ text: String, badge: String = "", badgeColor: Int = 0) -> LiveDanmakuMessage {
        var m = LiveDanmakuMessage(user: "某人", text: text, color: 0xFFFFFF, guardLevel: 0)
        m.badge = badge
        m.badgeColor = badgeColor
        return m
    }

    @Test func 普通消息变成白色滚动弹幕() throws {
        let item = try #require(YouTubeDanmakuFeed.item(for: Self.message("你好"), at: 12.5))
        #expect(item.text == "你好")
        #expect(item.time == 12.5)
        #expect(item.isScroll)
        #expect(item.isDefaultColor)
    }

    @Test func 主播管理员会员的消息用徽标颜色() throws {
        // 徽标色是 ARGB，弹幕色是 RGB：去掉最高的透明度字节。
        let item = try #require(YouTubeDanmakuFeed.item(for: Self.message("欢迎", badge: "主播", badgeColor: 0xFFE6_2117), at: 0))
        #expect(item.color == 0xE62117)
        #expect(!item.isDefaultColor)
    }

    @Test func 空白消息不显示() {
        #expect(YouTubeDanmakuFeed.item(for: Self.message("   \n "), at: 0) == nil)
    }

    @Test func 多行消息压成一行() throws {
        let item = try #require(YouTubeDanmakuFeed.item(for: Self.message("第一行\n第二行"), at: 0))
        #expect(item.text == "第一行 第二行")
    }

    @Test func 过长的消息截断() throws {
        let long = String(repeating: "啊", count: 200)
        let item = try #require(YouTubeDanmakuFeed.item(for: Self.message(long), at: 0))
        #expect(item.text.count == YouTubeDanmakuFeed.maxLength + 1)
        #expect(item.text.hasSuffix("…"))
    }

    @Test func 推送的消息送到已挂上的浮层() {
        let feed = YouTubeDanmakuFeed(clock: { 100 })
        let a = Recorder(), b = Recorder()
        feed.attach(a)
        feed.attach(b)
        feed.push(Self.message("来了"))
        #expect(a.items.map(\.text) == ["来了"])
        #expect(b.items.map(\.text) == ["来了"])
        // 出现时间比当前时钟稍晚一点，保证从屏幕右边完整滚入。
        #expect((a.items.first?.time ?? 0) > 100)
    }

    @Test func 关闭后不再推送() {
        let feed = YouTubeDanmakuFeed(clock: { 0 })
        let sink = Recorder()
        feed.attach(sink)
        feed.enabled = false
        feed.push(Self.message("看不到"))
        #expect(sink.items.isEmpty)
    }

    @Test func 卸下的浮层不再收到() {
        let feed = YouTubeDanmakuFeed(clock: { 0 })
        let sink = Recorder()
        feed.attach(sink)
        feed.detach(sink)
        feed.push(Self.message("没人收"))
        #expect(sink.items.isEmpty)
    }

    @Test func 暂停时不推送() {
        // 视频暂停或在放广告时，聊天还在走，但不该往静止的画面上飘。
        let feed = YouTubeDanmakuFeed(clock: { 0 })
        let sink = Recorder()
        feed.attach(sink)
        feed.paused = true
        feed.push(Self.message("先不飘"))
        #expect(sink.items.isEmpty)
        feed.paused = false
        feed.push(Self.message("继续"))
        #expect(sink.items.map(\.text) == ["继续"])
    }
}
