import AppKit
import Foundation

// 渲染调度：每帧都在跑的四条线路（弹幕、HDR 渲染、AI 增强、Anime4K）该不该跑、跑多快。
// 之前它们各跑各的，不看系统状态：窗口被挡住、最小化、机器发热、开了低电量模式时照常全速。
// 现在统一问 RenderPolicy：窗口看不见就全停；低电量或发热严重时停掉最吃 GPU 的画质增强，并把弹幕降到 30 帧。

/// 一条每帧线路。
enum RenderWork: CaseIterable, Sendable {
    /// 弹幕的滚动（CALayer 位置更新）。
    case danmaku
    /// HDR / 杜比视界的自绘（Metal 色调映射）。它画的就是视频画面本身。
    case hdr
    /// 系统 AI 超分 / 插帧。
    case enhance
    /// Anime4K 着色器链。
    case anime4k
}

/// CPU 渲染调度档位：避免在 120Hz ProMotion 屏上无谓空转拉高 CPU 占用。
enum CPUPowerMode: String, CaseIterable, Identifiable, Sendable {
    /// 极致省电：弹幕 30fps，HDR 最高 60fps。
    case efficiency
    /// 均衡节能（推荐默认）：弹幕与 HDR 封顶 60fps，暂停或无弹幕时完全冻结 DisplayLink。
    case balanced
    /// 高帧流畅：跟随屏幕最高刷新率（如 120Hz ProMotion）。
    case performance

    var id: String { rawValue }
    var title: String {
        switch self {
        case .efficiency: "极致省电（30Hz）"
        case .balanced: "均衡节能（60Hz · 推荐）"
        case .performance: "高帧流畅（120Hz）"
        }
    }
}

/// 决策依据的系统状态。
struct RenderConditions: Equatable, Sendable {
    /// 所在窗口有没有任何一部分在屏幕上看得见（没被完全挡住、没最小化、在当前桌面）。
    var windowVisible: Bool
    /// 系统的低电量模式。
    var lowPower: Bool
    /// 系统报告的发热程度。
    var thermal: ProcessInfo.ThermalState
    /// 低电量 / 发热时是否自动暂停画质增强（设置 › 画质与增强，默认开）。
    /// 低电量模式可以是常开的系统设置；不给这个开关，那些用户的画质增强就永远不工作。
    var throttleEnhancement = true
    /// CPU 渲染调度档位（默认 .performance 保持纯策略调用兼容；应用运行时由 RenderGovernor 读取用户设置，默认 .balanced）。
    var cpuMode: CPUPowerMode = .performance
}

/// 只在状态变化时通知一次。清空（空字符串）也算一次变化，所以同一句话隔一次清空后能再次通知。
struct StatusLatch {
    private var last: String?

    /// 状态变了就返回它（交给界面），没变返回 nil。
    mutating func update(_ status: String) -> String? {
        guard status != last else { return nil }
        last = status
        return status
    }
}

struct RenderDecision: Equatable, Sendable {
    /// 这条线路现在该不该跑。
    var run: Bool
    /// 帧率上限；nil 表示跟屏幕刷新率走。
    var maxFPS: Int?
}

enum RenderPolicy {
    /// 需要省资源：低电量模式，或发热到“严重”及以上（这时系统自己已经在降频了）。
    static func constrained(_ c: RenderConditions) -> Bool {
        c.lowPower || c.thermal == .serious || c.thermal == .critical
    }

    static func decide(_ work: RenderWork, _ c: RenderConditions) -> RenderDecision {
        // 看不见就不画：四条线路都停。画面恢复可见时各自从当前播放位置接着来。
        guard c.windowVisible else { return RenderDecision(run: false, maxFPS: nil) }
        guard constrained(c) else {
            switch (work, c.cpuMode) {
            case (.danmaku, .efficiency):
                return RenderDecision(run: true, maxFPS: 30)
            case (.danmaku, .balanced):
                return RenderDecision(run: true, maxFPS: 60)
            case (.hdr, .efficiency), (.hdr, .balanced):
                // 视频源绝大多数为 24/30/60fps，封顶 60Hz 避免 120Hz ProMotion 空转倍增 CPU/GPU 负载。
                return RenderDecision(run: true, maxFPS: 60)
            default:
                return RenderDecision(run: true, maxFPS: nil)
            }
        }
        switch work {
        case .hdr:
            // 画的是视频画面本身：停了黑屏，降帧视频会卡。照常。
            return RenderDecision(run: true, maxFPS: nil)
        case .danmaku:
            // 弹幕降到 30 帧：滚动略不如 60 / 120 帧顺，但文字照样看得清。
            return RenderDecision(run: true, maxFPS: 30)
        case .enhance, .anime4k:
            // 画质增强是锦上添花，也是最吃 GPU 的：让位，画面回到原始片源。用户可以在设置里关掉这个自动暂停。
            return RenderDecision(run: !c.throttleEnhancement, maxFPS: nil)
        }
    }

