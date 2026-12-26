import Foundation
import Testing
@testable import TwinTV

@Suite("系统集成：菜单栏命令、NowPlaying 与导航")
@MainActor
struct SystemIntegrationTests {
    @Test("PlaybackCenter.isOwner 准确反映当前活跃播放者并在切换与释放后更新")
    func playbackCenterOwnerTracking() {
        let a = NSObject()
        let b = NSObject()
        var aStopped = false

        PlaybackCenter.shared.claim(owner: a) { aStopped = true }
        #expect(PlaybackCenter.shared.isOwner(a))
        #expect(!PlaybackCenter.shared.isOwner(b))

        PlaybackCenter.shared.claim(owner: b) {}
        #expect(aStopped)
        #expect(!PlaybackCenter.shared.isOwner(a))
        #expect(PlaybackCenter.shared.isOwner(b))

        PlaybackCenter.shared.release(owner: a)
        #expect(PlaybackCenter.shared.isOwner(b))

        PlaybackCenter.shared.release(owner: b)
        #expect(!PlaybackCenter.shared.isOwner(b))
    }

    @Test("PlaybackCenter 在实际播放期间持有防息屏断言并在暂停、切换与释放时立刻释放")
    func playbackCenterDisplaySleepAssertionLifecycle() {
        #expect(PlaybackCenter.displaySleepOptions == .idleDisplaySleepDisabled)
        #expect(!PlaybackCenter.displaySleepOptions.contains(.userInitiated))
        #expect(!PlaybackCenter.displaySleepOptions.contains(.latencyCritical))

        let center = PlaybackCenter()
        var beginCount = 0
        var endCount = 0
        center.beginSleepActivity = { _ in
            beginCount += 1
            return NSObject()
        }
        center.endSleepActivity = { _ in
            endCount += 1
        }

        let playerA = NSObject()
        let playerB = NSObject()

        center.claim(owner: playerA) {}
        #expect(!center.preventsDisplaySleep)
        #expect(beginCount == 0)

        // 播放时申请一次，重复通知不重复申请。
        center.setPlaying(true, owner: playerA)
        center.setPlaying(true, owner: playerA)
        #expect(center.preventsDisplaySleep)
        #expect(beginCount == 1)
        #expect(endCount == 0)

        // 非当前 owner 的通知被忽略。
        center.setPlaying(false, owner: playerB)
        #expect(center.preventsDisplaySleep)
        #expect(endCount == 0)

        // 暂停立刻释放。
        center.setPlaying(false, owner: playerA)
        #expect(!center.preventsDisplaySleep)
        #expect(endCount == 1)

        // 再次播放并切换到另一个播放者时，自动释放前一个断言。
        center.setPlaying(true, owner: playerA)
        #expect(beginCount == 2)
        center.claim(owner: playerB) {}
        #expect(!center.preventsDisplaySleep)
        #expect(endCount == 2)

        // 释放当前播放者时同步释放断言。
        center.setPlaying(true, owner: playerB)
        #expect(beginCount == 3)
        center.release(owner: playerB)
        #expect(!center.preventsDisplaySleep)
        #expect(endCount == 3)
    }

    @Test("睡眠定时器只暂停当前视频，不销毁播放器或下一首操作")
    func sleepTimerKeepsCurrentSession() {
        let center = PlaybackCenter()
        let owner = NSObject()
        var pauses = 0
        var stops = 0
        center.claim(owner: owner, pause: { pauses += 1 }) { stops += 1 }
        center.pauseActive()
        #expect(pauses == 1 && stops == 0)
        #expect(center.isOwner(owner) && center.hasActivePlayer)
        center.stopAll()
        #expect(stops == 1 && !center.hasActivePlayer)
        center.pauseActive()
        #expect(pauses == 1)
    }

