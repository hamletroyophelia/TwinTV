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
}