    /// 画质增强被自动暂停时给界面看的一句话；没有被暂停（包括用户关掉了自动暂停）时为 nil。
    static func enhancementPauseReason(_ c: RenderConditions) -> String? {
        guard c.throttleEnhancement, let reason = limitReason(c) else { return nil }
        return "\(reason)，画质增强已暂停"
    }

    /// 正在被限制的原因（给界面显示）；没有限制时为 nil。发热比低电量更要紧。
    static func limitReason(_ c: RenderConditions) -> String? {
        if c.thermal == .serious || c.thermal == .critical { return "设备发热" }
        if c.lowPower { return "低电量模式" }
        return nil
    }
}

/// 发热恢复迟滞：进入 serious / critical 立刻限制；降到 nominal 立刻解除；
/// 降到 fair 时需持续满 `cooldown` 秒（默认 30 秒）才解除，避免在 serious ↔ fair 边缘反复开关画质增强。
struct ThermalHysteresis: Sendable {
    static let defaultCooldown: TimeInterval = 30

    let cooldown: TimeInterval
    private(set) var latched = false
    private var cooledAt: Date?

    init(cooldown: TimeInterval = defaultCooldown) {
        self.cooldown = cooldown
    }

    /// 喂入当前系统发热状态，返回“是否仍应按发热受限处理”。
    mutating func update(thermal: ProcessInfo.ThermalState, now: Date) -> Bool {
        switch thermal {
        case .serious, .critical:
            latched = true
            cooledAt = nil
            return true
        case .nominal:
            latched = false
            cooledAt = nil
            return false
        case .fair:
            guard latched else { return false }
            if let start = cooledAt {
                if now.timeIntervalSince(start) >= cooldown {
                    latched = false
                    cooledAt = nil
                    return false
                }
                return true
            }
            cooledAt = now
            return true
        @unknown default:
            return latched
        }
    }

    /// 正在 fair 冷却期时返回剩余秒数；其余情况返回 nil。
    func remainingCooldown(at now: Date) -> TimeInterval? {
        guard latched, let start = cooledAt else { return nil }
        return max(0, cooldown - now.timeIntervalSince(start))
    }
}

/// 持有发热迟滞状态机与冷却定时器的协调器：负责在进入 fair 冷却期时排定一次复查任务，
/// 并通过 token 保证被取消的旧任务绝不会误清后续新排定的任务。
@MainActor
final class ThermalCooldownCoordinator {
    private var hysteresis: ThermalHysteresis
    private var cooldownTask: Task<Void, Never>?
    private var cooldownToken: UUID?
    private let onCooldownExpired: @MainActor () -> Void

    init(
        cooldown: TimeInterval = ThermalHysteresis.defaultCooldown,
        onCooldownExpired: @escaping @MainActor () -> Void = {
            NotificationCenter.default.post(name: RenderGovernor.changed, object: nil)
        }
    ) {
        self.hysteresis = ThermalHysteresis(cooldown: cooldown)
        self.onCooldownExpired = onCooldownExpired
    }

    var hasScheduledCooldown: Bool { cooldownTask != nil }

    func process(_ raw: ProcessInfo.ThermalState, now: Date = Date()) -> ProcessInfo.ThermalState {
        let constrained = hysteresis.update(thermal: raw, now: now)
        if raw == .fair, constrained, let remaining = hysteresis.remainingCooldown(at: now) {
            if cooldownTask == nil {
                let wait = remaining
                let token = UUID()
                cooldownToken = token
                cooldownTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(wait))
                    guard let self, !Task.isCancelled, self.cooldownToken == token else { return }
                    self.cooldownTask = nil
                    self.cooldownToken = nil
                    self.onCooldownExpired()
                }
            }
            return .serious
        }
        cancel()
        return raw
    }

    func cancel() {
        cooldownTask?.cancel()
        cooldownTask = nil
        cooldownToken = nil
    }
}

