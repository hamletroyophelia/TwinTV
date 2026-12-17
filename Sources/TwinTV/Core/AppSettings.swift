import Foundation

/// 偏好设置的键与默认值，存放在 UserDefaults（域 com.wiliwili.mac）。
/// 界面用 `@AppStorage(AppSettings.Key.xxx)` 读写，默认值由 `registerDefaults()` 在启动时登记，各处不再各写一份。
enum AppSettings {
    enum Key {
        /// 去除广告：首页推荐里的广告网页与推广视频都不显示。wiliwili 原版没有这个开关（总是显示）。
        static let removeAds = "removeAds"
        /// 上报播放记录（登录后），对应上游 VideoDetail::REPORT_HISTORY，默认开。
        static let reportHistory = "reportHistory"
        /// 播放方式，对应上游 PLAYER_STRATEGY：0 自动播放推荐（默认），1 自动播放分集，2 循环当前视频，3 播完暂停。
        static let playerStrategy = "playerStrategy"
        /// HDR 视频：屏幕支持 HDR（EDR）时加入 HDR 真彩 / 杜比视界一档，默认开。
        static let hdr = "hdr"
        /// 断点续播：登录后从上次看到的位置继续（BiliKit / 官方客户端行为），默认开。
        static let resumePlayback = "resumePlayback"
        /// 跳过片头片尾（wiliwili 同名设置），默认开。
        static let skipClips = "skipClips"
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            Key.removeAds: true,
            Key.reportHistory: true,
            Key.playerStrategy: 0,
            Key.hdr: true,
            Key.resumePlayback: true,
            Key.skipClips: true,
        ])
    }
}
