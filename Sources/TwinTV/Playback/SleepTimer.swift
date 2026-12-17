import Foundation
import Observation

/// 跨平台睡眠定时器（B 站视频 / 番剧 / 直播 / YouTube 共用）：
/// 到时自动暂停当前播放并释放防息屏断言，让 Mac 按系统设置自然息屏休眠。
@MainActor
@Observable
final class SleepTimer {
    static let shared = SleepTimer()

    enum Preset: Int, CaseIterable, Identifiable, Sendable {
        case off = 0
        case m15 = 15
        case m30 = 30
        case m45 = 45
        case m60 = 60
        case m90 = 90

        var id: Int { rawValue }
        var title: String {
            rawValue == 0 ? "关闭" : "\(rawValue) 分钟"
        }
    }

    /// 剩余秒数（nil 表示未开启）。
    private(set) var remainingSeconds: Int? {
        didSet {
            if self === Self.shared {
                PlaybackMenuState.shared.sleepTimerLabel = remainingText
            }
        }
    }

    var isActive: Bool { remainingSeconds != nil }

    var remainingText: String? {
        guard let seconds = remainingSeconds else { return nil }
        return Self.format(seconds)
    }

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored var onFire: @MainActor () -> Void

    init(onFire: @escaping @MainActor () -> Void = { PlaybackCenter.shared.pauseActive() }) {
        self.onFire = onFire
    }

    func start(minutes: Int) {
        guard minutes > 0 else {
            cancel()
            return
        }
        start(seconds: minutes * 60)
    }

    func start(seconds: Int) {
        cancel()
        guard seconds > 0 else { return }
        remainingSeconds = seconds
        task = Task { [weak self] in
            var left = seconds
            while left > 0, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                left -= 1
                self.remainingSeconds = left
            }
            guard !Task.isCancelled, let self else { return }
            self.remainingSeconds = nil
            self.task = nil
            self.onFire()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        remainingSeconds = nil
    }

    static func format(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        let h = clamped / 3600
        let m = (clamped % 3600) / 60
        let s = clamped % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}