/// 系统状态的来源：低电量与发热变化时发通知，各条线路据此重新决定。
@MainActor
enum RenderGovernor {
    /// 低电量 / 发热状态变了。
    nonisolated static let changed = Notification.Name("TwinRenderGovernorChanged")
    /// 设置键：低电量 / 发热时自动暂停画质增强。
    nonisolated static let throttleKey = "render.throttleEnhancement"
    /// 设置键：CPU 渲染调度档位（默认 balanced 60Hz，大幅降低 ProMotion 空转占用）。
    nonisolated static let cpuModeKey = "render.cpuMode"
    private static var installed = false
    /// “低电量或发热时自动暂停”与 CPU 调度档位变化时，按条件变化通知各条线路。
    private static var throttleWatch: PreferenceWatch<String>?
    private static let thermalCoordinator = ThermalCooldownCoordinator()

    nonisolated static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            throttleKey: true,
            cpuModeKey: CPUPowerMode.balanced.rawValue,
        ])
    }

    /// 开始监听系统通知（幂等）。
    static func install() {
        guard !installed else { return }
        installed = true
        // 系统要求：先读一次 thermalState，之后才会发发热变化的通知（见 NSProcessInfo.h）；同时喂入迟滞状态机。
        _ = thermalCoordinator.process(ProcessInfo.processInfo.thermalState)
        NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { _ = thermalCoordinator.process(ProcessInfo.processInfo.thermalState) }
            NotificationCenter.default.post(name: changed, object: nil)
        }
        NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { _ in
            NotificationCenter.default.post(name: changed, object: nil)
        }
        throttleWatch = PreferenceWatch {
            "\(systemConditions.throttleEnhancement)|\(systemConditions.cpuMode.rawValue)"
        } onChange: { _ in
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// 不看窗口的系统状态（电量、发热、用户的自动暂停开关与 CPU 调度档位）。
    static var systemConditions: RenderConditions {
        let d = UserDefaults.standard
        let mode = CPUPowerMode(rawValue: d.string(forKey: cpuModeKey) ?? "") ?? .balanced
        return RenderConditions(
            windowVisible: true, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
            thermal: thermalCoordinator.process(ProcessInfo.processInfo.thermalState),
            throttleEnhancement: d.object(forKey: throttleKey) as? Bool ?? true,
            cpuMode: mode)
    }

    /// 某个视图当前面对的状态。
    static func conditions(for view: NSView) -> RenderConditions {
        var c = systemConditions
        // 还没放进窗口的视图不算“不可见”：这时暂停的话，之后放进一个本来就可见的窗口不会再有通知，
        // 线路会一直停着。没有窗口的视图本来也不会被刷新驱动，放着不管没有开销。
        c.windowVisible = view.window.map { $0.occlusionState.contains(.visible) } ?? true
        return c
    }

    static func decision(_ work: RenderWork, for view: NSView) -> RenderDecision {
        RenderPolicy.decide(work, conditions(for: view))
    }

    /// 画质增强现在允不允许开（只看电量、发热与用户开关，不看窗口）。
    static var allowsEnhancement: Bool { RenderPolicy.decide(.enhance, systemConditions).run }

    /// 画质增强被自动暂停时的说明；没有被暂停时为 nil。
    static var enhancementPauseReason: String? { RenderPolicy.enhancementPauseReason(systemConditions) }

    /// 把决定套到一条 display link 上：暂停 / 恢复，以及帧率上限。
    static func apply(_ decision: RenderDecision, to link: CADisplayLink?) {
        guard let link else { return }
        if link.isPaused == decision.run { link.isPaused = !decision.run }
        if let fps = decision.maxFPS {
            let rate = Float(fps)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(rate, 24), maximum: rate, preferred: rate)
        } else {
            link.preferredFrameRateRange = .default
        }
    }
}

/// 画质增强的配置：开了哪几项。
struct EnhancerConfig: Equatable, Sendable {
    var superResolution: Bool
    var interpolation: Bool

    /// 要不要重建处理引擎：换了视频，或开着的项目和正在运行的不一样（包括还没在运行）。
    static func needsRebuild(running: EnhancerConfig?, wanted: EnhancerConfig, sameItem: Bool) -> Bool {
        !sameItem || running != wanted
    }
}
