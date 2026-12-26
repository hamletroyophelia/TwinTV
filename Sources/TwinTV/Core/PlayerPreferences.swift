import AVKit
import AppKit
import SwiftUI

/// 播放器的可配置项：鼠标操作、快捷键、播放器行为、截图、缓存。都存在 UserDefaults，设置窗口与播放器共用。
enum PlayerPreferences {
    // MARK: 鼠标

    /// 鼠标操作可以绑定的动作。单击画面默认播放/暂停，双击默认全屏（与 QuickTime Player 一致）；其余默认为“无”。
    enum MouseAction: String, CaseIterable, Identifiable, Sendable {
        case none, playPause, fullScreen, seekForward, seekBackward, volumeUp, volumeDown, toggleDanmaku,
            pictureInPicture, screenshot, toggleMute, holdSpeed

        var id: String { rawValue }
        var title: String {
            switch self {
            case .none: "无"
            case .playPause: "播放 / 暂停"
            case .fullScreen: "全屏 / 退出全屏"
            case .seekForward: "快进"
            case .seekBackward: "快退"
            case .volumeUp: "音量加"
            case .volumeDown: "音量减"
            case .toggleDanmaku: "显示 / 隐藏弹幕"
            case .pictureInPicture: "画中画"
            case .screenshot: "截图"
            case .toggleMute: "静音"
            case .holdSpeed: "按住时加速播放"
            }
        }
    }

    /// 可绑定的鼠标操作。
    enum MouseTrigger: String, CaseIterable, Identifiable, Sendable {
        case singleClick, doubleClick, longPress, scrollUp, scrollDown, sideBack, sideForward, middleClick

        var id: String { rawValue }
        var title: String {
            switch self {
            case .singleClick: "单击画面"
            case .doubleClick: "双击画面"
            case .longPress: "长按画面"
            case .scrollUp: "滚轮向上"
            case .scrollDown: "滚轮向下"
            case .middleClick: "中键"
            case .sideBack: "侧键（后退键）"
            case .sideForward: "侧键（前进键）"
            }
        }
        var key: String { "mouse." + rawValue }
        var defaultAction: MouseAction {
            switch self {
            case .singleClick: .playPause
            case .doubleClick: .fullScreen
            default: .none
            }
        }
    }

    static func action(for trigger: MouseTrigger) -> MouseAction {
        MouseAction(rawValue: UserDefaults.standard.string(forKey: trigger.key) ?? "") ?? trigger.defaultAction
    }

    static var anyMouseActionEnabled: Bool {
        MouseTrigger.allCases.contains { action(for: $0) != .none }
    }

    // MARK: 播放器行为

    /// 预缓冲时长（秒）：0 = 系统自动；越大越不容易卡，但更占流量与内存。
    static let forwardBufferKey = "player.forwardBuffer"
    static var forwardBuffer: Double { UserDefaults.standard.double(forKey: forwardBufferKey) }
    static let seekStepKey = "player.seekStep"
    static let volumeStepKey = "player.volumeStep"
    static let chromeHideDelayKey = "player.chromeHideDelay"
    static let pipHidesAppKey = "player.pipHidesApp"

    static let seekSteps: [Double] = [5, 10, 15, 30, 60]
    static func validSeekStep(_ value: Double) -> Double { seekSteps.contains(value) ? value : 10 }
    static var seekStep: Double { validSeekStep(UserDefaults.standard.double(forKey: seekStepKey)) }
    static var volumeStep: Double { UserDefaults.standard.double(forKey: volumeStepKey) }
    /// 0 表示不自动隐藏。
    static var chromeHideDelay: Double { UserDefaults.standard.double(forKey: chromeHideDelayKey) }
    static var pipHidesApp: Bool { UserDefaults.standard.bool(forKey: pipHidesAppKey) }

    // MARK: 记住的播放状态（音量、静音、倍速）

    static let savedVolumeKey = "player.savedVolume"
    static let savedMutedKey = "player.savedMuted"
    static let savedRateKey = "player.savedRate"
    /// 长按加速的倍速（默认 2×）。
    static let holdRateKey = "player.holdRate"
    static var holdRate: Double {
        let r = UserDefaults.standard.double(forKey: holdRateKey)
        return r > 0 ? r : 2
    }

    static var savedVolume: Double { UserDefaults.standard.double(forKey: savedVolumeKey) }
    static var savedMuted: Bool { UserDefaults.standard.bool(forKey: savedMutedKey) }
    static var savedRate: Double {
        let r = UserDefaults.standard.double(forKey: savedRateKey)
        return r > 0 ? r : 1
    }

    // MARK: 画面比例

    /// 播放器画面填充模式：适应（完整显示）、铺满裁剪（去黑边，适合 21:9 或刘海屏）、拉伸铺满。
    enum VideoGravityMode: String, CaseIterable, Identifiable, Sendable {
        case aspect, fill, stretch

