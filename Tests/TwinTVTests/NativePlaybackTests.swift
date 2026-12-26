import AVFoundation
import AppKit
import Observation
import os
import Testing
@testable import TwinTV

@Suite struct NativePlaybackTests {
    @Test @MainActor func 画中画返回按钮仅在占位期间接收点击() throws {
        _ = NSApplication.shared
        let host = PictureInPictureHostView(frame: NSRect(x: 0, y: 0, width: 360, height: 202))
        var returns = 0
        host.onReturn = { returns += 1 }
        #expect(host.hitTest(.zero) == nil)
        host.showPlaceholder(true)
        host.layoutSubtreeIfNeeded()
        let button = host.returnButton
        let point = host.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
        #expect(host.showingPlaceholder)
        #expect(host.hitTest(point) === button)
        #expect(host.hitTest(NSPoint(x: 3, y: 3)) == nil)
        button.performClick(nil)
        #expect(returns == 1)
        host.showPlaceholder(false)
        #expect(!host.showingPlaceholder && host.hitTest(point) == nil)
        button.performClick(nil)
        #expect(returns == 1)
    }

    @Test @MainActor func 非主窗口仅允许收回已有画中画() {
        _ = NSApplication.shared
        let host = PictureInPictureHostView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        let coordinator = PlayerView.Coordinator()
        coordinator.pictureInPictureHost = host
        coordinator.observeCommands()
        defer {
            coordinator.stopObservingCommands()
            coordinator.tearDownPictureInPicture()
        }
        let center = NotificationCenter.default
        center.post(name: .twinTogglePictureInPicture, object: nil)
        #expect(coordinator.controls.notice == nil)
        #expect(!host.showingPlaceholder)
        host.showPlaceholder(true)
        coordinator.controls.setPictureInPicture(active: true, available: true)
        center.post(name: .twinTogglePictureInPicture, object: nil)
        #expect(!host.showingPlaceholder)
        #expect(!coordinator.controls.pictureInPictureActive)
        #expect(coordinator.pictureInPictureController == nil)
    }

