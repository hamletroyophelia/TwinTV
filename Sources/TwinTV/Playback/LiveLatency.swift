import Foundation

/// 直播要离直播点多远、什么时候才允许往前跳。
///
/// 每次缓冲都 seek 回直播点，画面就会一卡一跳。这里只在明显落后，或已经播起来后又卡住且直播点跑远时，才跳一次。
enum LiveLatencyPolicy {
    /// 起播停在直播点后面这么多秒，给本机转发和网络抖动留缓冲。
    static let offset: Double = 8
    /// 落后超过这么多秒才追。普通的几秒卡顿不跳。
    static let catchUpLatency: Double = 24
    /// 已经在播之后，连续缓冲这么多秒，并且直播点已经跑到偏移之外，才当成卡住。
    static let stuckWait: Double = 12

    enum Action: Equatable {
        case none
        case seek
    }

    /// `latency` 是直播点减去当前播放时间（秒）。`waiting` 是连续处于缓冲状态的秒数。
    static func action(latency: Double, waiting: Double, hasPlayed: Bool) -> Action {
        guard latency.isFinite else { return .none }
        if latency > catchUpLatency { return .seek }
        if hasPlayed, waiting >= stuckWait, latency > offset + 3 { return .seek }
        return .none
    }
}
