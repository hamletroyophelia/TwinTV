import Testing
@testable import TwinTV

@Suite struct SmokeTests {
    @Test func 测试目标能引用应用代码() {
        #expect(TwinRadius.panel == 20)
    }
}
