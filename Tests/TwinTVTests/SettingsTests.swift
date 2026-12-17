import Foundation
import Testing
@testable import TwinTV

struct SettingsTests {
    @Test func 旧版设置分类键能平滑映射到精简后的分类() {
        #expect(SettingsView.Category.allCases.count == 8)
        #expect(SettingsView.Category.resolve("subtitles") == .danmaku)
        #expect(SettingsView.Category.resolve("about") == .general)
        #expect(SettingsView.Category.resolve("playback") == .playback)
        #expect(SettingsView.Category.resolve("unknown") == .general)
    }

    @Test func 设置页不再包含已过时的番剧不支持下载文案() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/TwinTV/UI/SettingsView.swift"), encoding: .utf8)
        #expect(!source.contains("番剧、直播和 YouTube 不支持下载"))
        #expect(!source.contains("正在播放的视频会关闭"))
    }
}