        var id: String { rawValue }
        var title: String {
            switch self {
            case .aspect: "适应"
            case .fill: "铺满裁剪"
            case .stretch: "拉伸铺满"
            }
        }
        var gravity: AVLayerVideoGravity {
            switch self {
            case .aspect: .resizeAspect
            case .fill: .resizeAspectFill
            case .stretch: .resize
            }
        }
    }

    static let videoMirrorKey = "player.videoMirror"
    static let videoRotationKey = "player.videoRotation"

    /// 画面镜像与旋转变换（适合舞蹈教学、竖屏转横屏或倒置片源）。
    struct VideoTransform: Equatable, Sendable {
        var isMirrored: Bool = false
        /// 规范化到 0 / 90 / 180 / 270 度。
        var rotationDegrees: Int = 0

        init(isMirrored: Bool = false, rotationDegrees: Int = 0) {
            self.isMirrored = isMirrored
            let normalized = ((rotationDegrees % 360) + 360) % 360
            self.rotationDegrees = (normalized / 90) * 90
        }

        var isIdentity: Bool { !isMirrored && rotationDegrees == 0 }

        var summary: String {
            var parts: [String] = []
            if isMirrored { parts.append("镜像") }
            if rotationDegrees != 0 { parts.append("\(rotationDegrees)°") }
            return parts.isEmpty ? "正常" : parts.joined(separator: " · ")
        }

        mutating func rotateClockwise() {
            rotationDegrees = (rotationDegrees + 90) % 360
        }

        mutating func reset() {
            isMirrored = false
            rotationDegrees = 0
        }

        /// 生成围绕视图中心旋转与水平翻转的 `CATransform3D`。
        func layerTransform() -> CATransform3D {
            var t = CATransform3DIdentity
            if rotationDegrees != 0 {
                let radians = -CGFloat(rotationDegrees) * .pi / 180
                t = CATransform3DRotate(t, radians, 0, 0, 1)
            }
            if isMirrored {
                t = CATransform3DScale(t, -1, 1, 1)
            }
            return t
        }

        static var current: VideoTransform {
            let d = UserDefaults.standard
            return VideoTransform(
                isMirrored: d.bool(forKey: videoMirrorKey),
                rotationDegrees: d.integer(forKey: videoRotationKey))
        }
    }

    static let videoGravityKey = "player.videoGravity"
    static var videoGravityMode: VideoGravityMode {
        VideoGravityMode(rawValue: UserDefaults.standard.string(forKey: videoGravityKey) ?? "") ?? .aspect
    }
    static var videoGravity: AVLayerVideoGravity { videoGravityMode.gravity }

    // MARK: HDR 显示

    /// HDR / 杜比视界画面的亮度：
    /// auto（默认）：内嵌播放器色调映射为 SDR（同 wiliwili / mpv 的效果），全屏时用“柔和 HDR”；
    /// soft：始终柔和；full：始终完整 HDR（XDR 屏上高光非常亮）；sdr：转为普通画面。
    static let hdrDisplayKey = "player.hdrDisplay"

    @MainActor
    static func applyHDRDisplay(to view: AVPlayerView, fullScreen: Bool = false) {
        guard #available(macOS 26, *) else { return }
        let mode = UserDefaults.standard.string(forKey: hdrDisplayKey) ?? "auto"
        // 除“交给系统”外，HDR 画面由 HDRVideoView 自己色调映射并绘制，下面的 AVPlayerView 不必开 EDR。
        if mode != "system" {
            view.preferredDisplayDynamicRange = .standard
            return
        }
        // 交给系统：AVKit 自行决定（XDR 屏上可能用到完整亮度）。
        _ = fullScreen
        view.preferredDisplayDynamicRange = .automatic
    }

    // MARK: 截图

    static let screenshotFolderKey = "screenshot.folder"
    static let screenshotFormatKey = "screenshot.format"
    static let screenshotCopyKey = "screenshot.copyToClipboard"

    static var screenshotFolder: URL {
        if let path = UserDefaults.standard.string(forKey: screenshotFolderKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("双台", isDirectory: true)
    }

    static var screenshotIsJPEG: Bool { UserDefaults.standard.string(forKey: screenshotFormatKey) == "jpeg" }

    static func registerDefaults() {
        var defaults: [String: Any] = [
            seekStepKey: 10.0, volumeStepKey: 0.05, chromeHideDelayKey: 2.5, pipHidesAppKey: true,
            screenshotFormatKey: "png", screenshotCopyKey: true,
            hdrDisplayKey: "auto", videoGravityKey: VideoGravityMode.aspect.rawValue,
            savedVolumeKey: 1.0, savedMutedKey: false, savedRateKey: 1.0, holdRateKey: 2.0,
        ]
        for trigger in MouseTrigger.allCases { defaults[trigger.key] = trigger.defaultAction.rawValue }
        for command in ShortcutCommand.allCases { defaults[command.key] = command.defaultShortcut.storage }
        UserDefaults.standard.register(defaults: defaults)
    }
}

// MARK: - 快捷键

/// 可以自定义快捷键的菜单命令。
enum ShortcutCommand: String, CaseIterable, Identifiable, Sendable {
    case playPause, seekBackward, seekForward, toggleDanmaku, fullScreen, pictureInPicture, screenshot, search

