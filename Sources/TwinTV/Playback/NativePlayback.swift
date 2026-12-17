import AVFoundation

/// QuickTime Player 的跳转与变速策略。
///
/// 拖动进度时只追关键帧（容差无限），松手再精确落到那一帧；同一时间只保留一次正在进行的跳转。
/// 常速用频谱算法保音质，明显变速改用时域算法：音高不变，又不会在 2× 时把频谱算法的 CPU 拉满。
/// 分辨率不在这里按窗口缩小。AVPlayer 会按逻辑点而不是像素降档，Retina 上会把 1080P 压成 720P。
enum NativePlaybackTuning {
    /// 与 1× 相差在这个范围内仍用频谱；再远就用时域。
    static let spectralRateSlack = 0.05

    static func timePitchAlgorithm(forRate rate: Double) -> AVAudioTimePitchAlgorithm {
        abs(rate - 1) <= spectralRateSlack ? .spectral : .timeDomain
    }
}

/// 拖动时过滤掉还落在同一关键帧里的小幅移动。精确跳转（松手、键盘）始终放行。
struct NativeScrubGate: Sendable {
    /// 大约一个常见关键帧间隔。再密的 seek 只会重复解同一帧。
    static let minimumDelta = 0.35

    private(set) var lastIssued: Double?

    mutating func allow(seconds: Double, precise: Bool) -> Bool {
        if precise {
            lastIssued = seconds
            return true
        }
        if let lastIssued, abs(seconds - lastIssued) < Self.minimumDelta {
            return false
        }
        lastIssued = seconds
        return true
    }
}

/// 一次跳转请求。`precise == false` 时画面跟手即可，不要求落到那一帧。
struct NativeSeekCoalescer: Sendable {
    struct Request: Equatable, Sendable {
        var seconds: Double
        var precise: Bool
    }

    private(set) var inFlight: Request?
    private var pending: Request?

    /// 没有在途跳转时返回应当立刻执行的请求；否则只记住最后一次。
    /// 已经排队的精确跳转不会被之后的粗跳转盖掉（松手必须落到那一帧）。
    mutating func submit(_ request: Request) -> Request? {
        if inFlight != nil {
            if request.precise || pending?.precise != true {
                pending = request
            }
            return nil
        }
        inFlight = request
        pending = nil
        return request
    }

    /// 在途跳转结束。有排队的就把它变成新的在途请求并返回。
    mutating func finish() -> Request? {
        inFlight = nil
        guard let next = pending else { return nil }
        pending = nil
        inFlight = next
        return next
    }
}

/// 把 `NativeScrubGate` 和 `NativeSeekCoalescer` 接到一次 `AVPlayer.seek` 上。
/// token 用来丢掉已经 `reset`（换片、卸下播放器）之后才回来的完成回调。
@MainActor
final class NativeSeekDriver {
    enum CompleteResult: Equatable {
        /// 这次完成属于旧播放器，调用方什么都不要做。
        case ignored
        /// 已经接着发出下一次跳转。
        case startedNext
        /// 队列空了。
        case idle
    }

    private var gate = NativeScrubGate()
    private var coalescer = NativeSeekCoalescer()
    private var token = 0
    private var perform: ((NativeSeekCoalescer.Request, Int) -> Void)?

    func bind(_ perform: @escaping (NativeSeekCoalescer.Request, Int) -> Void) {
        self.perform = perform
    }

    func reset() {
        token &+= 1
        gate = NativeScrubGate()
        coalescer = NativeSeekCoalescer()
    }

    func seek(seconds: Double, precise: Bool) {
        guard seconds.isFinite, gate.allow(seconds: seconds, precise: precise) else { return }
        let request = NativeSeekCoalescer.Request(seconds: seconds, precise: precise)
        if let start = coalescer.submit(request) {
            perform?(start, token)
        }
    }

    func complete(token: Int) -> CompleteResult {
        guard token == self.token else { return .ignored }
        guard let next = coalescer.finish() else { return .idle }
        perform?(next, token)
        return .startedNext
    }

    /// 发不出去（播放器已经没了）：清掉队列，避免完成回调再也等不来。
    func cancel(token: Int) {
        guard token == self.token else { return }
        coalescer = NativeSeekCoalescer()
    }
}
