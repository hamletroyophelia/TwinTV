import AVFoundation
import MediaPlayer

/// 系统“正在播放”：控制中心与键盘媒体键（播放/暂停、上一首/下一首、进度跳转）。
/// 同时支持 B 站（AVPlayer）与 YouTube（自定义控制回调）；页面关闭时 `clear`。
@MainActor
enum NowPlaying {
    struct Controller {
        let owner: ObjectIdentifier
        let play: @MainActor () -> Void
        let pause: @MainActor () -> Void
        let togglePlayPause: @MainActor () -> Void
        let seek: @MainActor (Double) -> Void
        let next: (@MainActor () -> Void)?
    }

    private static var configured = false
    /// 当前响应媒体键的控制器（B 站或 YouTube）。
    private(set) static var current: Controller?

    static func update(player: AVPlayer, title: String, artist: String, duration: Double,
                       next: (@MainActor () -> Void)? = nil) {
        let elapsed = player.currentTime().seconds
        update(
            owner: player,
            title: title,
            artist: artist,
            elapsed: elapsed,
            duration: duration,
            rate: Double(player.rate),
            play: { [weak player] in player?.play() },
            pause: { [weak player] in player?.pause() },
            togglePlayPause: { [weak player] in
                guard let player else { return }
                if PlaybackControlsModel.shouldPause(status: player.timeControlStatus, rate: player.rate) {
                    player.pause()
                } else { player.play() }
            },
            seek: { [weak player] position in
                guard position.isFinite, position >= 0 else { return }
                player?.currentItem?.cancelPendingSeeks()
                player?.seek(to: CMTime(seconds: position, preferredTimescale: 600))
            }, next: next
        )
    }

    static func update(
        owner: AnyObject,
        title: String,
        artist: String,
        elapsed: Double,
        duration: Double,
        rate: Double,
        play: @escaping @MainActor () -> Void,
        pause: @escaping @MainActor () -> Void,
        togglePlayPause: @escaping @MainActor () -> Void,
        seek: @escaping @MainActor (Double) -> Void,
        next: (@MainActor () -> Void)? = nil
    ) {
        configureCommands()
        current = Controller(
            owner: ObjectIdentifier(owner),
            play: play,
            pause: pause,
            togglePlayPause: togglePlayPause,
            seek: seek,
            next: next
        )
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPMediaItemPropertyPlaybackDuration: duration.isFinite ? max(0, duration) : 0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed.isFinite ? max(0, elapsed) : 0,
            MPNowPlayingInfoPropertyPlaybackRate: rate.isFinite ? max(0, rate) : 0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        MPNowPlayingInfoCenter.default().playbackState = rate > 0 ? .playing : .paused
    }

    static func clear(player: AVPlayer) {
        clear(owner: player)
    }

    static func clear(owner: AnyObject) {
        guard current?.owner == ObjectIdentifier(owner) else { return }
        current = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    private static func configureCommands() {
        guard !configured else { return }
        configured = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { _ in
            Task { @MainActor in current?.play() }
            return .success
        }
        center.pauseCommand.addTarget { _ in
            Task { @MainActor in current?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { _ in
            Task { @MainActor in current?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { _ in
            Task { @MainActor in current?.next?() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in current?.seek(position) }
            return .success
        }
    }
}