    @Test("NowPlaying 支持自定义播放器控制回调且 clear 不误清其他播放者")
    func nowPlayingSupportsCustomController() {
        let ownerA = NSObject()
        let ownerB = NSObject()
        var played = false
        var paused = false
        var toggled = false
        var seekedTo: Double = -1
        var nextCalls = 0

        NowPlaying.update(
            owner: ownerA,
            title: "YouTube Test",
            artist: "Test Channel",
            elapsed: 12,
            duration: 120,
            rate: 1,
            play: { played = true },
            pause: { paused = true },
            togglePlayPause: { toggled = true },
            seek: { seekedTo = $0 }, next: { nextCalls += 1 }
        )

        #expect(NowPlaying.current?.owner == ObjectIdentifier(ownerA))
        NowPlaying.current?.play()
        NowPlaying.current?.pause()
        NowPlaying.current?.togglePlayPause()
        NowPlaying.current?.seek(42)
        NowPlaying.current?.next?()
        #expect(played && paused && toggled && seekedTo == 42 && nextCalls == 1)

        // 其他 owner 调用 clear 不会清掉当前 ownerA。
        NowPlaying.clear(owner: ownerB)
        #expect(NowPlaying.current?.owner == ObjectIdentifier(ownerA))

        NowPlaying.clear(owner: ownerA)
        #expect(NowPlaying.current == nil)
        NowPlaying.current?.next?()
        #expect(nextCalls == 1)
    }

    @Test("启动前过滤已经停用的平台，不能让旧的启动页先访问网络")
    func preventDisabledLaunchPage() {
        for item in MainView.Section.allCases {
            #expect(item.enabledDestination(bilibili: true, youtube: true) == item)
            #expect(item.enabledDestination(bilibili: true, youtube: false) == (item.isYouTube ? .home : item))
            #expect(item.enabledDestination(bilibili: false, youtube: true) == (item.isYouTube || item.isMusic ? item : .ytHome))
            #expect(!item.isEnabled(bilibili: false, youtube: false))
        }
    }

    @Test("冷启动链接只等待对应平台的凭据恢复")
    func waitForLinkOwner() throws {
        let yt = try #require(URL(string: "twintv://youtube/0ZozwjqRTt4?t=48"))
        let bili = try #require(URL(string: "twintv://video/BV1xx411c7mD?p=2"))
        #expect(MainView.readyLink(yt, waitingFor: [.bilibili, .youtube]) == nil)
        #expect(MainView.readyLink(yt, waitingFor: [.bilibili]) == yt)
        #expect(MainView.readyLink(bili, waitingFor: [.bilibili]) == nil)
        #expect(MainView.readyLink(bili, waitingFor: [.youtube]) == bili)
        #expect(MainView.readyLink(yt, waitingFor: []) == yt)
        #expect(MainView.readyLink(nil, waitingFor: []) == nil)
        #expect(MainView.readyLink(URL(string: "twintv://other"), waitingFor: []) == nil)
    }

    @Test("MainView.resolveNavigation 正确解析全部前往菜单项并尊重平台开关")
    func mainViewNavigationResolution() {
        #expect(MainView.resolveNavigation("home", bilibiliOn: true, youtubeOn: true) == .section(.home))
        #expect(MainView.resolveNavigation("dynamic", bilibiliOn: true, youtubeOn: true) == .section(.dynamic))
        #expect(MainView.resolveNavigation("mine", bilibiliOn: true, youtubeOn: true) == .section(.mine))
        #expect(MainView.resolveNavigation("youtube", bilibiliOn: true, youtubeOn: true) == .section(.ytHome))
        #expect(MainView.resolveNavigation("ytSubscriptions", bilibiliOn: true, youtubeOn: true) == .section(.ytSubscriptions))
        #expect(MainView.resolveNavigation("ytLibrary", bilibiliOn: true, youtubeOn: true) == .section(.ytLibrary))
        #expect(MainView.resolveNavigation("queue", bilibiliOn: true, youtubeOn: true) == .queue)
        #expect(MainView.resolveNavigation("downloads", bilibiliOn: true, youtubeOn: true) == .downloads)
        #expect(MainView.resolveNavigation("unknown", bilibiliOn: true, youtubeOn: true) == nil)

        // 关掉 YouTube 时，YouTube 栏目不可跳转，但播放清单依然可用。
        #expect(MainView.resolveNavigation("ytSubscriptions", bilibiliOn: true, youtubeOn: false) == nil)
        #expect(MainView.resolveNavigation("ytLibrary", bilibiliOn: true, youtubeOn: false) == nil)
        #expect(MainView.resolveNavigation("queue", bilibiliOn: false, youtubeOn: true) == .queue)

        // 关掉 B 站时，B 站栏目与下载列表不可跳转。
        #expect(MainView.resolveNavigation("home", bilibiliOn: false, youtubeOn: true) == nil)
        #expect(MainView.resolveNavigation("downloads", bilibiliOn: false, youtubeOn: true) == nil)
    }
}
