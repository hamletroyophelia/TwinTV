import Testing
@testable import TwinTV

@MainActor
@Suite struct ToastTests {
    @Test func 显示后能读到文字与类型() {
        let toasts = TwinToastState()
        toasts.show("已复制", kind: .success)
        #expect(toasts.current?.text == "已复制")
        #expect(toasts.current?.kind == .success)
    }

    @Test func 错误提示停留得比普通提示久() {
        #expect(TwinToastMessage(text: "失败", kind: .error).duration > TwinToastMessage(text: "好", kind: .info).duration)
    }

    @Test func 到时间自动消失() async throws {
        let toasts = TwinToastState(durationScale: 0.01)
        toasts.show("一闪而过")
        #expect(toasts.current != nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(toasts.current == nil)
    }

    @Test func 旧提示的计时不会清掉新提示() async throws {
        let toasts = TwinToastState(durationScale: 0.05)
        toasts.show("第一条", kind: .info)  // 2 秒 × 0.05 = 0.1 秒后到期
        try await Task.sleep(for: .milliseconds(60))
        toasts.show("第二条", kind: .error)  // 4 秒 × 0.05 = 0.2 秒后到期
        try await Task.sleep(for: .milliseconds(90))  // 第一条已到期，第二条还没
        #expect(toasts.current?.text == "第二条")
    }

    @Test func 空文字不显示() {
        let toasts = TwinToastState()
        toasts.show("   ")
        #expect(toasts.current == nil)
    }
}
