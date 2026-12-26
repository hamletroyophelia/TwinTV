import AppKit
import SwiftUI

@main
struct TwinTVApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage(GeneralSettings.appearanceKey) private var appearance = 0
    /// 文字大小通过 `TwinTextScale` 的 Observation 通知界面原地更新，不再重建主窗口。
    @AppStorage(TwinTextSize.settingKey) private var textSize = TwinTextSize.standard.rawValue
    @AppStorage(FontSettings.systemFontKey) private var systemFont = ""

    var body: some Scene {
        // 同步到响应式全局状态：`TwinFont` 与 `TwinTheme` 会通知使用它们的视图原地重绘，不中断正在播放的视频。
        let _ = TwinTextScale.apply(setting: textSize)
        let _ = TwinThemeMode.apply(setting: appearance)
        WindowGroup("TwinTV") {
            TwinTVLaunchView()
                .font(systemFont.isEmpty ? nil : Font.custom(systemFont, size: TwinFont.Size.body))
                .preferredColorScheme(GeneralSettings.colorScheme(for: appearance))
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        // 启动时总是显示主窗口：不依赖系统的窗口恢复（上次若在窗口隐藏时退出，恢复后会一个窗口都没有）。
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
        .commands { TwinCommands() }

        Settings {
            SettingsView()
                .font(systemFont.isEmpty ? nil : Font.custom(systemFont, size: TwinFont.Size.body))
                .preferredColorScheme(GeneralSettings.colorScheme(for: appearance))
        }
    }

    init() {
        if CommandLine.arguments.dropFirst().elementsEqual(["--verify-installation"]) { InstallationCheck.run() }
        TwinTextScale.restore()
        TwinThemeMode.apply(setting: UserDefaults.standard.integer(forKey: GeneralSettings.appearanceKey))
        AppSettings.registerDefaults()
        _ = FontSettings.registerImportedFonts()
        DanmakuSettings.registerDefaults()
        EnhanceSettings.registerDefaults()
        YouTubeSettings.register()
        PlayerPreferences.registerDefaults()
        SubtitleTranslator.registerDefaults()
        Anime4K.registerDefaults()
        FeedFilter.registerDefaults()
        SponsorBlock.registerDefaults()
        MediaCache.registerDefaults()
        RenderGovernor.registerDefaults()
        RecTuning.registerDefaults()
        DownloadSettings.registerDefaults()
        HoldToSpeedMonitor.shared.install()
    }
}

/// `swift run` 启动的可执行文件默认不是前台 App；这里把它设成普通 App 并激活窗口。
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            PlaybackCenter.shared.stopAll()
            DownloadManager.shared.flush()
            BookmarkStore.shared.flush()
            InterestStore.shared.flush()
        }
    }
}
