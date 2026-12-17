import Foundation
import Testing
@testable import TwinTV

/// 响应式主题与文字缩放不重建主窗口（只读源码校验；涉及全局可变状态的测试分别放在串行的 TextScaleTests / ContrastTests 中避免跨套件竞态）。
struct ReactiveThemeTests {
    @Test func TwinTVApp不再给MainView挂id导致切外观重建窗口() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let appSource = try String(contentsOf: root.appendingPathComponent("Sources/TwinTV/App/TwinTVApp.swift"), encoding: .utf8)
        #expect(!appSource.contains(".id(\"\\(textSize)"))
        let settingsSource = try String(contentsOf: root.appendingPathComponent("Sources/TwinTV/UI/SettingsView.swift"), encoding: .utf8)
        #expect(!settingsSource.contains("正在播放的视频会关闭"))
    }
}
