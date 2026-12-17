import Foundation
import Testing
@testable import TwinTV

/// 弹幕层只该在“弹幕相关的设置真的变了”时清屏重排。
/// 之前它对任何偏好设置变化都清屏：拖音量会连续写入音量值，弹幕就跟着反复清空重画（闪烁）。
@Suite(.serialized) struct DanmakuSettingsTests {
    @Test func 无关的偏好设置变化不需要重排弹幕() {
        DanmakuSettings.registerDefaults()
        let before = DanmakuSettings.Snapshot.current()
        // 模拟拖音量：写一个和弹幕无关的键。
        let key = PlayerPreferences.savedVolumeKey
        let old = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(old, forKey: key) }
        UserDefaults.standard.set(0.37, forKey: key)
        let after = DanmakuSettings.Snapshot.current()
        #expect(!after.requiresReset(from: before))
    }

    @Test func 弹幕样式变化需要重排() {
        var a = DanmakuSettings.Snapshot.current()
        var b = a
        b.alpha = a.alpha == 50 ? 60 : 50
        #expect(b.requiresReset(from: a))
        b = a
        b.fontSize += 2
        #expect(b.requiresReset(from: a))
        b = a
        b.showTop.toggle()
        #expect(b.requiresReset(from: a))
        a.on = true
        b = a
        b.on = false
        #expect(b.requiresReset(from: a))
    }

    @Test func 屏蔽词变化需要重排() {
        let a = DanmakuSettings.Snapshot.current()
        var b = a
        b.blockRules = DanmakuFilter.Rules(text: "某个新屏蔽词")
        #expect(b.requiresReset(from: a))
    }

    @Test func 完全相同的设置不需要重排() {
        let a = DanmakuSettings.Snapshot.current()
        #expect(!a.requiresReset(from: a))
    }
}
