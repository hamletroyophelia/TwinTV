import Foundation
import Observation

/// 全应用同一时间只播放一个视频。
///
/// B 站视频、番剧、直播与 YouTube 的播放器在开始播放前调用 `claim`，传入一个“停止自己”的闭包；
/// 中心会先调用上一个播放者的停止闭包。这样无论页面怎样切换（点相关推荐、从搜索打开、
/// 从画中画回到别的页面），都不会出现两个视频同时出声。
@MainActor
@Observable
final class PlaybackCenter {
    static let shared = PlaybackCenter()

    /// 有播放器在前台时为 true；菜单栏里无修饰键的快捷键（空格、D、F、方向键）只在这时启用，
    /// 否则会抢走搜索框等文本输入里的按键。
    private(set) var hasActivePlayer = false {
        didSet {
            PlaybackMenuState.shared.hasActivePlayer = hasActivePlayer
            if !hasActivePlayer {
                PlaybackMenuState.shared.youtube = false
                PlaybackMenuState.shared.live = false
                PlaybackMenuState.shared.series = false
            }
        }
    }
    /// 当前是否正在持有防息屏 / 防 App Nap 电源断言（仅在实际播放期间为 true）。
    private(set) var preventsDisplaySleep = false

    @ObservationIgnored private var currentOwner: ObjectIdentifier?
    @ObservationIgnored private var stopCurrent: (() -> Void)?
    @ObservationIgnored private var pauseCurrent: (() -> Void)?
    @ObservationIgnored private var sleepActivity: NSObjectProtocol?

    /// 仅使用 `.idleDisplaySleepDisabled`：只阻止无操作息屏，不干预 CPU 调度、定时器合并或系统休眠策略。
    static let displaySleepOptions: ProcessInfo.ActivityOptions = .idleDisplaySleepDisabled

    @ObservationIgnored var beginSleepActivity: (String) -> NSObjectProtocol = { reason in
        ProcessInfo.processInfo.beginActivity(options: PlaybackCenter.displaySleepOptions, reason: reason)
    }
    @ObservationIgnored var endSleepActivity: (NSObjectProtocol) -> Void = { token in
        ProcessInfo.processInfo.endActivity(token)
    }

    init() {}

    /// 由播放者在真正开始播放前调用。同一个 owner 重复调用（换分 P、换画质）不会停止自己。
    func claim(owner: AnyObject, pause: (() -> Void)? = nil, stop: @escaping () -> Void) {
        let id = ObjectIdentifier(owner)
        if currentOwner != id {
            endSleepAssertion()
            stopCurrent?()
        }
        currentOwner = id
        stopCurrent = stop
        pauseCurrent = pause ?? stop
        PlaybackMenuState.shared.youtube = owner is YouTubePlayerController
        PlaybackMenuState.shared.live = owner is LivePlayerModel || (owner as? YouTubePlayerController)?.isLive == true
        PlaybackMenuState.shared.series = (owner as? PlayerModel)?.lastRequest?.series == true
        hasActivePlayer = true
    }

    /// 同步播放状态：仅在实际播放中阻止 macOS 息屏 / 屏保 / App Nap；暂停或结束时立刻释放。
    func setPlaying(_ playing: Bool, owner: AnyObject) {
        guard currentOwner == ObjectIdentifier(owner) else { return }
        if playing {
            beginSleepAssertion()
        } else {
            endSleepAssertion()
        }
    }

    /// 播放者自己停止时调用，避免之后被误停。
    func release(owner: AnyObject) {
        guard currentOwner == ObjectIdentifier(owner) else { return }
        endSleepAssertion()
        currentOwner = nil
        stopCurrent = nil
        pauseCurrent = nil
        hasActivePlayer = false
    }

    /// 暂停当前活跃播放者并立即释放防息屏断言（供睡眠定时等场景调用）。
    func pauseActive() {
        endSleepAssertion()
        pauseCurrent?()
    }

    /// 应用退出时兜底清理：停止活跃播放器并释放防息屏断言。
    func stopAll() {
        let stop = stopCurrent
        endSleepAssertion()
        currentOwner = nil
        stopCurrent = nil
        pauseCurrent = nil
        hasActivePlayer = false
        stop?()
    }

    /// 判断某个播放控制器是否为当前活跃播放者。
    func isOwner(_ owner: AnyObject) -> Bool {
        currentOwner == ObjectIdentifier(owner)
    }

    private func beginSleepAssertion() {
        guard sleepActivity == nil else { return }
        sleepActivity = beginSleepActivity("TwinTV video playback")
        preventsDisplaySleep = true
    }

    private func endSleepAssertion() {
        guard let token = sleepActivity else { return }
        sleepActivity = nil
        preventsDisplaySleep = false
        endSleepActivity(token)
    }
}


import AppKit
import Combine

/// 菜单栏用的播放状态。`Commands` 不会可靠地跟踪 @Observable 单例的变化（菜单项一直是灰的），
/// 所以菜单栏通过 ObservableObject 订阅这份镜像。
@MainActor
final class PlaybackMenuState: ObservableObject {
    static let shared = PlaybackMenuState()
    @Published var hasActivePlayer = false
    @Published var youtube = false
    @Published var live = false
    @Published var series = false
    var supportsMini: Bool { hasActivePlayer && !series && (youtube || !live) }
    var supportsMusic: Bool { hasActivePlayer && !live && !series && !youtube }
    /// 正在任何文本输入框（评论、弹幕、搜索框、屏蔽词、打开链接等）里打字。
    @Published var typing = false
    /// 搜索页、打开链接、下载列表、播放清单、UP 空间等上层浮层盖住播放页时，禁用单键播放快捷键。
    @Published var overlayBlockingShortcuts = false
    /// 睡眠定时剩余时间（菜单栏展示用，nil 表示未开启）。
    @Published var sleepTimerLabel: String?

    /// 是否应当暂停不带修饰键的单键快捷键（空格、D、F、方向键、Q/W/E……），避免抢走文本输入或上层页面按键。
    var suppressesPlainShortcuts: Bool {
        typing || overlayBlockingShortcuts
    }

    /// 实时检查当前焦点是否处于文本编辑器或被浮层遮挡。
    static var isTextInputActive: Bool {
        if shared.suppressesPlainShortcuts { return true }
        if let responder = NSApp.keyWindow?.firstResponder, responder is NSText {
            return true
        }
        return false
    }

    /// 当浮层（如命令面板、搜索页）关闭时兜底复位 `typing`，防止文本框卸载未触发结束编辑通知导致单键快捷键失效。
    func clearTypingIfNoTextResponder() {
        if !(NSApp.keyWindow?.firstResponder is NSText) {
            typing = false
        }
    }

    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        let beginNames: [Notification.Name] = [
            NSControl.textDidBeginEditingNotification,
            NSText.didBeginEditingNotification,
        ]
        let endNames: [Notification.Name] = [
            NSControl.textDidEndEditingNotification,
            NSText.didEndEditingNotification,
            NSWindow.didResignKeyNotification,
        ]
        for name in beginNames {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.typing = true }
            })
        }
        for name in endNames {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // textDidEndEditingNotification 在 AppKit 尚未切换 firstResponder 时触发，
                    // 先立刻复位 typing，再在下一轮主线程事件循环检查是否焦到了另一个文本框。
                    self?.typing = false
                    DispatchQueue.main.async { [weak self] in
                        if NSApp.keyWindow?.firstResponder is NSText {
                            self?.typing = true
                        }
                    }
                }
            })
        }
    }
}
