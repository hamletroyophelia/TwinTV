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

    @Test func platformModeDoesNotShowUnavailableSettings() {
        let categories = SettingsView.Category.available(bilibili: false)
        #expect(!categories.contains(.danmaku) && !categories.contains(.quality))
        #expect(categories.contains(.storage) && categories.contains(.controls))
        #expect(SettingsView.Category.available(bilibili: true) == SettingsView.Category.allCases)
    }

    @Test func firstUseNeedsCurrentNoticeAndOfflinePolicyIsReadable() throws {
        #expect(TwinPrivacy.needsConsent(youtube: true, accepted: 0))
        #expect(!TwinPrivacy.needsConsent(youtube: false, accepted: 0))
        #expect(!TwinPrivacy.needsConsent(youtube: true, accepted: TwinPrivacy.version))
        let notice = try #require(TwinPrivacy.document)
        for item in ["YouTube API", TwinPrivacy.terms.absoluteString, TwinPrivacy.googlePrivacy.absoluteString,
                     "security.google.com/settings/security/permissions", "github.com/hamletroyophelia/TwinTV/issues"] {
            #expect(notice.contains(item))
        }
    }
}