    @Test @MainActor func 点播有直播偏移时仍能调速且暂停长按不会起播() {
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey: PlayerPreferences.savedRateKey)
        defer { defaults.set(old, forKey: PlayerPreferences.savedRateKey) }
        let item = AVPlayerItem(asset: AVMutableComposition())
        item.configuredTimeOffsetFromLive = CMTime(seconds: 18, preferredTimescale: 600)
        let player = AVPlayer(playerItem: item)
        let controls = PlaybackControlsModel()
        controls.attach(player)
        defer { controls.detach() }
        #expect(!controls.isLivePlayback)
        controls.setRate(1.25)
        #expect(player.defaultRate == 1.25)
        controls.beginHoldSpeed()
        #expect(!controls.holdSpeeding && player.rate == 0)
        controls.attach(player, live: true)
        #expect(controls.isLivePlayback)
        controls.setRate(2)
        #expect(player.defaultRate == 1)
        #expect(PlayerPreferences.savedRate == 1.25)
        controls.attach(player)
        #expect(!controls.isLivePlayback && player.defaultRate == 1.25)
    }

    @Test @MainActor func 跳转步长与按钮图标一致() {
        for step in PlayerPreferences.seekSteps {
            #expect(PlayerPreferences.validSeekStep(step) == step)
            for name in ["gobackward", "goforward"] {
                #expect(NSImage(systemSymbolName: "\(name).\(Int(step))", accessibilityDescription: nil) != nil)
            }
        }
        for invalid in [0, -1, 999, Double.nan, .infinity] {
            #expect(PlayerPreferences.validSeekStep(invalid) == 10)
        }
    }

    @Test func 拖动中的小幅移动不重复跳转() {
        var gate = NativeScrubGate()
        let first = gate.allow(seconds: 10, precise: false)
        let tiny = gate.allow(seconds: 10.2, precise: false)
        let next = gate.allow(seconds: 10.5, precise: false)
        let precise = gate.allow(seconds: 10.1, precise: true)
        #expect(first)
        #expect(!tiny)
        #expect(next)
        #expect(precise)
    }

    @Test func 跳转进行中只保留最后一次() {
        var coalescer = NativeSeekCoalescer()
        let first = coalescer.submit(.init(seconds: 1, precise: false))
        let second = coalescer.submit(.init(seconds: 2, precise: false))
        let third = coalescer.submit(.init(seconds: 3, precise: false))
        let next = coalescer.finish()
        let done = coalescer.finish()
        #expect(first == .init(seconds: 1, precise: false))
        #expect(second == nil)
        #expect(third == nil)
        #expect(next == .init(seconds: 3, precise: false))
        #expect(done == nil)
    }

    @Test func 松手的精确跳转不会被随后的粗跳转盖掉() {
        var coalescer = NativeSeekCoalescer()
        _ = coalescer.submit(.init(seconds: 1, precise: false))
        let precise = coalescer.submit(.init(seconds: 8, precise: true))
        let coarse = coalescer.submit(.init(seconds: 3, precise: false))
        let next = coalescer.finish()
        #expect(precise == nil)
        #expect(coarse == nil)
        #expect(next == .init(seconds: 8, precise: true))
    }

    @Test func 常速用频谱变速用时域() {
        #expect(NativePlaybackTuning.timePitchAlgorithm(forRate: 1) == .spectral)
        #expect(NativePlaybackTuning.timePitchAlgorithm(forRate: 1.02) == .spectral)
        #expect(NativePlaybackTuning.timePitchAlgorithm(forRate: 0.5) == .timeDomain)
        #expect(NativePlaybackTuning.timePitchAlgorithm(forRate: 2) == .timeDomain)
    }

    @Test @MainActor func 两处控制条都隐藏才停表() {
        let model = PlaybackControlsModel()
        let window = NSObject()
        let fullScreen = NSObject()
        #expect(model.publishesPlaybackClock)
        model.setChromeVisible(false, source: ObjectIdentifier(window))
        #expect(!model.publishesPlaybackClock)
        model.setChromeVisible(true, source: ObjectIdentifier(fullScreen))
        #expect(model.publishesPlaybackClock)
        model.setChromeVisible(false, source: ObjectIdentifier(fullScreen))
        #expect(!model.publishesPlaybackClock)
        model.removeChromeSource(ObjectIdentifier(window))
        model.removeChromeSource(ObjectIdentifier(fullScreen))
        #expect(model.publishesPlaybackClock)
    }

    @Test @MainActor func 排队的跳转在上一次完成后再发出() {
        let driver = NativeSeekDriver()
        var ran: [Double] = []
        driver.bind { request, _ in ran.append(request.seconds) }
        driver.seek(seconds: 5, precise: false)
        driver.seek(seconds: 9, precise: true)
        driver.seek(seconds: 4, precise: false)
        #expect(ran == [5])
        #expect(driver.complete(token: 0) == .startedNext)
        #expect(ran == [5, 9])
        #expect(driver.complete(token: 0) == .idle)
    }

    @Test @MainActor func 重置后旧的完成回调不再发跳转() {
        let driver = NativeSeekDriver()
        var ran: [Double] = []
        driver.bind { request, _ in ran.append(request.seconds) }
        driver.seek(seconds: 5, precise: false)
        driver.seek(seconds: 9, precise: true)
        driver.reset()
        #expect(driver.complete(token: 0) == .ignored)
        #expect(ran == [5])
    }

    @Test @MainActor func 重复写入相同控制状态不触发SwiftUI观察失效() {
        let model = PlaybackControlsModel()
        model.setFullScreen(true)
        model.setPictureInPicture(active: true, available: true)
        model.setRate(1.5)

        let invalidations = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = model.fullScreenActive
            _ = model.pictureInPictureActive
            _ = model.pictureInPictureAvailable
            _ = model.playbackRate
        } onChange: {
            invalidations.withLock { $0 += 1 }
        }
        // 写入相同值不应触发任何观察失效。
        model.setFullScreen(true)
        model.setPictureInPicture(active: true, available: true)
        model.setRate(1.5)
        #expect(invalidations.withLock { $0 } == 0)

        // 真正变化时才触发一次。
        model.setFullScreen(false)
        #expect(invalidations.withLock { $0 } == 1)
    }

    @Test @MainActor func detach清理通知并复位播放态() {
        let model = PlaybackControlsModel()
        let player = AVPlayer()
        model.attach(player)
        model.showNotice("测试提示")
        #expect(model.notice == "测试提示")
        model.detach()
        #expect(!model.isAttached)
        #expect(!model.isPlaying)
        #expect(model.notice == nil)
        #expect(model.currentTime == 0)
        #expect(model.duration == 0)
    }
}
