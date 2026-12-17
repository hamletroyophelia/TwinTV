import AVFoundation
import Testing
@testable import TwinTV

@Suite struct NativePlaybackTests {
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
}
