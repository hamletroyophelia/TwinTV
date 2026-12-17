import Foundation
import Testing
@testable import TwinTV

/// 偏好变化的统一入口：只在关心的设置真的变了时回调，同一轮里的多次写入合并成一次。
@MainActor @Suite(.serialized) struct PreferenceWatchTests {
    private let key = "test.preferenceWatch"

    /// 让主队列跑完排队的检查（PreferenceCenter 把检查排到下一轮主队列）。
    private func settle() async { try? await Task.sleep(for: .milliseconds(80)) }

    @Test func 无关的写入不回调() async {
        UserDefaults.standard.set(1, forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        var calls = 0
        let watch = PreferenceWatch { UserDefaults.standard.integer(forKey: key) } onChange: { _ in calls += 1 }
        // 模拟拖音量：只写别的键。
        let volumeKey = PlayerPreferences.savedVolumeKey
        let old = UserDefaults.standard.object(forKey: volumeKey)
        defer { UserDefaults.standard.set(old, forKey: volumeKey) }
        for v in stride(from: 0.1, through: 0.9, by: 0.1) { UserDefaults.standard.set(v, forKey: volumeKey) }
        await settle()
        #expect(calls == 0)
        _ = watch
    }

    @Test func 连续写入合并成一次回调并拿到最终值() async {
        UserDefaults.standard.set(0, forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        var seen: [Int] = []
        let watch = PreferenceWatch { UserDefaults.standard.integer(forKey: key) } onChange: { seen.append($0) }
        for v in 1...5 { UserDefaults.standard.set(v, forKey: key) }
        await settle()
        #expect(seen == [5])
        #expect(watch.value == 5)
    }

    @Test func 订阅者释放后不再回调() async {
        UserDefaults.standard.set(0, forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        var calls = 0
        var watch: PreferenceWatch<Int>? = PreferenceWatch { UserDefaults.standard.integer(forKey: key) } onChange: { _ in calls += 1 }
        _ = watch
        watch = nil
        UserDefaults.standard.set(7, forKey: key)
        await settle()
        #expect(calls == 0)
    }
}

struct PerformanceHelpersTests {
    @Test func 屏蔽规则按原文缓存且内容一致() {
        let a = DanmakuFilter.Rules.current()
        let b = DanmakuFilter.Rules.current()
        #expect(a.signature == b.signature)
    }

    @Test func 弹幕设置快照相等等于不需要重排() {
        let a = DanmakuSettings.Snapshot.current()
        var b = a
        #expect(a == b)
        b.speed += 10
        #expect(a != b)
    }

    @Test func 今日计数用本地日期() {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        #expect(FeedFilter.today == f.string(from: Date()))
    }
}