    var id: String { rawValue }
    var key: String { "shortcut." + rawValue }
    var title: String {
        switch self {
        case .playPause: "播放 / 暂停"
        case .seekBackward: "快退"
        case .seekForward: "快进"
        case .toggleDanmaku: "显示弹幕"
        case .fullScreen: "全屏"
        case .pictureInPicture: "画中画"
        case .screenshot: "截图"
        case .search: "搜索"
        }
    }

    var defaultShortcut: StoredShortcut {
        switch self {
        case .playPause: StoredShortcut(key: " ", modifiers: [])
        case .seekBackward: StoredShortcut(key: "←", modifiers: [])
        case .seekForward: StoredShortcut(key: "→", modifiers: [])
        case .toggleDanmaku: StoredShortcut(key: "d", modifiers: [])
        case .fullScreen: StoredShortcut(key: "f", modifiers: [])
        case .pictureInPicture: StoredShortcut(key: "p", modifiers: [.command, .shift])
        case .screenshot: StoredShortcut(key: "s", modifiers: [.command, .shift])
        case .search: StoredShortcut(key: "f", modifiers: [.command])
        }
    }

    /// 当前快捷键；nil 表示已清除（菜单项没有快捷键）。
    var shortcut: StoredShortcut? {
        StoredShortcut(storage: UserDefaults.standard.string(forKey: key) ?? defaultShortcut.storage)
    }
}

/// 存成字符串的快捷键：“修饰键位|按键”，例如 "cs|s" 为 ⌘⇧S；空字符串表示无。
struct StoredShortcut: Equatable, Sendable {
    var key: String
    var modifiers: NSEvent.ModifierFlags

    init(key: String, modifiers: NSEvent.ModifierFlags) {
        self.key = key
        self.modifiers = modifiers.intersection([.command, .shift, .option, .control])
    }

    init?(storage: String) {
        guard !storage.isEmpty else { return nil }
        let parts = storage.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        var m: NSEvent.ModifierFlags = []
        if parts[0].contains("c") { m.insert(.command) }
        if parts[0].contains("s") { m.insert(.shift) }
        if parts[0].contains("o") { m.insert(.option) }
        if parts[0].contains("t") { m.insert(.control) }
        self.init(key: parts[1], modifiers: m)
    }

    var storage: String {
        var m = ""
        if modifiers.contains(.command) { m += "c" }
        if modifiers.contains(.shift) { m += "s" }
        if modifiers.contains(.option) { m += "o" }
        if modifiers.contains(.control) { m += "t" }
        return m + "|" + key
    }

    /// 显示用：⌃⌥⇧⌘ + 键名。
    var display: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        switch key {
        case " ": s += "空格"
        default: s += key.uppercased()
        }
        return s
    }

    var keyEquivalent: KeyEquivalent {
        switch key {
        case " ": .space
        case "←": .leftArrow
        case "→": .rightArrow
        case "↑": .upArrow
        case "↓": .downArrow
        case "⏎": .return
        default: KeyEquivalent(Character(key))
        }
    }

    var eventModifiers: EventModifiers {
        var m: EventModifiers = []
        if modifiers.contains(.command) { m.insert(.command) }
        if modifiers.contains(.shift) { m.insert(.shift) }
        if modifiers.contains(.option) { m.insert(.option) }
        if modifiers.contains(.control) { m.insert(.control) }
        return m
    }

    /// 从按键事件得到快捷键（录制时用）。
    init?(event: NSEvent) {
        let key: String
        switch event.keyCode {
        case 49: key = " "
        case 123: key = "←"
        case 124: key = "→"
        case 126: key = "↑"
        case 125: key = "↓"
        case 36: key = "⏎"
        default:
            guard let chars = event.charactersIgnoringModifiers?.lowercased(), let first = chars.first,
                first.isLetter || first.isNumber || first.isPunctuation || first.isSymbol
            else { return nil }
            key = String(first)
        }
        self.init(key: key, modifiers: event.modifierFlags)
    }
}

extension View {
    /// 按设置里的快捷键绑定；清除了就不绑定；正在输入或打开上层浮层时暂停无修饰键快捷键。
    @ViewBuilder
    func twinShortcut(_ command: ShortcutCommand) -> some View {
        if let s = command.shortcut, !(PlaybackMenuState.shared.suppressesPlainShortcuts && s.eventModifiers.isEmpty) {
            keyboardShortcut(s.keyEquivalent, modifiers: s.eventModifiers)
        } else {
            self
        }
    }
}
