import Foundation
import Testing
@testable import TwinTV

@Suite struct LiveDanmakuSendTests {
    @Test func 空内容和超长弹幕在本地拦住() {
        #expect(LiveDanmakuSend.rejection(for: "  \n") == "内容不能为空")
        #expect(LiveDanmakuSend.rejection(for: "晚上好") == nil)
        let tooLong = String(repeating: "字", count: LiveDanmakuSend.maxLength + 1)
        #expect(LiveDanmakuSend.rejection(for: tooLong) == "直播弹幕最多 \(LiveDanmakuSend.maxLength) 个字")
    }

    @Test func 发送表单带房间号csrf和滚动样式() {
        let form = LiveDanmakuSend.form(roomID: 42, text: "你好", csrf: "token", rnd: 1_700_000_000)
        #expect(form.first { $0.0 == "roomid" }?.1 == "42")
        #expect(form.first { $0.0 == "msg" }?.1 == "你好")
        #expect(form.first { $0.0 == "csrf" }?.1 == "token")
        #expect(form.first { $0.0 == "csrf_token" }?.1 == "token")
        #expect(form.first { $0.0 == "color" }?.1 == "16777215")
        #expect(form.first { $0.0 == "mode" }?.1 == "1")
        #expect(form.first { $0.0 == "fontsize" }?.1 == "25")
        #expect(form.first { $0.0 == "rnd" }?.1 == "1700000000")
    }

    @Test func 自己发出的弹幕回声不再显示一次() {
        var echo = LiveDanmakuEcho()
        echo.note("来了")
        let ownEcho = echo.consume(text: "来了", user: "我", me: "我")
        let secondEcho = echo.consume(text: "来了", user: "我", me: "我")
        #expect(ownEcho)
        #expect(!secondEcho)

        echo.note("来了")
        let someoneElse = echo.consume(text: "来了", user: "别人", me: "我")
        #expect(!someoneElse)
        #expect(echo.pending == ["来了"])

        let unnamed = echo.consume(text: "来了", user: "路人", me: "")
        #expect(unnamed)
        echo.note("失败")
        echo.revoke("失败")
        #expect(echo.pending.isEmpty)
    }
}
