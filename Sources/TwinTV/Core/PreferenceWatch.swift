import Foundation

/// 偏好设置变化的统一入口。
///
/// UserDefaults 只有一种“有东西变了”的通知，不说是哪一项。之前弹幕层、HDR、AI 增强、Anime4K 各自直接监听它，
/// 拖音量这类高频写入时，每一步都让四条线路各读一遍设置（弹幕层还要重新编译屏蔽词正则）。
///
/// 现在只有 `PreferenceCenter` 监听这条通知：同一轮事件里的多次写入合并成一次检查；
/// 每个订阅者用 `PreferenceWatch` 给出自己关心的那部分设置（一个可比较的快照），快照真的变了才回调。
///
/// 用法：把 watch 存成属性，订阅者释放时它跟着释放，不需要手动注销。
/// ```swift
/// private lazy var prefs = PreferenceWatch { Settings.current() } onChange: { [weak self] in self?.apply($0) }
/// ```
@MainActor
final class PreferenceWatch<Value: Equatable>: PreferenceChecking {
    private(set) var value: Value
    private let read: @MainActor () -> Value
    private let onChange: @MainActor (Value) -> Void

    init(_ read: @escaping @MainActor () -> Value, onChange: @escaping @MainActor (Value) -> Void) {
        self.read = read
        self.onChange = onChange
        value = read()
        PreferenceCenter.shared.register(self)
    }

    func check() {
        let new = read()
        guard new != value else { return }
        value = new
        onChange(new)
    }
}

@MainActor
protocol PreferenceChecking: AnyObject {
    func check()
}

/// 唯一监听 `UserDefaults.didChangeNotification` 的地方，见 `PreferenceWatch`。
@MainActor
final class PreferenceCenter {
    static let shared = PreferenceCenter()

    private struct Entry { weak var watch: PreferenceChecking? }
    private var entries: [Entry] = []
    private var scheduled = false

    private init() {
        // 通知在写入的线程上发出；排到主队列再处理，订阅者都在主线程上。
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { PreferenceCenter.shared.schedule() }
        }
    }

    fileprivate func register(_ watch: PreferenceChecking) {
        entries.removeAll { $0.watch == nil }
        entries.append(Entry(watch: watch))
    }

    /// 同一轮事件里的多次写入（例如一次拖动里连续写音量）只检查一次。
    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated { PreferenceCenter.shared.flush() }
        }
    }

    private func flush() {
        scheduled = false
        entries.removeAll { $0.watch == nil }
        // 回调里可能注册新的订阅者：先取一份当前列表。
        for entry in entries { entry.watch?.check() }
    }
}
