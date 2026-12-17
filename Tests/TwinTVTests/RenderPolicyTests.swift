import AppKit
import Foundation
import Testing
@testable import TwinTV

/// 每帧都在跑的四条线路（弹幕、HDR 渲染、AI 增强、Anime4K）该不该跑、跑多快。
@Suite struct RenderPolicyTests {
    static let normal = RenderConditions(windowVisible: true, lowPower: false, thermal: .nominal)

    @Test(arguments: RenderWork.allCases)
    func 正常情况下全速运行(work: RenderWork) {
        let d = RenderPolicy.decide(work, Self.normal)
        #expect(d.run)
        #expect(d.maxFPS == nil)
    }

    @Test(arguments: RenderWork.allCases)
    func 窗口看不见时全部停下(work: RenderWork) {
        // 被别的窗口完全挡住、最小化、在别的桌面：画了也没人看。
        var c = Self.normal
        c.windowVisible = false
        #expect(!RenderPolicy.decide(work, c).run)
    }

    @Test func 低电量模式下停掉画质增强并把弹幕降到三十帧() {
        var c = Self.normal
        c.lowPower = true
        #expect(!RenderPolicy.decide(.enhance, c).run)
        #expect(!RenderPolicy.decide(.anime4k, c).run)
        #expect(RenderPolicy.decide(.danmaku, c) == RenderDecision(run: true, maxFPS: 30))
    }

    @Test func 低电量模式下画面本身照常渲染() {
        // HDR 渲染画的就是视频画面，停了会黑屏；也不降帧，否则视频会卡。
        var c = Self.normal
        c.lowPower = true
        #expect(RenderPolicy.decide(.hdr, c) == RenderDecision(run: true, maxFPS: nil))
    }

