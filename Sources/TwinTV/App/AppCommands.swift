import SwiftUI

/// 菜单栏命令发出的通知；播放器与主窗口各自订阅自己负责的那部分。
extension Notification.Name {
    static let twinTogglePlay = Notification.Name("twintv.togglePlay")
    static let twinToggleFullScreen = Notification.Name("twintv.toggleFullScreen")
    static let twinTogglePictureInPicture = Notification.Name("twintv.togglePictureInPicture")
    static let twinSeekBy = Notification.Name("twintv.seekBy")
    static let twinNavigate = Notification.Name("twintv.navigate")
    static let twinOpenSearch = Notification.Name("twintv.openSearch")
    static let twinOpenCommandPalette = Notification.Name("twintv.openCommandPalette")
    static let twinOpenURLPrompt = Notification.Name("twintv.openURLPrompt")
    static let twinScreenshot = Notification.Name("twintv.screenshot")
    static let twinToggleGIF = Notification.Name("twintv.toggleGIF")
    static let twinAddBookmark = Notification.Name("twintv.addBookmark")
    static let twinABLoopMark = Notification.Name("twintv.abLoopMark")
    static let twinStepFrame = Notification.Name("twintv.stepFrame")
    static let twinToggleMusicMode = Notification.Name("twintv.toggleMusicMode")
    static let twinToggleMiniPlayer = Notification.Name("twintv.toggleMiniPlayer")
}

/// 统一的菜单栏：播放器操作与页面导航都有固定的位置与快捷键，和播放器控件、侧栏的按钮一一对应。
struct TwinCommands: Commands {
    @AppStorage(DanmakuSettings.Key.on) private var danmakuOn = true
    @AppStorage(EnhanceSettings.superResolutionKey) private var superResolution = false
    @AppStorage(EnhanceSettings.interpolationKey) private var interpolation = false
    @ObservedObject private var center = PlaybackMenuState.shared
    // 读取这些键让菜单在快捷键改动后重建。
    @AppStorage(ShortcutCommand.playPause.key) private var s1 = ""
    @AppStorage(ShortcutCommand.seekBackward.key) private var s2 = ""
    @AppStorage(ShortcutCommand.seekForward.key) private var s3 = ""
    @AppStorage(ShortcutCommand.toggleDanmaku.key) private var s4 = ""
    @AppStorage(ShortcutCommand.fullScreen.key) private var s5 = ""
    @AppStorage(ShortcutCommand.pictureInPicture.key) private var s6 = ""
    @AppStorage(ShortcutCommand.screenshot.key) private var s7 = ""
    @AppStorage(ShortcutCommand.search.key) private var s8 = ""
    @AppStorage(PlayerPreferences.seekStepKey) private var seekStep = 10.0

    var body: some Commands {
        CommandMenu("播放") {
            Button("播放 / 暂停") { post(.twinTogglePlay) }
                .twinShortcut(.playPause)
                .disabled(!center.hasActivePlayer)
            Button("快退 \(Int(seekStep)) 秒") { NotificationCenter.default.post(name: .twinSeekBy, object: -seekStep) }
                .twinShortcut(.seekBackward)
                .disabled(!center.hasActivePlayer)
            Button("快进 \(Int(seekStep)) 秒") { NotificationCenter.default.post(name: .twinSeekBy, object: seekStep) }
                .twinShortcut(.seekForward)
                .disabled(!center.hasActivePlayer)
            Button("上一帧（,）") { NotificationCenter.default.post(name: .twinStepFrame, object: -1.0) }
                .disabled(!center.hasActivePlayer)
            Button("下一帧（.）") { NotificationCenter.default.post(name: .twinStepFrame, object: 1.0) }
                .disabled(!center.hasActivePlayer)
            Divider()
            Toggle("显示弹幕", isOn: $danmakuOn)
                .twinShortcut(.toggleDanmaku)
                .disabled(!center.hasActivePlayer)
            Button("全屏") { post(.twinToggleFullScreen) }
                .twinShortcut(.fullScreen)
                .disabled(!center.hasActivePlayer)
            Button("画中画") { post(.twinTogglePictureInPicture) }
                .twinShortcut(.pictureInPicture)
                .disabled(!center.hasActivePlayer)
            Button("截图") { post(.twinScreenshot) }
                .twinShortcut(.screenshot)
                .disabled(!center.hasActivePlayer)
            Button("录制 / 停止 GIF") { post(.twinToggleGIF) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(!center.hasActivePlayer)
            Button("记录时间点书签") { post(.twinAddBookmark) }
                .keyboardShortcut("b", modifiers: .command)
                .disabled(!center.hasActivePlayer)
            Button("A-B 片段循环标记") { post(.twinABLoopMark) }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!center.hasActivePlayer)
            Button("音乐模式 / 同步歌词") { post(.twinToggleMusicMode) }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!center.hasActivePlayer)
            Button("应用内小窗 / 恢复") { post(.twinToggleMiniPlayer) }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(!center.hasActivePlayer)
            Divider()
            Toggle("AI 超分", isOn: $superResolution)
                .disabled(!EnhanceSettings.superResolutionSupported)
            Toggle("AI 插帧", isOn: $interpolation)
                .disabled(!EnhanceSettings.interpolationSupported)
            Divider()
            Menu(center.sleepTimerLabel.map { "睡眠定时（\($0)）" } ?? "睡眠定时") {
                ForEach(SleepTimer.Preset.allCases.filter { $0 != .off }) { preset in
                    Button(preset.title) { SleepTimer.shared.start(minutes: preset.rawValue) }
                }
                if center.sleepTimerLabel != nil {
                    Divider()
                    Button("取消定时") { SleepTimer.shared.cancel() }
                }
            }
        }
        CommandMenu("前往") {
            Button("哔哩哔哩 · 首页") { navigate("home") }.keyboardShortcut("1", modifiers: .command)
            Button("哔哩哔哩 · 动态") { navigate("dynamic") }.keyboardShortcut("2", modifiers: .command)
            Button("哔哩哔哩 · 我的") { navigate("mine") }.keyboardShortcut("3", modifiers: .command)
            Divider()
            Button("YouTube · 首页") { navigate("youtube") }.keyboardShortcut("4", modifiers: .command)
            Button("YouTube · 订阅") { navigate("ytSubscriptions") }.keyboardShortcut("5", modifiers: .command)
            Button("YouTube · 媒体库") { navigate("ytLibrary") }.keyboardShortcut("6", modifiers: .command)
            Divider()
            Button("音乐空间") { navigate("music") }.keyboardShortcut("7", modifiers: .command)
            Divider()
            Button("播放清单") { navigate("queue") }.keyboardShortcut("l", modifiers: .command)
            Button("下载列表") { navigate("downloads") }.keyboardShortcut("j", modifiers: .command)
            Button("打开链接…") { post(.twinOpenURLPrompt) }.keyboardShortcut("o", modifiers: .command)
            Button("命令面板") { post(.twinOpenCommandPalette) }.keyboardShortcut("k", modifiers: .command)
            Button("搜索") { post(.twinOpenSearch) }.twinShortcut(.search)
        }
    }

    private func post(_ name: Notification.Name) { NotificationCenter.default.post(name: name, object: nil) }
    private func navigate(_ section: String) { NotificationCenter.default.post(name: .twinNavigate, object: section) }
}
