import AVFoundation
import AppKit
import Foundation
import Testing
@testable import TwinTV

@Suite("播放器滚轮与快捷键隔离测试", .serialized)
@MainActor
struct ScrollAndShortcutTests {
    final class ScrollRecorderView: NSView {
        var receivedScrollCount = 0
        override func scrollWheel(with event: NSEvent) {
            receivedScrollCount += 1
        }
    }

    @Test("PassivePlayerView 不成为第一响应者，且将滚轮事件转发给父级 ScrollView 而非拖拽播放进度")
    func passivePlayerViewForwardsScrollWithoutScrubbing() {
        let recorder = ScrollRecorderView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let playerView = PassivePlayerView(frame: recorder.bounds)
        recorder.addSubview(playerView)

        #expect(playerView.acceptsFirstResponder == false)

        if let cgEvent = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: 24,
            wheel2: 0,
            wheel3: 0
        ), let nsEvent = NSEvent(cgEvent: cgEvent) {
            playerView.scrollWheel(with: nsEvent)
            #expect(recorder.receivedScrollCount == 1)

            // 全屏模式下未绑定滚轮动作时静默吞掉，绝不拖拽播放进度。
            playerView.isFullScreenHost = true
            playerView.scrollWheel(with: nsEvent)
            #expect(recorder.receivedScrollCount == 1)
        }
    }

    @Test("PassivePlayerView.handleInterceptedScroll 消费滚轮事件并直达外层 ScrollView，全屏下静默吞掉")
    func passivePlayerViewInterceptsScrollBeforeAVKit() {
        let upKey = PlayerPreferences.MouseTrigger.scrollUp.key
        let downKey = PlayerPreferences.MouseTrigger.scrollDown.key
        let savedUp = UserDefaults.standard.object(forKey: upKey)
        let savedDown = UserDefaults.standard.object(forKey: downKey)
        defer {
            if let savedUp { UserDefaults.standard.set(savedUp, forKey: upKey) } else { UserDefaults.standard.removeObject(forKey: upKey) }
            if let savedDown { UserDefaults.standard.set(savedDown, forKey: downKey) } else { UserDefaults.standard.removeObject(forKey: downKey) }
        }
        UserDefaults.standard.set(PlayerPreferences.MouseAction.none.rawValue, forKey: upKey)
        UserDefaults.standard.set(PlayerPreferences.MouseAction.none.rawValue, forKey: downKey)

        let outer = ScrollRecorderView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let playerView = PassivePlayerView(frame: outer.bounds)
        outer.addSubview(playerView)

        if let cgEvent = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: -36,
            wheel2: 0,
            wheel3: 0
        ), let nsEvent = NSEvent(cgEvent: cgEvent) {
            let returned = playerView.handleInterceptedScroll(nsEvent)
            #expect(returned == nil)
            #expect(outer.receivedScrollCount == 1)

            playerView.isFullScreenHost = true
            let fsReturned = playerView.handleInterceptedScroll(nsEvent)
            #expect(fsReturned == nil)
            #expect(outer.receivedScrollCount == 1)
        }
    }

    @Test("PlayerChromeAutoHider 在未绑定滚轮动作时转发给父级视图，不落入 AVPlayerView")
    func autoHiderForwardsScrollWhenUnbound() {
        let upKey = PlayerPreferences.MouseTrigger.scrollUp.key
        let downKey = PlayerPreferences.MouseTrigger.scrollDown.key
        let savedUp = UserDefaults.standard.object(forKey: upKey)
        let savedDown = UserDefaults.standard.object(forKey: downKey)
        defer {
            if let savedUp { UserDefaults.standard.set(savedUp, forKey: upKey) } else { UserDefaults.standard.removeObject(forKey: upKey) }
            if let savedDown { UserDefaults.standard.set(savedDown, forKey: downKey) } else { UserDefaults.standard.removeObject(forKey: downKey) }
        }
        UserDefaults.standard.set(PlayerPreferences.MouseAction.none.rawValue, forKey: upKey)
        UserDefaults.standard.set(PlayerPreferences.MouseAction.none.rawValue, forKey: downKey)

        let recorder = ScrollRecorderView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let hider = PlayerChromeAutoHider(frame: recorder.bounds)
        var triggeredAction = false
        hider.onMouseAction = { _ in triggeredAction = true }
        recorder.addSubview(hider)

        if let cgEvent = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: -30,
            wheel2: 0,
            wheel3: 0
        ), let nsEvent = NSEvent(cgEvent: cgEvent) {
            hider.scrollWheel(with: nsEvent)
            #expect(recorder.receivedScrollCount == 1)
            #expect(triggeredAction == false)
        }
    }

    @Test("YouTubeHostView 在未绑定滚轮动作时同样将滚轮转发给外层页面滚动")
    func youtubeHostViewForwardsScrollWhenUnbound() {
        let upKey = PlayerPreferences.MouseTrigger.scrollUp.key
        let downKey = PlayerPreferences.MouseTrigger.scrollDown.key
        let savedUp = UserDefaults.standard.object(forKey: upKey)
        let savedDown = UserDefaults.standard.object(forKey: downKey)
        defer {
            if let savedUp { UserDefaults.standard.set(savedUp, forKey: upKey) } else { UserDefaults.standard.removeObject(forKey: upKey) }
            if let savedDown { UserDefaults.standard.set(savedDown, forKey: downKey) } else { UserDefaults.standard.removeObject(forKey: downKey) }
        }
        UserDefaults.standard.set(PlayerPreferences.MouseAction.none.rawValue, forKey: upKey)
        UserDefaults.standard.set(PlayerPreferences.MouseAction.none.rawValue, forKey: downKey)

        let recorder = ScrollRecorderView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let host = YouTubeHostView(frame: recorder.bounds)
        recorder.addSubview(host)

        if let cgEvent = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: -20,
            wheel2: 0,
            wheel3: 0
        ), let nsEvent = NSEvent(cgEvent: cgEvent) {
            host.scrollWheel(with: nsEvent)
            #expect(recorder.receivedScrollCount == 1)
        }
    }

    @Test("PlaybackMenuState 在输入文字或打开上层浮层时自动屏蔽无修饰键播放快捷键")
    func menuStateSuppressesPlainShortcutsDuringTypingOrOverlay() {
        let state = PlaybackMenuState.shared
        let savedTyping = state.typing
        let savedOverlay = state.overlayBlockingShortcuts
        defer {
            state.typing = savedTyping
            state.overlayBlockingShortcuts = savedOverlay
        }

        state.typing = false
        state.overlayBlockingShortcuts = false
        #expect(state.suppressesPlainShortcuts == false)

        state.typing = true
        #expect(state.suppressesPlainShortcuts == true)
        #expect(PlaybackMenuState.isTextInputActive == true)

        state.typing = false
        state.overlayBlockingShortcuts = true
        #expect(state.suppressesPlainShortcuts == true)
        #expect(PlaybackMenuState.isTextInputActive == true)
    }

    @Test("PassivePlayerView 与 YouTube 嵌入播放器默认关闭帧图像分析，避免触发 mediaanalysisd 高 CPU")
    func playersDisableMediaAnalysis() {
        let playerView = PassivePlayerView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        #expect(playerView.allowsVideoFrameAnalysis == false)

        let controller = YouTubePlayerController()
        let webView = controller.ensureWebView()
        #expect(webView.configuration.preferences.isTextInteractionEnabled == false)
    }

    @Test("PlaybackControlsModel.shouldPause 在播放中、缓冲等待中或 rate > 0 时均判定为暂停")
    func shouldPauseCoversPlayingAndWaitingStates() {
        #expect(PlaybackControlsModel.shouldPause(status: .paused, rate: 0) == false)
        #expect(PlaybackControlsModel.shouldPause(status: .playing, rate: 1) == true)
        #expect(PlaybackControlsModel.shouldPause(status: .waitingToPlayAtSpecifiedRate, rate: 0) == true)
        #expect(PlaybackControlsModel.shouldPause(status: .waitingToPlayAtSpecifiedRate, rate: 1) == true)
        #expect(PlaybackControlsModel.shouldPause(status: .paused, rate: 1) == true)
    }

    @Test("HoldToSpeedMonitor 拦截无修饰空格键以切换播放/暂停，且遵循输入态与自定义快捷键")
    func spacebarMonitorTogglesPlaybackAndRespectsGuards() {
        #expect(HoldToSpeedMonitor.shouldInterceptSpacebar(shortcut: StoredShortcut(key: " ", modifiers: [])) == true)
        #expect(HoldToSpeedMonitor.shouldInterceptSpacebar(shortcut: StoredShortcut(key: " ", modifiers: [.command])) == false)
        #expect(HoldToSpeedMonitor.shouldInterceptSpacebar(shortcut: StoredShortcut(key: "k", modifiers: [])) == false)
        #expect(HoldToSpeedMonitor.shouldInterceptSpacebar(shortcut: nil) == false)

        let state = PlaybackMenuState.shared
        let savedTyping = state.typing
        let savedOverlay = state.overlayBlockingShortcuts
        let savedShortcut = UserDefaults.standard.object(forKey: ShortcutCommand.playPause.key)
        let owner = NSObject()
        let player = AVPlayer()
        let controls = PlaybackControlsModel()
        defer {
            controls.detach()
            PlaybackCenter.shared.release(owner: owner)
            state.typing = savedTyping
            state.overlayBlockingShortcuts = savedOverlay
            if let savedShortcut {
                UserDefaults.standard.set(savedShortcut, forKey: ShortcutCommand.playPause.key)
            } else {
                UserDefaults.standard.removeObject(forKey: ShortcutCommand.playPause.key)
            }
        }

        UserDefaults.standard.set(ShortcutCommand.playPause.defaultShortcut.storage, forKey: ShortcutCommand.playPause.key)
        PlaybackCenter.shared.claim(owner: owner) {}
        controls.attach(player)
        state.typing = false
        state.overlayBlockingShortcuts = false

        // 活跃播放器下空格被消费，且重复按键不重复触发。
        #expect(HoldToSpeedMonitor.shared.handleSpacebarForTesting(isRepeat: false) == true)
        #expect(HoldToSpeedMonitor.shared.handleSpacebarForTesting(isRepeat: true) == true)

        // 打开命令面板/输入文字时不拦截空格。
        state.typing = true
        #expect(HoldToSpeedMonitor.shared.handleSpacebarForTesting(isRepeat: false) == false)

        // 浮层关闭时兜底复位 typing 后恢复响应空格。
        state.clearTypingIfNoTextResponder()
        #expect(state.typing == false)
        #expect(HoldToSpeedMonitor.shared.handleSpacebarForTesting(isRepeat: false) == true)
    }

    @Test("PassivePlayerView 禁用 AVKit 内部容器的 NSClickGestureRecognizer，防止吞掉暂停按钮与单击画面")
    func passivePlayerViewDisablesInternalClickRecognizers() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
            styleMask: [.titled],
            backing: .buffered,
            defer: false)
        let playerView = PassivePlayerView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        playerView.controlsStyle = .none
        window.contentView?.addSubview(playerView)
        window.layoutIfNeeded()
        playerView.disableInternalClickRecognizers()

        let overlay = playerView.contentOverlayView
        var enabledClickCount = 0
        func inspect(_ view: NSView) {
            if view === overlay { return }
            for recognizer in view.gestureRecognizers where recognizer is NSClickGestureRecognizer {
                if recognizer.isEnabled || recognizer.delaysPrimaryMouseButtonEvents {
                    enabledClickCount += 1
                }
            }
            for subview in view.subviews { inspect(subview) }
        }
        inspect(playerView)
        #expect(enabledClickCount == 0)
    }
}