    @Test func 轻微发热不做任何限制() {
        var c = Self.normal
        c.thermal = .fair
        for work in RenderWork.allCases { #expect(RenderPolicy.decide(work, c) == RenderDecision(run: true, maxFPS: nil)) }
    }

    @Test(arguments: [ProcessInfo.ThermalState.serious, .critical])
    func 发热严重时停掉画质增强并把弹幕降到三十帧(thermal: ProcessInfo.ThermalState) {
        var c = Self.normal
        c.thermal = thermal
        #expect(!RenderPolicy.decide(.enhance, c).run)
        #expect(!RenderPolicy.decide(.anime4k, c).run)
        #expect(RenderPolicy.decide(.danmaku, c) == RenderDecision(run: true, maxFPS: 30))
        #expect(RenderPolicy.decide(.hdr, c).run)
    }

    @Test func 被限制时能说出原因() {
        var c = Self.normal
        #expect(RenderPolicy.limitReason(c) == nil)
        c.lowPower = true
        #expect(RenderPolicy.limitReason(c) == "低电量模式")
        c.thermal = .serious
        // 两个都有时说更要紧的那个。
        #expect(RenderPolicy.limitReason(c) == "设备发热")
    }

    @MainActor @Test func 还没放进窗口的视图不算不可见() {
        // 渲染视图常常先建好、接上播放器，稍后才放进窗口。如果这时判成“不可见”把线路暂停，
        // 之后放进一个本来就可见的窗口不会再有通知，线路就一直停着（黑屏 / 没弹幕）。
        let detached = NSView(frame: .zero)
        #expect(RenderGovernor.conditions(for: detached).windowVisible)
    }

    // MARK: 审查后补的

    @Test func 用户关掉自动暂停后低电量与发热时增强照常运行() {
        // 低电量模式可以是常开的设置：不给开关的话，这些用户的画质增强永远不会工作。
        var c = Self.normal
        c.lowPower = true
        c.thermal = .serious
        c.throttleEnhancement = false
        #expect(RenderPolicy.decide(.enhance, c).run)
        #expect(RenderPolicy.decide(.anime4k, c).run)
        // 弹幕的降帧不受这个开关影响。
        #expect(RenderPolicy.decide(.danmaku, c).maxFPS == 30)
        // 没有东西被暂停，也就没有“暂停原因”。
        #expect(RenderPolicy.enhancementPauseReason(c) == nil)
    }

    @Test func 默认在低电量与发热时暂停增强并给出原因() {
        var c = Self.normal
        #expect(c.throttleEnhancement)
        #expect(RenderPolicy.enhancementPauseReason(c) == nil)
        c.lowPower = true
        #expect(RenderPolicy.enhancementPauseReason(c) == "低电量模式，画质增强已暂停")
        c.thermal = .critical
        #expect(RenderPolicy.enhancementPauseReason(c) == "设备发热，画质增强已暂停")
    }

    @Test func 状态只在变化时通知且清空后能再次通知同一句() {
        // 之前清空状态时没有更新“上一次的状态”，于是同一个原因第二次出现时被当成没变化而不显示。
        var latch = StatusLatch()
        #expect(latch.update("设备发热，画质增强已暂停") == "设备发热，画质增强已暂停")
        #expect(latch.update("设备发热，画质增强已暂停") == nil)
        #expect(latch.update("") == "")
        #expect(latch.update("") == nil)
        #expect(latch.update("设备发热，画质增强已暂停") == "设备发热，画质增强已暂停")
    }

    // MARK: 画质增强的配置

    @Test func 增强配置没变且还是同一个视频时不重建() {
        let a = EnhancerConfig(superResolution: true, interpolation: false)
        #expect(!EnhancerConfig.needsRebuild(running: a, wanted: a, sameItem: true))
    }

    @Test func 运行中单独切换超分或插帧要重建() {
        // 之前只在换视频时重建：开着超分再打开插帧，要等下一个视频才生效。
        let running = EnhancerConfig(superResolution: true, interpolation: false)
        #expect(EnhancerConfig.needsRebuild(running: running, wanted: EnhancerConfig(superResolution: true, interpolation: true), sameItem: true))
        #expect(EnhancerConfig.needsRebuild(running: running, wanted: EnhancerConfig(superResolution: false, interpolation: true), sameItem: true))
    }

    @Test func 换了视频要重建() {
        let a = EnhancerConfig(superResolution: true, interpolation: true)
        #expect(EnhancerConfig.needsRebuild(running: a, wanted: a, sameItem: false))
        #expect(EnhancerConfig.needsRebuild(running: nil, wanted: a, sameItem: true))
    }

    // MARK: 发热恢复迟滞

    @Test func 发热降到fair后在冷却期内保持限制满三十秒才恢复() {
        var h = ThermalHysteresis(cooldown: 30)
        let t0 = Date(timeIntervalSince1970: 1000)
        // 冷启动就是 fair：不限制（Review Focus #5）
        let coldFair = h.update(thermal: .fair, now: t0)
        #expect(!coldFair)
        #expect(h.remainingCooldown(at: t0) == nil)

        // 进入 serious：立刻限制
        let hitSerious = h.update(thermal: .serious, now: t0 + 1)
        #expect(hitSerious)
        #expect(h.latched)

        // 降到 fair：开始计时，29 秒时仍限制
        let dropToFair = h.update(thermal: .fair, now: t0 + 10)
        #expect(dropToFair)
        #expect(h.remainingCooldown(at: t0 + 10) == 30)
        let at29s = h.update(thermal: .fair, now: t0 + 39)
        #expect(at29s)
        #expect(h.remainingCooldown(at: t0 + 39) == 1)

        // 满 30 秒：恢复
        let at30s = h.update(thermal: .fair, now: t0 + 40)
        #expect(!at30s)
        #expect(!h.latched)
        #expect(h.remainingCooldown(at: t0 + 40) == nil)
    }

    @Test func 冷却期间再次发热严重会重置三十秒计时() {
        var h = ThermalHysteresis(cooldown: 30)
        let t0 = Date(timeIntervalSince1970: 2000)
        let s1 = h.update(thermal: .serious, now: t0)
        #expect(s1)
        let f1 = h.update(thermal: .fair, now: t0 + 5)
        #expect(f1)
        // 过了 20 秒又回到 serious：必须清掉旧冷却起点（Review Focus #4）
        let s2 = h.update(thermal: .serious, now: t0 + 25)
        #expect(s2)
        #expect(h.remainingCooldown(at: t0 + 25) == nil)

        // 再次降到 fair：要从 t0 + 30 起重新算满 30 秒
        let f2 = h.update(thermal: .fair, now: t0 + 30)
        #expect(f2)
        let at29s = h.update(thermal: .fair, now: t0 + 59)
        #expect(at29s)
        let at30s = h.update(thermal: .fair, now: t0 + 60)
        #expect(!at30s)
    }

    @Test func 降到nominal立刻恢复不等冷却() {
        var h = ThermalHysteresis(cooldown: 30)
        let t0 = Date(timeIntervalSince1970: 3000)
        let c1 = h.update(thermal: .critical, now: t0)
        #expect(c1)
        let f1 = h.update(thermal: .fair, now: t0 + 5)
        #expect(f1)
        // 直接降到 nominal：立刻解除（Review Focus #5）
        let nom = h.update(thermal: .nominal, now: t0 + 6)
        #expect(!nom)
        #expect(!h.latched)
        #expect(h.remainingCooldown(at: t0 + 6) == nil)
    }

    @MainActor @Test func 发热快速抖动时旧冷却任务取消不会清掉新冷却任务() async {
        var expiredCount = 0
        let coordinator = ThermalCooldownCoordinator(cooldown: 0.5) { expiredCount += 1 }
        defer { coordinator.cancel() }
        let t0 = Date(timeIntervalSince1970: 5000)
        // serious → fair（调度任务 A）→ serious（取消 A）→ fair（调度任务 B）
        #expect(coordinator.process(.serious, now: t0) == .serious)
        #expect(coordinator.process(.fair, now: t0 + 0.01) == .serious)
        #expect(coordinator.hasScheduledCooldown)
        #expect(coordinator.process(.serious, now: t0 + 0.02) == .serious)
        #expect(!coordinator.hasScheduledCooldown)
        #expect(coordinator.process(.fair, now: t0 + 0.03) == .serious)
        // 让已被取消的任务 A 的 continuation 有机会跑完：不能把任务 B 的句柄清成 nil，也不能提前触发过期回调。
        try? await Task.sleep(for: .milliseconds(20))
        #expect(coordinator.hasScheduledCooldown)
        #expect(expiredCount == 0)
        // 再切回 nominal：必须能干净取消任务 B。
        #expect(coordinator.process(.nominal, now: t0 + 0.05) == .nominal)
        #expect(!coordinator.hasScheduledCooldown)
    }
}
