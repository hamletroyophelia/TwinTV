import AppKit

/// 统一的播放器键盘增强监听（B 站与 YouTube 共用）：
/// - 轻按 →：松开时按 `PlayerPreferences.seekStep` 快进；按住 → 超过 0.35 秒：临时倍速播放，松开恢复；
/// - 辅助键：↑/↓ 调节音量，M 静音，C 开关字幕，Esc 退出 YouTube 全屏；
/// - 严格守卫：只要焦点在任意文本输入框或搜索/打开链接/图片查看器等浮层打开（`PlaybackMenuState.isTextInputActive`），
///   一律原样放行按键，绝不抢走打字或上层浮层快捷键。
@MainActor
final class HoldToSpeedMonitor {
    static let shared = HoldToSpeedMonitor()
    private var monitor: Any?
    private var pressed = false
    private var holdWork: DispatchWorkItem?

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
            let consumed = MainActor.assumeIsolated {
                self?.handle(event: event, modifiersEmpty: mods.isEmpty) ?? false
            }
            return consumed ? nil : event
        }
    }

    static var interceptsRightArrow: Bool {
        guard let s = ShortcutCommand.seekForward.shortcut else { return false }
        return s.key == "→" && s.modifiers.isEmpty
    }

    static var interceptsSpacebar: Bool {
        shouldInterceptSpacebar(shortcut: ShortcutCommand.playPause.shortcut)
    }

    static func shouldInterceptSpacebar(shortcut: StoredShortcut?) -> Bool {
        guard let shortcut else { return false }
        return shortcut.key == " " && shortcut.modifiers.isEmpty
    }

    private enum Target {
        case bilibili(PlaybackControlsModel)
        case youtube(YouTubePlayerController)
    }

    private var activeTarget: Target? {
        guard PlaybackCenter.shared.hasActivePlayer else { return nil }
        if let yt = YouTubePlayerController.current, PlaybackCenter.shared.isOwner(yt), yt.isKeyOrFullScreen {
            return .youtube(yt)
        }
        if let bili = PlaybackControlsModel.current, bili.isAttached {
            return .bilibili(bili)
        }
        return nil
    }

    /// 返回 true 表示吃掉这次按键。
    private func handle(event: NSEvent, modifiersEmpty: Bool) -> Bool {
        let keyCode = event.keyCode
        let isDown = event.type == .keyDown

        // keyUp：即使焦点刚变化也要完成松开清理，避免卡在加速状态。
        if !isDown {
            guard keyCode == 124, pressed else { return false }
            pressed = false
            holdWork?.cancel()
            holdWork = nil
            switch activeTarget {
            case .bilibili(let c):
                if c.holdSpeeding { c.endHoldSpeed() } else if !c.isLivePlayback { c.skip(PlayerPreferences.seekStep) }
            case .youtube(let c):
                if c.holdBoost { c.endHoldBoost() } else if !c.isLive { c.skip(PlayerPreferences.seekStep) }
            case nil:
                PlaybackControlsModel.current?.endHoldSpeed()
                YouTubePlayerController.current?.endHoldBoost()
            }
            return true
        }

        // 正在打字或上层浮层打开时，绝不拦截任何按键。
        guard modifiersEmpty, !PlaybackMenuState.isTextInputActive, let target = activeTarget else {
            return false
        }

        // 空格键直接切换播放/暂停：避免被 ScrollView、焦点按钮或隐藏菜单栏的全屏窗口吞掉。
        if keyCode == 49, Self.interceptsSpacebar {
            if !event.isARepeat {
                togglePlayback(on: target)
                notifyChrome(target)
            }
            return true
        }

        // → 键长按加速 / 点按快进
        if keyCode == 124, Self.interceptsRightArrow {
            if case .youtube(let yt) = target, yt.isLive { return false }
            if case .bilibili(let c) = target, c.isLivePlayback { return true }
            if event.isARepeat || pressed { return true }
            pressed = true
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.pressed else { return }
                    switch self.activeTarget {
                    case .bilibili(let c): c.beginHoldSpeed()
                    case .youtube(let c): c.beginHoldBoost()
                    case nil: break
                    }
                }
            }
            holdWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
            notifyChrome(target)
            return true
        }

        // ↑ / ↓ 调节音量，Esc 退出 YouTube 全屏，M 静音，C 字幕
        switch keyCode {
        case 126: // ↑
            let step = PlayerPreferences.volumeStep
            switch target {
            case .bilibili(let c): c.adjustVolume(by: step)
            case .youtube(let c): c.setVolume(c.volume + step * 100)
            }
            notifyChrome(target)
            return true
        case 125: // ↓
            let step = PlayerPreferences.volumeStep
            switch target {
            case .bilibili(let c): c.adjustVolume(by: -step)
            case .youtube(let c): c.setVolume(c.volume - step * 100)
            }
            notifyChrome(target)
            return true
        case 53: // Esc
            if case .youtube(let c) = target, c.fullScreen {
                c.fullScreen = false
                return true
            }
            return false
        default:
            break
        }

        guard let ch = event.charactersIgnoringModifiers?.lowercased(), ch.count == 1 else { return false }
        // 若用户把某个菜单命令自定义成了该单键，交给菜单栏处理，不重复触发。
        if ShortcutCommand.allCases.contains(where: { $0.shortcut?.modifiers.isEmpty == true && $0.shortcut?.key == ch }) {
            return false
        }
        switch ch {
        case ",":
            switch target {
            case .bilibili(let c): c.stepFrame(by: -1)
            case .youtube(let c) where !c.isLive: c.stepFrame(by: -1)
            default: return false
            }
            notifyChrome(target)
            return true
        case ".":
            switch target {
            case .bilibili(let c): c.stepFrame(by: 1)
            case .youtube(let c) where !c.isLive: c.stepFrame(by: 1)
            default: return false
            }
            notifyChrome(target)
            return true
        case "0", "1", "2", "3", "4", "5", "6", "7", "8", "9":
            guard let digit = Int(ch) else { return false }
            switch target {
            case .bilibili(let c) where c.duration > 0: c.seekToPercent(digit)
            case .youtube(let c) where !c.isLive && c.duration > 0: c.seekToPercent(digit)
            default: return false
            }
            notifyChrome(target)
            return true
        case "m":
            switch target {
            case .bilibili(let c): c.toggleMute()
            case .youtube(let c): c.setMuted(!c.muted)
            }
            notifyChrome(target)
            return true
        case "c":
            switch target {
            case .bilibili(let c) where c.hasSubtitles:
                c.toggleSubtitles()
            case .youtube(let c) where !c.captionTracks.isEmpty:
                if c.captionCode != nil {
                    c.setCaption(nil)
                } else if let t = c.captionTracks.first(where: { $0.code.hasPrefix("zh") })
                    ?? c.captionTracks.first(where: { $0.code.hasPrefix("en") }) ?? c.captionTracks.first
                {
                    c.setCaption(t.code)
                }
            default:
                return false
            }
            notifyChrome(target)
            return true
        default:
            return false
        }
    }

    private func togglePlayback(on target: Target) {
        switch target {
        case .bilibili(let c): c.togglePlayback()
        case .youtube(let c): c.togglePlay()
        }
    }

    /// 供单元测试直接验证空格键拦截逻辑（无需合成系统级 NSEvent）。
    @discardableResult
    func handleSpacebarForTesting(isRepeat: Bool = false, modifiersEmpty: Bool = true) -> Bool {
        guard modifiersEmpty, !PlaybackMenuState.isTextInputActive, Self.interceptsSpacebar, let target = activeTarget else {
            return false
        }
        if !isRepeat {
            togglePlayback(on: target)
            notifyChrome(target)
        }
        return true
    }

    private func notifyChrome(_ target: Target) {
        switch target {
        case .bilibili:
            NotificationCenter.default.post(name: .twinShowPlayerChrome, object: nil)
        case .youtube(let c):
            c.onUserActivity?()
        }
    }
}
