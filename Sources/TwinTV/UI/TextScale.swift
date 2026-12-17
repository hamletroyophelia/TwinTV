import Foundation
import Observation
import Synchronization

/// 界面文字大小的档位（设置 › 通用 › 文字大小）。
///
/// macOS 没有公开的接口能读到“系统设置 › 辅助功能 › 显示 › 文字大小”——那个设置只对系统自带的几个 App 生效，
/// 所以这里做成 App 自己的设置，而不是自动跟随系统。
/// 最大档只到 1.15：标签栏、胶囊这些控件的高度是固定的，再大文字会被裁掉。
enum TwinTextSize: String, CaseIterable, Sendable {
    case small, standard, large, xlarge

    static let settingKey = "general.textSize"

    init(setting: String?) {
        self = setting.flatMap(TwinTextSize.init(rawValue:)) ?? .standard
    }

    var scale: Double {
        switch self {
        case .small: 0.93
        case .standard: 1
        case .large: 1.08
        case .xlarge: 1.15
        }
    }

    var title: String {
        switch self {
        case .small: "小"
        case .standard: "标准"
        case .large: "大"
        case .xlarge: "特大"
        }
    }
}

/// 当前的文字缩放。`TwinFont` 的全部字号都乘上它。
/// 通过 `ObservationRegistrar` 暴露给 SwiftUI：任意在 `body` 中读取 `TwinFont` 的视图会自动订阅缩放变化，
/// 改文字大小时原地重绘而无需给 `MainView` 挂 `.id(...)` 重建窗口（不中断正在播放的视频）。
enum TwinTextScale {
    private final class Store: Observable, @unchecked Sendable {
        let registrar = ObservationRegistrar()
        let storage = Mutex<Double>(1.0)
        var value: Double { storage.withLock { $0 } }
    }

    private static let store = Store()

    static var current: Double {
        store.registrar.access(store, keyPath: \.value)
        return store.value
    }

    static func set(_ size: TwinTextSize) {
        let next = size.scale
        let changed = store.storage.withLock { $0 != next }
        guard changed else { return }
        store.registrar.withMutation(of: store, keyPath: \.value) {
            store.storage.withLock { $0 = next }
        }
    }

    /// 按保存的设置值套用。App 在求值场景前调用（见 TwinTVApp.body），通过 Observation 通知界面原地更新。
    static func apply(setting: String?) {
        set(TwinTextSize(setting: setting))
    }

    /// 启动时按保存的设置套用。
    static func restore() {
        apply(setting: UserDefaults.standard.string(forKey: TwinTextSize.settingKey))
    }
}
